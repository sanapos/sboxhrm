# Đưa bộ cài SBOX cho Windows lên máy chủ: link tải + app tự báo có bản mới.
#   .\scripts\deploy-windows-setup.ps1 -App pos -Notes "Sửa in Windows"
# Cần API có /api/app/windows-release (deploy API trước). Mỗi máy chủ một bản: pos → sboxpos.com, sbox → sboxhrm.com.
param(
    [Parameter(Mandatory = $true)][ValidateSet("pos", "sbox")][string]$App,
    [string]$Notes = "",
    [switch]$Force,
    [string]$SetupPath = "",
    [string]$User = "root",
    [string]$Password = $env:SBOX_DEPLOY_PASSWORD
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
. (Join-Path $PSScriptRoot "deploy-ssh-helpers.ps1")
$Server = @{ sbox = "103.133.224.176"; pos = "103.133.225.67" }[$App]
$plink = "C:\Program Files\PuTTY\plink.exe"
$pscp = "C:\Program Files\PuTTY\pscp.exe"
if (-not $Password -and -not $env:SBOX_DEPLOY_KEY) { Write-Error "Set SBOX_DEPLOY_KEY (SSH key) or SBOX_DEPLOY_PASSWORD env var" }

$version = (Select-String -Path (Join-Path $RepoRoot "flutter_client\pubspec.yaml") -Pattern '^version:\s*([^\s]+)').Matches[0].Groups[1].Value
$name, $code = $version -split '\+'
$id = @{ sbox = "SBOX"; pos = "SBOXPOS" }[$App]
if (-not $SetupPath) { $SetupPath = Join-Path $RepoRoot "dist\$id-Setup-$version.exe" }
if (-not (Test-Path $SetupPath)) { Write-Error "Chưa có $SetupPath — chạy scripts\build-windows.ps1 -App $App trước" }
$product = (Get-Item $SetupPath).VersionInfo
if ($product.FileVersion -ne "$name.0") { Write-Error "Bộ cài là bản $($product.FileVersion), pubspec là $name" }

$json = Join-Path $env:TEMP "sbox-windows-$App-release.json"
$meta = [ordered]@{ versionName = $name; versionCode = [int]$code; releaseNotes = $Notes; forceUpdate = [bool]$Force
                    publishedAt = (Get-Date).ToUniversalTime().ToString("o") }
[IO.File]::WriteAllText($json, ($meta | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))

Write-Host "==> $SetupPath ($([math]::Round((Get-Item $SetupPath).Length / 1MB, 1)) MB) -> $Server"
$dir = "/root/sbox-windows-release"
Invoke-PuttySsh -Plink $plink -Password $Password -User $User -Server $Server -Command "mkdir -p $dir"
Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath $SetupPath -RemotePath "${User}@${Server}:$dir/sbox-windows-$App-setup.exe"
Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath $json -RemotePath "${User}@${Server}:$dir/sbox-windows-$App-release.json"
# Chép tệp cài trước, thông tin phiên bản sau: không có lúc nào app được mời tải bản chưa có.
$remoteCmd = @'
set -e
CID=$(docker ps -qf name=zkteco_api | head -1)
if [ -z "$CID" ]; then CID=$(docker ps -qf name=zktecoadms-api | head -1); fi
if [ -z "$CID" ]; then echo "API container not found"; exit 1; fi
docker exec -u 0 "$CID" mkdir -p /app/wwwroot/downloads
for n in sbox-windows-__APP__-setup.exe sbox-windows-__APP__-release.json; do
  docker exec -u 0 -i "$CID" sh -c "cat > /app/wwwroot/downloads/$n.new && mv /app/wwwroot/downloads/$n.new /app/wwwroot/downloads/$n" < "/root/sbox-windows-release/$n"
done
docker exec "$CID" ls -la /app/wwwroot/downloads/
echo "WINDOWS SETUP DEPLOY DONE"
'@.Replace("__APP__", $App)
Invoke-PuttySshScript -Plink $plink -Pscp $pscp -Password $Password -User $User -Server $Server -Script $remoteCmd -RemoteName "deploy-windows-setup.sh"
