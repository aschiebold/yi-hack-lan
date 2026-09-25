# Leave a yi-hack-MStar camera reachable on the LAN and stop the rest.
# Uses the camera's existing set_configs.sh, then reboots so system.sh
# actually stops the Yi cloud processes.
#
# Keeps the web page, high-resolution RTSP with audio, snapshots, and NTP.
# Turns off cloud upload, telnet, FTP, SSH, ONVIF, mDNS, and the speaker path.
# With cloud off and REC_WITHOUT_CLOUD left at no, the camera does not
# record to the SD card.

[CmdletBinding()]
param(
    [string]$CameraIp,
    [switch]$NoReboot
)

$ErrorActionPreference = 'Stop'

if (-not $CameraIp) { $CameraIp = Read-Host 'Camera IP address' }
if ($CameraIp -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { throw "Not an IPv4 address: $CameraIp" }

$confirm = Read-Host "Apply LAN-only settings to http://${CameraIp}/ and reboot? Type YES"
if ($confirm -ne 'YES') { throw 'Cancelled.' }

$settings = [ordered]@{
    DISABLE_CLOUD     = 'yes'
    REC_WITHOUT_CLOUD = 'no'
    TELNETD           = 'no'
    SSHD              = 'no'
    FTPD              = 'no'
    ONVIF             = 'no'
    ONVIF_WSDD        = 'no'
    MDNSD             = 'no'
    SPEAKER_AUDIO     = 'no'
}

$json = $settings | ConvertTo-Json -Compress
$path = Join-Path $env:TEMP 'yi-lan-only.json'
$utf8 = New-Object System.Text.UTF8Encoding $false
[IO.File]::WriteAllText($path, $json, $utf8)

$save = curl.exe -sS -m 20 -H 'Content-Type: application/json' --data-binary "@$path" "http://$CameraIp/cgi-bin/set_configs.sh?conf=system"
Remove-Item -Force $path
if ($save -notmatch '"error"\s*:\s*"false"') {
    throw "Camera rejected the save: $save"
}

$readback = curl.exe -sS -m 15 "http://$CameraIp/cgi-bin/get_configs.sh?conf=system"
foreach ($key in $settings.Keys) {
    if ($readback -notmatch ('"' + $key + '":"' + $settings[$key] + '"')) {
        throw "Camera did not store $key=$($settings[$key])"
    }
}
Write-Host 'Settings stored.'

if ($NoReboot) {
    Write-Host 'Reboot the camera before the cloud processes actually stop.'
    return
}

curl.exe -sS -m 15 "http://$CameraIp/cgi-bin/reboot.sh" | Out-Host
Write-Host 'Rebooting. The web page and RTSP stream come back on the same network.'
Write-Host "Stream: rtsp://${CameraIp}/ch0_0.h264"
