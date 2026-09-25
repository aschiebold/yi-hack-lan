# Set Wi-Fi on a camera that is already running yi-hack-MStar.
# https://github.com/roleoroleo/yi-hack-MStar
#
# The hack runs /tmp/sd/yi-hack/startup.sh from system.sh on boot.
# This script writes that hook. The hook calls the camera's own
# /home/yi-hack/script/configure_wifi.sh, which stores the network in
# the mtd5 config partition. No Yi app and no QR code.
#
# Tested with yi-hack-MStar 0.5.7 on a Yi 1080p Home 6FUS (suffix y203c).
#
# SD mode: camera can be offline. Put the card in and power-cycle once.
# LAN mode: camera is already reachable. Pushes the same writer over HTTP, then reboots.

[CmdletBinding()]
param(
    [ValidateSet('sd', 'lan')]
    [string]$Mode,
    [string]$Drive,
    [string]$OutputDir,
    [string]$CameraIp,
    [string]$Ssid,
    [string]$Password,
    [switch]$AllowFixed
)

$ErrorActionPreference = 'Stop'

function Read-PlainSecret {
    param([string]$Prompt)
    $secure = Read-Host -Prompt $Prompt -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Test-WifiField {
    param(
        [string]$Value,
        [string]$Name
    )
    if ([string]::IsNullOrEmpty($Value)) {
        throw "$Name is empty. This camera's writer rejects a blank password."
    }
    if ($Value -match '[\r\n]') {
        throw "$Name cannot contain a line break."
    }
    if ($Value.Contains('\')) {
        throw "$Name cannot contain a backslash. The camera parser treats that as an escape."
    }
    if ($Value.Contains('"')) {
        throw "$Name cannot contain a double quote."
    }
    $bytes = [Text.Encoding]::ASCII.GetByteCount($Value)
    if ($bytes -ne $Value.Length) {
        throw "$Name must be plain ASCII. The flash writer stores raw bytes."
    }
    if ($bytes -gt 63) {
        throw "$Name is $bytes bytes. The camera stores at most 63."
    }
}

function Write-UnixFile {
    param(
        [string]$Path,
        [string]$Content
    )
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [IO.File]::WriteAllText($Path, ($Content -replace "`r`n", "`n" -replace "`r", "`n"), $utf8)
}

$startupSh = @'
#!/bin/sh
# One shot. Written by Set-YiWifi.ps1. Removed after a successful apply.
LOG=/tmp/sd/yi-hack/wifi_setup.log
CFG=/tmp/sd/yi-hack/configure_wifi.cfg
echo "start" >> "$LOG"
if [ ! -f /home/yi-hack/script/configure_wifi.sh ]; then
    echo "hack script missing" >> "$LOG"
    exit 1
fi
if [ ! -f "$CFG" ]; then
    echo "cfg missing" >> "$LOG"
    exit 1
fi
cp "$CFG" /tmp/configure_wifi.cfg
if /home/yi-hack/script/configure_wifi.sh force >/dev/null 2>&1; then
    echo "applied" >> "$LOG"
    rm -f "$CFG" /tmp/sd/yi-hack/startup.sh /tmp/sd/mtdblock5_*.bin /tmp/sd/mtdblock5_*.wip
    sync
    reboot -f
else
    echo "failed" >> "$LOG"
    exit 1
fi
'@

if (-not $Mode) {
    Write-Host '1) SD card — camera is offline or not on this network'
    Write-Host '2) LAN — camera web page already answers'
    $choice = Read-Host 'Choose 1 or 2'
    if ($choice -eq '2') { $Mode = 'lan' } else { $Mode = 'sd' }
}

if (-not $Ssid) { $Ssid = Read-Host 'Wi-Fi name (2.4 GHz)' }
$ssid = $Ssid
if (-not $Password) { $password = Read-PlainSecret 'Wi-Fi password' } else { $password = $Password }
try {
    Test-WifiField -Value $ssid -Name 'SSID'
    Test-WifiField -Value $password -Name 'Password'

    $cfg = @"
# Applied once by startup.sh, then deleted.
wifi_ssid=$ssid
wifi_psk=$password
"@

    if ($Mode -eq 'sd') {
        if ($OutputDir) {
            $destRoot = $OutputDir
        } else {
            if (-not $Drive) {
                Get-CimInstance Win32_LogicalDisk | Where-Object { $_.DriveType -eq 2 -or $_.DriveType -eq 3 } |
                    ForEach-Object { '{0}  {1}  free={2:N0} MB' -f $_.DeviceID, $_.VolumeName, ($_.FreeSpace / 1MB) } |
                    Write-Host
                $Drive = Read-Host 'SD card drive letter (example E)'
            }
            $Drive = $Drive.Trim().TrimEnd('\').ToUpperInvariant()
            if ($Drive -notmatch '^[A-Z]$') { $Drive = $Drive.TrimEnd(':') }
            if ($Drive -notmatch '^[A-Z]$') { throw "Drive must be a letter, not '$Drive'." }
            $root = $Drive + ':\'
            if ($root -eq $env:SystemDrive + '\') { throw 'Refusing to write the Windows system drive.' }
            $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($Drive):'"
            if (-not $disk) { throw "No disk at $($Drive):" }
            if ($disk.DriveType -ne 2 -and -not $AllowFixed) {
                throw "$($Drive): is not a removable disk. Pass -AllowFixed only if you are sure this is the SD card."
            }
            $confirm = Read-Host "Write Wi-Fi setup for '$ssid' to $($Drive): ? Type YES"
            if ($confirm -ne 'YES') { throw 'Cancelled.' }
            $destRoot = $root
        }

        $dir = Join-Path $destRoot 'yi-hack'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Write-UnixFile -Path (Join-Path $dir 'configure_wifi.cfg') -Content $cfg
        Write-UnixFile -Path (Join-Path $dir 'startup.sh') -Content $startupSh
        Write-Host "Wrote $dir"
        Write-Host 'Power the camera off, insert this card, then power it on.'
        Write-Host 'It reboots once. After it joins, pull the card or delete yi-hack\startup.sh.'
        Write-Host 'The card must be FAT32. If nothing happens, format it in the camera and run this again.'
    } else {
        if (-not $CameraIp) { $CameraIp = Read-Host 'Camera IP address' }
        if ($CameraIp -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { throw "Not an IPv4 address: $CameraIp" }
        $confirm = Read-Host "Send '$ssid' to http://${CameraIp}/ and reboot the camera? Type YES"
        if ($confirm -ne 'YES') { throw 'Cancelled.' }

        $body = @{
            WIFI_ESSID     = $ssid
            WIFI_PASSWORD  = $password
            WIFI_PASSWORD2 = $password
        } | ConvertTo-Json -Compress

        $save = Invoke-WebRequest -UseBasicParsing -Method POST -TimeoutSec 30 `
            -Uri "http://$CameraIp/cgi-bin/wifi.sh?action=save" `
            -ContentType 'application/json; charset=utf-8' `
            -Body $body
        if ($save.Content -notmatch '"error"\s*:\s*"false"') {
            throw "Camera rejected the save: $($save.Content)"
        }
        Invoke-WebRequest -UseBasicParsing -Method GET -TimeoutSec 15 `
            -Uri "http://$CameraIp/cgi-bin/reboot.sh" | Out-Null
        Write-Host 'Camera accepted the network and is rebooting. Check the router for its new address.'
    }
} finally {
    $password = $null
    $cfg = $null
    $body = $null
}
