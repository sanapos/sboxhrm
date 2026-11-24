# Deploy ZKTeco ADMS / SBOX to sboxpos.com (run from repo root)
#
# Buoc DB migration: cac script SQL liet ke trong scripts/sboxpos-migrations.txt duoc
# dong goi va chay tren server truoc khi API ban moi chay that; mot script loi la DUNG
# deploy. EF MigrateAsync khong dung duoc tren may chu nay (__EFMigrationsHistory thieu
# khuc giua, ZKTecoDbInitializer bat loi roi bo qua), nen manifest la cho duy nhat khai
# bao thay doi luoc do. Xem dau tep manifest de biet quy tac them script moi.
#   -SkipMigrations     bo qua buoc migration (chi khi biet ro dang lam gi)
#   -MigrationsOnly     chi chay migration, khong build/deploy API va Flutter web
#   -WithFullMigrations chay them apply_all_migrations.sql - CO GHI DU LIEU (de len
#                       hotline trong AppSettings, bat lai IsActive cua PosPriceListItems)
param(
    [string]$Server = "103.133.225.67",
    [string]$User = "root",
    [string]$Password = $(if ($env:SBOXPOS_DEPLOY_PASSWORD) { $env:SBOXPOS_DEPLOY_PASSWORD } else { $env:SBOX_DEPLOY_PASSWORD }),
    [switch]$SkipMigrations,
    [switch]$MigrationsOnly,
    [switch]$WithFullMigrations
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
. (Join-Path $PSScriptRoot "deploy-ssh-helpers.ps1")

$plink = "C:\Program Files\PuTTY\plink.exe"
$pscp = "C:\Program Files\PuTTY\pscp.exe"

if (-not $Password) {
    Write-Error "Set SBOXPOS_DEPLOY_PASSWORD or pass -Password"
}

# Dong goi script SQL trong manifest thanh mot tarball: sql/<ten tep>, ban manifest da
# rut gon, va _migrate_sboxpos.sh (doi sang LF cho bash). Tra ve duong dan tarball.
function New-SboxposMigrationBundle {
    param([switch]$IncludeFull)

    $manifestPath = Join-Path $RepoRoot "scripts\sboxpos-migrations.txt"
    if (-not (Test-Path $manifestPath)) { throw "Khong thay $manifestPath" }
    $runner = Join-Path $RepoRoot "scripts\_migrate_sboxpos.sh"
    if (-not (Test-Path $runner)) { throw "Khong thay $runner" }

    $rel = @()
    # apply_all_migrations.sql la catch-all cua EF nen phai chay truoc cac script le.
    if ($IncludeFull) { $rel += "apply_all_migrations.sql" }
    $rel += Get-Content $manifestPath | ForEach-Object { ($_ -split '#')[0].Trim() } | Where-Object { $_ }
    if ($rel.Count -eq 0) { throw "Manifest rong: $manifestPath" }

    # Tren server script duoc goi theo basename -> trung ten la chay sai tep.
    $dupe = $rel | Group-Object { Split-Path $_ -Leaf } | Where-Object { $_.Count -gt 1 }
    if ($dupe) { throw "Ten tep SQL trung nhau trong manifest: " + (($dupe | ForEach-Object { $_.Name }) -join ", ") }

    $stage = Join-Path $env:TEMP "sbox_migrations_stage"
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory -Path (Join-Path $stage "sql") -Force | Out-Null

    $warn = @()
    foreach ($r in $rel) {
        $src = Join-Path $RepoRoot ($r -replace '/', '\')
        if (-not (Test-Path $src)) { throw "Manifest tro den tep khong co: $r" }
        Copy-Item $src (Join-Path $stage "sql\$(Split-Path $r -Leaf)")
        if ((Get-Content -Raw $src) -match '(?im)^\s*(INSERT|UPDATE|DELETE|TRUNCATE)\b') { $warn += $r }
    }
    if ($warn.Count -gt 0) {
        Write-Host "    CANH BAO: script sau co ghi du lieu, chay lai moi lan deploy se de len du lieu cua hang:"
        $warn | ForEach-Object { Write-Host "      - $_" }
    }

    [IO.File]::WriteAllText(
        (Join-Path $stage "sboxpos-migrations.txt"),
        (($rel -join "`n") + "`n"),
        (New-Object Text.UTF8Encoding $false))

    $shBody = (Get-Content -Raw $runner) -replace "`r`n", "`n"
    [IO.File]::WriteAllText((Join-Path $stage "_migrate_sboxpos.sh"), $shBody,
        (New-Object Text.UTF8Encoding $false))

    $tarball = Join-Path $RepoRoot "sbox_migrations.tar.gz"
    if (Test-Path $tarball) { Remove-Item $tarball -Force }
    # Ten tarball phai la duong dan tuong doi: GNU tar (co san neu Git o truoc System32
    # trong PATH) doc "E:\..." thanh may chu o xa va bao "Cannot connect to E".
    Push-Location $RepoRoot
    tar -czf "sbox_migrations.tar.gz" -C $stage .
    $code = $LASTEXITCODE
    Pop-Location
    if ($code -ne 0) { throw "tar migration bundle failed (exit $code)" }

    $names = ($rel | ForEach-Object { Split-Path $_ -Leaf }) -join ", "
    Write-Host "    $($rel.Count) script: $names"
    return $tarball
}

$remoteMigrateCmd = "rm -rf /root/sbox_migrations && mkdir -p /root/sbox_migrations && " +
    "tar -xzf /root/sbox_migrations.tar.gz -C /root/sbox_migrations && " +
    "bash /root/sbox_migrations/_migrate_sboxpos.sh /root/sbox_migrations"

if ($MigrationsOnly) {
    Write-Host "==> Packing DB migrations..."
    $bundle = New-SboxposMigrationBundle -IncludeFull:$WithFullMigrations
    Write-Host "==> Uploading DB migrations..."
    Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath $bundle -RemotePath "${User}@${Server}:/root/sbox_migrations.tar.gz"
    Write-Host "==> Running DB migrations..."
    Invoke-PuttySsh -Plink $plink -Password $Password -User $User -Server $Server -Command $remoteMigrateCmd
    Write-Host "==> Migrations finished (API va web khong deploy)."
    exit 0
}

Write-Host "==> Packing API source..."
python -c @"
import tarfile, os
root = r'$RepoRoot\src'
out = r'$RepoRoot\api_src_sboxpos.tar.gz'
skip_parts = {'bin', 'obj', '.vs', 'TestResults'}
skip_www = {'downloads', 'canvaskit'}
def keep(name):
    parts = name.replace('\\','/').split('/')
    if any(p in skip_parts for p in parts):
        return False
    if 'wwwroot' in parts:
        i = parts.index('wwwroot')
        if i+1 < len(parts) and parts[i+1] in skip_www:
            return False
    return True
with tarfile.open(out, 'w:gz') as tar:
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in skip_parts and not (os.path.basename(dirpath)=='wwwroot' and d in skip_www)]
        rel = os.path.relpath(dirpath, root)
        for fn in filenames:
            full = os.path.join(dirpath, fn)
            arc = './'+fn if rel=='.' else './'+rel.replace('\\','/')+'/'+fn
            if keep(arc):
                tar.add(full, arcname=arc)
print(out, os.path.getsize(out))
"@

if ($SkipMigrations) {
    Write-Host "==> -SkipMigrations: BO QUA buoc DB migration."
} else {
    Write-Host "==> Packing DB migrations..."
    $migrationBundle = New-SboxposMigrationBundle -IncludeFull:$WithFullMigrations
}

$FlutterBat = "C:\Users\TH DECOR\flutter\bin\flutter.bat"
$ApiBaseUrl = "https://sboxpos.com"

function Invoke-FlutterWebBuild {
    param([string]$ClientDir, [string]$ApiUrl)
    Push-Location $ClientDir
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $FlutterBat build web --release `
        --dart-define=API_BASE_URL=$ApiUrl `
        --no-wasm-dry-run 2>&1 | ForEach-Object { Write-Host $_ }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    Pop-Location
    if ($code -ne 0) { throw "flutter build web failed (exit $code)" }
}

Write-Host "==> Building Flutter web (API_BASE_URL=$ApiBaseUrl)..."
Invoke-FlutterWebBuild -ClientDir "$RepoRoot\flutter_client" -ApiUrl $ApiBaseUrl
& (Join-Path $RepoRoot "scripts\patch-flutter-web-build.ps1") -WebDir "$RepoRoot\flutter_client\build\web"

Write-Host "==> Packing Flutter web..."
Push-Location "$RepoRoot\flutter_client\build"
if (-not (Test-Path "web\index.html")) { throw "Flutter web build output missing" }
tar -czf "$RepoRoot\flutter_web_sboxpos.tar.gz" web
Pop-Location

Write-Host "==> Uploading to server..."
Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath "$RepoRoot\api_src_sboxpos.tar.gz" -RemotePath "${User}@${Server}:/root/api_src.tar.gz"
Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath "$RepoRoot\flutter_web_sboxpos.tar.gz" -RemotePath "${User}@${Server}:/root/flutter_web.tar.gz"
Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath "$RepoRoot\flutter_client\nginx.conf" -RemotePath "${User}@${Server}:/root/flutter_nginx.conf"
if (-not $SkipMigrations) {
    Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath $migrationBundle -RemotePath "${User}@${Server}:/root/sbox_migrations.tar.gz"
}

$deploySh = Join-Path $RepoRoot "scripts\_deploy_sboxpos.sh"
$deployLf = Join-Path $env:TEMP "deploy_sboxpos_lf.sh"
$lfContent = (Get-Content -Raw $deploySh) -replace "`r`n", "`n"
[System.IO.File]::WriteAllText($deployLf, $lfContent)
Invoke-PuttyScp -Pscp $pscp -Password $Password -LocalPath $deployLf -RemotePath "${User}@${Server}:/root/_deploy_sboxpos.sh"

Write-Host "==> Running remote deploy..."
$skipFlag = if ($SkipMigrations) { "1" } else { "0" }
$remoteCmd = "chmod +x /root/_deploy_sboxpos.sh && API_BASE_URL=https://sboxpos.com SKIP_MIGRATIONS=$skipFlag /root/_deploy_sboxpos.sh"
Invoke-PuttySsh -Plink $plink -Password $Password -User $User -Server $Server -Command $remoteCmd

Write-Host "==> Deploy sboxpos.com finished."
