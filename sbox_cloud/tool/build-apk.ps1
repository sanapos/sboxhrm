# Build APK SBOX CLOUD. Chay trong terminal that (khong chay trong sandbox).
#   .\tool\build-apk.ps1                      -> ban that, noi pos.sana.vn
#   .\tool\build-apk.ps1 -Api http://...      -> ban thu
param([string]$Api = "", [string]$Flutter = "E:\Flutter\bin\flutter.bat", [string]$Arch = "android-arm,android-arm64")
Set-Location (Split-Path $PSScriptRoot)
if (Test-Path build\app) { Remove-Item -Recurse -Force build\app }
$a = @("build", "apk", "--release", "--target-platform", $Arch)
if ($Api) { $a += "--dart-define=API=$Api" }
& $Flutter @a
"BUILD_EXIT=$LASTEXITCODE"
