# Post-process Flutter web build: disable service worker + stamp version for cache bust.
param(
    [Parameter(Mandatory = $true)]
    [string]$WebDir
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path $WebDir)) { throw "WebDir not found: $WebDir" }

$buildStamp = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds().ToString()
$utf8 = New-Object System.Text.UTF8Encoding($false)

# App code goes to /app-code/<build>/ : the name never points at other content, so browsers may keep it for a year.
# Not /v/ : on the servers the outer nginx hands /v/... to the API (short links of the printed QR codes).
# dart2js resolves the deferred parts next to main.dart.js, so they move together.
$codeDir = "app-code"
$verRoot = Join-Path $WebDir $codeDir
$mainJs = Join-Path $WebDir "main.dart.js"
$versioned = $false
if (Test-Path $mainJs) {
    if (Test-Path $verRoot) { Remove-Item $verRoot -Recurse -Force }
    $verDir = Join-Path $verRoot $buildStamp
    New-Item -ItemType Directory -Force $verDir | Out-Null
    Get-ChildItem $WebDir -File -Filter "main.dart.js*" |
        Where-Object { $_.Name -match '^main\.dart\.js(_\d+\.part\.js)?$' } |
        Move-Item -Destination $verDir
    Get-ChildItem $WebDir -File -Filter "main.dart.js*" | Remove-Item -Force  # .br/.gz/.map of an older build
    $versioned = $true
    Write-Host "App code -> /$codeDir/$buildStamp/"
} elseif (Test-Path $verRoot) {
    # Already patched once: keep that build id.
    $buildStamp = (Get-ChildItem $verRoot -Directory | Sort-Object Name | Select-Object -Last 1).Name
    $versioned = $true
}

$index = Join-Path $WebDir "index.html"
if ($versioned -and (Test-Path $index)) {
    $html = [System.IO.File]::ReadAllText($index, $utf8)
    $preload = '<link rel="preload" as="script" href="/' + $codeDir + '/' + $buildStamp + '/main.dart.js">' + "`n" +
        '  <link rel="preload" as="script" href="flutter_bootstrap.js?v=' + $buildStamp + '">'
    $html = $html.Replace('<!--SBOX_PRELOAD-->', $preload).Replace('__SBOX_BUILD__', $buildStamp)
    [System.IO.File]::WriteAllText($index, $html, $utf8)
    if (-not $html.Contains("/$codeDir/$buildStamp/main.dart.js")) { throw "index.html: preload tag missing" }
}

$bootstrap = Join-Path $WebDir "flutter_bootstrap.js"
if (Test-Path $bootstrap) {
    $raw = [System.IO.File]::ReadAllText($bootstrap, $utf8)
    $load = '_flutter.loader.load();'
    if ($versioned) { $load = '_flutter.loader.load({ config: { entrypointBaseUrl: "/' + $codeDir + '/' + $buildStamp + '/" } });' }
    # Everything from the last loader call to the end of the file is Flutter's own start call.
    $at = $raw.LastIndexOf('_flutter.loader.load(')
    if ($at -lt 0) { throw "flutter_bootstrap.js: loader call not found" }
    $patched = $raw.Substring(0, $at) + $load + "`n"
    [System.IO.File]::WriteAllText($bootstrap, $patched, $utf8)
    Write-Host "Patched flutter_bootstrap.js (no service worker): $load"
}

$sw = Join-Path $WebDir "flutter_service_worker.js"
if (Test-Path $sw) {
    Remove-Item $sw -Force
    Write-Host "Removed flutter_service_worker.js"
}

$versionPath = Join-Path $WebDir "version.json"
$versionObj = @{ app_name = "zkteco_flutter_client"; version = "1.0.0"; build_number = $buildStamp; package_name = "zkteco_flutter_client" }
if (Test-Path $versionPath) {
    try {
        $existing = Get-Content -Raw $versionPath | ConvertFrom-Json
        $versionObj.version = $existing.version
        $versionObj.app_name = $existing.app_name
        $versionObj.package_name = $existing.package_name
    } catch { }
}
$versionObj | ConvertTo-Json -Compress | Set-Content -Path $versionPath -Encoding UTF8 -NoNewline
Write-Host "version.json build_number=$buildStamp"
