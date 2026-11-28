#!/usr/bin/env python3
"""Switch a go2rtc stream between high and low camera RTSP URLs based on Wi-Fi strength."""

import json
import logging
import os
import signal
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
    datefmt="%Y-%m-%dT%H:%M:%S",
)
log = logging.getLogger("yi-adaptive-stream")

_running = True


def _stop(_signum, _frame):
    global _running
    _running = False


def env_int(name, default):
    return int(os.environ.get(name, str(default)))


def load_config():
    camera_ip = os.environ.get("CAMERA_IP", "192.168.1.59").strip()
    high_url = os.environ.get("HIGH_RTSP_URL", f"rtsp://{camera_ip}/ch0_0.h264").strip()
    low_url = os.environ.get("LOW_RTSP_URL", f"rtsp://{camera_ip}/ch0_1.h264").strip()
    return {
        "camera_ip": camera_ip,
        "status_url": os.environ.get(
            "CAMERA_STATUS_URL", f"http://{camera_ip}/cgi-bin/status.json"
        ).strip(),
        "go2rtc_api": os.environ.get("GO2RTC_API", "http://127.0.0.1:1984").rstrip("/"),
        "stream_name": os.environ.get("STREAM_NAME", "cam_raw").strip(),
        "high_url": high_url,
        "low_url": low_url,
        "low_threshold": env_int("LOW_THRESHOLD", 45),
        "high_threshold": env_int("HIGH_THRESHOLD", 60),
        "low_streak": env_int("LOW_STREAK", 3),
        "high_streak": env_int("HIGH_STREAK", 5),
        "poll_interval": env_int("POLL_INTERVAL", 10),
        "http_timeout": env_int("HTTP_TIMEOUT", 5),
    }


def fetch_json(url, timeout, method="GET"):
    req = urllib.request.Request(url, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        body = resp.read().decode("utf-8", errors="replace")
        return json.loads(body) if body.strip() else {}


def read_wlan_strength(status_url, timeout):
    """Return integer wlan_strength from status.json, or None on error/missing field."""
    data = fetch_json(status_url, timeout=timeout)
    raw = data.get("wlan_strength")
    if raw is None or str(raw).strip() == "":
        return None
    return int(float(str(raw).strip()))


def get_current_source(go2rtc_api, stream_name, timeout):
    """Return the first configured producer URL for stream_name in go2rtc, or None."""
    streams = fetch_json(f"{go2rtc_api}/api/streams", timeout=timeout)
    info = streams.get(stream_name)
    if not isinstance(info, dict):
        return None
    producers = info.get("producers") or []
    if not producers:
        return None
    return producers[0].get("url")


def set_stream_source(go2rtc_api, stream_name, src_url, timeout):
    """Replace stream_name's producer in go2rtc with src_url."""
    query = urllib.parse.urlencode({"name": stream_name, "src": src_url})
    url = f"{go2rtc_api}/api/streams?{query}"
    req = urllib.request.Request(url, method="PUT")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        resp.read()


def main():
    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    cfg = load_config()
    if cfg["low_threshold"] >= cfg["high_threshold"]:
        raise ValueError("LOW_THRESHOLD must be less than HIGH_THRESHOLD")

    log.info(
        "Watching %s (low<%d for %d polls -> %s; high>=%d for %d polls -> %s)",
        cfg["status_url"],
        cfg["low_threshold"],
        cfg["low_streak"],
        cfg["low_url"],
        cfg["high_threshold"],
        cfg["high_streak"],
        cfg["high_url"],
    )

    desired_tier = "high"
    low_count = 0
    high_count = 0
    last_error = None

    while _running:
        strength = None
        try:
            strength = read_wlan_strength(cfg["status_url"], cfg["http_timeout"])
            if last_error is not None:
                log.info("Camera status recovered (wlan_strength=%s)", strength)
                last_error = None
        except (urllib.error.URLError, TimeoutError, OSError, ValueError, json.JSONDecodeError) as exc:
            err_msg = str(exc)
            if err_msg != last_error:
                log.warning("Camera status check failed: %s", err_msg)
                last_error = err_msg

        if strength is None:
            low_count += 1
            high_count = 0
        elif strength < cfg["low_threshold"]:
            low_count += 1
            high_count = 0
        elif strength >= cfg["high_threshold"]:
            high_count += 1
            low_count = 0
        else:
            # Hysteresis band: keep current tier and reset transition streaks.
            low_count = 0
            high_count = 0

        if desired_tier != "low" and low_count >= cfg["low_streak"]:
            desired_tier = "low"
            log.info(
                "Switching to low stream (wlan_strength=%s, streak=%d)",
                strength,
                low_count,
            )
        elif desired_tier != "high" and high_count >= cfg["high_streak"]:
            desired_tier = "high"
            log.info(
                "Switching to high stream (wlan_strength=%s, streak=%d)",
                strength,
                high_count,
            )

        target_url = cfg["low_url"] if desired_tier == "low" else cfg["high_url"]
        try:
            current_url = get_current_source(
                cfg["go2rtc_api"], cfg["stream_name"], cfg["http_timeout"]
            )
            if current_url != target_url:
                set_stream_source(
                    cfg["go2rtc_api"], cfg["stream_name"], target_url, cfg["http_timeout"]
                )
                log.info("Updated go2rtc stream %s -> %s", cfg["stream_name"], target_url)
        except (urllib.error.URLError, TimeoutError, OSError, ValueError, json.JSONDecodeError) as exc:
            log.warning("go2rtc sync failed: %s", exc)

        for _ in range(cfg["poll_interval"]):
            if not _running:
                break
            time.sleep(1)

    log.info("Stopped.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
