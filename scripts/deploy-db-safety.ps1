# Cài sao lưu tự động + cấu hình an toàn PostgreSQL lên máy chủ (docs/SAO-LUU-DB.md).
#   .\scripts\deploy-db-safety.ps1 -Server <ip>          bước 1: cài + sao lưu ngay, không khởi động lại gì
#   .\scripts\deploy-db-safety.ps1 -Server <ip> -Apply   bước 2: khởi động lại PostgreSQL + API (ngừng khoảng 1 phút)
param(
    [Parameter(Mandatory)][string]$Server,
    [string]$User = "root",
    [string]$Password = $env:SBOX_DEPLOY_PASSWORD,
    [switch]$Apply
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "deploy-ssh-helpers.ps1")
$plink = "C:\Program Files\PuTTY\plink.exe"
$pscp = "C:\Program Files\PuTTY\pscp.exe"
if (-not $Password -and -not $env:SBOX_DEPLOY_KEY) { Write-Error "Set SBOX_DEPLOY_PASSWORD or SBOX_DEPLOY_KEY env var" }

Invoke-PuttySsh -Plink $plink -Password $Password -User $User -Server $Server -Command "mkdir -p /root/db-safety"
foreach ($name in "sbox-db-backup.sh", "patch_compose_db_safety.py", "install-sbox-db-safety.sh") {
    # Luôn gửi LF: CRLF làm bash lỗi.
    $text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot $name)) -replace "`r`n", "`n"
    $tmp = Join-Path ([IO.Path]::GetTempPath()) $name
    [IO.File]::WriteAllText($tmp, $text, (New-Object Text.UTF8Encoding $false))
    Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath $tmp -RemotePath "${User}@${Server}:/root/db-safety/$name"
    Remove-Item $tmp
}
$arg = if ($Apply) { " --apply" } else { "" }
Invoke-PuttySsh -Plink $plink -Password $Password -User $User -Server $Server -Command "bash /root/db-safety/install-sbox-db-safety.sh$arg"
