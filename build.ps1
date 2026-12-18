# 编译 AI-Monitor.exe（本机无 dotnet SDK，用系统自带 csc + .NET Framework 4.x）
$csc = "C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { $csc = "C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe" }
if (-not (Test-Path $csc)) { Write-Host "找不到 csc.exe"; exit 1 }

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$out = Join-Path $root "AI-Monitor.exe"
$html = Join-Path $root "dashboard.html"
$ico = Join-Path $root "assets\app.ico"
$man = Join-Path $root "assets\app.manifest"

$argv = @(
  "/nologo", "/target:exe", "/optimize+", "/codepage:65001",
  "/out:$out",
  "/resource:$html,WebPage",
  "/win32icon:$ico",
  "/win32manifest:$man",
  "/reference:System.dll",
  "/reference:System.Drawing.dll",
  "/reference:System.Windows.Forms.dll",
  "/reference:System.Web.Extensions.dll",
  (Join-Path $root "src\VersionInfo.cs"),
  (Join-Path $root "src\AI-Monitor.cs"),
  (Join-Path $root "src\HttpServer.cs")
)

& $csc @argv
if ($LASTEXITCODE -eq 0) {
  Write-Host ("编译成功：" + $out + "  " + [math]::Round((Get-Item $out).Length/1024,1) + " KB")
} else {
  Write-Host "编译失败"
}
exit $LASTEXITCODE
