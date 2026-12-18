param([string]$Ver = "1.0.0")

# 生成发行版目录与压缩包：release\AI-Tool-Monitor-v<Ver>.zip
# 用法：powershell -ExecutionPolicy Bypass -File 打包.ps1 [-Ver 1.0.1]
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$rel = Join-Path $root 'release'
$pkgName = "AI-Tool-Monitor-v$Ver"
$pkg = Join-Path $rel $pkgName
$srcPkgName = "AI-Tool-Monitor-源码-v$Ver"
$srcPkg = Join-Path $rel $srcPkgName

Write-Host "== 1/6 编译 =="
& (Join-Path $root 'build.ps1')
if ($LASTEXITCODE -ne 0) { Write-Host '编译失败，停止打包'; exit 1 }

$exe = Join-Path $root 'AI-Monitor.exe'
if (-not (Test-Path $exe)) { Write-Host '没找到编译产物'; exit 1 }

Write-Host "== 2/6 准备目录 =="
foreach ($d in @($pkg, $srcPkg)) {
  if (Test-Path $d) { Remove-Item $d -Recurse -Force }
}
New-Item -ItemType Directory -Force $pkg | Out-Null
New-Item -ItemType Directory -Force $srcPkg | Out-Null

Write-Host "== 3/6 组装用户包 =="
# 主程序与数据文件
Copy-Item $exe (Join-Path $pkg 'AI-Monitor.exe') -Force
Copy-Item (Join-Path $root 'rules.json') (Join-Path $pkg 'rules.json') -Force
Copy-Item (Join-Path $root 'dashboard.html') (Join-Path $pkg 'dashboard.html') -Force

# 文档
$docs = @('使用说明.md', '更新日志.md', '免责声明与许可.txt')
foreach ($d in $docs) { Copy-Item (Join-Path $root "packaging\$d") (Join-Path $pkg $d) -Force }

# 双击入口（统一转成 CRLF + UTF-8 无 BOM，cmd 才不挑食）
$batDir = Join-Path $root 'packaging\bats'
foreach ($b in (Get-ChildItem $batDir -Filter *.bat)) {
  $text = (Get-Content $b.FullName -Raw -Encoding UTF8) -replace "`r`n", "`n" -replace "`n", "`r`n"
  [System.IO.File]::WriteAllText((Join-Path $pkg $b.Name), $text, (New-Object System.Text.UTF8Encoding($false)))
}

# 校验信息
$h = (Get-FileHash (Join-Path $pkg 'AI-Monitor.exe') -Algorithm SHA256).Hash
$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$info = @(
  "AI 进程监控台 v$Ver",
  "构建时间：$stamp",
  "主程序：AI-Monitor.exe  $([math]::Round((Get-Item (Join-Path $pkg 'AI-Monitor.exe')).Length/1024,1)) KB",
  "SHA256：$h",
  "",
  "校验方法：Windows 里执行  certutil -hashfile AI-Monitor.exe SHA256",
  "若哈希与上面不一致，说明文件在传输中被改动，请不要运行。"
)
[System.IO.File]::WriteAllText((Join-Path $pkg '校验信息.txt'), ($info -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

Write-Host "== 4/6 组装源码包 =="
Copy-Item (Join-Path $root 'src') (Join-Path $srcPkg 'src') -Recurse -Force
Copy-Item (Join-Path $root 'assets') (Join-Path $srcPkg 'assets') -Recurse -Force
Copy-Item (Join-Path $root 'tools') (Join-Path $srcPkg 'tools') -Recurse -Force
Copy-Item (Join-Path $root 'build.ps1') (Join-Path $srcPkg 'build.ps1') -Force
Copy-Item (Join-Path $root '打包.ps1') (Join-Path $srcPkg '打包.ps1') -Force
Copy-Item (Join-Path $root 'dashboard.html') (Join-Path $srcPkg 'dashboard.html') -Force
Copy-Item (Join-Path $root 'rules.json') (Join-Path $srcPkg 'rules.json') -Force
Copy-Item (Join-Path $root 'packaging\开发者说明.md') (Join-Path $srcPkg '开发者说明.md') -Force

Write-Host "== 5/6 压缩 =="
$zip = Join-Path $rel "$pkgName.zip"
$srcZip = Join-Path $rel "$srcPkgName.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
if (Test-Path $srcZip) { Remove-Item $srcZip -Force }
Compress-Archive -Path (Join-Path $pkg '*') -DestinationPath $zip -CompressionLevel Optimal
Compress-Archive -Path (Join-Path $srcPkg '*') -DestinationPath $srcZip -CompressionLevel Optimal

Write-Host "== 6/6 完成 =="
Write-Host ("用户包：" + $zip + "  " + [math]::Round((Get-Item $zip).Length/1024,1) + " KB")
Write-Host ("源码包：" + $srcZip + "  " + [math]::Round((Get-Item $srcZip).Length/1024,1) + " KB")
Write-Host ("exe SHA256：" + $h)
