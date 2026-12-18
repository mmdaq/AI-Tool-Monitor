<#
.SYNOPSIS
    AI 工具进程监控台（ComfyUI / llama.cpp / LM Studio / Ollama 等）

.DESCRIPTION
    实时采集 GPU、显存、CPU、内存，并把所有“吃内存/吃显存”的后台进程列出来：
    名称、端口、运行状态、空闲时长、内存、显存、GPU、CPU、清理建议。
    通过一个本地网页面板展示（默认 http://127.0.0.1:8765），可勾选后手动结束进程。

    空闲判定不是只看内存，而是分三层：
      1) 队列/接口层：ComfyUI 读 /queue；llama.cpp、LM Studio 读 /slots；Ollama 读 /api/ps
      2) 活动层：该进程的 GPU 引擎占用 & CPU 占用，有活动就刷新“最后活动时间”
      3) 时间层：最后活动时间距今超过阈值（默认 15 分钟）才给“建议清理”
    正在跑任务的进程一律标 busy，拒绝结束（手动点也不行）。

.PARAMETER Serve
    默认模式：起本地面板并打开浏览器。

.PARAMETER Report
    只在控制台打印一次快照，不起服务。

.PARAMETER CleanIdle
    控制台模式清理空闲目标（会二次确认）。

.PARAMETER Port
    面板端口，默认 8765，被占用时自动往后顺延。

.PARAMETER Interval
    刷新间隔秒数，默认 3。

.PARAMETER IdleMinutes
    判定“空闲到可以清理”的分钟数，默认 15。面板上可以随时改。

.PARAMETER MinRamMB
    额外纳入“其他”进程的内存门槛，默认 300 MB。

.PARAMETER NoBrowser
    起服务但不自动打开浏览器。

.PARAMETER KeepLauncher
    只结束目标进程，不关闭它残留的 cmd 启动窗口。

.PARAMETER SelfTest
    跑一遍自检：采集耗时、数据结构、保护名单、面板部件、配置读写，全部打印 PASS/FAIL。

.EXAMPLE
    .\AI-Monitor.ps1
    打开监控面板。

.EXAMPLE
    .\AI-Monitor.ps1 -Report
    控制台看一次快照（适合排查）。

.EXAMPLE
    .\AI-Monitor.ps1 -CleanIdle -IdleMinutes 30
    命令行清理空闲 30 分钟以上的进程。
#>

[CmdletBinding()]
param(
    [switch]$Serve,
    [switch]$Report,
    [switch]$CleanIdle,
    [int]$Port = 8765,
    [int]$Interval = 3,
    [int]$IdleMinutes = 15,
    [int]$MinRamMB = 300,
    [switch]$NoBrowser,
    [switch]$KeepLauncher,
    [switch]$SelfTest
)

$ErrorActionPreference = 'Continue'
$script:Root = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
$script:HtmlPath = Join-Path $script:Root 'dashboard.html'
$script:LogPath  = Join-Path $script:Root 'monitor-log.txt'
$script:Cores    = [Environment]::ProcessorCount
$script:PrevCpu  = @{}
$script:PrevTime = $null
$script:RamTotalMB = 0.0
$script:LastActive = @{}     # pid -> 最后一次看到活动的时间
$script:FirstSeen  = @{}     # pid -> 第一次被看到的时间
$script:HasGpuCounters = $true
$script:LastRows = @()
$script:LastEvent = $null
$script:Hist = @{ cpu = @(); gpu = @(); ram = @(); vram = @() }

# 安全与采集状态（Step 1）
$script:WatchStart = Get-Date      # 监控开始观察的时间点：更早的空闲时长一律不采信
$script:SelfPid    = $PID         # 监控程序自己，永不允许结束
$script:Token      = [guid]::NewGuid().ToString('N')   # 面板调用写接口的一次性口令
$script:PortCache     = @{}
$script:PortCacheTime = $null
$script:PortCacheTTL  = 12
$script:PortHealth    = 'unknown' # ok / failed
$script:DefaultPorts  = @{ 'ComfyUI' = 8188; 'llama.cpp' = 8080; 'LM Studio' = 1234; 'Ollama' = 11434; 'vLLM' = 8000; 'SD WebUI' = 7860 }
$script:IgnoreKeys    = @()       # 用户点了“忽略”的应用 key，存在 config.json
$script:LastPidRow    = @{}       # pid -> 子进程行，结束进程时按 pid 查
$script:ConfigPath    = Join-Path $script:Root 'config.json'
$script:PortFilePath  = Join-Path $script:Root 'panel-port.txt'

# 累计释放（存 config.json，跨重启累计）
$script:FreedCount = 0; $script:FreedRam = 0.0; $script:FreedVram = 0.0
$script:FreedSince = (Get-Date).ToString('yyyy-MM-dd')
$script:SessCount = 0; $script:SessRam = 0.0; $script:SessVram = 0.0

# 性能层（Step 3）：优先 .NET PerformanceCounter，失败退回 WMI
$script:PerfCpu = $null; $script:PerfMem = $null
$script:PerfGpuCat = $null
$script:GpuEngCounters = @{}      # 引擎实例名 -> PerformanceCounter
$script:GpuEngRefreshAt = [datetime]::MinValue
$script:GpuEngTtl = 20            # 秒：引擎实例列表的刷新周期（枚举本身约 400ms）
$script:PerfMode = 'unknown'      # perf / cim
$script:LastCollectMs = 0.0
$script:CmdCache = @{}            # pid -> 命令行，避免每帧全量查 WMI
$script:CmdCacheAt = [datetime]::MinValue
$script:CmdCacheTtl = 10          # 秒

# 受保护进程：这些结束会伤到系统 / 关掉防护 / 让你没有声音或没有桌面
$script:ProtectedNames = @(
    'system','idle','registry','memory compression','secure system','smss','csrss','wininit','winlogon',
    'services','lsass','lsaiso','svchost','spoolsv','audiodg','dwm','explorer','fontdrvhost','sihost',
    'taskhostw','wmiprvse','ctfmon','textinputhost','runtimebroker','shellexperiencehost',
    'startmenuexperiencehost','searchhost','searchapp','searchui','lockhost','userinit','logonui',
    'conhost','msmpeng','mpdefendercore','nissrv','securityhealthservice','securityhealthsystray',
    'wudfhost','nvcontainer','nvspcaps64','sppsvc','sgrmbroker','lsm','dcomlaunch'
)
$script:ProtectWhy = @{
    'system'='Windows 系统进程'; 'idle'='系统空闲进程'; 'registry'='注册表缓存'; 'memory compression'='内存压缩，正在帮系统省内存'
    'smss'='会话管理，结束会导致蓝屏/重启'; 'csrss'='关键系统进程，结束会导致蓝屏'; 'wininit'='关键系统进程，结束会导致蓝屏'
    'winlogon'='登录会话，结束会导致注销/黑屏'; 'services'='系统服务管理器，结束会导致系统异常'
    'lsass'='账户安全认证，结束会导致系统强制重启'; 'lsaiso'='安全认证辅助'; 'svchost'='系统服务宿主，结束会连带停掉多个系统服务'
    'spoolsv'='打印服务'; 'audiodg'='系统音频引擎，结束会没有声音'; 'dwm'='桌面窗口合成，结束会屏幕闪烁甚至黑屏'
    'explorer'='桌面与任务栏，结束会导致桌面重启'; 'fontdrvhost'='字体渲染'; 'sihost'='系统界面宿主'
    'taskhostw'='系统任务宿主'; 'wmiprvse'='WMI 查询服务，结束会让系统信息读取失效'
    'ctfmon'='输入法，结束会打不出中文'; 'textinputhost'='输入法界面'; 'runtimebroker'='系统应用权限代理'
    'conhost'='控制台窗口宿主，结束会关掉命令行窗口'; 'msmpeng'='Windows Defender 杀毒引擎，结束等于关掉防护'
    'mpdefendercore'='Windows Defender 核心服务'; 'nissrv'='Windows Defender 网络检测'
    'securityhealthservice'='Windows 安全中心'; 'wudfhost'='用户模式驱动宿主（打印机/外设）'
    'nvcontainer'='NVIDIA 驱动容器，结束会掉显卡驱动'
}

# 谨慎级：可能是你自己在用的程序，结束前要用户自己确认
$script:CautionNames = @(
    'chrome','msedge','firefox','brave','opera','vivaldi','360se','360chrome','qqbrowser','sogouexplorer',
    'code','code-insiders','devenv','idea64','pycharm64','webstorm64','goland64','clion64','rider64',
    'sublime_text','notepad++','hbuilderx','studio64','eclipse',
    'winword','excel','powerpnt','wps','et','wpp','acrobat','acrord32',
    'wechat','weixin','qq','tim','dingtalk','feishu','lark','doubao','telegram','discord','slack','zoom',
    'onedrive','dropbox','baidunetdisk','aliyundrive','nutstore','syncthing',
    'steam','epicgameslauncher','battle.net','wegame',
    'wsl','wslhost','vmware-vmx','virtualboxvm','qemu-system-x86_64',
    'clash','verge-mihomo','v2ray','xray','sing-box',
    'adb','scrcpy','dllhost','searchindexer'
)

# 访问 127.0.0.1 时不要被系统代理劫持
foreach ($v in 'HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','http_proxy','https_proxy','all_proxy','NO_PROXY','no_proxy') {
    Remove-Item -Path "env:$v" -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- 基础工具

function ToNum {
    param($Value, [double]$Default = 0)
    if ($null -eq $Value) { return $Default }
    $d = 0.0
    $clean = ([string]$Value) -replace '[^\d\.\-]', ''
    if ([double]::TryParse($clean, [ref]$d)) { return $d }
    return $Default
}

# nvidia-smi 在笔记本上经常返回 [N/A] / N/A / 空，统一转成 $null，别让它显示成 undefined
function Get-NumOrNull {
    param($Value)
    if ($null -eq $Value) { return $null }
    $s = ([string]$Value).Trim()
    if (-not $s) { return $null }
    if ($s -match '(?i)^\[?n/?a\]?$|^(unknown|not supported|not available)$') { return $null }
    $d = 0.0
    $clean = $s -replace '[^\d\.\-]', ''
    if ([double]::TryParse($clean, [ref]$d)) { return $d }
    return $null
}

function Fmt-Size {
    param([double]$MB)
    if ($MB -le 0) { return '0 MB' }
    if ($MB -ge 1024) { return ('{0:N1} GB' -f ($MB / 1024)) }
    return ('{0:N0} MB' -f $MB)
}

function Fmt-Span {
    param([double]$Seconds)
    if ($Seconds -lt 0) { return '-' }
    if ($Seconds -lt 60) { return ('{0:N0}秒' -f $Seconds) }
    if ($Seconds -lt 3600) { return ('{0:N0}分' -f [math]::Floor($Seconds / 60)) }
    if ($Seconds -lt 86400) { return ('{0:N0}时{1:N0}分' -f [math]::Floor($Seconds / 3600), [math]::Floor(($Seconds % 3600) / 60)) }
    return ('{0:N0}天' -f [math]::Floor($Seconds / 86400))
}

function Write-LogLine {
    param([string]$Text)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text
    try { Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 } catch {}
}

# ---------------------------------------------------------------- 配置持久化

function Import-Config {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return ((Get-Content -LiteralPath $Path -Raw -Encoding UTF8) | ConvertFrom-Json) }
    catch { Write-LogLine ('配置文件解析失败，已忽略：{0}' -f $_.Exception.Message); return $null }
}

function Export-Config {
    try {
        $obj = [ordered]@{
            idleMinutes = [int]$IdleMinutes
            minRamMB    = [int]$MinRamMB
            ignore      = @($script:IgnoreKeys)
            freed       = [ordered]@{
                count  = [int]$script:FreedCount
                ramMB  = [int][math]::Round($script:FreedRam, 0)
                vramMB = [int][math]::Round($script:FreedVram, 0)
                since  = [string]$script:FreedSince
            }
        }
        $json = $obj | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($script:ConfigPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { Write-LogLine ('配置保存失败：{0}' -f $_.Exception.Message) }
}

# 控制台对齐用（CJK 占两列）
$script:WideRanges = @(
    @(0x1100,0x115F), @(0x2E80,0x303E), @(0x3041,0x33FF), @(0x3400,0x4DBF),
    @(0x4E00,0x9FFF), @(0xA000,0xA4CF), @(0xAC00,0xD7A3), @(0xF900,0xFAFF),
    @(0xFE30,0xFE4F), @(0xFF00,0xFF60), @(0xFFE0,0xFFE6), @(0x20000,0x3FFFD)
)
function Test-WideChar {
    param([int]$Code)
    if ($Code -lt 0x1100) { return $false }
    foreach ($r in $script:WideRanges) { if ($Code -ge $r[0] -and $Code -le $r[1]) { return $true } }
    return $false
}
function Pad-Disp {
    param([string]$Text, [int]$Width, [switch]$Right)
    $Text = [string]$Text
    $w = 0
    foreach ($ch in $Text.ToCharArray()) { if (Test-WideChar ([int]$ch)) { $w += 2 } else { $w += 1 } }
    if ($w -ge $Width) {
        $sb = New-Object System.Text.StringBuilder
        $acc = 0
        foreach ($ch in $Text.ToCharArray()) {
            $cw = if (Test-WideChar ([int]$ch)) { 2 } else { 1 }
            if ($acc + $cw -gt $Width) { break }
            [void]$sb.Append($ch); $acc += $cw
        }
        return $sb.ToString()
    }
    $pad = ' ' * ($Width - $w)
    if ($Right) { return $pad + $Text }
    return $Text + $pad
}

# ---------------------------------------------------------------- 采集

# 快速性能层：.NET PerformanceCounter 每次 ~10ms，WMI 性能类每次 ~300ms
function Initialize-PerfCounters {
    try {
        $script:PerfCpu = New-Object System.Diagnostics.PerformanceCounter('Processor', '% Processor Time', '_Total')
        [void]$script:PerfCpu.NextValue()          # 第一次只是取基准
        $script:PerfMem = New-Object System.Diagnostics.PerformanceCounter('Memory', 'Available MBytes')
        [void]$script:PerfMem.NextValue()
        $script:PerfMode = 'perf'
    } catch {
        $script:PerfCpu = $null; $script:PerfMem = $null; $script:PerfMode = 'cim'
    }
    try { $script:PerfGpuCat = New-Object System.Diagnostics.PerformanceCounterCategory('GPU Engine') }
    catch { $script:PerfGpuCat = $null }
}

# 系统整体 CPU / 可用内存
function Get-SystemUsage {
    $cpu = $null; $free = $null
    if ($script:PerfCpu -and $script:PerfMem) {
        try {
            $cpu = [double]$script:PerfCpu.NextValue()
            $free = [double]$script:PerfMem.NextValue()
        } catch { $script:PerfCpu = $null; $script:PerfMem = $null }
    }
    if ($null -eq $cpu) {
        try { $cpu = [double](Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime } catch { $cpu = 0.0 }
    }
    if ($null -eq $free -or $free -le 0) {
        try { $free = ToNum (Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory).AvailableMBytes } catch { $free = 0.0 }
        if ($free -le 0) { try { $free = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1024, 1) } catch {} }
    }
    if ($cpu -lt 0) { $cpu = 0.0 }
    if ($cpu -gt 100) { $cpu = 100.0 }
    return [pscustomobject]@{ CpuPct = [math]::Round($cpu, 1); RamFreeMB = [math]::Round([double]$free, 1) }
}

# GPU 引擎占用（按 pid 汇总）：实例列表缓存 20 秒，逐帧只读已有计数器
function Update-GpuEngineCache {
    if (-not $script:PerfGpuCat) { return }
    $names = @()
    try { $names = @($script:PerfGpuCat.GetInstanceNames()) } catch { $names = @() }
    foreach ($n in $script:GpuEngCounters.Keys) {
        try { $script:GpuEngCounters[$n].Dispose() } catch {}
    }
    $script:GpuEngCounters = @{}
    foreach ($n in $names) {
        # 只看真正干活的引擎；Adapter/其他噪声引擎不读，减少开销
        if ($n -notmatch '(?i)engtype_(3D|Copy|VideoDecode|Compute)') { continue }
        if ($n -notmatch '(?i)^pid_(\d+)') { continue }
        try {
            $script:GpuEngCounters[$n] = New-Object System.Diagnostics.PerformanceCounter('GPU Engine', 'Utilization Percentage', $n)
        } catch {}
    }
    $script:GpuEngRefreshAt = Get-Date
}

function Get-GpuEngineUtil {
    if (-not $script:PerfGpuCat) { return $null }
    if ($script:GpuEngCounters.Count -eq 0 -or ((Get-Date) - $script:GpuEngRefreshAt).TotalSeconds -ge $script:GpuEngTtl) {
        Update-GpuEngineCache
    }
    if ($script:GpuEngCounters.Count -eq 0) { return $null }
    $res = @{}
    $dead = @()
    foreach ($kv in $script:GpuEngCounters.GetEnumerator()) {
        try {
            $v = [double]$kv.Value.NextValue()
            if ($v -le 0) { continue }
            if ($kv.Key -match '(?i)^pid_(\d+)') {
                $procId = [int]$Matches[1]
                if (-not $res.ContainsKey($procId)) { $res[$procId] = 0.0 }
                $res[$procId] += $v
            }
        } catch { $dead += $kv.Key }
    }
    foreach ($d in $dead) {
        try { $script:GpuEngCounters[$d].Dispose() } catch {}
        $script:GpuEngCounters.Remove($d)
    }
    return $res
}

function Get-GpuInfo {
    if (-not (Get-Command nvidia-smi -ErrorAction SilentlyContinue)) { return $null }
    $rows = & nvidia-smi --query-gpu=index,name,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu,power.draw,fan.speed --format=csv,noheader,nounits 2>$null
    $list = @()
    foreach ($r in $rows) {
        if (-not $r) { continue }
        $f = $r -split '\s*,\s*'
        if ($f.Count -lt 9) { continue }
        $list += [pscustomobject]@{
            Index = [int](ToNum $f[0]); Name = ([string]$f[1]).Trim()
            TotalMB = ToNum $f[2]; UsedMB = ToNum $f[3]; FreeMB = ToNum $f[4]
            Util = ToNum $f[5]
            Temp = (Get-NumOrNull $f[6]); Power = (Get-NumOrNull $f[7]); Fan = (Get-NumOrNull $f[8])
        }
    }
    return $list
}

# 单进程显存 / GPU 引擎占用：显存走 WMI（本身只要十几毫秒），引擎占用走缓存计数器
function Get-GpuProcessUsage {
    $result = @{}
    if (-not $script:HasGpuCounters) { return $result }
    $utilMap = Get-GpuEngineUtil
    try {
        $mem = Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -ErrorAction Stop
        foreach ($m in $mem) {
            if ($m.Name -notmatch '^pid_(\d+)') { continue }
            $procId = [int]$Matches[1]
            if (-not $result.ContainsKey($procId)) { $result[$procId] = @{ MemMB = 0.0; Util = 0.0 } }
            $result[$procId].MemMB += (ToNum $m.DedicatedUsage) / 1MB
        }
    } catch { $script:HasGpuCounters = $false }
    if ($utilMap) {
        foreach ($procId in $utilMap.Keys) {
            if (-not $result.ContainsKey($procId)) { $result[$procId] = @{ MemMB = 0.0; Util = 0.0 } }
            $result[$procId].Util = [math]::Min(100.0, [double]$utilMap[$procId])
        }
    } else {
        # 计数器分类不可用时的兜底
        try {
            $eng = Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -Filter "Name LIKE '%engtype_3D%'" -ErrorAction Stop
            foreach ($m in $eng) {
                if ($m.Name -notmatch '^pid_(\d+)') { continue }
                $procId = [int]$Matches[1]
                if (-not $result.ContainsKey($procId)) { $result[$procId] = @{ MemMB = 0.0; Util = 0.0 } }
                $result[$procId].Util += (ToNum $m.UtilizationPercentage)
            }
        } catch {}
    }
    return $result
}

function Get-ListeningPortMap {
    # 端口表变化很慢，缓存 12 秒；netstat 不在 PATH 时用 Get-NetTCPConnection 兜底
    $now = Get-Date
    if ($script:PortCacheTime -and (($now - $script:PortCacheTime).TotalSeconds -lt $script:PortCacheTTL)) {
        return $script:PortCache
    }
    $map = @{}
    $raw = $null
    try {
        if (Get-Command netstat -ErrorAction SilentlyContinue) { $raw = & netstat -ano -p TCP 2>$null }
    } catch { $raw = $null }
    if (-not $raw) {
        try {
            $raw = @(Get-NetTCPConnection -State Listen -ErrorAction Stop |
                     ForEach-Object { 'TCP {0}:{1} LISTENING {2}' -f $_.LocalAddress, $_.LocalPort, $_.OwningProcess })
        } catch { $raw = $null }
    }
    if (-not $raw) {
        $script:PortHealth = 'failed'
        $script:PortCache = @{}
        $script:PortCacheTime = $now
        return $script:PortCache
    }
    foreach ($l in $raw) {
        if ($l -notmatch '(?i)LISTENING') { continue }
        $parts = @($l -split '\s+' | Where-Object { $_ -ne '' })
        if ($parts.Count -lt 4) { continue }
        $procId = [int](ToNum $parts[$parts.Count - 1])
        if ($procId -le 0) { continue }
        $port = [int](ToNum (($parts[1] -split ':')[-1]))
        if ($port -le 0) { continue }
        if (-not $map.ContainsKey($procId)) { $map[$procId] = @() }
        if ($map[$procId] -notcontains $port) { $map[$procId] = $map[$procId] + $port }
    }
    $script:PortHealth = 'ok'
    $script:PortCache = $map
    $script:PortCacheTime = $now
    return $map
}

function Invoke-Api {
    param([int]$Port, [string]$Path, [string]$Method = 'Get', [int]$Timeout = 2)
    if (-not $Port) { return $null }
    try {
        return Invoke-RestMethod -Uri ("http://127.0.0.1:{0}{1}" -f $Port, $Path) -Method $Method -TimeoutSec $Timeout -ErrorAction Stop
    } catch { return $null }
}

# 给进程打标签
function Get-ProcTag {
    param([string]$Name, [string]$Cmd, [string]$PathStr)
    if (-not $Cmd) { $Cmd = '' }
    if (-not $PathStr) { $PathStr = '' }
    if ($Cmd -match '(?i)comfyui' -and $Cmd -match '(?i)main\.py') { return 'ComfyUI' }
    if ($Cmd -match '(?i)LM-?Studio|lmstudio' -or $PathStr -match '(?i)LM-?Studio') { return 'LM Studio' }
    if ($Name -match '(?i)^(llama-server|llama-cli|llama-simple|server)\.exe' -and $Cmd -match '(?i)llama') { return 'llama.cpp' }
    if ($Cmd -match '(?i)llama-server' -or $Cmd -match '(?i)llama\.cpp' -or $Name -match '(?i)^llama') { return 'llama.cpp' }
    if ($Cmd -match '(?i)ollama' -or $Name -match '(?i)ollama') { return 'Ollama' }
    if ($Cmd -match '(?i)vllm') { return 'vLLM' }
    if ($Cmd -match '(?i)stable-?diffusion|sd-?webui|webui\.(bat|ps1)|a1111|forge') { return 'SD WebUI' }
    if ($Cmd -match '(?i)text-generation-webui|koboldcpp|tabby|LocalAI') { return 'LLM 服务' }
    return ''
}

# 给进程定“能不能动”的级别：protected 永不允许结束 / caution 要用户自己确认 / safe 空闲可清理
function Get-ProcGuard {
    param([int]$ProcId, [string]$Name, [string]$PathStr, [string]$Tag)
    $n = (([string]$Name) -replace '(?i)\.exe$', '').ToLower().Trim()
    if ($ProcId -eq $script:SelfPid) {
        return [pscustomobject]@{ Tier = 'protected'; Why = '这是监控程序自己，不能结束' }
    }
    if ($script:ProtectedNames -contains $n) {
        $why = $script:ProtectWhy[$n]
        if (-not $why) { $why = 'Windows 系统核心进程，结束会导致系统异常' }
        return [pscustomobject]@{ Tier = 'protected'; Why = $why }
    }
    if ($PathStr -and $PathStr -match '(?i)\\(Windows\\System32|Windows\\SysWOW64|Windows\\SystemApps|Windows Defender)\\' -and $n -ne 'python') {
        return [pscustomobject]@{ Tier = 'protected'; Why = '运行在 Windows 系统目录，属于系统组件' }
    }
    if ($Tag -and $Tag -ne '其他') {
        return [pscustomobject]@{ Tier = 'safe'; Why = 'AI 工具，空闲时结束只影响它自己' }
    }
    if ($script:CautionNames -contains $n) {
        return [pscustomobject]@{ Tier = 'caution'; Why = '可能是你正在用的程序（浏览器/编辑器/聊天/同步盘），结束可能丢失未保存内容' }
    }
    return [pscustomobject]@{ Tier = 'caution'; Why = '普通后台程序，结束前请确认它不是你在用的' }
}

# 结束前现场再探一次接口，防止拿过期快照去杀掉正在跑任务的进程
function Test-ToolBusyFresh {
    param([string]$Tag, [int]$Port)
    if (-not $Port) { return $null }
    if ($Tag -eq 'ComfyUI') {
        $cs = Get-ComfyQueueState -Port $Port
        if ($cs) { return (($cs.Running + $cs.Pending) -gt 0) }
        return $null
    }
    if ($Tag -eq 'llama.cpp' -or $Tag -eq 'LM Studio') {
        $ss = Get-SlotsState -Port $Port
        if ($ss) { return [bool]$ss.Busy }
    }
    return $null
}

function Get-ComfyQueueState {
    param([int]$Port)
    $q = Invoke-Api -Port $Port -Path '/queue'
    if ($null -eq $q) { return $null }
    $running = @($q.queue_running).Count
    $pending = @($q.queue_pending).Count
    $lastAct = $null
    $h = Invoke-Api -Port $Port -Path '/history?max_items=8'
    if ($h) {
        $maxTs = [double]0
        foreach ($name in $h.PSObject.Properties.Name) {
            $e = $h.$name
            try { $ct = [double]$e.prompt[3].create_time; if ($ct -gt $maxTs) { $maxTs = $ct } } catch {}
            try {
                foreach ($m in @($e.status.messages)) {
                    $ts = [double]$m[1].timestamp
                    if ($ts -gt $maxTs) { $maxTs = $ts }
                }
            } catch {}
        }
        if ($maxTs -gt 0) { $lastAct = [System.DateTimeOffset]::FromUnixTimeMilliseconds([int64]$maxTs).LocalDateTime }
    }
    return [pscustomobject]@{ Running = $running; Pending = $pending; LastAct = $lastAct }
}

# llama.cpp / LM Studio 的 /slots：有 is_processing 就是正在推理
function Get-SlotsState {
    param([int]$Port)
    $slots = Invoke-Api -Port $Port -Path '/slots'
    if ($null -eq $slots) { return $null }
    $busy = @($slots | Where-Object { $_.is_processing -eq $true }).Count -gt 0
    return [pscustomobject]@{ Busy = $busy; Count = @($slots).Count }
}

function Get-OllamaState {
    param([int]$Port)
    $ps = Invoke-Api -Port $Port -Path '/api/ps'
    if ($null -eq $ps) { return $null }
    return [pscustomobject]@{ Models = @($ps.models).Count; Busy = $false }
}

# ---------------------------------------------------------------- 快照

function Get-MonitorSnapshot {
    $now = Get-Date
    $swTotal = [System.Diagnostics.Stopwatch]::StartNew()
    $gpus = Get-GpuInfo
    $gpuProc = Get-GpuProcessUsage
    $portMap = Get-ListeningPortMap

    # 需要命令行才能判断类型；缓存 10 秒，避免每帧都查 WMI
    if (((Get-Date) - $script:CmdCacheAt).TotalSeconds -ge $script:CmdCacheTtl -or $script:CmdCache.Count -eq 0) {
        $cim = @()
        try {
            $cim = @(Get-CimInstance Win32_Process -Filter "Name LIKE 'python%' OR Name LIKE 'llama%' OR Name LIKE 'ollama%' OR Name LIKE 'LM%' OR Name LIKE 'node%' OR Name LIKE 'server%' OR Name LIKE 'kobold%' OR Name LIKE 'vllm%'" -ErrorAction SilentlyContinue)
        } catch {}
        $cmdNew = @{}
        foreach ($c in $cim) { $cmdNew[[int]$c.ProcessId] = [string]$c.CommandLine }
        $script:CmdCache = $cmdNew
        $script:CmdCacheAt = Get-Date
    }
    $cmdByPid = $script:CmdCache

    # 进程采样（CPU% = 两次采样的 CPU 时间差）
    $elapsed = 0.0
    if ($script:PrevTime) { $elapsed = ($now - $script:PrevTime).TotalSeconds }

    $procs = @{}
    $all = @()
    foreach ($pr in (Get-Process -ErrorAction SilentlyContinue)) {
        $cpuSec = 0.0
        try { if ($null -ne $pr.CPU) { $cpuSec = [double]$pr.CPU } } catch {}
        $pct = 0.0
        if ($elapsed -gt 0.2 -and $script:PrevCpu.ContainsKey([int]$pr.Id)) {
            $delta = $cpuSec - $script:PrevCpu[[int]$pr.Id]
            if ($delta -gt 0) { $pct = [math]::Round($delta / $elapsed / $script:Cores * 100, 1) }
        }
        $script:PrevCpu[[int]$pr.Id] = $cpuSec

        $ws = 0.0
        try { $ws = $pr.WorkingSet64 / 1MB } catch {}
        $priv = 0.0
        try { $priv = $pr.PrivateMemorySize64 / 1MB } catch {}
        $startTime = $null
        try { $startTime = $pr.StartTime } catch {}
        $pathStr = ''
        try { $pathStr = [string]$pr.Path } catch {}

        $item = [pscustomobject]@{
            Pid = [int]$pr.Id; Name = [string]$pr.ProcessName
            MB = [math]::Round($ws, 1); PrivateMB = [math]::Round($priv, 1); CpuPct = $pct
            GpuMB = 0.0; GpuUtil = 0.0
            StartTime = $startTime; Path = $pathStr
            Cmd = [string]$cmdByPid[[int]$pr.Id]
            Ports = $(if ($portMap.ContainsKey([int]$pr.Id)) { @($portMap[[int]$pr.Id]) } else { @() })
        }
        if ($gpuProc.ContainsKey([int]$pr.Id)) {
            $item.GpuMB = [math]::Round($gpuProc[[int]$pr.Id].MemMB, 1)
            $item.GpuUtil = [math]::Round([math]::Min(100.0, $gpuProc[[int]$pr.Id].Util), 1)
        }
        $procs[[int]$pr.Id] = $item
        $all += $item
    }
    $script:PrevTime = $now

    # 清掉已经退出的 PID，避免表无限增长 + PID 被复用后算错空闲时长
    $liveIds = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($k in $procs.Keys) { [void]$liveIds.Add([int]$k) }
    foreach ($dict in @($script:PrevCpu, $script:LastActive, $script:FirstSeen)) {
        foreach ($k in @($dict.Keys)) {
            if (-not $liveIds.Contains([int]$k)) { $dict.Remove($k) }
        }
    }

    # 系统整体
    if ($script:RamTotalMB -le 0) {
        try { $script:RamTotalMB = [math]::Round((Get-CimInstance Win32_OperatingSystem).TotalVisibleMemorySize / 1024, 1) } catch {}
    }
    $ramFreeMB = 0.0
    $cpuTotal = 0.0
    $su = Get-SystemUsage
    if ($su) { $ramFreeMB = [double]$su.RamFreeMB; $cpuTotal = [double]$su.CpuPct }

    # ---- 挑出候选进程 ----
    $thresholdSec = [double]$IdleMinutes * 60
    $rows = @()
    $children = @()
    $ignoredCount = 0

    # 先给每个进程定类型；同类工具有多个进程时，默认端口只认一个主人（真正在监听的那个，其次内存最大的）
    $tagCache = @{}
    $portOwner = @{}
    foreach ($p in $all) {
        $t = Get-ProcTag -Name $p.Name -Cmd $p.Cmd -PathStr $p.Path
        $tagCache[$p.Pid] = $t
        if (-not $t -or -not $script:DefaultPorts.ContainsKey($t)) { continue }
        $dp = [int]$script:DefaultPorts[$t]
        $hasReal = ($p.Ports -contains $dp)
        $best = $portOwner[$t]
        if (-not $best -or ($hasReal -and -not $best.Real) -or ($hasReal -eq $best.Real -and $p.MB -gt $best.MB)) {
            $portOwner[$t] = [pscustomobject]@{ Pid = $p.Pid; MB = $p.MB; Real = $hasReal }
        }
    }

    foreach ($p in $all) {
        $tag = $tagCache[$p.Pid]
        $guard = Get-ProcGuard -ProcId $p.Pid -Name $p.Name -PathStr $p.Path -Tag $tag
        $isBig = ($p.MB -ge $MinRamMB) -or ($p.GpuMB -ge 300)
        if (-not $tag -and -not $isBig) { continue }
        if ($p.Name -match '(?i)memory compression|registry') { continue }

        if (-not $script:FirstSeen.ContainsKey($p.Pid)) { $script:FirstSeen[$p.Pid] = $now }

        # 端口：优先常见端口；端口表读不到时退回该工具的默认端口
        $port = $null
        if ($p.Ports.Count -gt 0) {
            $prefer = @(8188, 8080, 1234, 11434, 8081, 7860, 5000)
            foreach ($pf in $prefer) { if ($p.Ports -contains $pf) { $port = $pf; break } }
            if (-not $port) { $port = [int]($p.Ports | Sort-Object)[0] }
        }
        if (-not $port -and $tag) {
            $owner = $portOwner[$tag]
            if ($owner -and $owner.Pid -eq $p.Pid) { $port = $script:DefaultPorts[$tag] }
        }

        # 接口层状态：none=这类工具没有接口 / ok=问到了 / failed=问了但没答
        $busy = $false
        $note = ''
        $lastSignal = $null
        $probe = if (@('ComfyUI','llama.cpp','LM Studio','Ollama') -contains $tag) { 'failed' } else { 'none' }
        if ($tag -eq 'ComfyUI') {
            if ($port) {
                $cs = Get-ComfyQueueState -Port $port
                if ($cs) {
                    $probe = 'ok'
                    $busy = ($cs.Running + $cs.Pending) -gt 0
                    $note = '队列 {0}运行/{1}排队' -f $cs.Running, $cs.Pending
                    if ($cs.LastAct) { $lastSignal = $cs.LastAct }
                } else { $note = '接口无响应' }
            } else { $note = '未找到监听的端口' }
        } elseif (($tag -eq 'llama.cpp' -or $tag -eq 'LM Studio') -and $port) {
            $ss = Get-SlotsState -Port $port
            if ($ss) {
                $probe = 'ok'
                $busy = $ss.Busy
                $note = if ($ss.Busy) { '推理中' } else { '槽位空闲 {0} 个' -f $ss.Count }
            } else { $note = '无 /slots 接口' }
        } elseif ($tag -eq 'Ollama' -and $port) {
            $osd = Get-OllamaState -Port $port
            if ($osd) { $probe = 'ok'; $note = '已加载模型 {0} 个' -f $osd.Models } else { $note = '接口无响应' }
        } elseif (@('ComfyUI','llama.cpp','LM Studio','Ollama') -contains $tag) {
            $note = '没有可用的端口'
        }

        # 活动层：GPU / CPU 有动静就算活着（AI 工具更敏感，普通程序更保守，避免误判系统进程）
        $gpuThr = if ($tag) { 3 } else { 8 }
        $cpuThr = if ($tag) { 5 } else { 10 }
        $active = ($p.GpuUtil -ge $gpuThr) -or ($p.CpuPct -ge $cpuThr)
        if ($busy -or $active) { $script:LastActive[$p.Pid] = $now }

        # 时间层：接口确认“此刻没有任务”时才敢用启动时间；否则只算我们亲眼看过的那一段
        $approx = $false
        $idleStart = $null
        if ($script:LastActive.ContainsKey($p.Pid)) { $idleStart = $script:LastActive[$p.Pid] }
        if ($lastSignal -and (-not $idleStart -or $lastSignal -gt $idleStart)) { $idleStart = $lastSignal }
        if (-not $idleStart) {
            if ($p.StartTime -and $p.StartTime -gt $script:WatchStart) {
                $idleStart = $p.StartTime           # 从头看到尾，时长是准的
            } elseif ($probe -eq 'ok' -and $p.StartTime) {
                $idleStart = $p.StartTime           # 接口确认当前无任务，时长按启动时间估
                $approx = $true
            } else {
                $idleStart = $script:WatchStart     # 什么都没确认，只认观察窗口
            }
        }
        $idleSec = if ($idleStart) { [math]::Max(0, ($now - $idleStart).TotalSeconds) } else { 0 }
        $idleText = if ($approx) { '≈' + (Fmt-Span $idleSec) } else { Fmt-Span $idleSec }
        $idleKnown = $true

        $status = 'idle'; $statusText = '空闲'; $suggest = '正常'; $color = 'gray'
        $canFlag = $false
        if ($guard.Tier -eq 'protected') {
            $status = 'system'; $statusText = '系统'; $suggest = '受保护·别动'; $color = 'gray'
        } elseif ($busy) {
            $status = 'busy'; $statusText = '运行中'; $suggest = '跑任务中·别关'; $color = 'cyan'
        } elseif ($active) {
            $status = 'active'; $statusText = '工作中'; $suggest = '正在用·保留'; $color = 'blue'
        } elseif ($idleSec -ge $thresholdSec) {
            if ($probe -eq 'failed') {
                # 接口问不到 = 无法确认它是不是在跑任务，只给“疑似”，不进一键清理
                $suggest = '疑似空闲·请确认'; $color = 'amber'
            } elseif ($guard.Tier -eq 'safe') {
                $suggest = '建议清理'; $color = 'amber'; $canFlag = $true
            } elseif ($p.GpuMB -ge 500) {
                $suggest = '占显存·可考虑关'; $color = 'amber'
            } elseif ($p.MB -ge 1500) {
                $suggest = '占内存·可考虑关'; $color = 'amber'
            }
        }

        $extra = ''
        if ($p.PrivateMB -gt 1024 -and $p.PrivateMB -gt ($p.MB * 3)) {
            $extra = '提交 {0}' -f (Fmt-Size $p.PrivateMB)
        }
        if ($guard.Tier -eq 'protected') { $note = $guard.Why }
        elseif ($note -and $extra) { $note = "$note · $extra" } elseif ($extra) { $note = $extra }

        if (-not $tag) { $tag = '其他' }

        # 有效内存：内存映射型程序（如 ComfyUI 加载模型）工作集很小，看提交内存才真实
        $effMB = if ($p.PrivateMB -gt 1024 -and $p.PrivateMB -gt ($p.MB * 2.5)) { $p.PrivateMB } else { $p.MB }
        $effNote = if ($effMB -gt ($p.MB * 2) -and $p.PrivateMB -gt 1024) { '工作集只有 {0}，其余是模型文件映射' -f (Fmt-Size $p.MB) } else { '' }

        $child = [pscustomobject]@{
            Pid = $p.Pid; Name = $p.Name; Tag = $tag; Port = $port
            Key = $(if ($tag -ne '其他') { ([string]$tag).ToLower() } else { ([string]$p.Name).ToLower() })
            Status = $status; StatusText = $statusText; Suggest = $suggest; Color = $color
            Busy = $busy; Active = $active
            IdleSec = $idleSec; IdleText = $idleText; IdleKnown = $idleKnown; Approx = $approx
            RamMB = $p.MB; EffMB = $effMB; VramMB = $p.GpuMB; GpuUtil = $p.GpuUtil; CpuPct = $p.CpuPct
            Note = $note; EffNote = $effNote; Tier = $guard.Tier; GuardWhy = $guard.Why; Evidence = $probe
            CanKill = ((-not $busy) -and ($guard.Tier -ne 'protected'))
            StartTime = $p.StartTime
            IsTool = ($tag -ne '其他')
            CanClean = ($canFlag -and $guard.Tier -eq 'safe' -and -not $busy)
        }
        $children += $child
    }

    # ---- 按应用聚合：一个应用一行，子进程收进详情 ----
    $bucket = [ordered]@{}
    foreach ($c in $children) {
        if (-not $bucket.Contains($c.Key)) {
            $bucket[$c.Key] = [pscustomobject]@{ Key = $c.Key; Children = @(); Name = $c.Name; Tag = $c.Tag }
        }
        $bucket[$c.Key].Children += $c
    }

    $rows = @()
    foreach ($entry in $bucket.GetEnumerator()) {
        $ch = @($entry.Value.Children)
        if ($script:IgnoreKeys -contains $entry.Key) { $ignoredCount++; continue }
        if ($ch.Count -eq 0) { continue }
        $first = $ch[0]

        $sumRam = 0.0; $sumVram = 0.0; $sumGpu = 0.0; $sumCpu = 0.0
        $anyBusy = $false; $anyActive = $false; $anyWeak = $false
        $minIdle = [double]::MaxValue; $approx = $false; $port = $null
        $tier = 'safe'; $notes = @()
        foreach ($c in $ch) {
            $sumRam += [double]$c.EffMB
            $sumVram += [double]$c.VramMB
            $sumGpu += [double]$c.GpuUtil
            $sumCpu += [double]$c.CpuPct
            if ($c.Busy) { $anyBusy = $true }
            if ($c.Active) { $anyActive = $true }
            if ($c.Evidence -eq 'failed') { $anyWeak = $true }
            if ($c.IdleSec -lt $minIdle) { $minIdle = [double]$c.IdleSec }
            if ($c.Approx) { $approx = $true }
            if (-not $port -and $c.Port) { $port = $c.Port }
            if ($c.Tier -eq 'protected') { $tier = 'protected' }
            elseif ($c.Tier -eq 'caution' -and $tier -ne 'protected') { $tier = 'caution' }
            if ($c.Note -and $c.Note -notmatch '^Windows|^桌面|^系统|^输入法') { $notes += $c.Note }
        }
        $count = $ch.Count

        $status = 'idle'; $statusText = '空闲'; $color = 'gray'
        if ($tier -eq 'protected') { $status = 'system'; $statusText = '系统' }
        elseif ($anyBusy) { $status = 'busy'; $statusText = '运行中'; $color = 'cyan' }
        elseif ($anyActive) { $status = 'active'; $statusText = '工作中'; $color = 'blue' }

        $suggest = '正常'; $canFlag = $false; $why = ''
        if ($tier -eq 'protected') {
            $suggest = '受保护·别动'; $why = $first.GuardWhy
        } elseif ($anyBusy) {
            $suggest = '跑任务中·别关'; $why = '正在跑任务，现在关会中断它'
        } elseif ($anyActive) {
            $suggest = '正在用·保留'; $why = '刚刚还在动，说明你正在用它'
        } elseif ($minIdle -ge $thresholdSec) {
            $idleT = if ($approx) { '≈' + (Fmt-Span $minIdle) } else { Fmt-Span $minIdle }
            if ($anyWeak) {
                $suggest = '疑似空闲·请确认'
                $why = '已经{0}没动作，但接口没问到，不能确认它没在跑任务' -f $idleT
            } elseif ($tier -eq 'safe') {
                $suggest = '建议清理'; $canFlag = $true
                $why = '已空转 {0}，队列/槽位里没有任务，关掉不影响以后打开' -f $idleT
            } elseif ($sumVram -ge 500) {
                $suggest = '占显存·可考虑关'
                $why = '已经{0}没用它，却占着 {1} 显卡内存；确认不用就关' -f $idleT, (Fmt-Size $sumVram)
            } elseif ($sumRam -ge 1500) {
                $suggest = '占内存·可考虑关'
                $why = '已经{0}没用它，却占着 {1} 内存；确认不用就关' -f $idleT, (Fmt-Size $sumRam)
            }
        }
        if (-not $why) {
            if (($sumRam + $sumVram) -ge 1500) { $why = '刚还在动，不算空转；不过占得不小，注意别同时开太多' }
            else { $why = '占用不大，也没到空闲阈值，不用管' }
        }

        $idleText = if ($anyBusy) { '0秒' } elseif ($approx) { '≈' + (Fmt-Span $minIdle) } else { Fmt-Span $minIdle }
        $canClean = $canFlag -and ($tier -eq 'safe') -and (-not $anyBusy) -and (@($ch | Where-Object { -not $_.CanClean }).Count -eq 0)

        $rows += [pscustomobject]@{
            Key = $entry.Key; Name = $first.Name; Label = (Get-AppLabel $entry.Key $first.Tag)
            Tag = $(if ($count -gt 1 -and $first.Tag -eq '其他') { '其他' } else { $first.Tag })
            Tier = $tier; GuardWhy = $first.GuardWhy
            Status = $status; StatusText = $statusText; Suggest = $suggest; Color = $color
            Busy = $anyBusy; Active = $anyActive
            IdleSec = $minIdle; IdleText = $idleText; IdleKnown = $true; Approx = $approx
            RamMB = [math]::Round($sumRam, 1); VramMB = [math]::Round($sumVram, 1)
            GpuUtil = [math]::Min(100.0, [math]::Round($sumGpu, 1)); CpuPct = [math]::Round($sumCpu, 1)
            Count = $count; Port = $port; Note = ($notes -join ' · '); Why = $why
            Evidence = $(if ($anyWeak) { 'failed' } elseif (@($ch | Where-Object { $_.Evidence -eq 'ok' }).Count -gt 0) { 'ok' } else { 'none' })
            CanKill = (@($ch | Where-Object { -not $_.CanKill }).Count -eq 0)
            CanClean = $canClean
            IsTool = ($first.Tag -ne '其他')
            Pids = @($ch | ForEach-Object { $_.Pid })
            Children = $ch
        }
    }

    $rows = @($rows | Sort-Object @{ Expression = { switch ($_.Tier) { 'safe' { 2 } 'caution' { 1 } default { 0 } } }; Descending = $true },
                                     @{ Expression = { $_.RamMB + $_.VramMB }; Descending = $true })

    $cleanable = @($rows | Where-Object { $_.CanClean })

    $pidIndex = @{}
    foreach ($r in $rows) {
        foreach ($c in $r.Children) {
            # 带上所属应用名，拒绝结束时提示能说出人话
            $c | Add-Member -NotePropertyName GroupLabel -NotePropertyValue $r.Label -Force
            $pidIndex[[int]$c.Pid] = $c
        }
    }
    $script:LastPidRow = $pidIndex
    $script:LastRows = $rows

    $swTotal.Stop()
    $script:LastCollectMs = [math]::Round($swTotal.Elapsed.TotalMilliseconds, 0)

    return [pscustomobject]@{
        Time = $now
        Gpus = $gpus
        CpuPct = $cpuTotal
        Cores = $script:Cores
        RamTotalMB = $script:RamTotalMB
        RamUsedMB = [math]::Round($script:RamTotalMB - $ramFreeMB, 1)
        ProcCount = $all.Count
        Rows = $rows
        Threshold = $thresholdSec
        Cleanable = $cleanable
        IgnoredCount = $ignoredCount
    }
}

function Get-AppLabel {
    param([string]$Key, [string]$Tag)
    $map = @{
        'msedge' = 'Edge 浏览器'; 'chrome' = 'Chrome 浏览器'; 'firefox' = 'Firefox 浏览器'
        'doubao' = '豆包'; 'wechat' = '微信'; 'weixin' = '微信'; 'qq' = 'QQ'
        'code' = 'VS Code'; 'devenv' = 'Visual Studio'; 'idea64' = 'IntelliJ IDEA'
        'pycharm64' = 'PyCharm'; 'explorer' = '资源管理器'; 'dwm' = '桌面窗口管理'
        'msmpeng' = 'Windows Defender'; 'svchost' = 'Windows 服务宿主'
        'onepoint' = '一云通'; 'onedrive' = 'OneDrive'; 'baidunetdisk' = '百度网盘'
        'steam' = 'Steam'; 'python' = 'python 程序'; 'node' = 'Node.js'; 'java' = 'Java 程序'
    }
    if ($map.ContainsKey($Key)) { return $map[$Key] }
    if ($Tag -and $Tag -ne '其他') { return $Tag }
    return $Key
}

# ---------------------------------------------------------------- 结束进程

function Remove-Target {
    param($Row)

    $procId = [int]$Row.Pid
    $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
    if (-not $p) { return [pscustomobject]@{ Ok = $false; Msg = '进程已退出'; RamMB = 0; VramMB = 0 } }

    $ramMB = [math]::Round($p.WorkingSet64 / 1MB, 1)
    $vramMB = [math]::Round([double]$Row.VramMB, 1)
    $gpuBefore = 0.0
    $g = Get-GpuInfo
    if ($g) { $gpuBefore = $g[0].UsedMB }

    $parentId = $null
    try { $parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue).ParentProcessId } catch {}

    Write-LogLine ("结束 {0} pid={1} 空闲={2} 内存={3}MB 显存={4}MB" -f $Row.Tag, $procId, $Row.IdleText, $ramMB, $vramMB)

    # ComfyUI 先中断，避免任务写到一半
    if ($Row.Tag -eq 'ComfyUI' -and $Row.Port) {
        [void](Invoke-Api -Port $Row.Port -Path '/interrupt' -Method 'Post' -Timeout 3)
    }

    try { [void]$p.CloseMainWindow() } catch {}
    Start-Sleep -Milliseconds 800

    if (Get-Process -Id $procId -ErrorAction SilentlyContinue) {
        # 只有识别出的 AI 工具才连子进程一起结束，普通/谨慎级进程只动它自己
        $killArgs = @('/PID', $procId, '/F')
        if ($Row.IsTool) { $killArgs = @('/PID', $procId, '/T', '/F') }
        try { & taskkill.exe @killArgs 2>&1 | Out-Null } catch {}
        Start-Sleep -Milliseconds 700
        if (Get-Process -Id $procId -ErrorAction SilentlyContinue) {
            try { Stop-Process -Id $procId -Force -ErrorAction Stop } catch {}
        }
    }
    Start-Sleep -Milliseconds 400

    $gone = -not (Get-Process -Id $procId -ErrorAction SilentlyContinue)

    # 关掉残留的启动器 cmd
    $launcherClosed = $false
    if ($gone -and $parentId -and -not $KeepLauncher) {
        $pp = Get-CimInstance Win32_Process -Filter "ProcessId=$parentId" -ErrorAction SilentlyContinue
        $pcmd = ''
        if ($pp) { $pcmd = [string]$pp.CommandLine }
        $kw = '(?i)comfy|llama|ollama|lm-?studio|vllm'
        if ($pp -and $pp.Name -match '(?i)^(cmd|bash|sh)\.exe$' -and $pcmd -match $kw -and ($pcmd -match '(?i)\.(bat|cmd|sh)' -or $pcmd -match '(?i)main\.py')) {
            try { Stop-Process -Id $parentId -Force -ErrorAction Stop; $launcherClosed = $true } catch {}
        }
    }

    $freedVram = 0.0
    $g2 = Get-GpuInfo
    if ($g2 -and $gpuBefore -gt 0) { $freedVram = [math]::Max(0, $gpuBefore - $g2[0].UsedMB) }

    if ($script:LastActive.ContainsKey($procId)) { $script:LastActive.Remove($procId) }
    if ($script:FirstSeen.ContainsKey($procId)) { $script:FirstSeen.Remove($procId) }

    $msg = if ($gone) { '已结束' } else { '结束失败（可能被保护）' }
    Write-LogLine ("  -> {0}，释放内存≈{1}MB，显存≈{2}MB{3}" -f $msg, $ramMB, [math]::Round($vramMB, 0), $(if ($launcherClosed) { '，已关闭启动器' } else { '' }))

    return [pscustomobject]@{ Ok = $gone; Msg = $msg; RamMB = $ramMB; VramMB = $vramMB; FreedV = $freedVram; Launcher = $launcherClosed }
}

# ---------------------------------------------------------------- 控制台输出

function Show-ConsoleReport {
    param($Snap)
    try { Clear-Host } catch { Write-Host '' }
    $sep = '─' * 108
    Write-Host ('AI 进程监控  ' + $Snap.Time.ToString('yyyy-MM-dd HH:mm:ss') + ('   空闲阈值 {0} 分钟' -f ($Snap.Threshold / 60))) -ForegroundColor White
    Write-Host $sep -ForegroundColor DarkGray
    if ($Snap.Gpus) {
        foreach ($g in $Snap.Gpus) {
            Write-Host ('[GPU{0}] {1}   显存 {2}/{3}' -f $g.Index, $g.Name, (Fmt-Size $g.UsedMB), (Fmt-Size $g.TotalMB)) -ForegroundColor Gray
            $parts = @(('利用 {0:N0}%' -f $g.Util))
            if ($null -ne $g.Temp)  { $parts += ('温度 {0:N0}C' -f $g.Temp) }
            if ($null -ne $g.Power) { $parts += ('功耗 {0:N1}W' -f $g.Power) }
            if ($null -ne $g.Fan)   { $parts += ('风扇 {0:N0}%' -f $g.Fan) }
            Write-Host ('       ' + ($parts -join '   ')) -ForegroundColor DarkGray
        }
    } else { Write-Host '[GPU] 无 nvidia-smi（GPU 卡片不可用，其它功能正常）' -ForegroundColor DarkYellow }
    if ($script:PortHealth -eq 'failed') {
        Write-Host '[采集] 端口表读取失败：无法探活接口，"建议清理"已降级为"疑似空闲·请确认"' -ForegroundColor DarkYellow
    }
    Write-Host ('[CPU] {0} 线程 {1:N0}%    [RAM] {2}/{3}' -f $Snap.Cores, $Snap.CpuPct, (Fmt-Size $Snap.RamUsedMB), (Fmt-Size $Snap.RamTotalMB)) -ForegroundColor Gray
    Write-Host $sep -ForegroundColor DarkGray

    $hdr = (Pad-Disp '应用' 24) + (Pad-Disp '类型' 11) + (Pad-Disp '进程' 5) + (Pad-Disp '端口' 6) +
           (Pad-Disp '状态' 9) + (Pad-Disp '空闲' 11) + (Pad-Disp '内存' 9) + (Pad-Disp '显存' 9) +
           (Pad-Disp 'GPU' 5) + (Pad-Disp 'CPU' 6) + '建议'
    Write-Host $hdr -ForegroundColor DarkGray
    foreach ($r in $Snap.Rows) {
        $name = [string]$r.Label
        if ($r.Count -gt 1) { $name = '{0}（{1}进程）' -f $name, $r.Count }
        $row = (Pad-Disp $name 24) + (Pad-Disp $r.Tag 11) + (Pad-Disp ([string]$r.Count) 5) +
               (Pad-Disp $(if ($r.Port) { [string]$r.Port } else { '-' }) 6) +
               (Pad-Disp $r.StatusText 9) + (Pad-Disp $r.IdleText 11) +
               (Pad-Disp (Fmt-Size $r.RamMB) 9) + (Pad-Disp (Fmt-Size $r.VramMB) 9) +
               (Pad-Disp ('{0:N0}%' -f $r.GpuUtil) 5) + (Pad-Disp ('{0:N1}%' -f $r.CpuPct) 6) + $r.Suggest
        $col = switch ($r.Status) { 'busy' { 'Cyan' } 'active' { 'Gray' } default { if ($r.CanClean) { 'Yellow' } else { 'DarkGray' } } }
        Write-Host $row -ForegroundColor $col
    }
    Write-Host $sep -ForegroundColor DarkGray
    $sumRam = 0.0; $sumVram = 0.0
    foreach ($c in $Snap.Cleanable) { $sumRam += $c.RamMB; $sumVram += $c.VramMB }
    $msg = ('共 {0} 个应用，可清理 {1} 个' -f $Snap.Rows.Count, $Snap.Cleanable.Count)
    if ($Snap.Cleanable.Count) { $msg += ('，可回收 ≈ {0} 内存 / {1} 显存' -f (Fmt-Size $sumRam), (Fmt-Size $sumVram)) }
    if ($Snap.IgnoredCount) { $msg += ('（另有 {0} 个已忽略）' -f $Snap.IgnoredCount) }
    Write-Host $msg -ForegroundColor $(if ($Snap.Cleanable.Count) { 'Yellow' } else { 'DarkGray' })
}

# ---------------------------------------------------------------- 自检

$script:SelfTestFail = 0

function Write-Check {
    param([bool]$Ok, [string]$Name, [string]$Detail = '')
    if (-not $Ok) { $script:SelfTestFail++ }
    $tag = if ($Ok) { 'PASS' } else { 'FAIL' }
    $col = if ($Ok) { 'Green' } else { 'Red' }
    $line = '[{0}] {1}' -f $tag, $Name
    if ($Detail) { $line += '  — ' + $Detail }
    Write-Host $line -ForegroundColor $col
}

# ---------------------------------------------------------------- 内置 HTTP 服务

$csCode = @'
using System;
using System.Collections.Concurrent;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class MiniDash
{
    private static TcpListener _listener;
    private static Thread _thread;
    public static string Page = "<h1>loading</h1>";
    public static string Json = "{}";
    public static string Token = "";
    public static int Port = 0;
    public static readonly ConcurrentQueue<int> KillQueue = new ConcurrentQueue<int>();
    public static readonly ConcurrentQueue<string> ConfigQueue = new ConcurrentQueue<string>();
    private static bool _running;

    public static int Start(int startPort)
    {
        for (int p = startPort; p < startPort + 30; p++)
        {
            try
            {
                var l = new TcpListener(IPAddress.Loopback, p);
                l.Start();
                _listener = l;
                _running = true;
                Port = p;
                _thread = new Thread(Loop);
                _thread.IsBackground = true;
                _thread.Start();
                return p;
            }
            catch { }
        }
        return -1;
    }

    public static void Stop()
    {
        _running = false;
        try { if (_listener != null) _listener.Stop(); } catch { }
    }

    private static void Loop()
    {
        while (_running)
        {
            TcpClient c = null;
            try { c = _listener.AcceptTcpClient(); }
            catch { break; }
            try { Handle(c); } catch { }
            try { if (c != null) c.Close(); } catch { }
        }
    }

    private static bool GoodToken(string path)
    {
        if (string.IsNullOrEmpty(Token)) return false;
        int i = path.IndexOf("t=");
        if (i < 0) return false;
        string v = path.Substring(i + 2);
        int amp = v.IndexOf('&');
        if (amp >= 0) v = v.Substring(0, amp);
        return string.Equals(v, Token, StringComparison.Ordinal);
    }

    // 只接受本机面板自己发出的请求，挡住浏览器里跨站偷偷调接口
    private static bool GoodOrigin(string origin, string referer)
    {
        string[] ok = new string[] {
            "http://127.0.0.1:" + Port, "http://localhost:" + Port
        };
        if (!string.IsNullOrEmpty(origin))
        {
            foreach (string o in ok) if (string.Equals(origin, o, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }
        if (!string.IsNullOrEmpty(referer))
        {
            foreach (string o in ok) if (referer.StartsWith(o, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }
        return true;   // 有些浏览器同源 POST 不带 Origin，此时由 token 兜底
    }

    private static void Handle(TcpClient c)
    {
        c.ReceiveTimeout = 4000;
        NetworkStream s = c.GetStream();
        StreamReader r = new StreamReader(s, Encoding.ASCII);
        string req = r.ReadLine();
        if (req == null) return;
        string[] parts = req.Split(' ');
        string method = parts.Length > 1 ? parts[0] : "GET";
        string path = parts.Length > 1 ? parts[1] : "/";
        string h, origin = null, referer = null;
        while ((h = r.ReadLine()) != null && h.Length > 0)
        {
            string t = h.Trim();
            if (t.StartsWith("Origin:", StringComparison.OrdinalIgnoreCase)) origin = t.Substring(7).Trim();
            else if (t.StartsWith("Referer:", StringComparison.OrdinalIgnoreCase)) referer = t.Substring(8).Trim();
        }

        string type = "text/html; charset=utf-8";
        string body;
        int status = 200;
        string statusText = "OK";

        if (path.StartsWith("/api/snapshot"))
        {
            body = Json; type = "application/json; charset=utf-8";
        }
        else if (path.StartsWith("/kill") || path.StartsWith("/set") || path.StartsWith("/ignore"))
        {
            bool allowed = (method == "POST") && GoodToken(path) && GoodOrigin(origin, referer);
            if (!allowed)
            {
                status = 403; statusText = "Forbidden";
                body = "{\"ok\":false,\"err\":\"forbidden\"}";
                type = "application/json; charset=utf-8";
            }
            else if (path.StartsWith("/kill"))
            {
                int pid = 0;
                int i = path.IndexOf("pid=");
                if (i >= 0)
                {
                    string v = path.Substring(i + 4);
                    int amp = v.IndexOf('&');
                    if (amp >= 0) v = v.Substring(0, amp);
                    int.TryParse(v.Trim(), out pid);
                }
                if (pid > 0) KillQueue.Enqueue(pid);
                body = "{\"ok\":true,\"pid\":" + pid + "}";
                type = "application/json; charset=utf-8";
            }
            else
            {
                int i = path.IndexOf("threshold=");
                if (i >= 0) ConfigQueue.Enqueue(path.Substring(i));
                else
                {
                    int k = path.IndexOf("ignore=");
                    if (k >= 0)
                    {
                        string key = path.Substring(k + 7);
                        int amp = key.IndexOf('&');
                        if (amp >= 0) key = key.Substring(0, amp);
                        string onv = "1";
                        int o = path.IndexOf("on=");
                        if (o >= 0)
                        {
                            onv = path.Substring(o + 3);
                            int amp2 = onv.IndexOf('&');
                            if (amp2 >= 0) onv = onv.Substring(0, amp2);
                        }
                        ConfigQueue.Enqueue("ignore=" + key.Trim() + "|" + onv.Trim());
                    }
                }
                body = "{\"ok\":true}"; type = "application/json; charset=utf-8";
            }
        }
        else if (path.StartsWith("/ping")) { body = "pong"; type = "text/plain; charset=utf-8"; }
        else if (path.StartsWith("/favicon")) { body = ""; type = "text/plain"; }
        else { body = Page; }

        byte[] bytes = Encoding.UTF8.GetBytes(body == null ? "" : body);
        StringBuilder sb = new StringBuilder();
        sb.Append("HTTP/1.1 ").Append(status).Append(" ").Append(statusText).Append("\r\n");
        sb.Append("Content-Type: ").Append(type).Append("\r\n");
        sb.Append("Content-Length: ").Append(bytes.Length).Append("\r\n");
        sb.Append("Cache-Control: no-store, no-cache\r\n");
        sb.Append("X-Content-Type-Options: nosniff\r\n");
        sb.Append("Connection: close\r\n\r\n");
        byte[] head = Encoding.ASCII.GetBytes(sb.ToString());
        s.Write(head, 0, head.Length);
        if (bytes.Length > 0) { s.Write(bytes, 0, bytes.Length); }
        s.Flush();
    }
}
'@

if (-not ('MiniDash' -as [type])) {
    Add-Type -TypeDefinition $csCode -Language CSharp -ErrorAction Stop | Out-Null
}

# ---------------------------------------------------------------- JSON 组装

function ConvertTo-DashJson {
    param($Snap)

    # 历史曲线（保留最近 40 个点）
    $g0 = if ($Snap.Gpus -and $Snap.Gpus.Count -gt 0) { $Snap.Gpus[0] } else { $null }
    $gpuUtil = if ($g0) { [math]::Round($g0.Util, 1) } else { 0 }
    $vramPct = if ($g0 -and $g0.TotalMB -gt 0) { [math]::Round($g0.UsedMB / $g0.TotalMB * 100, 1) } else { 0 }
    $ramPct = if ($Snap.RamTotalMB -gt 0) { [math]::Round($Snap.RamUsedMB / $Snap.RamTotalMB * 100, 1) } else { 0 }
    foreach ($k in @('cpu','gpu','ram','vram')) { }
    $script:Hist['cpu']  += [math]::Round($Snap.CpuPct, 1)
    $script:Hist['gpu']  += $gpuUtil
    $script:Hist['ram']  += $ramPct
    $script:Hist['vram'] += $vramPct
    foreach ($k in @('cpu','gpu','ram','vram')) {
        while ($script:Hist[$k].Count -gt 40) { $script:Hist[$k] = @($script:Hist[$k][1..($script:Hist[$k].Count - 1)]) }
    }

    $rows = @()
    foreach ($r in $Snap.Rows) {
        $kids = @()
        foreach ($c in $r.Children) {
            $kids += [ordered]@{
                pid = $c.Pid; name = $c.Name
                port = $(if ($c.Port) { [int]$c.Port } else { 0 })
                status = $c.Status; statusText = $c.StatusText
                ramMB = [int]([math]::Round($c.EffMB, 0)); vramMB = [math]::Round($c.VramMB, 1)
                gpu = [math]::Round($c.GpuUtil, 1); cpu = [math]::Round($c.CpuPct, 1)
                idleText = $c.IdleText; note = $c.Note; effNote = $c.EffNote
                canKill = [bool]$c.CanKill; canClean = [bool]$c.CanClean
                suggest = $c.Suggest; tier = $c.Tier
            }
        }
        $rows += [ordered]@{
            key = $r.Key; name = $r.Name; label = $r.Label; tag = $r.Tag; tier = $r.Tier
            status = $r.Status; statusText = $r.StatusText
            idleSec = [int]$r.IdleSec; idleText = $r.IdleText; approx = [bool]$r.Approx
            ramMB = [int]([math]::Round($r.RamMB, 0)); vramMB = [math]::Round($r.VramMB, 1)
            gpu = [math]::Round($r.GpuUtil, 1); cpu = [math]::Round($r.CpuPct, 1)
            count = [int]$r.Count
            port = $(if ($r.Port) { [int]$r.Port } else { 0 })
            suggest = $r.Suggest; why = $r.Why; note = $r.Note
            evidence = $r.Evidence; guardWhy = $r.GuardWhy
            canKill = [bool]$r.CanKill; canClean = [bool]$r.CanClean; isTool = [bool]$r.IsTool
            pids = @($r.Pids)
            children = $kids
        }
    }

    $sumRam = 0.0; $sumVram = 0.0
    foreach ($c in $Snap.Cleanable) { $sumRam += $c.RamMB; $sumVram += $c.VramMB }

    # 需要你确认的：谨慎级、闲着、占得不小、且脚本确实给出了清理倾向
    $confCount = 0; $confRam = 0.0; $confVram = 0.0
    foreach ($r in $Snap.Rows) {
        if ($r.Tier -ne 'caution' -or $r.Status -ne 'idle') { continue }
        if ($r.Suggest -eq '正常') { continue }
        if ($r.RamMB -lt 800 -and $r.VramMB -lt 500) { continue }
        $confCount++; $confRam += $r.RamMB; $confVram += $r.VramMB
    }

    # 空转的大户：优先"确定能关"的，其次才是闲置占得多的
    $idleBig = @($Snap.Rows | Where-Object { $_.Status -eq 'idle' -and ($_.RamMB + $_.VramMB) -ge 800 })
    $idleRam = 0.0; $idleVram = 0.0
    foreach ($r in $idleBig) { $idleRam += $r.RamMB; $idleVram += $r.VramMB }
    $top = $null
    $pick = if ($Snap.Cleanable.Count -gt 0) { @($Snap.Cleanable) } else { $idleBig }
    if (@($pick).Count -gt 0) {
        $t = $pick | Sort-Object @{ Expression = { $_.RamMB + $_.VramMB }; Descending = $true } | Select-Object -First 1
        $top = [ordered]@{
            label = $t.Label; idleText = $t.IdleText
            ramMB = [int]([math]::Round($t.RamMB, 0)); vramMB = [math]::Round($t.VramMB, 1)
            suggest = $t.Suggest; tier = $t.Tier; count = [int]$t.Count; why = $t.Why
            canClean = [bool]$t.CanClean
        }
    }
    $hiddenSystem = @($Snap.Rows | Where-Object { $_.Tier -eq 'protected' }).Count

    $stats = [ordered]@{
        groups = $Snap.Rows.Count; cleanable = $Snap.Cleanable.Count
        freeRam = [int]([math]::Round($sumRam, 0)); freeVram = [int]([math]::Round($sumVram, 0))
        confirm = $confCount; confirmRam = [int]([math]::Round($confRam, 0)); confirmVram = [int]([math]::Round($confVram, 0))
        idleBig = $idleBig.Count; idleRam = [int]([math]::Round($idleRam, 0)); idleVram = [int]([math]::Round($idleVram, 0))
        hiddenSystem = $hiddenSystem; ignored = [int]$Snap.IgnoredCount
        ignoredKeys = @($script:IgnoreKeys)
        freedCount = [int]$script:FreedCount
        freedRam = [int][math]::Round($script:FreedRam, 0)
        freedVram = [int][math]::Round($script:FreedVram, 0)
        freedSince = [string]$script:FreedSince
        sessCount = [int]$script:SessCount
        sessRam = [int][math]::Round($script:SessRam, 0)
        sessVram = [int][math]::Round($script:SessVram, 0)
        collectMs = [int]$script:LastCollectMs
    }
    # 采集异常要说出来，别让降级的数据冒充结论
    $warns = @()
    if ($script:PortHealth -eq 'failed') { $warns += '端口表读取失败：无法探活接口，“建议清理”已降级为“疑似空闲·请确认”' }
    if (-not $script:HasGpuCounters) { $warns += '显存计数器不可用：显存列可能为 0' }
    if (-not $Snap.Gpus) { $warns += '未检测到 nvidia-smi：GPU 卡片不可用，其它功能正常' }

    $obj = [ordered]@{
        time = $Snap.Time.ToString('HH:mm:ss')
        interval = $Interval
        threshold = [int]$Snap.Threshold
        thresholdMin = [int]($Snap.Threshold / 60)
        token = $script:Token
        health = [ordered]@{
            ports = $script:PortHealth
            gpuCounters = [bool]$script:HasGpuCounters
            gpuSmi = [bool]$Snap.Gpus
            watchMin = [math]::Round(($Snap.Time - $script:WatchStart).TotalMinutes, 1)
            warns = $warns
        }
        sys = [ordered]@{
            cpu = [math]::Round($Snap.CpuPct, 1)
            cores = $Snap.Cores
            ramUsed = [int]$Snap.RamUsedMB
            ramTotal = [int]$Snap.RamTotalMB
            procCount = $Snap.ProcCount
            gpu = $(if ($g0) { [ordered]@{
                name = $g0.Name; util = $gpuUtil
                memUsed = [int]$g0.UsedMB; memTotal = [int]$g0.TotalMB
                temp = $g0.Temp; power = $g0.Power; fan = $g0.Fan; free = [int]$g0.FreeMB
            } } else { $null })
        }
        hist = [ordered]@{ cpu = $script:Hist['cpu']; gpu = $script:Hist['gpu']; ram = $script:Hist['ram']; vram = $script:Hist['vram'] }
        stats = $stats
        top = $top
        rows = $rows
        event = $script:LastEvent
    }
    return ($obj | ConvertTo-Json -Depth 6 -Compress)
}

# ---------------------------------------------------------------- 主流程

function Invoke-KillRequest {
    param([int]$TargetPid)
    $row = $script:LastPidRow[[int]$TargetPid]
    if (-not $row) {
        $script:LastEvent = @{ time = (Get-Date -Format 'HH:mm:ss'); ok = $false; text = "PID $TargetPid 已不在列表中" }
        return
    }
    $label = $row.Tag
    if ($row.PSObject.Properties['GroupLabel'] -and $row.GroupLabel) { $label = $row.GroupLabel }
    $live = Get-Process -Id $TargetPid -ErrorAction SilentlyContinue
    if (-not $live) {
        $script:LastEvent = @{ time = (Get-Date -Format 'HH:mm:ss'); ok = $false; text = "PID $TargetPid 已退出" }
        return
    }
    # PID 可能被系统复用，名字对不上就绝不按旧快照动手
    if ($live.ProcessName -ne $row.Name) {
        $script:LastEvent = @{ time = (Get-Date -Format 'HH:mm:ss'); ok = $false; text = "PID $TargetPid 已被其他进程复用，已拒绝" }
        Write-LogLine ("拒绝结束 pid={0}：PID 已被 {1} 复用" -f $TargetPid, $live.ProcessName)
        return
    }
    if ($row.Tier -eq 'protected') {
        $script:LastEvent = @{ time = (Get-Date -Format 'HH:mm:ss'); ok = $false; text = "{0} 是受保护的系统进程（{1}），已拒绝结束" -f $label, $row.GuardWhy }
        Write-LogLine ("拒绝结束 pid={0}：受保护进程 {1}" -f $TargetPid, $row.Name)
        return
    }
    if ($row.Busy) {
        $script:LastEvent = @{ time = (Get-Date -Format 'HH:mm:ss'); ok = $false; text = "PID $TargetPid 正在跑任务，已拒绝结束" }
        Write-LogLine ("拒绝结束 pid={0}：状态 busy" -f $TargetPid)
        return
    }
    # 快照可能已过期，现场再探一次接口
    if ($row.Port -and $row.Tag -ne '其他') {
        $fresh = Test-ToolBusyFresh -Tag $row.Tag -Port $row.Port
        if ($fresh -eq $true) {
            $script:LastEvent = @{ time = (Get-Date -Format 'HH:mm:ss'); ok = $false; text = "刚检测到 PID $TargetPid 正在跑任务，已拒绝结束" }
            Write-LogLine ("拒绝结束 pid={0}：现场探活为 busy" -f $TargetPid)
            return
        }
    }
    $res = Remove-Target -Row $row
    if ($res.Ok) {
        $script:SessCount++; $script:SessRam += [double]$res.RamMB; $script:SessVram += [double]$res.VramMB
        $script:FreedCount++; $script:FreedRam += [double]$res.RamMB; $script:FreedVram += [double]$res.VramMB
        Export-Config
    }
    $txt = '{0} {1}：{2}，释放 {3} 内存' -f $label, $TargetPid, $res.Msg, (Fmt-Size $res.RamMB)
    if ($res.VramMB -gt 0) { $txt += (' / {0} 显存' -f (Fmt-Size $res.VramMB)) }
    if ($res.Launcher) { $txt += '（已关启动器）' }
    $script:LastEvent = @{ time = (Get-Date -Format 'HH:mm:ss'); ok = [bool]$res.Ok; text = $txt }
    Write-Host $txt -ForegroundColor $(if ($res.Ok) { 'Green' } else { 'Red' })
}

# ---- 读取配置：命令行显式传的参数优先于 config.json ----
$cfgFile = Import-Config $script:ConfigPath
if ($cfgFile) {
    if (-not $PSBoundParameters.ContainsKey('IdleMinutes') -and $null -ne $cfgFile.idleMinutes) { $IdleMinutes = [int]$cfgFile.idleMinutes }
    if (-not $PSBoundParameters.ContainsKey('MinRamMB') -and $null -ne $cfgFile.minRamMB) { $MinRamMB = [int]$cfgFile.minRamMB }
    if ($cfgFile.ignore) { $script:IgnoreKeys = @($cfgFile.ignore | ForEach-Object { ([string]$_).ToLower() }) }
    if ($cfgFile.freed) {
        $script:FreedCount = [int]$cfgFile.freed.count
        $script:FreedRam = [double]$cfgFile.freed.ramMB
        $script:FreedVram = [double]$cfgFile.freed.vramMB
        if ($cfgFile.freed.since) { $script:FreedSince = [string]$cfgFile.freed.since }
    }
}
Initialize-PerfCounters

if ($SelfTest) {
    Write-Host 'AI 进程监控台 · 自检' -ForegroundColor White
    Write-Host ('-' * 70) -ForegroundColor DarkGray
    Write-Check ($script:PerfMode -eq 'perf') '快速计数器可用（PerformanceCounter）' ('模式：' + $script:PerfMode)

    # 1) 采集耗时：第 1 帧含预热，看后两帧
    $times = @()
    $snap = $null
    for ($i = 1; $i -le 3; $i++) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $s = Get-MonitorSnapshot
        $sw.Stop()
        $times += [math]::Round($sw.Elapsed.TotalMilliseconds, 0)
        if ($i -eq 3) { $snap = $s }
        Start-Sleep -Milliseconds 1200
    }
    $steady = [math]::Round((($times[1] + $times[2]) / 2), 0)
    Write-Check ($steady -le 1200) '采集耗时（稳态）' ('三帧：{0} ms，稳态 {1} ms（目标 ≤1200ms）' -f ($times -join ' / '), $steady)

    # 2) 数据结构：key 唯一、每组都有子进程、数值非负
    $keys = @($snap.Rows | ForEach-Object { $_.Key })
    Write-Check (($keys | Sort-Object -Unique).Count -eq $keys.Count) '应用分组 key 唯一' ('共 ' + $keys.Count + ' 组')
    $emptyGroup = @($snap.Rows | Where-Object { @($_.Children).Count -eq 0 }).Count
    Write-Check ($emptyGroup -eq 0) '每个应用都带子进程明细' ('空组 ' + $emptyGroup + ' 个')
    $badNum = @($snap.Rows | Where-Object { $_.RamMB -lt 0 -or $_.VramMB -lt 0 -or $_.Count -lt 1 }).Count
    Write-Check ($badNum -eq 0) '占用数值合法' ('异常 ' + $badNum + ' 组')

    # 3) 受保护进程绝不可结束
    $prot = @($snap.Rows | Where-Object { $_.Tier -eq 'protected' })
    $protKillable = @($prot | Where-Object { $_.CanKill }).Count
    Write-Check ($protKillable -eq 0) '受保护进程不可结束' ('受保护 ' + $prot.Count + ' 组，可结束 ' + $protKillable + ' 组')
    $mustHave = @('dwm', 'explorer', 'msmpeng')
    $missing = @($mustHave | Where-Object { $script:ProtectedNames -notcontains $_ })
    Write-Check ($missing.Count -eq 0) '系统关键进程在保护名单里' ('缺失：' + $(if ($missing.Count) { $missing -join ',' } else { '无' }))

    # 4) 采集健康
    Write-Check ($script:PortHealth -eq 'ok') '端口表读取正常' ('状态：' + $script:PortHealth)
    Write-Check ([bool]$script:HasGpuCounters) '显存计数器可用' ('GPU 计数器：' + [bool]$script:HasGpuCounters)

    # 5) 面板与配置
    $html = ''
    if (Test-Path -LiteralPath $script:HtmlPath) { $html = Get-Content -LiteralPath $script:HtmlPath -Raw -Encoding UTF8 }
    $need = @('conclMain', 'release', 'data-kill', 'ignCount')
    $missTag = @($need | Where-Object { $html -notmatch [regex]::Escape($_) })
    Write-Check ($missTag.Count -eq 0) 'dashboard.html 关键部件齐全' ('缺失：' + $(if ($missTag.Count) { $missTag -join ',' } else { '无' }))
    Export-Config
    $cfgOk = $false
    try { $cfgOk = (Test-Path -LiteralPath $script:ConfigPath) } catch {}
    Write-Check $cfgOk 'config.json 可写' ($script:ConfigPath)
    $cfgBack = Import-Config $script:ConfigPath
    Write-Check ([bool]($cfgBack -and $null -ne $cfgBack.idleMinutes)) 'config.json 可回读' ('idleMinutes=' + $(if ($cfgBack) { $cfgBack.idleMinutes } else { 'n/a' }))

    # 6) 隐藏的系统进程有原因说明
    $noWhy = @($prot | Where-Object { -not $_.GuardWhy }).Count
    Write-Check ($noWhy -eq 0) '受保护进程都有人话原因' ('缺原因 ' + $noWhy + ' 组')

    Write-Host ('-' * 70) -ForegroundColor DarkGray
    if ($script:SelfTestFail -eq 0) { Write-Host '自检全部通过。' -ForegroundColor Green }
    else { Write-Host ('自检有 {0} 项未通过。' -f $script:SelfTestFail) -ForegroundColor Red }
    return
}

if ($Report) {
    $snap = Get-MonitorSnapshot
    Show-ConsoleReport -Snap $snap
    return
}

if ($CleanIdle) {
    $snap = Get-MonitorSnapshot
    Show-ConsoleReport -Snap $snap
    $cands = $snap.Cleanable
    if ($cands.Count -eq 0) { Write-Host '没有达到阈值的空闲应用。' -ForegroundColor DarkGray; return }
    $targets = @()
    foreach ($g in $cands) { foreach ($c in $g.Children) { if ($c.CanKill) { $targets += $c } } }
    Write-Host ''
    Write-Host ('准备结束 {0} 个空闲应用（{1} 个进程）：' -f $cands.Count, $targets.Count) -ForegroundColor Yellow
    foreach ($g in $cands) {
        Write-Host ('  {0}（{1} 进程）  空闲 {2}  内存 {3}  显存 {4}' -f $g.Label, $g.Count, $g.IdleText, (Fmt-Size $g.RamMB), (Fmt-Size $g.VramMB)) -ForegroundColor Yellow
    }
    $ans = ''
    try { $ans = Read-Host '确认结束？输入 y 回车确认' } catch { $ans = '' }
    if ($ans -notmatch '^(y|Y|yes|YES)$') { Write-Host '已取消。' -ForegroundColor DarkGray; return }
    foreach ($c in $targets) {
        # 每个进程结束前都再校验一次（PID 复用 / 受保护 / 现场探活）
        Invoke-KillRequest -TargetPid $c.Pid
    }
    return
}

# 默认：起面板

# 单实例：已经有一个面板在跑，就只把浏览器打开，不重复起第二个
$mutexCreated = $false
try { $script:SingleMutex = New-Object System.Threading.Mutex($false, 'Local\AIMonitorPanel_v3', [ref]$mutexCreated) }
catch { $mutexCreated = $true }
if (-not $mutexCreated) {
    $oldPort = 0
    try {
        if (Test-Path -LiteralPath $script:PortFilePath) {
            $oldPort = [int]((Get-Content -LiteralPath $script:PortFilePath -Raw).Trim())
        }
    } catch {}
    # 端口文件可能是上次留下的，实地 ping 一下再决定打开哪个
    $okPort = 0
    foreach ($pp in @($oldPort, 8765, 8766, 8767)) {
        if ($pp -le 0) { continue }
        try {
            if ((Invoke-WebRequest ("http://127.0.0.1:{0}/ping" -f $pp) -TimeoutSec 1 -UseBasicParsing).StatusCode -eq 200) { $okPort = $pp; break }
        } catch {}
    }
    $oldUrl = if ($okPort -gt 0) { "http://127.0.0.1:$okPort/" } else { "http://127.0.0.1:$Port/" }
    Write-Host ('已有面板在运行，直接打开：' + $oldUrl) -ForegroundColor Yellow
    if (-not $NoBrowser) { try { Start-Process $oldUrl } catch {} }
    return
}

$htmlText = ''
if (Test-Path -LiteralPath $script:HtmlPath) {
    try { $htmlText = Get-Content -LiteralPath $script:HtmlPath -Raw -Encoding UTF8 } catch {}
}
if (-not $htmlText) { $htmlText = '<h1 style="font-family:sans-serif">dashboard.html 缺失，请把它和脚本放在同一目录</h1>' }
[MiniDash]::Page = $htmlText
[MiniDash]::Token = $script:Token

$actualPort = [MiniDash]::Start($Port)
if ($actualPort -le 0) {
    Write-Host '无法监听本地端口（8765-8794 都被占用），请用 -Port 指定其它端口。' -ForegroundColor Red
    return
}

$url = "http://127.0.0.1:$actualPort/"
try { [System.IO.File]::WriteAllText($script:PortFilePath, [string]$actualPort, (New-Object System.Text.UTF8Encoding($false))) } catch {}
Write-Host ('监控面板已启动：' + $url) -ForegroundColor Green
Write-Host '关闭此窗口或按 Ctrl+C 即停止监控（不会影响被监控的进程）。' -ForegroundColor DarkGray
Write-LogLine ('面板启动 port={0}' -f $actualPort)

if (-not $NoBrowser) { try { Start-Process $url } catch {} }

# 预热 CPU 采样
foreach ($pr in (Get-Process -ErrorAction SilentlyContinue)) {
    try { if ($null -ne $pr.CPU) { $script:PrevCpu[[int]$pr.Id] = [double]$pr.CPU } } catch {}
}
$script:PrevTime = Get-Date
Start-Sleep -Milliseconds 900

$htmlStamp = (Get-Item -LiteralPath $script:HtmlPath -ErrorAction SilentlyContinue).LastWriteTime

while ($true) {
    $frameStart = Get-Date

    $cfg = ''
    while ([MiniDash]::ConfigQueue.TryDequeue([ref]$cfg)) {
        if ($cfg -match '(?i)^threshold=(\d+)') {
            # 面板传的是秒，存的是分钟
            $IdleMinutes = [math]::Max(1, [int][math]::Round(([int]$Matches[1]) / 60))
            Write-LogLine ('阈值改为 {0} 分钟' -f $IdleMinutes)
            Export-Config
        }
        elseif ($cfg -match '(?i)^ignore=([^|]*)\|([01])') {
            $key = ([uri]::UnescapeDataString($Matches[1])).ToLower().Trim()
            $on = ($Matches[2] -eq '1')
            if ($key) {
                if ($on) { if ($script:IgnoreKeys -notcontains $key) { $script:IgnoreKeys += $key } }
                else { $script:IgnoreKeys = @($script:IgnoreKeys | Where-Object { $_ -ne $key }) }
                Export-Config
                Write-LogLine ('忽略名单：{0} {1}' -f $(if ($on) { '加入' } else { '移出' }), $key)
            }
        }
    }

    $kpid = 0
    while ([MiniDash]::KillQueue.TryDequeue([ref]$kpid)) {
        Invoke-KillRequest -TargetPid $kpid
    }

    # 热重载页面
    $fi = Get-Item -LiteralPath $script:HtmlPath -ErrorAction SilentlyContinue
    if ($fi -and $fi.LastWriteTime -ne $htmlStamp) {
        try { [MiniDash]::Page = (Get-Content -LiteralPath $script:HtmlPath -Raw -Encoding UTF8); $htmlStamp = $fi.LastWriteTime } catch {}
    }

    $snap = Get-MonitorSnapshot
    [MiniDash]::Json = ConvertTo-DashJson -Snap $snap

    $cost = ((Get-Date) - $frameStart).TotalSeconds
    $remain = [math]::Max(0.3, $Interval - $cost)
    Start-Sleep -Milliseconds ([int]($remain * 1000))
}
