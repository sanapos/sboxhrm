<#
.SYNOPSIS
    Deploy MoMo speaker MQTT relay lên server sboxpos.com (103.133.225.67).
.DESCRIPTION
    Copy momo_speaker_relay.py + systemd service, mở cổng 9094, khởi động relay.
    Chạy:  powershell -ExecutionPolicy Bypass -File scripts\deploy-momo-relay.ps1
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

. (Join-Path $PSScriptRoot 'deploy-ssh-helpers.ps1')

$server   = '103.133.225.67'
$user     = 'root'
$password = if ($env:SBOXPOS_DEPLOY_PASSWORD) { $env:SBOXPOS_DEPLOY_PASSWORD } else { $env:SBOX_DEPLOY_PASSWORD }
$plink    = 'C:\Program Files\PuTTY\plink.exe'
$pscp     = 'C:\Program Files\PuTTY\pscp.exe'

if (-not $password -and -not $env:SBOX_DEPLOY_KEY) {
    throw 'Set $env:SBOXPOS_DEPLOY_PASSWORD or $env:SBOX_DEPLOY_KEY first'
}

Write-Host '=== Deploy MoMo Speaker Relay ===' -ForegroundColor Cyan

# 1. Copy relay script
Write-Host '[1/3] Uploading relay...'
Invoke-PuttyScp -Pscp $pscp -Password $password `
    -LocalPath (Join-Path $PSScriptRoot 'momo_speaker_relay.py') `
    -RemotePath "${user}@${server}:/tmp/momo_speaker_relay.py"

# 2. Copy systemd service
Write-Host '[2/3] Uploading systemd service...'
Invoke-PuttyScp -Pscp $pscp -Password $password `
    -LocalPath (Join-Path $PSScriptRoot 'momo-speaker-relay.service') `
    -RemotePath "${user}@${server}:/tmp/momo-speaker-relay.service"

# 3. Run setup on server
Write-Host '[3/3] Setting up on server...'
$setupScript = @'
#!/bin/bash
set -e

# Tạo thư mục
mkdir -p /opt/sbox/momo-relay

# Copy file
cp /tmp/momo_speaker_relay.py /opt/sbox/momo-relay/momo_speaker_relay.py
cp /tmp/momo-speaker-relay.service /etc/systemd/system/momo-speaker-relay.service
chmod +x /opt/sbox/momo-relay/momo_speaker_relay.py

# Mở cổng 9094 (nếu dùng ufw)
if command -v ufw &>/dev/null; then
    ufw allow 9094/tcp comment 'MoMo speaker relay' 2>/dev/null || true
fi
# Nếu dùng iptables trực tiếp
if command -v iptables &>/dev/null; then
    iptables -C INPUT -p tcp --dport 9094 -j ACCEPT 2>/dev/null || \
    iptables -I INPUT -p tcp --dport 9094 -j ACCEPT 2>/dev/null || true
fi

# Reload và (re)start service
systemctl daemon-reload
systemctl enable momo-speaker-relay
systemctl restart momo-speaker-relay
sleep 2
systemctl status momo-speaker-relay --no-pager || true

echo ""
echo "=== DONE: relay listening on :9094 ==="
'@

Invoke-PuttySshScript -Plink $plink -Pscp $pscp -Password $password `
    -User $user -Server $server -Script $setupScript -RemoteName 'setup-momo-relay.sh'

Write-Host ''
Write-Host '=== Deploy complete ===' -ForegroundColor Green
Write-Host "Relay running on ${server}:9094"
Write-Host 'Next: patch ESP32 firmware with this IP and flash via OTA'
