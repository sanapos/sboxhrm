# Kết nối Google Drive để máy chủ tự đẩy bản sao lưu lên (docs/SAO-LUU-DB.md). Chạy trên máy Windows có trình duyệt.
#   .\scripts\connect-google-drive.ps1 -Server <ip>
# Hỏi Client ID và Client secret (mã kết nối riêng tạo ở Google Cloud), mở trình duyệt để bạn đăng nhập và bấm Cho phép, rồi
# chép kết nối lên máy chủ và đẩy thử. Máy chủ chỉ thấy được những tệp do chính nó đẩy lên, không đọc được tệp khác trên Drive.
param(
    [Parameter(Mandatory)][string]$Server,
    [string]$User = "root",
    [string]$Password = $env:SBOX_DEPLOY_PASSWORD
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "deploy-ssh-helpers.ps1")
$plink = "C:\Program Files\PuTTY\plink.exe"
$pscp = "C:\Program Files\PuTTY\pscp.exe"
if (-not $Password -and -not $env:SBOX_DEPLOY_KEY) { Write-Error "Set SBOX_DEPLOY_PASSWORD or SBOX_DEPLOY_KEY env var" }
$rclone = (Get-Command rclone -ErrorAction SilentlyContinue).Source
if (-not $rclone) { Write-Error "Máy này chưa có rclone (https://rclone.org/downloads/)" }

$id = (Read-Host "Client ID (dạng ...apps.googleusercontent.com)").Trim()
if ($id -notlike "*.apps.googleusercontent.com") { Write-Error "Client ID không đúng dạng" }
$secure = Read-Host "Client secret (không hiện khi gõ)" -AsSecureString
$secret = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)).Trim()
if (-not $secret) { Write-Error "Chưa nhập Client secret" }

$conf = Join-Path ([IO.Path]::GetTempPath()) ("sboxbackup-" + [guid]::NewGuid().ToString("N") + ".conf")
try {
    Write-Host "Trình duyệt sẽ mở: đăng nhập tài khoản Google muốn chứa bản sao lưu rồi bấm Cho phép."
    & $rclone config create sboxbackup drive "client_id=$id" "client_secret=$secret" scope=drive.file --config $conf --no-output
    if ($LASTEXITCODE -ne 0) { throw "Chưa kết nối được Google Drive" }
    & $rclone about sboxbackup: --config $conf
    if ($LASTEXITCODE -ne 0) { throw "Kết nối xong nhưng không đọc được dung lượng Drive" }
    $remote = "/opt/zkteco/rclone.conf"
    Invoke-PuttySsh -Plink $plink -Password $Password -User $User -Server $Server -Command "install -m 600 /dev/null $remote"
    Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath $conf -RemotePath "${User}@${Server}:$remote"
    Invoke-PuttySsh -Plink $plink -Password $Password -User $User -Server $Server `
        -Command "chmod 600 $remote; /opt/zkteco/bin/sbox-db-backup.sh push && /opt/zkteco/bin/sbox-db-backup.sh list"
} finally {
    if (Test-Path $conf) { Remove-Item $conf -Force }
}
