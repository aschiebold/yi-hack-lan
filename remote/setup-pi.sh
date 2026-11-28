#!/usr/bin/env bash
# Run on a Raspberry Pi on the same LAN as the camera:
#   sudo ./setup-pi.sh <cloudflare-tunnel-token> [rtsp-url]
#
# Installs go2rtc (pulls the camera's RTSP stream and serves a browser player on
# 127.0.0.1:1984) and cloudflared (carries that port out through a Cloudflare
# Tunnel). Nothing is opened on the router, and the camera firmware is unchanged.
set -euo pipefail

TOKEN="${1:-}"
RTSP_URL="${2:-rtsp://192.168.1.59/ch0_0.h264}"
GO2RTC_VERSION="v1.9.14"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo." >&2
  exit 1
fi
if [ -z "$TOKEN" ]; then
  echo "Usage: sudo $0 <cloudflare-tunnel-token> [rtsp-url]" >&2
  exit 1
fi

case "$(uname -m)" in
  aarch64) GO2RTC_ASSET=go2rtc_linux_arm64 ;;
  armv7l)  GO2RTC_ASSET=go2rtc_linux_arm ;;
  armv6l)  GO2RTC_ASSET=go2rtc_linux_armv6 ;;
  x86_64)  GO2RTC_ASSET=go2rtc_linux_amd64 ;;
  *) echo "Unsupported CPU: $(uname -m)" >&2; exit 1 ;;
esac

echo "== go2rtc $GO2RTC_VERSION ($GO2RTC_ASSET)"
curl -fsSL -o /usr/local/bin/go2rtc \
  "https://github.com/AlexxIT/go2rtc/releases/download/$GO2RTC_VERSION/$GO2RTC_ASSET"
chmod 755 /usr/local/bin/go2rtc

id go2rtc >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin go2rtc
install -d -o go2rtc -g go2rtc /etc/go2rtc

# The API and loopback RTSP listener stay on 127.0.0.1, so the tunnel is the
# only way in. ffmpeg transcodes the camera's G.711 u-law audio to AAC so HLS
# and MSE players receive audio alongside WebRTC, while video stays copy-only.
cat > /etc/go2rtc/go2rtc.yaml <<EOF
api:
  listen: "127.0.0.1:1984"
rtsp:
  listen: "127.0.0.1:8554"
webrtc:
  listen: ":8555"
  candidates:
    - stun:8555
streams:
  cam_raw: $RTSP_URL
  cam:
    - rtsp://127.0.0.1:8554/cam_raw
    - ffmpeg:cam_raw#audio=aac
EOF
chown go2rtc:go2rtc /etc/go2rtc/go2rtc.yaml

cat > /etc/systemd/system/go2rtc.service <<'EOF'
[Unit]
Description=go2rtc camera restreamer
Wants=network-online.target
After=network-online.target

[Service]
User=go2rtc
ExecStart=/usr/local/bin/go2rtc -config /etc/go2rtc/go2rtc.yaml
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

echo "== ffmpeg"
if ! command -v ffmpeg >/dev/null 2>&1; then
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q ffmpeg
fi

echo "== cloudflared"
if ! command -v cloudflared >/dev/null 2>&1; then
  install -d -m 0755 /usr/share/keyrings
  curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
    -o /usr/share/keyrings/cloudflare-main.gpg
  echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
    > /etc/apt/sources.list.d/cloudflared.list
  apt-get update -q
  apt-get install -y -q cloudflared
fi

# A dashboard-managed tunnel. Its public hostname and Access policy live in the
# Cloudflare Zero Trust dashboard, not on the Pi.
if [ -f /etc/systemd/system/cloudflared.service ]; then
  cloudflared service uninstall || true
fi
cloudflared service install "$TOKEN"

systemctl daemon-reload
systemctl enable --now go2rtc
systemctl restart cloudflared

if [ -f "$SCRIPT_DIR/yi-adaptive-stream.py" ] && command -v python3 >/dev/null 2>&1; then
  echo "== yi-adaptive-stream"
  CAMERA_HOST="${RTSP_URL#rtsp://}"
  CAMERA_HOST="${CAMERA_HOST#*@}"
  CAMERA_HOST="${CAMERA_HOST%%/*}"
  CAMERA_HOST="${CAMERA_HOST%%:*}"

  install -m 755 "$SCRIPT_DIR/yi-adaptive-stream.py" /usr/local/bin/yi-adaptive-stream.py

  if [ ! -f /etc/default/yi-adaptive-stream ]; then
    cat > /etc/default/yi-adaptive-stream <<EOF
CAMERA_IP=$CAMERA_HOST
STREAM_NAME=cam_raw
LOW_THRESHOLD=45
HIGH_THRESHOLD=60
LOW_STREAK=3
HIGH_STREAK=5
POLL_INTERVAL=10
EOF
  fi

  cat > /etc/systemd/system/yi-adaptive-stream.service <<'EOF'
[Unit]
Description=Adaptive RTSP stream switcher for yi-hack camera
Wants=go2rtc.service
After=go2rtc.service

[Service]
User=go2rtc
EnvironmentFile=-/etc/default/yi-adaptive-stream
ExecStart=/usr/bin/python3 -u /usr/local/bin/yi-adaptive-stream.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

  # Ensure both ch0_0.h264 (high) and ch0_1.h264 (low) are enabled on the camera.
  if curl -fsS -m 5 "http://$CAMERA_HOST/cgi-bin/get_configs.sh?conf=system" | grep -q '"RTSP_STREAM":"high"'; then
    curl -fsS -m 5 -H 'Content-Type: application/json' \
      -d '{"RTSP_STREAM":"both"}' \
      "http://$CAMERA_HOST/cgi-bin/set_configs.sh?conf=system" >/dev/null || true
    curl -fsS -m 5 "http://$CAMERA_HOST/cgi-bin/service.sh?name=rtsp&action=stop" >/dev/null || true
    curl -fsS -m 4 "http://$CAMERA_HOST/cgi-bin/service.sh?name=rtsp&action=start" >/dev/null || true
  fi

  systemctl daemon-reload
  systemctl enable --now yi-adaptive-stream
fi

sleep 3
echo
systemctl --no-pager --lines=0 status go2rtc cloudflared yi-adaptive-stream || true
echo
if curl -fs http://127.0.0.1:1984/api/streams >/dev/null; then
  echo "go2rtc is up. On the Pi: curl http://127.0.0.1:1984/api/streams"
else
  echo "go2rtc did not answer yet. Check: journalctl -u go2rtc -n 50" >&2
fi
