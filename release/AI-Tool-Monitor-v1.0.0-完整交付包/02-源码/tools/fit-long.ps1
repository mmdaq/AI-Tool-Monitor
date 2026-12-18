Add-Type -AssemblyName System.Drawing
$edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
$html = "F:\AI-Tool-Monitor\promo\p5.html"
$raw  = "F:\AI-Tool-Monitor\promo\p5-raw.png"
& $edge --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=1 "--window-size=1080,3200" --virtual-time-budget=6000 --user-data-dir="$env:TEMP\edgefit" --screenshot="$raw" "file:///$html" 2>&1 | Out-Null

$img = [System.Drawing.Bitmap]::FromFile($raw)
$w = $img.Width; $h = $img.Height
$last = 0
for ($y = $h - 1; $y -ge 0; $y--) {
    $maxL = 0
    for ($x = 0; $x -lt $w; $x += 6) {
        $c = $img.GetPixel($x, $y)
        $l = [int](($c.R + $c.G + $c.B) / 3)
        if ($l -gt $maxL) { $maxL = $l }
    }
    if ($maxL -gt 70) { $last = $y; break }
}
"内容底边 y=$last  (画布 $w x $h)"
$pad = 70
$newH = [Math]::Min($h, $last + $pad)
$dst = New-Object System.Drawing.Bitmap $w, $newH
$g = [System.Drawing.Graphics]::FromImage($dst)
$g.DrawImage($img, (New-Object System.Drawing.Rectangle 0,0,$w,$newH), (New-Object System.Drawing.Rectangle 0,0,$w,$newH), 'Pixel')
$g.Dispose()
$dst.Save("F:\AI-Tool-Monitor\promo\宣传长图-详情页.png", [System.Drawing.Imaging.ImageFormat]::Png)
"裁切后：$w x $newH"
$dst.Dispose(); $img.Dispose()
Remove-Item $raw, "$env:TEMP\edgefit" -Recurse -Force -ErrorAction SilentlyContinue
