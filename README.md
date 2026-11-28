# yi-hack LAN helpers

Small Windows scripts for a camera that is already running [yi-hack-MStar](https://github.com/roleoroleo/yi-hack-MStar). They do not replace that firmware. The first install is still the SD-card flash from that project (`home_<suffix>` and `sys_<suffix>`).

Tested on a Yi 1080p Home **6FUS**, model suffix **y203c**, hack **0.5.7**, stock home firmware **4.5.0.0C**.

## What you get

- Join a 2.4 GHz network without the Yi app or a QR code.
- Turn off the Yi cloud and the extra services, and keep the camera on the LAN.
- Install later hack releases over Wi-Fi, with the SD card left in the camera.

## Set the Wi-Fi

The camera must already be running yi-hack-MStar. `system.sh` in that firmware runs `/tmp/sd/yi-hack/startup.sh` at boot. This script writes that file. On boot it calls the camera's own `/home/yi-hack/script/configure_wifi.sh`, which stores the network name and password in the `mtd5` config partition. That writer is part of yi-hack-MStar. It accepts ASCII only, 63 bytes or less, and rejects `\` and `"`.

Camera is off the network:

```powershell
powershell -File .\Set-YiWifi.ps1 -Mode sd
```

Power the camera off, insert the FAT32 card, and power it on. It writes the network, deletes the password file, and reboots once. If the card is ignored, format it in the camera and run the script again.

Camera is already on the LAN:

```powershell
powershell -File .\Set-YiWifi.ps1 -Mode lan -CameraIp 192.168.1.10
```

That posts to `cgi-bin/wifi.sh?action=save` and then calls `cgi-bin/reboot.sh`. Both endpoints belong to yi-hack-MStar.

## LAN only

```powershell
powershell -File .\Set-YiLanOnly.ps1 -CameraIp 192.168.1.10
```

This stores the following in `system.conf` and reboots:

| Left on | Turned off |
| --- | --- |
| Web page (port 80) | Yi cloud (`DISABLE_CLOUD`) |
| RTSP high stream and audio (port 554) | Telnet, FTP, SSH |
| Snapshots | ONVIF and WS-Discovery |
| NTP (`pool.ntp.org`) | mDNS and the speaker path |

`REC_WITHOUT_CLOUD` stays `no`, so the camera does not record to the card once the cloud is off. NTP still reaches the internet for the clock. The Yi app is not part of the path. Delete the camera from the Yi account only after this reboot, so the camera is no longer online to receive an unbind.

## Later firmware installs

`fw_upgrade.sh` in yi-hack-MStar downloads an archive onto the SD card and reboots. The bootloader flashes `home_*` and `sys_*` from that card. The script exits with "No SD detected" if the card is missing, and the image is too large to stage in the camera's RAM. Leave a FAT32 card with about 100 MB free inserted.

Official releases: open the Maintenance page and choose Upgrade Firmware. The camera only moves forward to the latest GitHub release. The bootloader also skips an archive whose hash matches the one it already flashed.

Any other build: copy `y203c_x.x.x.tgz` (use your model suffix) to the card over the network, then use the same Upgrade button. You do not take the card out.

## Watch from the internet

The camera stays LAN only. A Raspberry Pi on the same network pulls the RTSP stream with [go2rtc](https://github.com/AlexxIT/go2rtc) and sends it out through a [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/). You open no router ports, so it also works behind carrier-grade NAT such as Starlink. Cloudflare Access sits in front and asks for an email code before anything reaches the Pi.

The camera does not run this itself because it has 60 MB of RAM with about 16 MB free. The firmware is unchanged.

1. In the Cloudflare dashboard, open **Zero Trust → Networks → Tunnels → Create a tunnel** and choose **Cloudflared**. Name it, then copy the token from the install command it shows (the long string after `--token`).
2. In the tunnel's **Public Hostname** tab, add a hostname such as `cam.example.com` with service URL `http://localhost:1984` (plain `http`; Cloudflare serves HTTPS to visitors).
3. **Before you open the page**, go to **Zero Trust → Access → Applications → Add → Self-hosted** for `cam.example.com`. Add an Allow policy with **Include → Emails** set to your own address. go2rtc has no login of its own, so this policy is the lock.
4. On the Pi (Raspberry Pi OS, armv7 or arm64):

   ```bash
   sudo ./remote/setup-pi.sh <tunnel-token>
   ```

   A second argument overrides the stream (default `rtsp://192.168.1.59/ch0_0.h264`). Give the camera a DHCP reservation so that address stays put.

5. Open `https://cam.example.com/stream.html?src=cam`.

go2rtc listens on `127.0.0.1:1984` (and `127.0.0.1:8554` for local `ffmpeg` audio transcoding), so the tunnel is the only way in. A single `ffmpeg` producer copies H.264 video untouched and transcodes the camera's G.711 audio to 48 kHz AAC (`ffmpeg:cam_raw#video=copy#audio=aac#raw=-ar#raw=48000#raw=-b:a#raw=48k`) so video and audio stay synchronized for HLS, MSE, and WebRTC.

### Adaptive quality on weak Wi-Fi

`yi-hack-MStar` encodes fixed profiles in hardware (`ch0_0.h264` at 1080p and `ch0_1.h264` at 360p) without a runtime bitrate slider. When `remote/setup-pi.sh` runs, it also installs `yi-adaptive-stream` ([yi-adaptive-stream.py](remote/yi-adaptive-stream.py)) on the Pi and sets `RTSP_STREAM=both` on the camera so both streams are available (only the stream `go2rtc` pulls crosses Wi-Fi).

The service polls `http://<camera-ip>/cgi-bin/status.json` every 10 seconds for `wlan_strength`:
- Drops `cam_raw` in `go2rtc` to `ch0_1.h264` (360p) if `wlan_strength < 45` (or status times out) for 3 consecutive checks.
- Returns `cam_raw` to `ch0_0.h264` (1080p) once `wlan_strength >= 60` for 5 consecutive checks.

Thresholds can be tuned in `/etc/default/yi-adaptive-stream` on the Pi (`systemctl restart yi-adaptive-stream` to apply).

Logs: `journalctl -u go2rtc`, `journalctl -u yi-adaptive-stream`, and `journalctl -u cloudflared`.

## Credit

The camera firmware, the Wi-Fi flash writer, the SD startup hook, the web API, and the upgrade path are [yi-hack-MStar](https://github.com/roleoroleo/yi-hack-MStar) by [roleoroleo](https://github.com/roleoroleo).

That project is itself a port of [yi-hack-v4](https://github.com/TheCrypt0/yi-hack-v4) by [TheCrypt0](https://github.com/TheCrypt0). RTSP on MStar follows work by PieVo and the earlier RTSP approach from [andy2301](https://github.com/xmflsct/yi-hack-1080p/issues/5#issuecomment-294326131). The SD-card Wi-Fi procedure this script automates is the [Change WiFi credentials](https://github.com/roleoroleo/yi-hack-MStar/wiki/Change-WiFi-credentials-(deprecated-from-0.4.0)) wiki page, marked deprecated after 0.4.0 because the web page replaced it. `system.sh` still runs the startup script, which is why the offline path works on 0.5.7.

Remote viewing uses [go2rtc](https://github.com/AlexxIT/go2rtc) by [AlexxIT](https://github.com/AlexxIT) and Cloudflare's [cloudflared](https://github.com/cloudflare/cloudflared).

These scripts are new. They call that firmware. They are not a fork of it.

## License

GNU General Public License v3.0. The upstream firmware is GPL-3.0, and these helpers are released the same way. See [LICENSE](LICENSE).
