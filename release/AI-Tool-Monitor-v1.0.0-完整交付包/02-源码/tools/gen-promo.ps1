Add-Type -AssemblyName System.Drawing
$root = "F:\AI-Tool-Monitor"
$out  = Join-Path $root "promo"
if (-not (Test-Path $out)) { New-Item -ItemType Directory $out | Out-Null }

function CropOne([string]$src, [string]$dst, [int]$x, [int]$y, [int]$w, [int]$h) {
    $img = [System.Drawing.Image]::FromFile($src)
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = 'HighQualityBicubic'
    $g.DrawImage($img, (New-Object System.Drawing.Rectangle 0,0,$w,$h), (New-Object System.Drawing.Rectangle $x,$y,$w,$h), 'Pixel')
    $bmp.Save($dst, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose(); $img.Dispose()
}

CropOne "$out\balloon-full.png" "$out\crop-toast.png" 1484 920 410 136
CropOne "$root\预览截图-v1.0.0.png" "$out\crop-conclusion.png" 16 62 1424 118
CropOne "$root\预览截图-v1.0.0.png" "$out\crop-table.png"      16 300 1424 440

function ToB64([string]$p) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($p)) }
$shot  = ToB64 "$root\预览截图-v1.0.0.png"
$toast = ToB64 "$out\crop-toast.png"
$table = ToB64 "$out\crop-table.png"

# ================= 1x1 主图 =================
$p1 = @'
<!doctype html><html><head><meta charset="utf-8"><style>
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:"Microsoft YaHei UI","Microsoft YaHei",sans-serif;background:#0b0f14;color:#e8eef6;overflow:hidden}
.wrap{position:relative;width:100%;height:100%;padding:52px;background:
 radial-gradient(900px 600px at 88% -10%, rgba(62,207,142,.15), transparent 60%),
 radial-gradient(820px 700px at -5% 112%, rgba(70,140,255,.10), transparent 60%), #0b0f14;}
.tag{display:inline-block;font-size:18px;letter-spacing:.4px;color:#7f8c9b;border:1px solid #232c38;background:#111823;padding:8px 16px;border-radius:999px}
h1{font-size:64px;line-height:1.14;font-weight:800;letter-spacing:-1px;margin-top:18px}
h1 em{font-style:normal;color:#3ecf8e}
.sub{font-size:21px;line-height:1.6;color:#98a6b7;margin-top:14px}
.win{margin-top:24px;width:94%;border-radius:14px;overflow:hidden;border:1px solid #1e2836;background:#0e141c;
 box-shadow:0 26px 60px rgba(0,0,0,.55)}
.bar{height:34px;background:#151d28;display:flex;align-items:center;gap:7px;padding:0 14px;border-bottom:1px solid #1e2836}
.dot{width:10px;height:10px;border-radius:50%}
.addr{margin-left:8px;font-size:14px;color:#6f7d8c;background:#0f151d;border:1px solid #1c2531;border-radius:7px;padding:3px 10px}
img{display:block;width:100%}
.chips{display:flex;gap:12px;margin-top:20px}
.chip{font-size:18px;color:#cfe0d9;background:rgba(62,207,142,.10);border:1px solid rgba(62,207,142,.30);border-radius:9px;padding:9px 16px}
.chip b{color:#3ecf8e;font-weight:800}
</style></head><body><div class="wrap">
<div class="tag">Windows 10 / 11 · 单文件 138 KB · 本地离线不联网</div>
<h1>谁在<em>空转</em>，<br>一眼看清</h1>
<div class="sub">不用学任务管理器。它直接告诉你：谁在空转、空了多久、占多少内存和显存、点了能省多少。</div>
<div class="win"><div class="bar"><div class="dot" style="background:#ff5f56"></div><div class="dot" style="background:#ffbd2e"></div><div class="dot" style="background:#27c93f"></div><div class="addr">127.0.0.1:8765 · 本机面板</div></div>
<img src="data:image/png;base64,__SHOT__"></div>
<div class="chips"><div class="chip"><b>四条件</b>才判空转</div><div class="chip"><b>二次确认</b>才结束</div><div class="chip"><b>离线</b>不上传</div><div class="chip"><b>免安装</b>双击即用</div></div>
</div></body></html>
'@.Replace("__SHOT__", $shot)
[IO.File]::WriteAllText("$out\p1.html", $p1, (New-Object System.Text.UTF8Encoding($false)))

# ================= 3:4 竖版封面 =================
$p2 = @'
<!doctype html><html><head><meta charset="utf-8"><style>
*{margin:0;padding:0;box-sizing:border-box}
html,body{height:100%}
body{font-family:"Microsoft YaHei UI",sans-serif;background:#0b0f14;color:#e8eef6;overflow:hidden}
.wrap{position:relative;width:100%;height:100%;padding:62px 52px 60px;display:flex;flex-direction:column;justify-content:flex-start;background:
 radial-gradient(800px 620px at 90% -8%, rgba(62,207,142,.16), transparent 62%),
 radial-gradient(700px 700px at -10% 112%, rgba(70,140,255,.12), transparent 62%), #0b0f14;}
.tag{align-self:flex-start;font-size:18px;color:#7f8c9b;border:1px solid #232c38;background:#111823;padding:7px 15px;border-radius:999px}
h1{font-size:60px;line-height:1.2;font-weight:800;letter-spacing:-1px;margin-top:20px}
h1 em{font-style:normal;color:#3ecf8e}
.lead{font-size:21px;line-height:1.6;color:#98a6b7;margin-top:16px}
.win{margin-top:28px;border-radius:14px;overflow:hidden;border:1px solid #1e2836;background:#0e141c;box-shadow:0 24px 56px rgba(0,0,0,.5)}
.bar{height:32px;background:#151d28;display:flex;align-items:center;gap:7px;padding:0 14px;border-bottom:1px solid #1e2836}
.dot{width:9px;height:9px;border-radius:50%}
img{display:block;width:100%}
.rows{margin-top:22px}
.row{display:flex;align-items:center;gap:13px;font-size:20px;color:#b9c7d6;padding:13px 0;border-bottom:1px solid #172028}
.row i{width:8px;height:8px;border-radius:50%;background:#3ecf8e;flex:0 0 auto}
.row b{color:#e8eef6;font-weight:700}
.quote{margin-top:24px;border-left:3px solid #3ecf8e;background:rgba(62,207,142,.07);padding:14px 18px;border-radius:0 10px 10px 0;font-size:19px;line-height:1.6;color:#cfe0d9}
.foot{margin-top:auto;display:flex;justify-content:space-between;font-size:17px;color:#5d6b7a;padding-top:34px}
</style></head><body><div class="wrap">
<div class="tag">AI 进程监控台 v1.0.0</div>
<h1>后台偷内存的<br>到底<em>是谁</em></h1>
<div class="lead">ComfyUI 关了界面还在吃 3 GB？一堆 python 分不清哪个在算？<br>它把结论直接写给你看。</div>
<div class="win"><div class="bar"><div class="dot" style="background:#ff5f56"></div><div class="dot" style="background:#ffbd2e"></div><div class="dot" style="background:#27c93f"></div></div>
<img src="data:image/png;base64,__SHOT__"></div>
<div class="rows">
<div class="row"><i></i><div><b>四条件</b>才判"真空闲"，还在动就明说</div></div>
<div class="row"><i></i><div>结束前<b>二次确认</b>，可能丢数据的标"强制"</div></div>
<div class="row"><i></i><div>常驻托盘，<b>10 分钟</b>只吵你一次</div></div>
<div class="row"><i></i><div><b>离线运行</b>，数据不出这台电脑</div></div>
</div>
<div class="quote">"有 4 个应用还占着 5.9 GB" —— 这就是你打开面板第一眼看到的东西。</div>
<div class="foot"><span>单文件 138 KB · 免安装</span><span>解压即用 · 不自动杀进程</span></div>
</div></body></html>
'@.Replace("__SHOT__", $shot)
[IO.File]::WriteAllText("$out\p2.html", $p2, (New-Object System.Text.UTF8Encoding($false)))

# ================= 判定逻辑 =================
$p3 = @'
<!doctype html><html><head><meta charset="utf-8"><style>
*{margin:0;padding:0;box-sizing:border-box}
html,body{height:100%}
body{font-family:"Microsoft YaHei UI",sans-serif;background:#0b0f14;color:#e8eef6;overflow:hidden}
.wrap{position:relative;width:100%;height:100%;padding:56px;display:flex;flex-direction:column;justify-content:center;background:
 radial-gradient(820px 600px at 85% -10%, rgba(62,207,142,.13), transparent 62%), #0b0f14;}
.kicker{font-size:19px;color:#3ecf8e;letter-spacing:2px;font-weight:700}
h1{font-size:54px;font-weight:800;margin-top:10px;letter-spacing:-1px}
.sub{font-size:20px;color:#94a2b3;margin-top:12px;line-height:1.6}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:16px;margin-top:30px}
.card{background:#111823;border:1px solid #1f2937;border-radius:13px;padding:20px 22px}
.card .n{font-size:14px;color:#586674;letter-spacing:1px}
.card .t{font-size:25px;font-weight:800;margin-top:5px}
.card .d{font-size:17px;color:#8e9dae;line-height:1.55;margin-top:8px}
.stamp{margin-top:22px;display:flex;align-items:center;gap:16px;background:rgba(62,207,142,.09);border:1px solid rgba(62,207,142,.28);border-radius:13px;padding:18px 22px}
.stamp .x{font-size:32px;font-weight:800;color:#3ecf8e}
.stamp .txt{font-size:20px;color:#cfe0d9}
.cmp{display:grid;grid-template-columns:1fr 1fr;gap:16px;margin-top:18px}
.c{border-radius:13px;padding:18px 20px;border:1px solid #1f2937;background:#0e141c}
.c .s{font-size:15px;letter-spacing:1px;color:#6f7d8c}
.c .v{font-size:22px;font-weight:800;margin-top:6px}
.c.grey .v{color:#b9c7d6}
.c.green{border-color:rgba(62,207,142,.35);background:rgba(62,207,142,.07)}
.c.green .v{color:#3ecf8e}
.c .note{font-size:16px;color:#8e9dae;margin-top:6px}
</style></head><body><div class="wrap">
<div class="kicker">HOW IT JUDGES · 判定逻辑</div>
<h1>不是 CPU 0% 就叫"空闲"</h1>
<div class="sub">四条同时满足，才认定"这个程序可以关"。少一条它只会写"还在动，不算空转"，不会催你。</div>
<div class="grid">
<div class="card"><div class="n">条件 01</div><div class="t">队列里没活</div><div class="d">ComfyUI 的 queue、任务槽位都是空的</div></div>
<div class="card"><div class="n">条件 02</div><div class="t">没有 GPU / CPU 活动</div><div class="d">不是瞬间掉到 0，而是持续无计算</div></div>
<div class="card"><div class="n">条件 03</div><div class="t">超过空闲阈值</div><div class="d">默认 15 分钟没动静，可自己改</div></div>
<div class="card"><div class="n">条件 04</div><div class="t">内存还压着</div><div class="d">低于门槛不展示，避免刷屏</div></div>
</div>
<div class="stamp"><div class="x">4 / 4</div><div class="txt">全部满足 → 进入候选，标"结束"（可安全关闭）</div></div>
<div class="cmp">
<div class="c grey"><div class="s">少一条时，它写的是</div><div class="v">还在动，不算空转</div><div class="note">有未保存文件、正在跑任务的，标"强制"</div></div>
<div class="c green"><div class="s">四条都满足时</div><div class="v">空闲 ≈16 分钟 · 可安全关闭</div><div class="note">要你勾选 + 再确认一次才动手</div></div>
</div>
</div></body></html>
'@
[IO.File]::WriteAllText("$out\p3.html", $p3, (New-Object System.Text.UTF8Encoding($false)))

# ================= 提醒卡片 =================
$p4 = @'
<!doctype html><html><head><meta charset="utf-8"><style>
*{margin:0;padding:0;box-sizing:border-box}
html,body{height:100%}
body{font-family:"Microsoft YaHei UI",sans-serif;background:#0b0f14;color:#e8eef6;overflow:hidden}
.wrap{position:relative;width:100%;height:100%;padding:56px;display:flex;flex-direction:column;justify-content:center;background:
 radial-gradient(760px 560px at 20% 0%, rgba(62,207,142,.13), transparent 60%),
 radial-gradient(700px 600px at 100% 100%, rgba(70,140,255,.10), transparent 60%), #0b0f14;}
h1{font-size:54px;font-weight:800;letter-spacing:-1px;line-height:1.22}
h1 em{font-style:normal;color:#3ecf8e}
.sub{font-size:20px;color:#94a2b3;margin-top:14px;line-height:1.6}
.desk{margin-top:34px;border-radius:16px;padding:26px;background:
 linear-gradient(160deg, rgba(255,255,255,.04), rgba(255,255,255,.01)), #10161e;
 border:1px solid #1c2531;box-shadow:0 28px 64px rgba(0,0,0,.6);position:relative;overflow:hidden}
.desk .st{position:absolute;left:26px;right:26px;top:26px;font-size:14px;color:#4d5a68;letter-spacing:1px}
.card{margin-top:30px;background:#212a35;border:1px solid #2e3947;border-radius:12px;padding:22px 26px 18px 26px;position:relative;
 box-shadow:0 18px 40px rgba(0,0,0,.45)}
.card .bar{position:absolute;left:0;top:14px;bottom:14px;width:5px;border-radius:3px;background:#3ecf8e}
.card .t{font-size:26px;font-weight:800;color:#f2f6fb}
.card .b{font-size:19px;line-height:1.6;color:#c6d2df;margin-top:10px}
.card .b b{color:#fff;font-weight:700}
.card .f{font-size:16px;color:#78879a;margin-top:16px}
.card .x{position:absolute;right:18px;top:14px;font-size:20px;color:#7b8899}
.cap{margin-top:14px;font-size:16px;color:#5d6b7a}
.rows{margin-top:28px;display:grid;grid-template-columns:1fr 1fr 1fr;gap:14px}
.item{background:#111823;border:1px solid #1f2937;border-radius:12px;padding:18px}
.item .t{font-size:21px;font-weight:800}
.item .d{font-size:16px;color:#8e9dae;margin-top:7px;line-height:1.5}
.note{margin-top:22px;font-size:17px;color:#5d6b7a;text-align:center}
</style></head><body><div class="wrap">
<h1>它自己会提醒，<br>但只在你<em>该知道</em>的时候</h1>
<div class="sub">某个程序真的空转很久、又占着大块内存、还确认能安全关——托盘才弹这一张卡。</div>
<div class="desk"><div class="st">屏幕右下角 · 不抢焦点</div>
<div class="card"><div class="bar"></div><div class="x">×</div>
<div class="t">有 1 个应用在空转，能省 ≈ 1.5 GB</div>
<div class="b"><b>豆包</b> 已经 ≈16 分钟没动静，还占用 <b>1.5 GB</b>。点这里打开面板，可以一键释放。</div>
<div class="f">点卡片打开面板 · 10 秒后自动消失</div></div></div>
<div class="cap">按实际界面复刻：同样的文案、同样的配色、同样的 10 秒自动消失</div>
<div class="rows">
<div class="item"><div class="t">10 分钟冷却</div><div class="d">同一件事不重复骚扰</div></div>
<div class="item"><div class="t">你在用就不弹</div><div class="d">3 分钟内有键鼠输入就安静</div></div>
<div class="item"><div class="t">通知关了也能弹</div><div class="d">系统通知被关走自绘卡片</div></div>
</div>
<div class="note">提醒只是告诉你"有这么个东西"，关不关还是你决定。</div>
</div></body></html>
'@
[IO.File]::WriteAllText("$out\p4.html", $p4, (New-Object System.Text.UTF8Encoding($false)))

# ================= 详情长图 =================
$p5 = @'
<!doctype html><html><head><meta charset="utf-8"><style>
*{margin:0;padding:0;box-sizing:border-box}
body{font-family:"Microsoft YaHei UI",sans-serif;background:#0b0f14;color:#e8eef6;overflow:hidden}
.wrap{position:relative;width:100%;height:100%;padding:64px 66px;background:
 radial-gradient(900px 620px at 90% -6%, rgba(62,207,142,.15), transparent 62%),
 radial-gradient(760px 700px at -8% 105%, rgba(70,140,255,.10), transparent 62%), #0b0f14;}
.tag{display:inline-block;font-size:18px;color:#7f8c9b;border:1px solid #232c38;background:#111823;padding:7px 15px;border-radius:999px}
h1{font-size:64px;line-height:1.18;font-weight:800;margin-top:22px;letter-spacing:-1px}
h1 em{font-style:normal;color:#3ecf8e}
.lead{font-size:21px;line-height:1.65;color:#98a6b7;margin-top:16px}
.win{margin-top:28px;border-radius:14px;overflow:hidden;border:1px solid #1e2836;box-shadow:0 24px 56px rgba(0,0,0,.5)}
.bar{height:34px;background:#151d28;display:flex;align-items:center;gap:8px;padding:0 14px;border-bottom:1px solid #1e2836}
.dot{width:10px;height:10px;border-radius:50%}
.win img{display:block;width:100%}
h2{font-size:31px;font-weight:800;margin-top:40px}
h2 i{font-style:normal;color:#3ecf8e;font-size:18px;margin-right:10px;letter-spacing:2px}
.body{font-size:19px;line-height:1.75;color:#9dabbc;margin-top:12px}
.body b{color:#e8eef6}
.quote{margin-top:16px;border-left:3px solid #3ecf8e;background:rgba(62,207,142,.06);padding:16px 20px;border-radius:0 10px 10px 0;font-size:18px;line-height:1.7;color:#cfe0d9}
.crop{margin-top:16px;border-radius:10px;overflow:hidden;border:1px solid #1e2836}
.crop img{display:block;width:100%}
.list{margin-top:10px}
.li{display:flex;gap:12px;font-size:19px;line-height:1.7;color:#9dabbc;padding:10px 0;border-bottom:1px solid #172028}
.li b{color:#e8eef6}
.li .k{color:#3ecf8e;font-weight:800;flex:0 0 100px}
.final{margin-top:34px;text-align:center;font-size:23px;color:#7f8c9b;border-top:1px solid #1a232e;padding-top:24px}
</style></head><body><div class="wrap">
<div class="tag">AI 进程监控台 v1.0.0 · Windows 10/11 · 单文件 138 KB</div>
<h1>把后台的"看不见"<br>变成<em>一句话结论</em></h1>
<div class="lead">电脑越用越卡，打开任务管理器：几百个进程、名字全英文、内存条一片红——却不知道哪个能关。</div>
<div class="win"><div class="bar"><div class="dot" style="background:#ff5f56"></div><div class="dot" style="background:#ffbd2e"></div><div class="dot" style="background:#27c93f"></div></div>
<img src="data:image/png;base64,__SHOT__"></div>

<h2><i>01</i>先给结论，不给数据</h2>
<div class="body">面板第一行就是人话，底下才是明细。默认只列<b>值得关注的应用</b>，几十个系统进程不来烦你。</div>
<div class="quote">"暂时没有确定能关的程序，但有 4 个应用还占着 5.9 GB。占得最多的是 Photoshop，刚跑完（空闲 ≈16 秒）但占用还没退，占 2.0 GB 内存 + 146 MB 显存。"</div>

<h2><i>02</i>四条同时满足，才叫"真空闲"</h2>
<div class="list">
<div class="li"><b class="k">条件 1</b><div>队列 / 槽位里<b>没有待办任务</b></div></div>
<div class="li"><b class="k">条件 2</b><div>持续<b>没有 GPU / CPU 活动</b></div></div>
<div class="li"><b class="k">条件 3</b><div>超过空闲阈值（默认 <b>15 分钟</b>，可改）</div></div>
<div class="li"><b class="k">条件 4</b><div>内存仍<b>高于展示门槛</b>，低于的不刷屏</div></div>
</div>
<div class="body">少一条，它只写"还在动，不算空转"。<b>不催、不推、不自动杀。</b></div>
<div class="crop"><img src="data:image/png;base64,__TABLE__"></div>

<h2><i>03</i>确认后才释放，二次确认</h2>
<div class="body">勾选 → 点"结束选中" → 再确认一次。能安全关的标<b>结束</b>；可能丢数据的（比如 Photoshop 有未保存文件）标<b>强制</b>，并明说会丢什么。</div>

<h2><i>04</i>给不懂电脑的人用，所以更难做错</h2>
<div class="list">
<div class="li"><b class="k">离线</b><div>面板是本机 127.0.0.1 上的网页，<b>不联网、不上传、不要账号</b></div></div>
<div class="li"><b class="k">免安装</b><div>一个 <b>138 KB</b> 的 exe，双击就跑，无安装向导、无捆绑</div></div>
<div class="li"><b class="k">自适应</b><div>首次运行读总内存，自动定展示门槛（32 GB→400 MB，16 GB→300 MB）</div></div>
<div class="li"><b class="k">保护名单</b><div>系统进程、浏览器主进程、输入法等<b>根本进不了候选</b></div></div>
<div class="li"><b class="k">15 项自检</b><div><b>-SelfTest</b> 一次跑完，哪项不过直接说原因</div></div>
<div class="li"><b class="k">有日志</b><div>每次启动 / 端口 / 释放了谁都留痕，512 KB 自动滚动</div></div>
</div>

<div class="final">解压即用 · 不联网 · 不自动杀进程 · 给朋友的电脑装也行</div>
</div></body></html>
'@.Replace("__SHOT__", $shot).Replace("__TABLE__", $table)
[IO.File]::WriteAllText("$out\p5.html", $p5, (New-Object System.Text.UTF8Encoding($false)))

"html ready"

# ================= 渲染 =================
$edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
$jobs = @(
  @{f='p1.html'; w=1080; h=1080; o='宣传主图-1x1.png';            long=$false},
  @{f='p2.html'; w=1080; h=1440; o='宣传图-小红书封面-3x4.png';   long=$false},
  @{f='p3.html'; w=1080; h=1080; o='宣传图-判定逻辑.png';        long=$false},
  @{f='p4.html'; w=1080; h=1080; o='宣传图-提醒卡片.png';        long=$false},
  @{f='p5.html'; w=1080; h=3200; o='宣传长图-详情页.png';        long=$true}
)
foreach ($j in $jobs) {
  $html = Join-Path $out $j.f
  $png  = Join-Path $out $j.o
  if (Test-Path $png) { Remove-Item $png -Force }
  $ws = "--window-size=$($j.w),$($j.h)"
  & $edge --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=1 $ws --virtual-time-budget=6000 --user-data-dir="$env:TEMP\edgepromo" --screenshot="$png" "file:///$html" 2>&1 | Out-Null
  if ($j.long -and (Test-Path $png)) {
    $img = [System.Drawing.Bitmap]::FromFile($png)
    $w = $img.Width; $h = $img.Height; $last = 0
    for ($y = $h - 1; $y -ge 0; $y--) {
      $maxL = 0
      for ($x = 0; $x -lt $w; $x += 6) {
        $c = $img.GetPixel($x, $y); $l = [int](($c.R + $c.G + $c.B) / 3)
        if ($l -gt $maxL) { $maxL = $l }
      }
      if ($maxL -gt 70) { $last = $y; break }
    }
    $newH = [Math]::Min($h, $last + 70)
    $dst = New-Object System.Drawing.Bitmap $w, $newH
    $g2 = [System.Drawing.Graphics]::FromImage($dst)
    $g2.DrawImage($img, (New-Object System.Drawing.Rectangle 0,0,$w,$newH), (New-Object System.Drawing.Rectangle 0,0,$w,$newH), 'Pixel')
    $g2.Dispose(); $img.Dispose(); $dst.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $dst.Dispose()
  }
  if (Test-Path $png) {
    $i = [System.Drawing.Image]::FromFile($png)
    "{0} -> {1}x{2}  {3} KB" -f $j.o, $i.Width, $i.Height, [math]::Round((Get-Item $png).Length/1KB)
    $i.Dispose()
  } else { "FAIL $($j.o)" }
}
Remove-Item "$env:TEMP\edgepromo" -Recurse -Force -ErrorAction SilentlyContinue