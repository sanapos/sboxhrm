# Build APK SBOX CLOUD. Chay trong terminal that (khong chay trong sandbox).
#   .\tool\build-apk.ps1                      -> ban that, noi pos.sana.vn
#   .\tool\build-apk.ps1 -Api http://...      -> ban thu
param([string]$Api = "", [string]$Flutter = "E:\Flutter\bin\flutter.bat", [string]$Arch = "android-arm,android-arm64",
  # Ban thu man ho tro tu xa voi may khach gia: -Target tool\remote_main.dart -Page http://...  -Suffix .thu (cai song song ban that)
  [string]$Target = "", [string]$Page = "", [string]$Suffix = "")
Set-Location (Split-Path $PSScriptRoot)
if (Test-Path build\app) { Remove-Item -Recurse -Force build\app }
# Sua ma trong luc dang dung lam Flutter tuong khong co gi moi va dong goi ma cu: luon bien dich lai
if (Test-Path .dart_tool\flutter_build) { Remove-Item -Recurse -Force .dart_tool\flutter_build }
$a = @("build", "apk", "--release", "--target-platform", $Arch)
if ($Api) { $a += "--dart-define=API=$Api" }
if ($Target) { $a += @("-t", $Target) }
if ($Page) { $a += "--dart-define=PAGE=$Page" }
if ($Suffix) { $a += @("--android-project-arg", "idSuffix=$Suffix") }
& $Flutter @a
"BUILD_EXIT=$LASTEXITCODE"
