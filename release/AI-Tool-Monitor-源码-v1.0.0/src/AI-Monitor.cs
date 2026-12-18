using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

// AI 进程监控台 · 单文件 C# 版（.NET Framework 4.x / WinForms / csc 编译）
// 托盘常驻 + 本地面板 + 按应用聚合 + 一键释放

static class Native
{
    [DllImport("iphlpapi.dll", SetLastError = true)]
    public static extern int GetExtendedTcpTable(IntPtr pTcpTable, ref int pdwSize, bool bOrder, int ulAf, int tableClass, int reserved);

    [DllImport("kernel32.dll")]
    public static extern IntPtr GetConsoleWindow();

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [StructLayout(LayoutKind.Sequential)]
    public struct MEMORYSTATUSEX
    {
        public uint dwLength; public uint dwMemoryLoad;
        public ulong ullTotalPhys; public ulong ullAvailPhys;
        public ulong ullTotalPageFile; public ulong ullAvailPageFile;
        public ulong ullTotalVirtual; public ulong ullAvailVirtual;
        public ulong ullAvailExtendedVirtual;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX lpBuffer);

    [StructLayout(LayoutKind.Sequential)]
    public struct LASTINPUTINFO
    {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

    [DllImport("kernel32.dll")]
    public static extern uint GetTickCount();

    // 用户已经多久没碰键鼠（秒）。>3 分钟就当他不在电脑前，提醒先憋着。
    public static int UserIdleSec()
    {
        try
        {
            LASTINPUTINFO li = new LASTINPUTINFO();
            li.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
            if (!GetLastInputInfo(ref li)) return 0;
            uint now = GetTickCount();
            uint d = now - li.dwTime;   // uint 相减，天然处理 49 天回绕
            return (int)(d / 1000);
        }
        catch { return 0; }
    }

    public const int AF_INET = 2;
    public const int TCP_TABLE_OWNER_PID_LISTENER = 3;
    public const int TCP_TABLE_OWNER_PID_CONNECTIONS = 4;
}

class Config
{
    public int IdleMinutes = 15;
    public int MinRamMB = 300;
    public List<string> Ignore = new List<string>();
    public bool Notify = true;
    public int FreedCount = 0;
    public double FreedRam = 0;
    public double FreedVram = 0;
    public string FreedSince = DateTime.Now.ToString("yyyy-MM-dd");
}

// ---------------- 规则表（rules.json） ----------------
class TagRule
{
    public string Tag = "";
    public int DefaultPort;
    public List<string> Process = new List<string>();
    public List<string> PathContains = new List<string>();
    public List<int> PortAny = new List<int>();
    public bool NeedPathOrPort;
}

class ProtectRule
{
    public string Match = "";
    public string Why = "";
}

class Rules
{
    public List<TagRule> Tags = new List<TagRule>();
    public List<ProtectRule> Protected = new List<ProtectRule>();
    public List<string> Caution = new List<string>();
    public string CautionWhy = "常用程序：关之前确认没有未保存的内容";
    public Dictionary<string, string> Labels = new Dictionary<string, string>();
    public string Source = "内置默认";

    public const string DefaultJson = @"{
  ""_说明"": ""改完保存，重启 AI-Monitor.exe 生效。process=进程名前缀；pathContains=完整路径关键字（小写）；portAny=监听端口；needPathOrPort=true 时必须路径或端口命中才算这个工具（否则会把所有 python 都算成 ComfyUI）。"",
  ""tags"": [
    { ""tag"": ""ComfyUI"", ""defaultPort"": 8188, ""process"": [""python"", ""pythonw"", ""conda""], ""pathContains"": [""comfy""], ""portAny"": [8188], ""needPathOrPort"": true },
    { ""tag"": ""SD WebUI"", ""defaultPort"": 7860, ""process"": [""python"", ""pythonw""], ""pathContains"": [""stable-diffusion"", ""sd-webui"", ""forge""], ""portAny"": [7860], ""needPathOrPort"": true },
    { ""tag"": ""vLLM"", ""defaultPort"": 8000, ""process"": [""python"", ""pythonw""], ""pathContains"": [""vllm""], ""portAny"": [8000], ""needPathOrPort"": true },
    { ""tag"": ""llama.cpp"", ""defaultPort"": 8080, ""process"": [""llama-server"", ""llama-cli"", ""llama""], ""pathContains"": [], ""portAny"": [], ""needPathOrPort"": false },
    { ""tag"": ""Ollama"", ""defaultPort"": 11434, ""process"": [""ollama""], ""pathContains"": [], ""portAny"": [], ""needPathOrPort"": false },
    { ""tag"": ""LM Studio"", ""defaultPort"": 1234, ""process"": [""lm studio"", ""lms"", ""lmstudio""], ""pathContains"": [""lm studio""], ""portAny"": [1234], ""needPathOrPort"": false },
    { ""tag"": ""LM Studio"", ""defaultPort"": 1234, ""process"": [""node""], ""pathContains"": [""lm studio""], ""portAny"": [1234], ""needPathOrPort"": true },
    { ""tag"": ""KoboldCpp"", ""defaultPort"": 5001, ""process"": [""kobold""], ""pathContains"": [], ""portAny"": [], ""needPathOrPort"": false }
  ],
  ""protected"": [
    { ""match"": ""system"", ""why"": ""Windows 系统进程"" },
    { ""match"": ""idle"", ""why"": ""系统空闲进程"" },
    { ""match"": ""registry"", ""why"": ""注册表缓存"" },
    { ""match"": ""memory compression"", ""why"": ""内存压缩，正在帮系统省内存"" },
    { ""match"": ""secure system"", ""why"": ""系统安全进程"" },
    { ""match"": ""smss"", ""why"": ""会话管理，结束会导致蓝屏/重启"" },
    { ""match"": ""csrss"", ""why"": ""关键系统进程，结束会导致蓝屏"" },
    { ""match"": ""wininit"", ""why"": ""关键系统进程，结束会导致蓝屏"" },
    { ""match"": ""winlogon"", ""why"": ""登录会话，结束会导致注销/黑屏"" },
    { ""match"": ""services"", ""why"": ""系统服务管理器，结束会导致系统异常"" },
    { ""match"": ""lsass"", ""why"": ""账户安全认证，结束会导致系统强制重启"" },
    { ""match"": ""lsaiso"", ""why"": ""安全认证辅助"" },
    { ""match"": ""svchost"", ""why"": ""系统服务宿主，结束会连带停掉多个系统服务"" },
    { ""match"": ""spoolsv"", ""why"": ""打印服务"" },
    { ""match"": ""audiodg"", ""why"": ""系统音频引擎，结束会没有声音"" },
    { ""match"": ""dwm"", ""why"": ""桌面窗口合成，结束会屏幕闪烁甚至黑屏"" },
    { ""match"": ""explorer"", ""why"": ""桌面与任务栏，结束会导致桌面重启"" },
    { ""match"": ""fontdrvhost"", ""why"": ""字体渲染"" },
    { ""match"": ""sihost"", ""why"": ""系统界面宿主"" },
    { ""match"": ""taskhostw"", ""why"": ""系统任务宿主"" },
    { ""match"": ""wmiprvse"", ""why"": ""WMI 查询服务，结束会让系统信息读取失效"" },
    { ""match"": ""ctfmon"", ""why"": ""输入法，结束会打不出中文"" },
    { ""match"": ""textinputhost"", ""why"": ""输入法界面"" },
    { ""match"": ""runtimebroker"", ""why"": ""系统应用权限代理"" },
    { ""match"": ""shellexperiencehost"", ""why"": ""系统外壳体验宿主"" },
    { ""match"": ""startmenuexperiencehost"", ""why"": ""开始菜单"" },
    { ""match"": ""searchhost"", ""why"": ""系统搜索"" },
    { ""match"": ""searchapp"", ""why"": ""系统搜索界面"" },
    { ""match"": ""searchui"", ""why"": ""系统搜索界面"" },
    { ""match"": ""lockhost"", ""why"": ""锁屏"" },
    { ""match"": ""userinit"", ""why"": ""登录初始化"" },
    { ""match"": ""logonui"", ""why"": ""登录界面"" },
    { ""match"": ""conhost"", ""why"": ""控制台窗口宿主，结束会关掉命令行窗口"" },
    { ""match"": ""msmpeng"", ""why"": ""Windows Defender 杀毒引擎，结束等于关掉防护"" },
    { ""match"": ""mpdefendercore"", ""why"": ""Windows Defender 核心服务"" },
    { ""match"": ""nissrv"", ""why"": ""Windows Defender 网络检测"" },
    { ""match"": ""securityhealthservice"", ""why"": ""Windows 安全中心"" },
    { ""match"": ""securityhealthsystray"", ""why"": ""Windows 安全中心托盘"" },
    { ""match"": ""wudfhost"", ""why"": ""用户模式驱动宿主（打印机/外设）"" },
    { ""match"": ""nvcontainer"", ""why"": ""NVIDIA 驱动容器，结束会掉显卡驱动"" },
    { ""match"": ""nvspcaps64"", ""why"": ""NVIDIA 驱动组件"" },
    { ""match"": ""sppsvc"", ""why"": ""Windows 激活服务"" },
    { ""match"": ""sgrmbroker"", ""why"": ""系统守护服务"" },
    { ""match"": ""lsm"", ""why"": ""登录会话管理"" },
    { ""match"": ""dcomlaunch"", ""why"": ""DCOM 服务启动器"" }
  ],
  ""caution"": [
    ""chrome"", ""msedge"", ""firefox"", ""brave"", ""opera"", ""vivaldi"", ""360se"", ""360chrome"", ""qqbrowser"", ""sogouexplorer"",
    ""code"", ""code-insiders"", ""devenv"", ""idea64"", ""pycharm64"", ""webstorm64"", ""goland64"", ""clion64"", ""rider64"", ""sublime_text"", ""notepad++"", ""hbuilderx"", ""studio64"", ""eclipse"",
    ""winword"", ""excel"", ""powerpnt"", ""wps"", ""et"", ""wpp"", ""acrobat"", ""acrord32"",
    ""wechat"", ""weixin"", ""qq"", ""tim"", ""dingtalk"", ""feishu"", ""lark"", ""doubao"", ""telegram"", ""discord"", ""slack"", ""zoom"",
    ""onedrive"", ""dropbox"", ""baidunetdisk"", ""aliyundrive"", ""nutstore"", ""syncthing"",
    ""steam"", ""epicgameslauncher"", ""battle.net"", ""wegame"",
    ""pwsh"", ""powershell"", ""cmd"", ""java"", ""javaw"", ""dotnet"", ""ruby"", ""perl""
  ],
  ""cautionWhy"": ""常用程序：关之前确认没有未保存的内容"",
  ""labels"": {
    ""msedge"": ""Edge 浏览器"", ""chrome"": ""Chrome 浏览器"", ""firefox"": ""Firefox 浏览器"",
    ""doubao"": ""豆包"", ""weixin"": ""微信"", ""wechat"": ""微信"", ""qq"": ""QQ"", ""code"": ""VS Code"",
    ""devenv"": ""Visual Studio"", ""pycharm64"": ""PyCharm"", ""explorer"": ""资源管理器"",
    ""dwm"": ""桌面窗口管理"", ""msmpeng"": ""Windows Defender"", ""svchost"": ""Windows 服务宿主"",
    ""onedrive"": ""OneDrive"", ""baidunetdisk"": ""百度网盘"", ""node"": ""Node.js"",
    ""python"": ""python 程序"", ""pythonw"": ""python 程序"", ""powershell"": ""PowerShell"", ""pwsh"": ""PowerShell""
  }
}";

    public static Rules Load(string path)
    {
        try
        {
            if (!File.Exists(path)) return Defaults();
            return Parse(File.ReadAllText(path, Encoding.UTF8), path);
        }
        catch
        {
            Rules d = Defaults();
            d.Source = "内置默认（rules.json 读取失败）";
            return d;
        }
    }

    public static Rules Defaults()
    {
        return Parse(DefaultJson, "内置默认");
    }

    public static Rules Parse(string text, string source)
    {
        Rules r = new Rules();
        r.Source = source;
        JavaScriptSerializer ser = new JavaScriptSerializer();
        Dictionary<string, object> d = (Dictionary<string, object>)ser.DeserializeObject(text);

        object[] tags = GetArr(d, "tags");
        foreach (object o in tags)
        {
            Dictionary<string, object> t = (Dictionary<string, object>)o;
            TagRule tr = new TagRule();
            tr.Tag = GetStr(t, "tag");
            tr.DefaultPort = GetInt(t, "defaultPort");
            tr.NeedPathOrPort = GetBool(t, "needPathOrPort");
            foreach (object x in GetArr(t, "process")) tr.Process.Add(((string)x).ToLower());
            foreach (object x in GetArr(t, "pathContains")) tr.PathContains.Add(((string)x).ToLower());
            foreach (object x in GetArr(t, "portAny")) { try { tr.PortAny.Add(Convert.ToInt32(x)); } catch { } }
            if (tr.Tag.Length > 0) r.Tags.Add(tr);
        }

        foreach (object o in GetArr(d, "protected"))
        {
            Dictionary<string, object> p = (Dictionary<string, object>)o;
            ProtectRule pr = new ProtectRule();
            pr.Match = GetStr(p, "match").ToLower();
            pr.Why = GetStr(p, "why");
            if (pr.Match.Length > 0) r.Protected.Add(pr);
        }

        foreach (object o in GetArr(d, "caution")) r.Caution.Add(((string)o).ToLower());

        string cw = GetStr(d, "cautionWhy");
        if (cw.Length > 0) r.CautionWhy = cw;

        object lab;
        if (d.TryGetValue("labels", out lab))
            foreach (KeyValuePair<string, object> kv in (Dictionary<string, object>)lab)
                r.Labels[kv.Key.ToLower()] = (string)kv.Value;

        if (r.Tags.Count == 0 || r.Protected.Count == 0) throw new ArgumentException("规则表为空");
        return r;
    }

    static object[] GetArr(Dictionary<string, object> d, string key)
    {
        object v;
        if (!d.TryGetValue(key, out v) || v == null) return new object[0];
        return (object[])v;
    }

    static string GetStr(Dictionary<string, object> d, string key)
    {
        object v;
        if (!d.TryGetValue(key, out v) || v == null) return "";
        return v.ToString();
    }

    static int GetInt(Dictionary<string, object> d, string key)
    {
        object v;
        if (!d.TryGetValue(key, out v) || v == null) return 0;
        try { return Convert.ToInt32(v); } catch { return 0; }
    }

    static bool GetBool(Dictionary<string, object> d, string key)
    {
        object v;
        if (!d.TryGetValue(key, out v) || v == null) return false;
        try { return Convert.ToBoolean(v); } catch { return false; }
    }
}

class GpuInfo
{    public int Index; public string Name = "";
    public double TotalMB, UsedMB, FreeMB, Util;
    public double? Temp, Power, Fan;
}

class ProcSample
{
    public int Pid; public string Name = ""; public string Path = "";
    public double WorkingMB, PrivateMB, CpuPct, GpuMB, GpuUtil;
    public List<int> Ports = new List<int>();
}

class Probe
{
    public bool Ok; public bool Busy; public DateTime? LastAct;
    public string Src = "";     // 调用来源（人话）：谁提交的
    public string SrcWho = "";  // 谁正连着接口（进程名）
    public string SrcRaw = "";  // 原始 client_id，详情里用
}

class ChildRow
{
    public int Pid; public string Name = ""; public int Port;
    public string Status = "idle", StatusText = "空闲";
    public string Suggest = "正常", Tier = "safe", Note = "", EffNote = "", GuardWhy = "";
    public double RamMB, VramMB, GpuUtil, CpuPct;
    public double IdleSec; public string IdleText = "0秒"; public bool Approx;
    public bool Busy, Active, CanKill, CanClean, IsTool;
    public string Evidence = "none";
    public string GroupLabel = "";
    public string Src = "", SrcWho = "";
}

class Group
{
    public string Key = "", Name = "", Label = "", Tag = "", Tier = "safe";
    public string Status = "idle", StatusText = "空闲", Suggest = "正常", Why = "", Note = "";
    public string Evidence = "none", GuardWhy = "";
    public int Count, Port;
    public double RamMB, VramMB, GpuUtil, IdleSec, CpuPctF;
    public bool Approx, Busy, Active, CanKill, CanClean, IsTool;
    public string IdleText = "0秒";
    public List<int> Pids = new List<int>();
    public List<ChildRow> Children = new List<ChildRow>();
    public string Src = "", SrcWho = "";
}

class EventRec
{
    public string Time = ""; public string Text = ""; public bool Ok = true;
}

class Engine
{
    public static Engine I;

    public string Root, ConfigPath, PortFile, LogPath, HtmlPath, RulesPath;
    public const string Ver = "1.0.0";
    public bool FirstRun;
    public Rules R;
    public string Token = Guid.NewGuid().ToString("N");
    public int Interval = 3;
    public int Port = 8765;
    public Config Cfg = new Config();
    public DateTime WatchStart = DateTime.Now;
    public object Sync = new object();

    Dictionary<int, double> prevCpu = new Dictionary<int, double>();
    Dictionary<int, DateTime> firstSeen = new Dictionary<int, DateTime>();
    Dictionary<int, DateTime> lastActive = new Dictionary<int, DateTime>();
    Dictionary<int, List<int>> portMap = new Dictionary<int, List<int>>();
    DateTime portCacheAt = DateTime.MinValue;
    const int PortCacheTtl = 20;
    public bool PortOk = true;

    Dictionary<int, List<PerformanceCounter>> engByPid = new Dictionary<int, List<PerformanceCounter>>();
    Dictionary<int, List<PerformanceCounter>> memByPid = new Dictionary<int, List<PerformanceCounter>>();
    DateTime gpuCtrAt = DateTime.MinValue;
    const int GpuCtrTtl = 20;
    public bool HasGpuCounters = true;

    GpuInfo gpuCache;
    DateTime gpuCacheAt = DateTime.MinValue;

    PerformanceCounter pcCpu, pcMem;
    public string PerfMode = "cim";
    DateTime prevTime = DateTime.MinValue;
    bool prevTimeSet = false;
    double ramTotalMB;

    Dictionary<string, Probe> probeCache = new Dictionary<string, Probe>();

    List<double> histCpu = new List<double>(), histGpu = new List<double>();
    List<double> histRam = new List<double>(), histVram = new List<double>();

    public List<Group> Rows = new List<Group>();
    public Dictionary<int, ChildRow> PidIndex = new Dictionary<int, ChildRow>();
    public string Json = "{}";
    public EventRec LastEvent;
    public double LastCollectMs;
    public string LastDiag = "";
    public int LastCleanable;
    public double LastFreeRam, LastFreeVram;
    public string LastTop = "";
    public string NotifyTitle = "", NotifyBody = "";
    public bool PendingBalloon;
    public DateTime LastBalloonAt = DateTime.MinValue;

    public int SessCount; public double SessRam, SessVram;

    public void Init(string root)
    {
        Root = root;
        ConfigPath = Path.Combine(root, "config.json");
        PortFile = Path.Combine(root, "panel-port.txt");
        LogPath = Path.Combine(root, "monitor-log.txt");
        HtmlPath = Path.Combine(root, "dashboard.html");
        bool cfgExisted = File.Exists(ConfigPath);
        LoadConfig();
        if (!cfgExisted)
        {
            // 第一次在任何一台机器上跑：按这台机器的内存大小给个合适的最小展示门槛
            FirstRun = true;
            double totalMB = TotalRamMB();
            Cfg.MinRamMB = totalMB >= 32000 ? 400 : (totalMB >= 16000 ? 300 : 250);
            SaveConfig();
            LogLine("首次运行：生成 config.json（最小展示 " + Cfg.MinRamMB + " MB）");
        }
        RulesPath = Path.Combine(root, "rules.json");
        bool firstRun = !File.Exists(RulesPath);
        R = Rules.Load(RulesPath);
        if (firstRun)
        {
            try { File.WriteAllText(RulesPath, Rules.DefaultJson, new UTF8Encoding(false)); } catch { }
        }
        try
        {
            pcCpu = new PerformanceCounter("Processor", "% Processor Time", "_Total");
            pcCpu.NextValue();
            pcMem = new PerformanceCounter("Memory", "Available MBytes");
            pcMem.NextValue();
            PerfMode = "perf";
        }
        catch { pcCpu = null; pcMem = null; PerfMode = "cim"; }
    }

    // ---------------- 配置 ----------------
    public static double TotalRamMB()
    {
        try
        {
            Native.MEMORYSTATUSEX m = new Native.MEMORYSTATUSEX();
            m.dwLength = (uint)Marshal.SizeOf(typeof(Native.MEMORYSTATUSEX));
            if (Native.GlobalMemoryStatusEx(ref m)) return m.ullTotalPhys / 1048576.0;
        }
        catch { }
        return 0;
    }

    public void LoadConfig()
    {
        try
        {
            if (!File.Exists(ConfigPath)) return;
            string t = File.ReadAllText(ConfigPath, Encoding.UTF8);
            Match m = Regex.Match(t, "\"idleMinutes\"\\s*:\\s*(\\d+)");
            if (m.Success) Cfg.IdleMinutes = int.Parse(m.Groups[1].Value);
            m = Regex.Match(t, "\"minRamMB\"\\s*:\\s*(\\d+)");
            if (m.Success) Cfg.MinRamMB = int.Parse(m.Groups[1].Value);
            m = Regex.Match(t, "\"ignore\"\\s*:\\s*\\[([^\\]]*)\\]");
            if (m.Success)
            {
                Cfg.Ignore.Clear();
                foreach (Match im in Regex.Matches(m.Groups[1].Value, "\"([^\"]+)\""))
                    Cfg.Ignore.Add(im.Groups[1].Value.ToLower());
            }
            m = Regex.Match(t, "\"count\"\\s*:\\s*(\\d+)");
            if (m.Success) Cfg.FreedCount = int.Parse(m.Groups[1].Value);
            m = Regex.Match(t, "\"ramMB\"\\s*:\\s*(\\d+)");
            if (m.Success) Cfg.FreedRam = double.Parse(m.Groups[1].Value);
            m = Regex.Match(t, "\"vramMB\"\\s*:\\s*(\\d+)");
            if (m.Success) Cfg.FreedVram = double.Parse(m.Groups[1].Value);
            m = Regex.Match(t, "\"since\"\\s*:\\s*\"([^\"]*)\"");
            if (m.Success) Cfg.FreedSince = m.Groups[1].Value;
            m = Regex.Match(t, "\"notify\"\\s*:\\s*(true|false)", RegexOptions.IgnoreCase);
            if (m.Success) Cfg.Notify = m.Groups[1].Value.ToLower() == "true";
        }
        catch { }
    }

    public void SaveConfig()
    {
        try
        {
            StringBuilder sb = new StringBuilder();
            sb.Append("{\n  \"idleMinutes\": ").Append(Cfg.IdleMinutes).Append(",\n");
            sb.Append("  \"minRamMB\": ").Append(Cfg.MinRamMB).Append(",\n");
            sb.Append("  \"ignore\": [");
            for (int i = 0; i < Cfg.Ignore.Count; i++)
            {
                if (i > 0) sb.Append(", ");
                sb.Append('"').Append(Cfg.Ignore[i]).Append('"');
            }
            sb.Append("],\n");
            sb.Append("  \"notify\": ").Append(Cfg.Notify ? "true" : "false").Append(",\n");
            sb.Append("  \"freed\": { \"count\": ").Append(Cfg.FreedCount)
              .Append(", \"ramMB\": ").Append((int)Cfg.FreedRam)
              .Append(", \"vramMB\": ").Append((int)Cfg.FreedVram)
              .Append(", \"since\": \"").Append(Cfg.FreedSince).Append("\" }\n}");
            File.WriteAllText(ConfigPath, sb.ToString(), new UTF8Encoding(false));
        }
        catch (Exception ex) { LogLine("配置保存失败：" + ex.Message); }
    }

    public void LogLine(string s)
    {
        try
        {
            // 日志超过 512 KB 就滚一份旧的，避免长期使用无限增长
            if (File.Exists(LogPath) && new FileInfo(LogPath).Length > 512 * 1024)
            {
                string old = Path.Combine(Root, "monitor-log.old.txt");
                try { if (File.Exists(old)) File.Delete(old); } catch { }
                try { File.Move(LogPath, old); } catch { }
            }
            File.AppendAllText(LogPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + s + Environment.NewLine, Encoding.UTF8);
        }
        catch { }
    }

    // ---------------- 端口表 ----------------
    List<int[]> ReadListeners()
    {
        int size = 4096;
        IntPtr buf = Marshal.AllocHGlobal(size);
        try
        {
            for (int attempt = 0; attempt < 5; attempt++)
            {
                int rc = Native.GetExtendedTcpTable(buf, ref size, false, Native.AF_INET, Native.TCP_TABLE_OWNER_PID_LISTENER, 0);
                if (rc == 0) break;
                if (rc == 122) { Marshal.FreeHGlobal(buf); buf = Marshal.AllocHGlobal(size); continue; }
                return null;
            }
            int n = Marshal.ReadInt32(buf);
            List<int[]> list = new List<int[]>(n);
            for (int i = 0; i < n; i++)
            {
                int off = 4 + i * 24;
                int port = Marshal.ReadInt32(buf, off + 8);
                int pid = Marshal.ReadInt32(buf, off + 20);
                int p = ((port & 0xFF) << 8) | ((port >> 8) & 0xFF);
                list.Add(new int[] { pid, p });
            }
            return list;
        }
        catch { return null; }
        finally { try { Marshal.FreeHGlobal(buf); } catch { } }
    }

    // 谁正连着这个端口（ESTABLISHED），返回 PID 列表；失败返回 null
    List<int> ReadConnsTo(int port)
    {
        int size = 16384;
        IntPtr buf = Marshal.AllocHGlobal(size);
        try
        {
            for (int attempt = 0; attempt < 5; attempt++)
            {
                int rc = Native.GetExtendedTcpTable(buf, ref size, false, Native.AF_INET, Native.TCP_TABLE_OWNER_PID_CONNECTIONS, 0);
                if (rc == 0) break;
                if (rc == 122) { Marshal.FreeHGlobal(buf); buf = Marshal.AllocHGlobal(size); continue; }
                return null;
            }
            int n = Marshal.ReadInt32(buf);
            List<int> list = new List<int>();
            for (int i = 0; i < n; i++)
            {
                int off = 4 + i * 24;
                int state = Marshal.ReadInt32(buf, off);
                int rport = Marshal.ReadInt32(buf, off + 16);
                int pid = Marshal.ReadInt32(buf, off + 20);
                if (state != 5) continue;
                int rp = ((rport & 0xFF) << 8) | ((rport >> 8) & 0xFF);
                if (rp != port || pid <= 0) continue;
                if (!list.Contains(pid)) list.Add(pid);
            }
            return list;
        }
        catch { return null; }
        finally { try { Marshal.FreeHGlobal(buf); } catch { } }
    }

    void RefreshPorts()
    {
        DateTime now = DateTime.Now;
        if (portMap.Count > 0 && (now - portCacheAt).TotalSeconds < PortCacheTtl) return;
        List<int[]> l = ReadListeners();
        if (l == null) { PortOk = false; portMap = new Dictionary<int, List<int>>(); portCacheAt = now; return; }
        Dictionary<int, List<int>> map = new Dictionary<int, List<int>>();
        foreach (int[] e in l)
        {
            int pid = e[0], p = e[1];
            if (pid <= 0 || p <= 0) continue;
            if (!map.ContainsKey(pid)) map[pid] = new List<int>();
            if (!map[pid].Contains(p)) map[pid].Add(p);
        }
        portMap = map; PortOk = true; portCacheAt = now;
    }

    // ---------------- GPU ----------------
    void RefreshGpuCounters()
    {
        engByPid.Clear(); memByPid.Clear();
        HasGpuCounters = true;
        try
        {
            PerformanceCounterCategory cat = new PerformanceCounterCategory("GPU Engine");
            foreach (string n in cat.GetInstanceNames())
            {
                if (!Regex.IsMatch(n, "(?i)engtype_(3D|Copy|VideoDecode|Compute)")) continue;
                Match m = Regex.Match(n, "^pid_(\\d+)", RegexOptions.IgnoreCase);
                if (!m.Success) continue;
                int pid = int.Parse(m.Groups[1].Value);
                try
                {
                    PerformanceCounter pc = new PerformanceCounter("GPU Engine", "Utilization Percentage", n);
                    if (!engByPid.ContainsKey(pid)) engByPid[pid] = new List<PerformanceCounter>();
                    engByPid[pid].Add(pc);
                }
                catch { }
            }
        }
        catch { HasGpuCounters = false; }
        try
        {
            PerformanceCounterCategory cat2 = new PerformanceCounterCategory("GPU Process Memory");
            foreach (string n in cat2.GetInstanceNames())
            {
                Match m = Regex.Match(n, "^pid_(\\d+)", RegexOptions.IgnoreCase);
                if (!m.Success) continue;
                int pid = int.Parse(m.Groups[1].Value);
                try
                {
                    PerformanceCounter pc = new PerformanceCounter("GPU Process Memory", "Dedicated Usage", n);
                    if (!memByPid.ContainsKey(pid)) memByPid[pid] = new List<PerformanceCounter>();
                    memByPid[pid].Add(pc);
                }
                catch { }
            }
        }
        catch { }
        gpuCtrAt = DateTime.Now;
    }

    // 只读关心的进程，避免每帧翻 200 多个计数器
    void ReadGpuForPid(int pid, out double util, out double mb)
    {
        util = 0; mb = 0;
        if ((DateTime.Now - gpuCtrAt).TotalSeconds >= GpuCtrTtl) RefreshGpuCounters();
        List<PerformanceCounter> lst;
        if (engByPid.TryGetValue(pid, out lst))
            foreach (PerformanceCounter pc in lst)
            {
                try { util += pc.NextValue(); } catch { }
            }
        if (util > 100) util = 100;
        if (memByPid.TryGetValue(pid, out lst))
            foreach (PerformanceCounter pc in lst)
            {
                try { mb += pc.NextValue() / 1048576.0; } catch { }
            }
    }

    GpuInfo GetGpu()
    {
        if (gpuCache != null && (DateTime.Now - gpuCacheAt).TotalSeconds < 5) return gpuCache;
        gpuCache = GetGpuRaw();
        gpuCacheAt = DateTime.Now;
        return gpuCache;
    }

    GpuInfo GetGpuRaw()
    {
        string exe = FindNvidiaSmi();
        if (exe == null) return null;
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo(exe,
                "--query-gpu=index,name,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu,power.draw,fan.speed --format=csv,noheader,nounits");
            psi.UseShellExecute = false; psi.CreateNoWindow = true; psi.RedirectStandardOutput = true;
            psi.StandardOutputEncoding = Encoding.UTF8;
            using (Process p = Process.Start(psi))
            {
                string outp = p.StandardOutput.ReadToEnd();
                p.WaitForExit(3000);
                string line = outp.Split(new char[] { '\n', '\r' }, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
                if (line == null) return null;
                string[] f = line.Split(',');
                if (f.Length < 9) return null;
                GpuInfo g = new GpuInfo();
                g.Index = ParseInt(f[0]); g.Name = f[1].Trim();
                g.TotalMB = ParseD(f[2]); g.UsedMB = ParseD(f[3]); g.FreeMB = ParseD(f[4]); g.Util = ParseD(f[5]);
                g.Temp = ParseNull(f[6]); g.Power = ParseNull(f[7]); g.Fan = ParseNull(f[8]);
                return g;
            }
        }
        catch { return null; }
    }

    static string FindNvidiaSmi()
    {
        string[] cand = {
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "nvidia-smi.exe"),
            @"C:\Windows\System32\nvidia-smi.exe",
            @"C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe"
        };
        foreach (string c in cand) if (File.Exists(c)) return c;
        // 再扫一遍 PATH，兼容装在别处的驱动
        try
        {
            string[] dirs = Environment.GetEnvironmentVariable("PATH").Split(';');
            foreach (string d in dirs)
            {
                if (d.Trim().Length == 0) continue;
                string f = Path.Combine(d.Trim(), "nvidia-smi.exe");
                if (File.Exists(f)) return f;
            }
        }
        catch { }
        return null;
    }

    static int ParseInt(string s) { try { return (int)double.Parse(s.Trim()); } catch { return 0; } }
    static double ParseD(string s) { try { return double.Parse(s.Trim()); } catch { return 0; } }
    static double? ParseNull(string s)
    {
        string v = s.Trim();
        if (v.Length == 0 || v == "[N/A]" || v == "[Not Supported]" || v == "N/A") return null;
        try { return double.Parse(v); } catch { return null; }
    }

    // ---------------- 接口探活 ----------------
    public static string HttpGet(string url, int timeoutMs)
    {
        try
        {
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
            req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs; req.Proxy = null;
            using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
            using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                return sr.ReadToEnd();
        }
        catch { return null; }
    }

    static int ArrayCount(string json, string key)
    {
        int i = json.IndexOf("\"" + key + "\"");
        if (i < 0) return -1;
        int lb = json.IndexOf('[', i);
        int rb = json.IndexOf(']', lb);
        if (lb < 0 || rb < 0) return -1;
        string body = json.Substring(lb + 1, rb - lb - 1).Trim();
        if (body.Length == 0) return 0;
        return 1; // 只关心“空 / 非空”，不数条数，避免解析大响应
    }

    static DateTime UnixToLocal(double v)
    {
        if (v > 1e12) return DateTimeOffset.FromUnixTimeMilliseconds((long)v).LocalDateTime;
        return DateTimeOffset.FromUnixTimeSeconds((long)v).LocalDateTime;
    }

    // 从 ComfyUI 的 /queue 或 /history 里取 client_id
    static string ClientIn(string json, bool last)
    {
        string found = "";
        foreach (Match m in Regex.Matches(json, "\"client_id\"\\s*:\\s*\"([^\"]*)\""))
        {
            found = m.Groups[1].Value;
            if (!last) return found;
        }
        return found;
    }

    // client_id → 人话：网页前端 / 外部脚本
    static string PrettyClient(string cid)
    {
        if (cid == null || cid.Length == 0) return "";
        if (Regex.IsMatch(cid, "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"))
            return "网页界面";
        if (cid.Length > 22) return "外部调用（" + cid.Substring(0, 8) + "…）";
        return "外部脚本「" + cid + "」";
    }

    // 谁正连着这个接口（排除自己）
    string WhoConnects(int port)
    {
        List<int> pids = ReadConnsTo(port);
        if (pids == null) return "";
        int me = Process.GetCurrentProcess().Id;
        List<string> names = new List<string>();
        foreach (int pid in pids)
        {
            if (pid == me) continue;
            string n = "";
            try { n = Process.GetProcessById(pid).ProcessName; } catch { continue; }
            if (n.Length == 0) continue;
            string l = n.ToLower();
            if (l == "system" || l == "idle" || l == "registry" || l == "memory compression") continue;
            string friendly = n;
            if (l == "chrome") friendly = "Chrome";
            else if (l == "msedge") friendly = "Edge";
            else if (l == "firefox") friendly = "Firefox";
            else if (l == "node") friendly = "Node";
            else if (l == "python" || l == "pythonw") friendly = "Python";
            else if (l == "ai-monitor") continue;
            if (!names.Contains(friendly)) names.Add(friendly);
        }
        return string.Join("、", names.ToArray());
    }

    Probe ProbeTool(string tag, int port)
    {
        string key = tag + "|" + port;
        if (probeCache.ContainsKey(key)) return probeCache[key];
        Probe r = new Probe();
        if (port > 0)
        {
            if (tag == "ComfyUI")
            {
                string q = HttpGet("http://127.0.0.1:" + port + "/queue", 1800);
                if (q != null)
                {
                    int running = ArrayCount(q, "queue_running");
                    int pending = ArrayCount(q, "queue_pending");
                    r.Ok = true;
                    r.Busy = running > 0 || pending > 0;
                    string cid = ClientIn(q, false);
                    // 队列里有活就不必再问历史，省掉一次大响应
                    string h = r.Busy ? null : HttpGet("http://127.0.0.1:" + port + "/history?max_items=8", 1800);
                    if (h != null)
                    {
                        double maxTs = 0;
                        foreach (Match m in Regex.Matches(h, "\"timestamp\"\\s*:\\s*([0-9.]+)"))
                            maxTs = Math.Max(maxTs, double.Parse(m.Groups[1].Value));
                        foreach (Match m in Regex.Matches(h, "\"create_time\"\\s*:\\s*([0-9.]+)"))
                            maxTs = Math.Max(maxTs, double.Parse(m.Groups[1].Value));
                        if (maxTs > 0) r.LastAct = UnixToLocal(maxTs);
                        if (cid.Length == 0) cid = ClientIn(h, true);
                    }
                    r.SrcRaw = cid;
                    r.Src = PrettyClient(cid);
                    r.SrcWho = WhoConnects(port);
                }
            }
            else if (tag == "llama.cpp" || tag == "LM Studio")
            {
                string s = HttpGet("http://127.0.0.1:" + port + "/slots", 1800);
                if (s != null)
                {
                    r.Ok = true;
                    r.Busy = Regex.IsMatch(s, "\"is_processing\"\\s*:\\s*true");
                    r.SrcWho = WhoConnects(port);
                }
            }
            else if (tag == "Ollama")
            {
                string s = HttpGet("http://127.0.0.1:" + port + "/api/ps", 1800);
                if (s != null) { r.Ok = true; r.Busy = false; r.SrcWho = WhoConnects(port); }
            }
        }
        probeCache[key] = r;
        return r;
    }

    // ---------------- 分类（全部来自 rules.json） ----------------
    static bool NameHit(string name, List<string> prefixes)
    {
        string n = name.ToLower();
        foreach (string pre in prefixes)
        {
            if (pre.Length == 0) continue;
            if (n == pre || n.StartsWith(pre)) return true;
        }
        return false;
    }

    int DefaultPortOf(string tag)
    {
        foreach (TagRule t in R.Tags) if (t.Tag == tag) return t.DefaultPort;
        return 0;
    }

    bool NameLooksLikeTool(string name)
    {
        foreach (TagRule t in R.Tags) if (NameHit(name, t.Process)) return true;
        return false;
    }

    string GetTag(ProcSample p)
    {
        string path = (p.Path ?? "").ToLower();
        foreach (TagRule t in R.Tags)
        {
            if (!NameHit(p.Name, t.Process)) continue;
            bool pathHit = false;
            foreach (string k in t.PathContains) if (k.Length > 0 && path.Contains(k)) { pathHit = true; break; }
            bool portHit = false;
            foreach (int pp in t.PortAny) if (p.Ports.Contains(pp)) { portHit = true; break; }
            if (t.NeedPathOrPort && !pathHit && !portHit) continue;
            return t.Tag;
        }
        return null;
    }

    string TierOf(string name, string path, string tag)
    {
        string n = name.ToLower();
        foreach (ProtectRule pr in R.Protected) if (pr.Match == n) return "protected";
        if (tag != null && tag.Length > 0) return "safe";
        return "caution";
    }

    string GuardWhyOf(string name, string tier)
    {
        string n = name.ToLower();
        foreach (ProtectRule pr in R.Protected) if (pr.Match == n) return pr.Why;
        if (tier == "protected") return "系统关键进程，结束会影响系统";
        if (tier == "safe") return "";
        if (NameHit(name, R.Caution)) return R.CautionWhy;
        return "普通后台程序，结束前请确认它不是你在用的";
    }

    string LabelOf(string key, string tag)
    {
        string v;
        if (R.Labels.TryGetValue(key, out v) && v.Length > 0) return v;
        if (tag != null && tag.Length > 0) return tag;
        if (key.Length <= 1) return key.ToUpper();
        return char.ToUpper(key[0]) + key.Substring(1);
    }

    public static string FmtSize(double mb)
    {
        if (mb >= 1024) return (mb / 1024).ToString("0.0") + " GB";
        return Math.Round(mb).ToString("0") + " MB";
    }

    static string FmtSpan(double sec)
    {
        if (sec < 60) return Math.Max(0, (int)Math.Round(sec)) + "秒";
        if (sec < 3600) return (int)(sec / 60) + "分";
        return (int)(sec / 3600) + "时" + (int)((sec % 3600) / 60) + "分";
    }

    // ---------------- 采集 ----------------
    public void Collect()
    {
        lock (Sync) { CollectCore(); }
    }

    void CollectCore()
    {
        DateTime now = DateTime.Now;
        Stopwatch sw = Stopwatch.StartNew();
        probeCache.Clear();
        RefreshPorts();
        double tPort = sw.Elapsed.TotalMilliseconds;
        GpuInfo gpu = GetGpu();
        double tSmi = sw.Elapsed.TotalMilliseconds;

        double elapsed = 0;
        if (prevTimeSet) elapsed = (now - prevTime).TotalSeconds;

        // 只对“可能有戏”的进程建对象：名字像 AI 工具，或占得够大
        List<ProcSample> all = new List<ProcSample>();
        HashSet<int> live = new HashSet<int>();
        Process[] procs;
        try { procs = Process.GetProcesses(); } catch { procs = new Process[0]; }
        double minMB = Cfg.MinRamMB;
        foreach (Process pr in procs)
        {
            int pid; string pname;
            try { pid = pr.Id; pname = pr.ProcessName; } catch { continue; }
            live.Add(pid);
            double ws = 0, priv = 0;
            try { ws = pr.WorkingSet64 / 1048576.0; } catch { }
            try { priv = pr.PrivateMemorySize64 / 1048576.0; } catch { }
            if (!NameLooksLikeTool(pname) && ws < minMB && priv < minMB) continue;

            ProcSample s = new ProcSample();
            s.Pid = pid; s.Name = pname;
            double cpuSec = 0;
            try { cpuSec = pr.TotalProcessorTime.TotalSeconds; } catch { }
            if (elapsed > 0.2 && prevCpu.ContainsKey(pid))
            {
                double d = cpuSec - prevCpu[pid];
                if (d > 0) s.CpuPct = Math.Round(d / elapsed / Environment.ProcessorCount * 100, 1);
            }
            prevCpu[pid] = cpuSec;
            s.WorkingMB = ws; s.PrivateMB = priv;
            try { s.Path = pr.MainModule.FileName; } catch { s.Path = ""; }
            if (portMap.ContainsKey(pid)) s.Ports = portMap[pid];
            double gu, gm;
            ReadGpuForPid(pid, out gu, out gm);
            s.GpuUtil = gu; s.GpuMB = gm;
            all.Add(s);
        }
        prevTime = now; prevTimeSet = true;
        CleanDict(prevCpu, live); CleanDict(firstSeen, live); CleanDict(lastActive, live);

        double cpuTotal = 0, ramFree = 0;
        if (pcCpu != null && pcMem != null)
        {
            try { cpuTotal = pcCpu.NextValue(); ramFree = pcMem.NextValue(); }
            catch { pcCpu = null; pcMem = null; }
        }
        if (cpuTotal <= 0)
        {
            try
            {
                PerformanceCounter c = new PerformanceCounter("Processor", "% Processor Time", "_Total");
                c.NextValue(); Thread.Sleep(120); cpuTotal = c.NextValue(); c.Dispose();
            }
            catch { cpuTotal = 0; }
        }
        if (ramTotalMB <= 0)
        {
            try
            {
                Native.MEMORYSTATUSEX ms = new Native.MEMORYSTATUSEX();
                ms.dwLength = (uint)Marshal.SizeOf(typeof(Native.MEMORYSTATUSEX));
                if (Native.GlobalMemoryStatusEx(ref ms))
                {
                    ramTotalMB = ms.ullTotalPhys / 1048576.0;
                    if (ramFree <= 0) ramFree = ms.ullAvailPhys / 1048576.0;
                }
            }
            catch { }
        }
        double ramTotal = ramTotalMB;
        if (ramFree <= 0) ramFree = 0;

        int procCount = live.Count;
        double tProc = sw.Elapsed.TotalMilliseconds;
        BuildGroups(all, now, gpu, cpuTotal, ramFree, procCount);
        double tGroup = sw.Elapsed.TotalMilliseconds;
        BuildJson(now, gpu, cpuTotal, ramFree, ramTotal, procCount);
        sw.Stop();
        LastCollectMs = sw.Elapsed.TotalMilliseconds;
        LastDiag = string.Format("端口 {0} / nvidia-smi {1} / 进程扫描(含显存) {2} / 分组+探活 {3} / 出 JSON {4} / 合计 {5} ms",
            (int)tPort, (int)(tSmi - tPort), (int)(tProc - tSmi),
            (int)(tGroup - tProc), (int)(sw.Elapsed.TotalMilliseconds - tGroup), (int)LastCollectMs);
    }

    static void CleanDict(Dictionary<int, double> d, HashSet<int> live)
    {
        List<int> dead = new List<int>();
        foreach (int k in d.Keys) if (!live.Contains(k)) dead.Add(k);
        foreach (int k in dead) d.Remove(k);
    }
    static void CleanDict(Dictionary<int, DateTime> d, HashSet<int> live)
    {
        List<int> dead = new List<int>();
        foreach (int k in d.Keys) if (!live.Contains(k)) dead.Add(k);
        foreach (int k in dead) d.Remove(k);
    }

    double ThresholdSec { get { return Cfg.IdleMinutes * 60.0; } }

    void BuildGroups(List<ProcSample> all, DateTime now, GpuInfo gpu, double cpuTotal, double ramFree, int procCount)
    {
        double th = ThresholdSec;
        Dictionary<int, string> tags = new Dictionary<int, string>();
        Dictionary<string, int[]> owner = new Dictionary<string, int[]>();
        foreach (ProcSample p in all)
        {
            string t = GetTag(p);
            tags[p.Pid] = t;
            if (t == null) continue;
            int dp = DefaultPortOf(t);
            bool hasReal = p.Ports.Contains(dp);
            if (!owner.ContainsKey(t) || (hasReal && owner[t][1] == 0) ||
                (hasReal == (owner[t][1] == 1) && p.WorkingMB > owner[t][2]))
                owner[t] = new int[] { p.Pid, hasReal ? 1 : 0, (int)p.WorkingMB };
        }

        List<ChildRow> children = new List<ChildRow>();
        foreach (ProcSample p in all)
        {
            string tag = tags[p.Pid];
            if (tag == null && p.WorkingMB < Cfg.MinRamMB && p.GpuMB < 300) continue;
            string key = tag != null ? tag.ToLower() : p.Name.ToLower();
            if (Cfg.Ignore.Contains(key)) continue;
            string nl = p.Name.ToLower();
            if (nl == "memory compression" || nl == "registry") continue;

            int port = 0;
            if (p.Ports.Count > 0)
            {
                int[] prefer = { 8188, 8080, 1234, 11434, 8081, 7860, 5000 };
                foreach (int pf in prefer) if (p.Ports.Contains(pf)) { port = pf; break; }
                if (port == 0) port = p.Ports.OrderBy(x => x).First();
            }
            if (tag != null && owner.ContainsKey(tag) && owner[tag][0] == p.Pid && port == 0)
                port = DefaultPortOf(tag);

            string tier = TierOf(p.Name, p.Path, tag);
            if (!firstSeen.ContainsKey(p.Pid)) firstSeen[p.Pid] = now;
            if (!lastActive.ContainsKey(p.Pid)) lastActive[p.Pid] = now;
            DateTime la = lastActive[p.Pid];

            ChildRow c = new ChildRow();
            c.Pid = p.Pid; c.Name = p.Name; c.Port = port; c.Tier = tier; c.IsTool = tag != null;
            c.CpuPct = p.CpuPct; c.GpuUtil = p.GpuUtil;
            double effMB = p.WorkingMB;
            if (p.PrivateMB > 1024 && p.PrivateMB > p.WorkingMB * 2.5) effMB = p.PrivateMB;
            c.RamMB = Math.Round(effMB, 0); c.VramMB = Math.Round(p.GpuMB, 1);
            c.GuardWhy = GuardWhyOf(p.Name, tier);

            Probe prb = null;
            if (tag != null && port > 0) prb = ProbeTool(tag, port);
            bool busy = prb != null && prb.Ok && prb.Busy;
            c.Busy = busy;
            if (prb != null) { c.Src = prb.Src; c.SrcWho = prb.SrcWho; }
            bool active = tier == "protected" ? false : (p.GpuUtil >= 3 || p.CpuPct >= 5);
            c.Active = !busy && active;
            if (busy || active) lastActive[p.Pid] = now;

            if (prb != null && prb.Ok) c.Evidence = "ok";
            else if (prb != null || (tag != null && port > 0)) c.Evidence = "failed";
            else c.Evidence = "none";

            DateTime anchor = la;
            bool approx = true;
            if (prb != null && prb.Ok && prb.LastAct != null)
            {
                if (prb.LastAct.Value > anchor) anchor = prb.LastAct.Value;
                approx = false;
            }
            if (anchor < WatchStart) anchor = WatchStart;
            double idle = (now - anchor).TotalSeconds;
            if (idle < 0) idle = 0;
            c.IdleSec = idle; c.Approx = approx;
            c.IdleText = (approx ? "≈" : "") + FmtSpan(idle);

            string sug = "正常", why = "";
            string srcTxt = (prb != null && prb.Src.Length > 0) ? ("（" + prb.Src + " 提交）") : "";
            if (tier == "protected") { sug = "受保护·别动"; why = c.GuardWhy; c.Status = "system"; c.StatusText = "系统"; }
            else if (busy) { sug = "跑任务中·别关"; why = "正在跑任务" + srcTxt + "，关会中断；要停点「强制结束」"; c.Status = "busy"; c.StatusText = "运行中"; }
            else if (c.Active) { sug = "正在用·保留"; why = "刚刚还在动，说明你正在用它"; c.Status = "active"; c.StatusText = "工作中"; }
            else if (idle >= th)
            {
                string idleT = (approx ? "≈" : "") + FmtSpan(idle);
                if (c.Evidence == "failed")
                {
                    sug = "疑似空闲·请确认";
                    why = "已经" + idleT + "没动作，但接口没问到，不能确认它没在跑任务";
                }
                else if (tier == "safe")
                {
                    sug = "建议清理";
                    why = "已空转 " + idleT + "，队列/槽位里没有任务，关掉不影响以后打开";
                }
                else if (c.VramMB >= 500)
                {
                    sug = "占显存·可考虑关";
                    why = "已经" + idleT + "没用它，却占着 " + FmtSize(c.VramMB) + " 显卡内存；确认不用就关";
                }
                else if (c.RamMB >= 1500)
                {
                    sug = "占内存·可考虑关";
                    why = "已经" + idleT + "没用它，却占着 " + FmtSize(c.RamMB) + " 内存；确认不用就关";
                }
            }
            if (why.Length == 0)
            {
                if (c.RamMB + c.VramMB >= 1500) why = "刚还在动，不算空转；不过占得不小，注意别同时开太多";
                else why = "占用不大，也没到空闲阈值，不用管";
            }
            c.Suggest = sug; c.Note = why;
            if (c.Status != "idle") c.IdleText = "—";
            c.CanKill = tier != "protected";
            c.CanClean = tier == "safe" && !busy && c.Evidence == "ok" && idle >= th;
            c.EffNote = (p.PrivateMB > 1024 && p.PrivateMB > p.WorkingMB * 2.5) ? ("提交 " + FmtSize(p.PrivateMB)) : "";
            children.Add(c);
        }

        Dictionary<string, List<ChildRow>> buckets = new Dictionary<string, List<ChildRow>>();
        List<string> order = new List<string>();
        foreach (ChildRow c in children)
        {
            string tag = tags.ContainsKey(c.Pid) ? tags[c.Pid] : null;
            string key = tag != null ? tag.ToLower() : c.Name.ToLower();
            if (!buckets.ContainsKey(key)) { buckets[key] = new List<ChildRow>(); order.Add(key); }
            buckets[key].Add(c);
        }

        List<Group> rows = new List<Group>();
        foreach (string key in order)
        {
            List<ChildRow> ch = buckets[key];
            ChildRow first = ch[0];
            Group g = new Group();
            g.Key = key;
            g.Tag = (tags.ContainsKey(first.Pid) && tags[first.Pid] != null) ? tags[first.Pid] : "其他";
            g.Name = first.Name;
            g.Label = LabelOf(key, tags.ContainsKey(first.Pid) ? tags[first.Pid] : null);
            g.Count = ch.Count;
            foreach (ChildRow c in ch) g.Pids.Add(c.Pid);
            g.Children = ch;
            double sumRam = 0, sumVram = 0, sumGpu = 0, sumCpu = 0, minIdle = double.MaxValue;
            bool anyBusy = false, anyActive = false, anyWeak = false, approx = false;
            int port = 0;
            List<string> notes = new List<string>();
            string tier = "safe";
            foreach (ChildRow c in ch)
            {
                sumRam += c.RamMB; sumVram += c.VramMB; sumGpu += c.GpuUtil; sumCpu += c.CpuPct;
                if (c.Busy) anyBusy = true;
                if (c.Active) anyActive = true;
                if (c.Evidence == "failed") anyWeak = true;
                if (c.IdleSec < minIdle) minIdle = c.IdleSec;
                if (c.Approx) approx = true;
                if (port == 0 && c.Port > 0) port = c.Port;
                if (g.Src.Length == 0 && c.Src.Length > 0) g.Src = c.Src;
                if (g.SrcWho.Length == 0 && c.SrcWho.Length > 0) g.SrcWho = c.SrcWho;
                if (c.Tier == "protected") tier = "protected";
                else if (c.Tier == "caution" && tier != "protected") tier = "caution";
                if (c.Note.Length > 0 && !c.Note.StartsWith("占用不大")) notes.Add(c.Note);
                c.GroupLabel = g.Label;
            }
            if (minIdle == double.MaxValue) minIdle = 0;
            g.Tier = tier; g.RamMB = Math.Round(sumRam, 1); g.VramMB = Math.Round(sumVram, 1);
            g.GpuUtil = Math.Min(100, Math.Round(sumGpu, 1)); g.CpuPctF = Math.Round(sumCpu, 1);
            g.IdleSec = minIdle; g.Approx = approx; g.Port = port;
            g.IdleText = (approx ? "≈" : "") + FmtSpan(minIdle);
            g.Evidence = anyWeak ? "failed" : (ch.Any(x => x.Evidence == "ok") ? "ok" : "none");
            g.Busy = anyBusy; g.Active = anyActive;
            g.Note = string.Join(" · ", notes.ToArray());
            g.IsTool = !(g.Tag == "其他");
            g.GuardWhy = first.GuardWhy;
            g.CanKill = ch.All(x => x.CanKill);
            g.CanClean = tier == "safe" && !anyBusy && ch.All(x => x.CanClean) && minIdle >= th;

            if (g.Tier == "protected") { g.Status = "system"; g.StatusText = "系统"; g.Suggest = "受保护·别动"; g.Why = first.GuardWhy; }
            else if (anyBusy) { g.Status = "busy"; g.StatusText = "运行中"; g.Suggest = "跑任务中·别关"; g.Why = "正在跑任务" + (g.Src.Length > 0 ? ("（" + g.Src + " 提交）") : "") + "，关会中断；要停点「强制结束」"; }
            else if (anyActive) { g.Status = "active"; g.StatusText = "工作中"; g.Suggest = "正在用·保留"; g.Why = "刚刚还在动，说明你正在用它"; }
            else
            {
                g.Status = "idle";
                if (minIdle >= th && anyWeak) { g.Suggest = "疑似空闲·请确认"; g.Why = "已经" + FmtSpan(minIdle) + "没动作，但接口没问到，不能确认它没在跑任务"; }
                else if (minIdle >= th && tier == "safe") { g.Suggest = "建议清理"; g.Why = "已空转 " + FmtSpan(minIdle) + "，队列/槽位里没有任务，关掉不影响以后打开"; }
                else if (minIdle >= th && sumVram >= 500) { g.Suggest = "占显存·可考虑关"; g.Why = "已经" + FmtSpan(minIdle) + "没用它，却占着 " + FmtSize(sumVram) + " 显卡内存；确认不用就关"; }
                else if (minIdle >= th && sumRam >= 1500) { g.Suggest = "占内存·可考虑关"; g.Why = "已经" + FmtSpan(minIdle) + "没用它，却占着 " + FmtSize(sumRam) + " 内存；确认不用就关"; }
                else { g.Suggest = "正常"; g.Why = (sumRam + sumVram >= 1500) ? "刚还在动，不算空转；不过占得不小，注意别同时开太多" : "占用不大，也没到空闲阈值，不用管"; }
                g.StatusText = "空闲";
            }
            if (g.Status != "idle") g.IdleText = "—";
            rows.Add(g);
        }

        rows.Sort(delegate(Group a, Group b)
        {
            int ta = a.Tier == "safe" ? 2 : (a.Tier == "caution" ? 1 : 0);
            int tb = b.Tier == "safe" ? 2 : (b.Tier == "caution" ? 1 : 0);
            if (ta != tb) return tb - ta;
            return (b.RamMB + b.VramMB).CompareTo(a.RamMB + a.VramMB);
        });

        Rows = rows;
        PidIndex.Clear();
        foreach (Group g in rows) foreach (ChildRow c in g.Children) PidIndex[c.Pid] = c;

        LastCleanable = rows.Count(x => x.CanClean);
        LastFreeRam = rows.Where(x => x.CanClean).Sum(x => x.RamMB);
        LastFreeVram = rows.Where(x => x.CanClean).Sum(x => x.VramMB);
        Group top = rows.Where(x => x.CanClean).OrderByDescending(x => x.RamMB + x.VramMB).FirstOrDefault();
        if (top == null) top = rows.Where(x => x.Status == "idle" && x.RamMB + x.VramMB >= 800).OrderByDescending(x => x.RamMB + x.VramMB).FirstOrDefault();
        LastTop = top == null ? "" : top.Label;
    }

    // ---------------- JSON ----------------
    public static string J(string s)
    {
        if (s == null) return "";
        StringBuilder sb = new StringBuilder();
        foreach (char c in s)
        {
            if (c == '"') sb.Append("\\\"");
            else if (c == '\\') sb.Append("\\\\");
            else if (c == '\n') sb.Append("\\n");
            else if (c == '\r') sb.Append("\\r");
            else if (c < ' ') sb.Append(' ');
            else sb.Append(c);
        }
        return sb.ToString();
    }

    public static string JsStr(string s) { return J(s); }

    public string IgnoreJson()
    {
        StringBuilder sb = new StringBuilder("[");
        for (int i = 0; i < Cfg.Ignore.Count; i++)
        {
            if (i > 0) sb.Append(",");
            sb.Append("\"").Append(J(Cfg.Ignore[i])).Append("\"");
        }
        return sb.Append("]").ToString();
    }

    void Push(List<double> h, double v)
    {
        h.Add(Math.Round(v, 1));
        while (h.Count > 40) h.RemoveAt(0);
    }

    static string JoinNums(List<double> l)
    {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < l.Count; i++) { if (i > 0) sb.Append(","); sb.Append(l[i]); }
        return sb.ToString();
    }

    string RowJson(Group g)
    {
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"key\":\"").Append(J(g.Key)).Append("\",\"name\":\"").Append(J(g.Name))
          .Append("\",\"label\":\"").Append(J(g.Label)).Append("\",\"tag\":\"").Append(J(g.Tag))
          .Append("\",\"tier\":\"").Append(g.Tier).Append("\",\"status\":\"").Append(g.Status)
          .Append("\",\"statusText\":\"").Append(J(g.StatusText))
          .Append("\",\"idleSec\":").Append((int)g.IdleSec).Append(",\"idleText\":\"").Append(J(g.IdleText))
          .Append("\",\"approx\":").Append(g.Approx ? "true" : "false")
          .Append(",\"ramMB\":").Append((int)Math.Round(g.RamMB)).Append(",\"vramMB\":").Append(Math.Round(g.VramMB, 1))
          .Append(",\"gpu\":").Append(Math.Round(g.GpuUtil, 1)).Append(",\"cpu\":").Append(Math.Round(g.CpuPctF, 1))
          .Append(",\"count\":").Append(g.Count).Append(",\"port\":").Append(g.Port)
          .Append(",\"suggest\":\"").Append(J(g.Suggest)).Append("\",\"why\":\"").Append(J(g.Why))
          .Append("\",\"note\":\"").Append(J(g.Note)).Append("\",\"evidence\":\"").Append(g.Evidence)
          .Append("\",\"guardWhy\":\"").Append(J(g.GuardWhy))
          .Append("\",\"src\":\"").Append(J(g.Src)).Append("\",\"srcWho\":\"").Append(J(g.SrcWho))
          .Append("\",\"canKill\":").Append(g.CanKill ? "true" : "false")
          .Append(",\"canClean\":").Append(g.CanClean ? "true" : "false")
          .Append(",\"isTool\":").Append(g.IsTool ? "true" : "false")
          .Append(",\"pids\":[").Append(string.Join(",", g.Pids.Select(x => x.ToString()).ToArray())).Append("]")
          .Append(",\"children\":[");
        for (int k = 0; k < g.Children.Count; k++)
        {
            if (k > 0) sb.Append(",");
            ChildRow c = g.Children[k];
            sb.Append("{\"pid\":").Append(c.Pid).Append(",\"name\":\"").Append(J(c.Name))
              .Append("\",\"port\":").Append(c.Port).Append(",\"status\":\"").Append(c.Status)
              .Append("\",\"statusText\":\"").Append(J(c.StatusText)).Append("\",\"ramMB\":").Append((int)Math.Round(c.RamMB))
              .Append(",\"vramMB\":").Append(Math.Round(c.VramMB, 1)).Append(",\"gpu\":").Append(Math.Round(c.GpuUtil, 1))
              .Append(",\"cpu\":").Append(Math.Round(c.CpuPct, 1)).Append(",\"idleText\":\"").Append(J(c.IdleText))
              .Append("\",\"note\":\"").Append(J(c.Note)).Append("\",\"effNote\":\"").Append(J(c.EffNote))
              .Append("\",\"src\":\"").Append(J(c.Src)).Append("\",\"srcWho\":\"").Append(J(c.SrcWho))
              .Append("\",\"canKill\":").Append(c.CanKill ? "true" : "false")
              .Append(",\"canClean\":").Append(c.CanClean ? "true" : "false")
              .Append(",\"suggest\":\"").Append(J(c.Suggest)).Append("\",\"tier\":\"").Append(c.Tier).Append("\"}");
        }
        return sb.Append("]}").ToString();
    }

    void BuildJson(DateTime now, GpuInfo gpu, double cpuTotal, double ramFree, double ramTotal, int procCount)
    {
        double vramPct = gpu != null && gpu.TotalMB > 0 ? gpu.UsedMB / gpu.TotalMB * 100 : 0;
        double ramUsed = Math.Max(0, ramTotal - ramFree);
        double ramPct = ramTotal > 0 ? ramUsed / ramTotal * 100 : 0;
        Push(histCpu, cpuTotal); Push(histGpu, gpu != null ? gpu.Util : 0);
        Push(histRam, ramPct); Push(histVram, vramPct);

        int cleanable = LastCleanable;
        double freeRam = LastFreeRam, freeVram = LastFreeVram;
        int confCount = 0; double confRam = 0, confVram = 0;
        foreach (Group g in Rows)
        {
            if (g.Tier != "caution" || g.Status != "idle") continue;
            if (g.Suggest == "正常") continue;
            if (g.RamMB < 800 && g.VramMB < 500) continue;
            confCount++; confRam += g.RamMB; confVram += g.VramMB;
        }
        List<Group> idleBig = Rows.Where(x => x.Status == "idle" && x.RamMB + x.VramMB >= 800).ToList();
        double idleRam = idleBig.Sum(x => x.RamMB), idleVram = idleBig.Sum(x => x.VramMB);
        int hiddenSystem = Rows.Count(x => x.Tier == "protected");

        List<string> warns = new List<string>();
        if (!PortOk) warns.Add("端口表读取失败：无法探活接口，“建议清理”已降级为“疑似空闲·请确认”");
        if (!HasGpuCounters) warns.Add("显存计数器不可用：显存列可能为 0");
        if (gpu == null) warns.Add("未检测到 nvidia-smi（System32 和 PATH 里都没找到），GPU 卡片不可用；其它功能正常");

        StringBuilder sb = new StringBuilder();
        sb.Append("{\"time\":\"").Append(now.ToString("HH:mm:ss")).Append("\"");
        sb.Append(",\"interval\":").Append(Interval);
        sb.Append(",\"threshold\":").Append((int)ThresholdSec);
        sb.Append(",\"thresholdMin\":").Append(Cfg.IdleMinutes);
        sb.Append(",\"token\":\"").Append(Token).Append("\"");
        sb.Append(",\"ver\":\"").Append(Ver).Append("\"");
        sb.Append(",\"health\":{\"ports\":\"").Append(PortOk ? "ok" : "failed")
          .Append("\",\"gpuCounters\":").Append(HasGpuCounters ? "true" : "false")
          .Append(",\"gpuSmi\":").Append(gpu != null ? "true" : "false")
          .Append(",\"watchMin\":").Append(Math.Round((now - WatchStart).TotalMinutes, 1))
          .Append(",\"warns\":[");
        for (int i = 0; i < warns.Count; i++) { if (i > 0) sb.Append(","); sb.Append("\"").Append(J(warns[i])).Append("\""); }
        sb.Append("]}");
        sb.Append(",\"sys\":{\"cpu\":").Append(Math.Round(cpuTotal, 1))
          .Append(",\"cores\":").Append(Environment.ProcessorCount)
          .Append(",\"ramUsed\":").Append((int)ramUsed)
          .Append(",\"ramTotal\":").Append((int)ramTotal)
          .Append(",\"procCount\":").Append(procCount)
          .Append(",\"gpu\":");
        if (gpu == null) sb.Append("null");
        else
        {
            sb.Append("{\"name\":\"").Append(J(gpu.Name)).Append("\",\"util\":").Append(Math.Round(gpu.Util, 1))
              .Append(",\"memUsed\":").Append((int)gpu.UsedMB)
              .Append(",\"memTotal\":").Append((int)gpu.TotalMB)
              .Append(",\"temp\":").Append(gpu.Temp.HasValue ? Math.Round(gpu.Temp.Value, 0).ToString() : "null")
              .Append(",\"power\":").Append(gpu.Power.HasValue ? Math.Round(gpu.Power.Value, 1).ToString() : "null")
              .Append(",\"fan\":").Append(gpu.Fan.HasValue ? Math.Round(gpu.Fan.Value, 0).ToString() : "null")
              .Append(",\"free\":").Append((int)gpu.FreeMB).Append("}");
        }
        sb.Append("}");
        sb.Append(",\"hist\":{\"cpu\":[").Append(JoinNums(histCpu)).Append("],\"gpu\":[").Append(JoinNums(histGpu))
          .Append("],\"ram\":[").Append(JoinNums(histRam)).Append("],\"vram\":[").Append(JoinNums(histVram)).Append("]}");
        sb.Append(",\"stats\":{\"groups\":").Append(Rows.Count)
          .Append(",\"cleanable\":").Append(cleanable)
          .Append(",\"freeRam\":").Append((int)Math.Round(freeRam)).Append(",\"freeVram\":").Append((int)Math.Round(freeVram))
          .Append(",\"confirm\":").Append(confCount).Append(",\"confirmRam\":").Append((int)Math.Round(confRam)).Append(",\"confirmVram\":").Append((int)Math.Round(confVram))
          .Append(",\"idleBig\":").Append(idleBig.Count).Append(",\"idleRam\":").Append((int)Math.Round(idleRam)).Append(",\"idleVram\":").Append((int)Math.Round(idleVram))
          .Append(",\"hiddenSystem\":").Append(hiddenSystem)
          .Append(",\"ignored\":").Append(Cfg.Ignore.Count)
          .Append(",\"ignoredKeys\":").Append(IgnoreJson())
          .Append(",\"freedCount\":").Append(Cfg.FreedCount)
          .Append(",\"freedRam\":").Append((int)Math.Round(Cfg.FreedRam)).Append(",\"freedVram\":").Append((int)Math.Round(Cfg.FreedVram))
          .Append(",\"freedSince\":\"").Append(J(Cfg.FreedSince)).Append("\"")
          .Append(",\"sessCount\":").Append(SessCount).Append(",\"sessRam\":").Append((int)Math.Round(SessRam)).Append(",\"sessVram\":").Append((int)Math.Round(SessVram))
          .Append(",\"collectMs\":").Append((int)Math.Round(LastCollectMs)).Append("}");
        Group top = Rows.Where(x => x.CanClean).OrderByDescending(x => x.RamMB + x.VramMB).FirstOrDefault();
        if (top == null) top = idleBig.OrderByDescending(x => x.RamMB + x.VramMB).FirstOrDefault();
        sb.Append(",\"top\":");
        if (top == null) sb.Append("null");
        else
        {
            sb.Append("{\"label\":\"").Append(J(top.Label)).Append("\",\"idleText\":\"").Append(J(top.IdleText))
              .Append("\",\"ramMB\":").Append((int)Math.Round(top.RamMB)).Append(",\"vramMB\":").Append(Math.Round(top.VramMB, 1))
              .Append(",\"suggest\":\"").Append(J(top.Suggest)).Append("\",\"tier\":\"").Append(top.Tier)
              .Append("\",\"count\":").Append(top.Count).Append(",\"why\":\"").Append(J(top.Why))
              .Append("\",\"canClean\":").Append(top.CanClean ? "true" : "false").Append("}");
        }
        sb.Append(",\"rows\":[");
        for (int i = 0; i < Rows.Count; i++)
        {
            if (i > 0) sb.Append(",");
            sb.Append(RowJson(Rows[i]));
        }
        sb.Append("]");
        sb.Append(",\"event\":");
        if (LastEvent == null) sb.Append("null");
        else sb.Append("{\"time\":\"").Append(J(LastEvent.Time)).Append("\",\"text\":\"").Append(J(LastEvent.Text))
                 .Append("\",\"ok\":").Append(LastEvent.Ok ? "true" : "false").Append("}");
        sb.Append("}");
        Json = sb.ToString();
        PendingBalloon = LastCleanable > 0 && Cfg.Notify;
        BuildNotify();
    }

    // 提醒文案：一句话说清“谁在空转、占多少、点了能给什么”
    public void BuildNotify()
    {
        NotifyTitle = ""; NotifyBody = "";
        if (!Cfg.Notify) return;
        List<Group> ok = Rows.Where(g => g.CanClean).ToList();
        if (ok.Count == 0) return;
        Group top = ok.OrderByDescending(g => g.RamMB + g.VramMB).First();
        double total = LastFreeRam + LastFreeVram;
        NotifyTitle = "有 " + ok.Count + " 个应用在空转，能省 ≈ " + FmtSize(total);
        string idleWord = top.IdleSec >= 3600 ? ((int)(top.IdleSec / 3600)) + " 小时"
                        : top.IdleSec >= 60 ? ((int)(top.IdleSec / 60)) + " 分钟"
                        : Math.Max(1, (int)top.IdleSec) + " 秒";
        string body = top.Label + " 已经 " + idleWord + " 没动静，还占着 " + FmtSize(top.RamMB + top.VramMB) + "。";
        if (ok.Count > 1)
        {
            double rest = total - top.RamMB - top.VramMB;
            if (rest > 1) body += "另外 " + (ok.Count - 1) + " 个合计 " + FmtSize(rest) + "。";
        }
        body += "点这里打开面板，可以一键释放。";
        NotifyBody = body;
    }

    // ---------------- 结束进程 ----------------
    public string Kill(int pid)
    {
        lock (Sync) { return KillCore(pid, false); }
    }

    // force=true：用户在面板上确认过「强制结束」，允许中断正在跑的任务
    public string Kill(int pid, bool force)
    {
        lock (Sync) { return KillCore(pid, force); }
    }

    string KillCore(int pid, bool force)
    {
        if (!PidIndex.ContainsKey(pid))
        {
            LastEvent = new EventRec { Time = DateTime.Now.ToString("HH:mm:ss"), Ok = false, Text = "PID " + pid + " 已不在列表中" };
            return LastEvent.Text;
        }
        ChildRow c = PidIndex[pid];
        string label = c.GroupLabel.Length > 0 ? c.GroupLabel : c.Name;
        Process live;
        try { live = Process.GetProcessById(pid); } catch
        {
            LastEvent = new EventRec { Time = DateTime.Now.ToString("HH:mm:ss"), Ok = false, Text = "PID " + pid + " 已退出" };
            return LastEvent.Text;
        }
        if (live.ProcessName != c.Name)
        {
            LastEvent = new EventRec { Time = DateTime.Now.ToString("HH:mm:ss"), Ok = false, Text = "PID " + pid + " 已被其他进程复用，已拒绝" };
            return LastEvent.Text;
        }
        if (c.Tier == "protected")
        {
            LastEvent = new EventRec { Time = DateTime.Now.ToString("HH:mm:ss"), Ok = false, Text = label + " 是受保护的系统进程（" + c.GuardWhy + "），已拒绝结束" };
            LogLine("拒绝结束 pid=" + pid + "：受保护进程 " + c.Name);
            return LastEvent.Text;
        }
        if (c.Busy && !force)
        {
            LastEvent = new EventRec { Time = DateTime.Now.ToString("HH:mm:ss"), Ok = false, Text = label + " 正在跑任务" + (c.Src.Length > 0 ? ("（" + c.Src + "）") : "") + "，已锁定；真要停请点「强制结束」" };
            return LastEvent.Text;
        }
        string tag = null;
        foreach (Group g in Rows) if (g.Pids.Contains(pid)) tag = g.Tag;
        if (tag != null && c.Port > 0)
        {
            probeCache.Clear();
            Probe prb = ProbeTool(tag, c.Port);
            if (prb.Ok && prb.Busy && !force)
            {
                LastEvent = new EventRec { Time = DateTime.Now.ToString("HH:mm:ss"), Ok = false, Text = "刚检测到 " + label + " 正在跑任务，已锁定；真要停请点「强制结束」" };
                return LastEvent.Text;
            }
        }
        double ramMB = c.RamMB, vramMB = c.VramMB;
        if (c.IsTool && c.Port > 0) HttpGet("http://127.0.0.1:" + c.Port + "/interrupt", 800);
        bool gone = false;
        try
        {
            live.CloseMainWindow();
            Thread.Sleep(700);
            if (!live.HasExited)
            {
                if (c.IsTool) RunHidden("taskkill.exe", "/PID " + pid + " /T /F");
                else RunHidden("taskkill.exe", "/PID " + pid + " /F");
                Thread.Sleep(500);
            }
            gone = !Process.GetProcesses().Any(p => { try { return p.Id == pid; } catch { return false; } });
        }
        catch { }
        if (gone)
        {
            SessCount++; SessRam += ramMB; SessVram += vramMB;
            Cfg.FreedCount++; Cfg.FreedRam += ramMB; Cfg.FreedVram += vramMB;
            SaveConfig();
            LogLine((force && c.Busy ? "强制结束（中断任务）" : "结束") + " " + c.Name + " pid=" + pid + " 释放≈" + FmtSize(ramMB) + " 内存 / " + FmtSize(vramMB) + " 显存");
        }
        string txt = label + " " + pid + "：" + (gone ? "已结束" : "结束失败（可能被保护）") + "，释放 " + FmtSize(ramMB) + " 内存";
        LastEvent = new EventRec { Time = DateTime.Now.ToString("HH:mm:ss"), Ok = gone, Text = txt };
        return txt;
    }

    public bool KillAllClean()
    {
        List<int> pids = new List<int>();
        foreach (Group g in Rows) if (g.CanClean) foreach (int p in g.Pids) pids.Add(p);
        bool allOk = pids.Count > 0;
        foreach (int pid in pids)
        {
            string r = Kill(pid);
            if (r.Contains("结束失败") || r.Contains("拒绝") || r.Contains("已不在")) allOk = false;
            Thread.Sleep(300);
        }
        return allOk;
    }

    static void RunHidden(string exe, string args)
    {
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo(exe, args);
            psi.UseShellExecute = false; psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true; psi.RedirectStandardError = true;
            using (Process p = Process.Start(psi)) { p.StandardOutput.ReadToEnd(); p.StandardError.ReadToEnd(); p.WaitForExit(5000); }
        }
        catch { }
    }

    public void SetThreshold(int seconds)
    {
        Cfg.IdleMinutes = Math.Max(1, (int)Math.Round(seconds / 60.0));
        SaveConfig();
        LogLine("阈值改为 " + Cfg.IdleMinutes + " 分钟");
    }

    public void SetIgnore(string key, bool on)
    {
        key = (key ?? "").Trim().ToLower();
        if (key.Length == 0) return;
        if (on) { if (!Cfg.Ignore.Contains(key)) Cfg.Ignore.Add(key); }
        else Cfg.Ignore.Remove(key);
        SaveConfig();
        LogLine("忽略名单：" + (on ? "加入 " : "移出 ") + key);
    }

    // 设置窗口一次性提交：阈值 / 最小展示 / 提醒开关 / 忽略名单
    public void ApplySettings(int idleMinutes, int minRamMB, bool notify, List<string> ignore)
    {
        lock (Sync)
        {
            Cfg.IdleMinutes = Math.Max(1, Math.Min(180, idleMinutes));
            Cfg.MinRamMB = Math.Max(30, Math.Min(20000, minRamMB));
            Cfg.Notify = notify;
            Cfg.Ignore.Clear();
            if (ignore != null)
                foreach (string s in ignore)
                {
                    string t = (s ?? "").Trim().ToLower();
                    if (t.Length > 0 && !Cfg.Ignore.Contains(t)) Cfg.Ignore.Add(t);
                }
            SaveConfig();
        }
        LogLine("设置已保存：空闲阈值 " + Cfg.IdleMinutes + " 分钟，最小展示 " + Cfg.MinRamMB
                + " MB，忽略 " + Cfg.Ignore.Count + " 项，提醒" + (notify ? "开" : "关"));
        Collect();
    }

    public void ResetFreed()
    {
        Cfg.FreedCount = 0; Cfg.FreedRam = 0; Cfg.FreedVram = 0;
        Cfg.FreedSince = DateTime.Now.ToString("yyyy-MM-dd");
        SaveConfig();
        LogLine("累计统计已清零");
    }

    // ---------------- 自检 ----------------
    public int SelfTest(TextWriter o)
    {
        int fail = 0;
        List<string> lines = new List<string>();
        Action<bool, string, string> check = delegate(bool ok, string name, string detail)
        {
            if (!ok) fail++;
            lines.Add("[" + (ok ? "PASS" : "FAIL") + "] " + name + (detail.Length > 0 ? "  — " + detail : ""));
        };
        check(PerfMode == "perf", "快速计数器可用（PerformanceCounter）", "模式：" + PerfMode);
        check(TotalRamMB() > 0 && Environment.OSVersion.Version.Major >= 6, "运行环境",
            "Windows " + Environment.OSVersion.Version.Major + "." + Environment.OSVersion.Version.Minor
            + " / 内存 " + (int)TotalRamMB() + " MB / CLR " + Environment.Version + " / v" + Ver);
        double t1, t2, t3;
        Collect(); t1 = LastCollectMs;
        Thread.Sleep(1000); Collect(); t2 = LastCollectMs;
        Thread.Sleep(1000); Collect(); t3 = LastCollectMs;
        double steady = (t2 + t3) / 2;
        check(steady <= 600, "采集耗时（稳态）", string.Format("三帧：{0}/{1}/{2} ms，稳态 {3} ms", (int)t1, (int)t2, (int)t3, (int)steady));
        HashSet<string> keys = new HashSet<string>();
        bool dup = false;
        foreach (Group g in Rows) if (!keys.Add(g.Key)) dup = true;
        check(!dup, "应用分组 key 唯一", "共 " + Rows.Count + " 组");
        check(Rows.All(g => g.Children.Count > 0), "每个应用都带子进程明细", "空组 " + Rows.Count(g => g.Children.Count == 0) + " 个");
        check(Rows.All(g => g.RamMB >= 0 && g.VramMB >= 0 && g.Count >= 1), "占用数值合法", "异常 " + Rows.Count(g => g.RamMB < 0 || g.Count < 1) + " 组");
        List<Group> prot = Rows.Where(g => g.Tier == "protected").ToList();
        check(prot.All(g => !g.CanKill), "受保护进程不可结束", "受保护 " + prot.Count + " 组，可结束 " + prot.Count(g => g.CanKill) + " 组");
        check(R.Protected.Any(x => x.Match == "dwm") && R.Protected.Any(x => x.Match == "explorer") && R.Protected.Any(x => x.Match == "msmpeng") && R.Protected.All(x => x.Why.Length > 0),
            "规则表已加载（保护名单有人话原因）", "来源：" + R.Source + "，保护 " + R.Protected.Count + " 条 / 工具 " + R.Tags.Count + " 条 / 谨慎 " + R.Caution.Count + " 条");
        check(PortOk, "端口表读取正常", "状态：" + (PortOk ? "ok" : "failed"));
        check(HasGpuCounters, "显存计数器可用", "GPU 计数器：" + HasGpuCounters);
        bool extHtml = File.Exists(HtmlPath);
        bool embHtml = false;
        try
        {
            Stream st = typeof(HttpServer).Assembly.GetManifestResourceStream("WebPage");
            embHtml = st != null;
            if (st != null) st.Close();
        }
        catch { }
        check(extHtml || embHtml, "面板页面可用", extHtml ? "外部 dashboard.html（优先使用）" : (embHtml ? "内嵌页面（没放外部文件也能用）" : "外部与内嵌都缺失"));
        SaveConfig();
        check(File.Exists(ConfigPath), "config.json 可写", ConfigPath);
        check(prot.All(g => g.GuardWhy.Length > 0), "受保护进程都有人话原因", "缺原因 " + prot.Count(g => g.GuardWhy.Length == 0) + " 组");
        check(Application.ExecutablePath.ToLower().EndsWith(".exe"), "以单 exe 运行（不依赖 ps1）", Application.ExecutablePath);
        string smi = FindNvidiaSmi();
        check(smi != null, "nvidia-smi 定位", smi == null ? "System32 / PATH 均未找到（GPU 卡片会不可用）" : smi);

        foreach (string s in lines) o.WriteLine(s);
        o.WriteLine("--------------------------------------------------------------");
        o.WriteLine(fail == 0 ? "自检全部通过。" : ("自检有 " + fail + " 项未通过。"));
        return fail;
    }

    // ---------------- 控制台报表 ----------------
    public void Report(TextWriter o)
    {
        Collect();
        Thread.Sleep(1000);
        Collect();
        GpuInfo g = GetGpu();
        o.WriteLine("AI 进程监控（单 exe）  " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "   空闲阈值 " + Cfg.IdleMinutes + " 分钟   采集 " + (int)LastCollectMs + " ms");
        o.WriteLine(new string('-', 104));
        if (g == null) o.WriteLine("[GPU] 无 nvidia-smi（GPU 卡片不可用，其它功能正常）");
        else o.WriteLine("[GPU] " + g.Name + "  显存 " + FmtSize(g.UsedMB) + "/" + FmtSize(g.TotalMB) + "  利用 " + g.Util + "%");
        o.WriteLine(Pad("应用", 34) + Pad("类型", 12) + Pad("状态", 10) + Pad("空闲", 12) +
                    Pad("内存", 12) + Pad("显存", 12) + "建议");
        foreach (Group gr in Rows)
        {
            string name = gr.Label + (gr.Count > 1 ? "（" + gr.Count + "进程）" : "");
            o.WriteLine(Pad(name, 34) + Pad(gr.Tag, 12) + Pad(gr.StatusText, 10) + Pad(gr.IdleText, 12) +
                        Pad(FmtSize(gr.RamMB), 12) + Pad(FmtSize(gr.VramMB), 12) + gr.Suggest);
        }
        o.WriteLine(new string('-', 104));
        o.WriteLine("共 " + Rows.Count + " 个应用，可清理 " + LastCleanable + " 个" +
                    (LastCleanable > 0 ? "（≈ " + FmtSize(LastFreeRam) + " 内存 / " + FmtSize(LastFreeVram) + " 显存）" : ""));
        if (LastDiag.Length > 0) o.WriteLine("耗时拆解：" + LastDiag);
    }

    static int DispW(string s)
    {
        int w = 0;
        foreach (char c in s) w += (c >= 0x2E80 && c <= 0xFFEF) ? 2 : 1;
        return w;
    }

    static string Pad(string s, int width)
    {
        int w = DispW(s);
        if (w >= width) return s;
        return s + new string(' ', width - w);
    }
}

class TrayApp
{
    public NotifyIcon NI;
    public ToolStripMenuItem KillItem, AutoItem, CfgItem;
    public Form Sync;
    public System.Windows.Forms.Timer Tick;
    public int Port;
    public Engine E;

    public void Build(Engine e, int port)
    {
        E = e;
        Port = port;
        Sync = new Form();
        Sync.ShowInTaskbar = false;
        Sync.WindowState = FormWindowState.Minimized;
        Sync.FormBorderStyle = FormBorderStyle.None;
        Sync.Opacity = 0;
        Sync.Show();

        NI = new NotifyIcon();
        NI.Icon = MakeIcon();
        NI.Visible = true;
        NI.Text = "AI 进程监控台";

        ContextMenuStrip menu = new ContextMenuStrip();
        menu.Items.Add("打开面板", null, delegate { OpenPanel(); });
        KillItem = new ToolStripMenuItem("一键释放");
        KillItem.Click += delegate
        {
            int before = e.SessCount; double bRam = e.SessRam, bVr = e.SessVram;
            bool r = e.KillAllClean();
            e.Collect();
            int n = e.SessCount - before;
            double got = e.SessRam - bRam + e.SessVram - bVr;
            if (r && n > 0)
                Note(e, "已释放，内存回来了", "刚结束 " + n + " 个空闲应用，收回 ≈ " + Engine.FmtSize(got) + "。", ToolTipIcon.Info);
            else
                Note(e, "这次没释放成", "没有达到阈值的空闲应用，或者被占用/拒绝了。", ToolTipIcon.Info);
        };
        menu.Items.Add(KillItem);
        menu.Items.Add(new ToolStripSeparator());
        AutoItem = new ToolStripMenuItem("开机自启");
        AutoItem.CheckOnClick = true;
        AutoItem.Checked = File.Exists(AutoLnk());
        AutoItem.CheckedChanged += delegate { SetAuto(AutoItem.Checked); };
        menu.Items.Add(AutoItem);
        CfgItem = new ToolStripMenuItem("设置…");
        CfgItem.Click += delegate { OpenSettings(); };
        menu.Items.Add(CfgItem);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("退出", null, delegate { Exit(); });
        NI.ContextMenuStrip = menu;
        NI.DoubleClick += delegate { OpenPanel(); };
        NI.BalloonTipClicked += delegate { OpenPanel(); };

        Tick = new System.Windows.Forms.Timer();
        Tick.Interval = 2500;
        Tick.Tick += delegate
        {
            KillItem.Text = e.LastCleanable > 0
                ? "一键释放 " + e.LastCleanable + " 个（≈" + Engine.FmtSize(e.LastFreeRam + e.LastFreeVram) + "）"
                : "一键释放（暂无）";
            KillItem.Enabled = e.LastCleanable > 0;
            string tip = e.LastCleanable > 0
                ? "AI 监控 · 可释放 " + e.LastCleanable + " 个"
                : "AI 监控 · 正常";
            if (tip.Length > 60) tip = tip.Substring(0, 60);
            NI.Text = tip;
            if (e.PendingBalloon && e.Cfg.Notify && e.NotifyTitle.Length > 0 && (DateTime.Now - e.LastBalloonAt).TotalMinutes >= 10)
            {
                // 人不在电脑前就别弹，等他回来再提醒（超过 3 分钟没动键鼠）
                if (Native.UserIdleSec() > 180) return;
                e.PendingBalloon = false;
                e.LastBalloonAt = DateTime.Now;
                Note(e, e.NotifyTitle, e.NotifyBody, ToolTipIcon.Warning);
                e.LogLine("已提醒：" + e.NotifyTitle + "（" + e.NotifyBody + "）");
            }
        };
        Tick.Start();
    }

    // 弹提醒：优先系统托盘气泡；系统把气泡关了就用自绘卡片兜底（保证一定看得见）
    public void Note(Engine e, string title, string body, ToolTipIcon icon)
    {
        if (BalloonsEnabled())
        {
            try { NI.ShowBalloonTip(8000, title, body, icon); return; }
            catch (Exception ex) { e.LogLine("托盘气泡失败：" + ex.Message); }
        }
        try { Toast.Show(title, body, Port); }
        catch (Exception ex) { e.LogLine("自绘卡片失败：" + ex.Message); }
    }

    public static bool BalloonsEnabled()
    {
        try
        {
            // Explorer 的“启用气泡提示”
            Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced");
            if (k != null)
            {
                object v = k.GetValue("EnableBalloonTips");
                k.Close();
                if (v != null && Convert.ToInt32(v) == 0) return false;
            }
            // Windows 10/11 的系统通知总开关（关掉后气泡根本不显示，也不进通知中心）
            Microsoft.Win32.RegistryKey p = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\PushNotifications");
            if (p != null)
            {
                object v2 = p.GetValue("ToastEnabled");
                p.Close();
                if (v2 != null && Convert.ToInt32(v2) == 0) return false;
            }
            return true;
        }
        catch { return true; }
    }

    public void OpenSettings()
    {
        try
        {
            using (SettingsForm f = new SettingsForm(E)) { f.ShowDialog(); }
        }
        catch (Exception ex) { try { E.LogLine("设置窗口打开失败：" + ex.Message); } catch { } }
        try { E.Collect(); } catch { }
    }

    void OpenPanel()
    {
        try { Process.Start("http://127.0.0.1:" + Port + "/"); } catch { }
    }

    static System.Drawing.Icon MakeIcon()
    {
        Bitmap bmp = new Bitmap(32, 32);
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Color.Transparent);
            using (SolidBrush b = new SolidBrush(Color.FromArgb(62, 207, 142)))
                g.FillEllipse(b, 2, 2, 28, 28);
            using (SolidBrush b2 = new SolidBrush(Color.FromArgb(13, 17, 23)))
            {
                Font f = new Font("Segoe UI", 15, FontStyle.Bold);
                g.DrawString("A", f, b2, 7.5f, 6f);
                f.Dispose();
            }
        }
        return System.Drawing.Icon.FromHandle(bmp.GetHicon());
    }

    static string AutoLnk()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup), "AI进程监控台.lnk");
    }

    static void SetAuto(bool on)
    {
        try
        {
            string lnk = AutoLnk();
            if (on)
            {
                Type shellType = Type.GetTypeFromProgID("WScript.Shell");
                object sh = Activator.CreateInstance(shellType);
                object sc = shellType.InvokeMember("CreateShortcut", System.Reflection.BindingFlags.InvokeMethod, null, sh, new object[] { lnk });
                Type t = sc.GetType();
                t.InvokeMember("TargetPath", System.Reflection.BindingFlags.SetProperty, null, sc, new object[] { Application.ExecutablePath });
                t.InvokeMember("WorkingDirectory", System.Reflection.BindingFlags.SetProperty, null, sc, new object[] { Path.GetDirectoryName(Application.ExecutablePath) });
                t.InvokeMember("WindowStyle", System.Reflection.BindingFlags.SetProperty, null, sc, new object[] { 7 });
                t.InvokeMember("Description", System.Reflection.BindingFlags.SetProperty, null, sc, new object[] { "AI 进程监控台（登录后自动启动）" });
                t.InvokeMember("Save", System.Reflection.BindingFlags.InvokeMethod, null, sc, null);
            }
            else if (File.Exists(lnk)) File.Delete(lnk);
        }
        catch { }
    }

    public void Exit()
    {
        try { Tick.Stop(); } catch { }
        try { NI.Visible = false; NI.Dispose(); } catch { }
        Application.ExitThread();
    }
}

// 自绘提醒卡片（系统托盘气泡被关掉时的兜底，也用于 -TestBalloon 可视化验证）
class Toast
{
    static Toast Cur;
    public Form F;

    public static void Show(string title, string body, int port)
    {
        if (Cur != null) { try { Cur.F.Close(); } catch { } Cur = null; }

        Toast t = new Toast();
        Form f = new Form();
        t.F = f;
        f.Text = "AI 监控提醒";
        f.FormBorderStyle = FormBorderStyle.None;
        f.ShowInTaskbar = false;
        f.TopMost = true;
        f.StartPosition = FormStartPosition.Manual;
        f.AutoScaleMode = AutoScaleMode.None;   // 防止高分屏二次缩放把卡片撑出屏幕
        f.BackColor = Color.FromArgb(22, 27, 34);
        float k = 1f;
        try { using (Graphics gg = f.CreateGraphics()) { k = gg.DpiX / 96f; } }
        catch { }
        if (k < 1f) k = 1f;
        int W = (int)(420 * k), H = (int)(140 * k), M = (int)(18 * k);
        f.Width = W;
        f.Height = H;
        Rectangle wa = Screen.PrimaryScreen.WorkingArea;
        f.Left = wa.Right - W - M;
        f.Top = wa.Bottom - H - M;
        f.Padding = new Padding(0);

        int padL = (int)(20 * k);
        Label lt = new Label();
        lt.Text = title;
        lt.Font = new Font("Microsoft YaHei UI", 12f, FontStyle.Bold);
        lt.ForeColor = Color.FromArgb(236, 241, 246);
        lt.SetBounds(padL, (int)(14 * k), W - padL - (int)(34 * k), (int)(28 * k));
        f.Controls.Add(lt);

        Label lb = new Label();
        lb.Text = body;
        lb.Font = new Font("Microsoft YaHei UI", 10f);
        lb.ForeColor = Color.FromArgb(168, 180, 194);
        lb.SetBounds(padL, (int)(46 * k), W - padL - (int)(30 * k), (int)(62 * k));
        f.Controls.Add(lb);

        Label lh = new Label();
        lh.Text = "点卡片打开面板  ·  10 秒后自动消失";
        lh.Font = new Font("Microsoft YaHei UI", 8.5f);
        lh.ForeColor = Color.FromArgb(108, 120, 134);
        lh.SetBounds(padL, (int)(110 * k), W - padL - (int)(30 * k), (int)(20 * k));
        f.Controls.Add(lh);

        Panel bar = new Panel();
        bar.BackColor = Color.FromArgb(62, 207, 142);
        bar.SetBounds(0, (int)(16 * k), (int)(4 * k), (int)(108 * k));
        f.Controls.Add(bar);

        Label lx = new Label();
        lx.Text = "×";
        lx.Font = new Font("Segoe UI", 10f);
        lx.ForeColor = Color.FromArgb(140, 150, 164);
        lx.TextAlign = ContentAlignment.MiddleCenter;
        lx.SetBounds(W - (int)(36 * k), (int)(8 * k), (int)(22 * k), (int)(22 * k));
        lx.Cursor = Cursors.Hand;
        lx.Click += delegate { t.CloseIt(); };
        f.Controls.Add(lx);

        f.Click += delegate { t.OpenPanel(port); };
        lt.Click += delegate { t.OpenPanel(port); };
        lb.Click += delegate { t.OpenPanel(port); };
        lh.Click += delegate { t.OpenPanel(port); };

        Round(f, (int)(14 * k));
        System.Windows.Forms.Timer tm = new System.Windows.Forms.Timer();
        tm.Interval = 10000;
        tm.Tick += delegate { tm.Stop(); t.CloseIt(); };
        tm.Start();

        f.Show();
        Cur = t;
    }

    void OpenPanel(int port)
    {
        try { Process.Start("http://127.0.0.1:" + port + "/"); } catch { }
        CloseIt();
    }

    public void CloseIt()
    {
        try { F.Close(); } catch { }
        if (Cur == this) Cur = null;
    }

    static void Round(Form f, int r)
    {
        GraphicsPath p = new GraphicsPath();
        p.AddArc(0, 0, r, r, 180, 90);
        p.AddArc(f.Width - r, 0, r, r, 270, 90);
        p.AddArc(f.Width - r, f.Height - r, r, r, 0, 90);
        p.AddArc(0, f.Height - r, r, r, 90, 90);
        p.CloseFigure();
        f.Region = new Region(p);
    }
}

static class Program
{
    static Engine E;
    static TrayApp Tray;
    static Mutex Mtx; // 常驻引用：否则句柄被回收，单实例会失效

    [STAThread]
    static void Main(string[] args)
    {
        Console.OutputEncoding = Encoding.UTF8;
        string root = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        E = new Engine(); Engine.I = E;
        E.Init(root);

        int port = 8765, interval = 3, idle = -1;
        bool noBrowser = false, report = false, selfTest = false, cleanIdle = false, testBalloon = false, showVer = false, openSettings = false;
        for (int i = 0; i < args.Length; i++)
        {
            string a = args[i].ToLower();
            if (a == "-port" && i + 1 < args.Length) port = int.Parse(args[++i]);
            else if (a == "-interval" && i + 1 < args.Length) interval = Math.Max(2, int.Parse(args[++i]));
            else if (a == "-idleminutes" && i + 1 < args.Length) idle = int.Parse(args[++i]);
            else if (a == "-nobrowser") noBrowser = true;
            else if (a == "-report") report = true;
            else if (a == "-selftest") selfTest = true;
            else if (a == "-cleanidle") cleanIdle = true;
            else if (a == "-testballoon") testBalloon = true;
            else if (a == "-settings") openSettings = true;
            else if (a == "-version" || a == "--version") showVer = true;
        }
        E.Interval = interval;
        E.Port = port;
        if (idle > 0) E.Cfg.IdleMinutes = idle;

        if (showVer)
        {
            Console.WriteLine("AI 进程监控台 v" + Engine.Ver + "  (AI Tool Monitor)");
            Console.WriteLine("单文件版 · Windows 10/11 · 本地运行，不联网");
            return;
        }

        if (report)
        {
            HideConsole(false);
            E.Report(Console.Out);
            return;
        }
        if (selfTest)
        {
            HideConsole(false);
            Console.WriteLine("AI 进程监控台 v" + Engine.Ver + " · 自检（单 exe）");
            Console.WriteLine(new string('-', 62));
            Environment.ExitCode = E.SelfTest(Console.Out);
            return;
        }
        if (cleanIdle)
        {
            HideConsole(false);
            E.Report(Console.Out);
            List<int> targets = new List<int>();
            foreach (Group g in E.Rows) if (g.CanClean) foreach (int p in g.Pids) targets.Add(p);
            if (targets.Count == 0) { Console.WriteLine("没有达到阈值的空闲应用。"); return; }
            Console.WriteLine("准备结束 " + targets.Count + " 个空闲进程，确认？(y/N)");
            string ans = Console.ReadLine();
            if (ans == null || ans.Trim().ToLower() != "y") { Console.WriteLine("已取消。"); return; }
            foreach (int pid in targets) Console.WriteLine(E.Kill(pid));
            return;
        }

        HideConsole(true);
        bool created = true;
        try { Mtx = new Mutex(false, "Local\\AIMonitorPanel_v4", out created); }
        catch { created = true; }
        if (!created)
        {
            int oldPort = 0;
            try { if (File.Exists(E.PortFile)) oldPort = int.Parse(File.ReadAllText(E.PortFile).Trim()); } catch { }
            int okPort = 0;
            int[] tries = { oldPort, 8765, 8766, 8767 };
            foreach (int pp in tries)
            {
                if (pp <= 0) continue;
                if (HttpGetPing(pp)) { okPort = pp; break; }
            }
            string url = "http://127.0.0.1:" + (okPort > 0 ? okPort : port) + "/";
            Console.WriteLine("已有面板在运行，直接打开：" + url);
            if (!noBrowser) try { Process.Start(url); } catch { }
            return;
        }
        int actual = HttpServer.Start(E, port);
        if (actual <= 0)
        {
            MessageBox.Show("无法监听本地端口（8765 起的 30 个端口都被占用）", "AI 进程监控台");
            return;
        }
        E.Port = actual;
        try { File.WriteAllText(E.PortFile, actual.ToString(), new UTF8Encoding(false)); } catch { }
        E.LogLine("面板启动 port=" + actual + "（单 exe）");

        E.Collect();
        Thread worker = new Thread(new ThreadStart(delegate
        {
            while (true)
            {
                Thread.Sleep(E.Interval * 1000);
                try { E.Collect(); } catch { }
            }
        }));
        worker.IsBackground = true;
        worker.Start();

        Tray = new TrayApp();
        Tray.Build(E, actual);
        E.LogLine("提醒渠道=" + (TrayApp.BalloonsEnabled() ? "系统托盘气泡" : "自绘卡片（系统气泡已被关闭）"));

        if (E.FirstRun && !testBalloon)
            Tray.Note(E, "装好了，已经在托盘常驻",
                "面板已经打开。想省内存：右键托盘图标 → 一键释放；以后有应用空转、且确认能关时会提醒你。",
                ToolTipIcon.Info);

        if (testBalloon)
        {
            string t1 = E.NotifyTitle.Length > 0 ? E.NotifyTitle : "有 1 个应用在空转，能省 ≈ 1.5 GB";
            string t2 = E.NotifyBody.Length > 0 ? E.NotifyBody : "豆包 已经 ≈16 分钟没动静，还占着 1.5 GB。点这里打开面板，可以一键释放。";
            Tray.Note(E, t1, t2, ToolTipIcon.Warning);
            E.LogLine("气泡测试：" + t1 + " / " + t2);
            noBrowser = true;
        }

        if (openSettings) Tray.OpenSettings();

        string url2 = "http://127.0.0.1:" + actual + "/";
        if (!noBrowser) try { Process.Start(url2); } catch { }
        Application.Run();
        try { HttpServer.Stop(); } catch { }
    }

    static bool HttpGetPing(int port)
    {
        try
        {
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:" + port + "/ping");
            req.Timeout = 1000;
            using (HttpWebResponse r = (HttpWebResponse)req.GetResponse())
                return r.StatusCode == HttpStatusCode.OK;
        }
        catch { return false; }
    }

    static void HideConsole(bool hide)
    {
        try
        {
            IntPtr h = Native.GetConsoleWindow();
            if (h != IntPtr.Zero) Native.ShowWindow(h, hide ? 0 : 5);
        }
        catch { }
    }
}

// 托盘「设置…」窗口：给人看的界面，不用去改 config.json
class SettingsForm : Form
{
    Engine E;
    float K = 1f;
    NumericUpDown NudIdle, NudRam;
    CheckBox ChkNotify;
    CheckedListBox Lst;
    Label LblStat;
    int RecMB;

    class IgnItem
    {
        public string Key, Text;
        public IgnItem(string k, string t) { Key = k; Text = t; }
        public override string ToString() { return Text; }
    }

    public SettingsForm(Engine e)
    {
        E = e;
        Text = "AI 进程监控台 · 设置";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false; MinimizeBox = false;
        ShowInTaskbar = true;
        StartPosition = FormStartPosition.CenterScreen;
        AutoScaleMode = AutoScaleMode.None;   // 坐标自己按 DPI 缩放，避免二次放大
        BackColor = Color.FromArgb(246, 248, 251);
        Font = new Font("Microsoft YaHei UI", 9f);
        try { using (Graphics g = CreateGraphics()) { K = g.DpiX / 96f; } } catch { K = 1f; }
        if (K < 1f) K = 1f;
        ClientSize = new Size(R(556), R(612));

        double total = Engine.TotalRamMB();
        RecMB = total >= 32000 ? 400 : (total >= 16000 ? 300 : 250);

        Build(total);
        LoadValues();
    }

    int R(int v) { return (int)(v * K); }

    Label Lbl(string text, int x, int y, int w, int h, float size, bool bold, Color c)
    {
        Label l = new Label();
        l.Text = text;
        l.Font = new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular);
        l.ForeColor = c;
        l.AutoSize = false;
        l.TextAlign = ContentAlignment.MiddleLeft;
        l.SetBounds(R(x), R(y), R(w), R(h));
        Controls.Add(l);
        return l;
    }

    void Build(double totalGB)
    {
        Color dark = Color.FromArgb(27, 36, 48);
        Color grey = Color.FromArgb(122, 134, 148);
        Color green = Color.FromArgb(38, 130, 96);

        Lbl("设置", 22, 14, 300, 30, 15f, true, dark);
        Lbl("改完点「保存」就生效，不用重启程序。", 22, 46, 380, 20, 8.75f, false, grey);

        Lbl("判定规则", 22, 82, 200, 20, 9.5f, true, green);

        Lbl("多久没动静，算「空转」", 22, 110, 236, 24, 9.5f, false, dark);
        NudIdle = new NumericUpDown();
        NudIdle.Minimum = 1; NudIdle.Maximum = 180; NudIdle.Increment = 1;
        NudIdle.SetBounds(R(262), R(108), R(84), R(26));
        NudIdle.Font = new Font("Microsoft YaHei UI", 9f);
        Controls.Add(NudIdle);
        Lbl("分钟", 354, 110, 40, 24, 9.5f, false, dark);
        Lbl("默认 15 分钟。调到 10 以下更容易提醒，也更容易误报。", 22, 140, 512, 18, 8.25f, false, grey);

        Lbl("小于这个内存的程序，不显示", 22, 168, 236, 24, 9.5f, false, dark);
        NudRam = new NumericUpDown();
        NudRam.Minimum = 30; NudRam.Maximum = 5000; NudRam.Increment = 10;
        NudRam.SetBounds(R(262), R(166), R(86), R(26));
        NudRam.Font = new Font("Microsoft YaHei UI", 9f);
        Controls.Add(NudRam);
        Lbl("MB", 352, 168, 28, 24, 9.5f, false, dark);
        Button rec = new Button();
        rec.Text = "用推荐值 " + RecMB + " MB";
        rec.FlatStyle = FlatStyle.Flat;
        rec.FlatAppearance.BorderColor = Color.FromArgb(206, 214, 224);
        rec.BackColor = Color.White;
        rec.ForeColor = Color.FromArgb(52, 66, 82);
        rec.Font = new Font("Microsoft YaHei UI", 8.5f);
        rec.SetBounds(R(378), R(161), R(156), R(28));
        rec.Click += delegate { NudRam.Value = RecMB; };
        Controls.Add(rec);
        string ram = totalGB >= 1024 ? ((int)(totalGB / 1024)) + " GB" : ((int)totalGB) + " MB";
        Lbl("推荐值按本机内存算（这台机器 " + ram + " → " + RecMB + " MB）。调大只显示大程序，调小会更啰嗦。",
            22, 198, 512, 18, 8.25f, false, grey);

        Lbl("不监控的应用", 22, 230, 200, 20, 9.5f, true, green);
        Lbl("勾上的程序：不进列表、不提醒、也不会被一键释放。", 22, 256, 512, 18, 8.25f, false, grey);
        Lst = new CheckedListBox();
        Lst.CheckOnClick = true;
        Lst.IntegralHeight = false;
        Lst.BorderStyle = BorderStyle.FixedSingle;
        Lst.Font = new Font("Microsoft YaHei UI", 9f);
        Lst.BackColor = Color.White;
        Lst.SetBounds(R(22), R(278), R(512), R(150));
        Controls.Add(Lst);

        Lbl("提醒", 22, 442, 200, 20, 9.5f, true, green);
        ChkNotify = new CheckBox();
        ChkNotify.Text = "有空闲程序时，在右下角提醒我";
        ChkNotify.Font = new Font("Microsoft YaHei UI", 9.5f);
        ChkNotify.ForeColor = dark;
        ChkNotify.AutoSize = false;
        ChkNotify.SetBounds(R(22), R(466), R(380), R(26));
        Controls.Add(ChkNotify);
        Lbl("关掉后完全不弹提醒，面板里照样能看到谁在空转。", 22, 494, 512, 18, 8.25f, false, grey);

        LblStat = Lbl("", 22, 528, 360, 22, 8.25f, false, grey);
        Button clr = new Button();
        clr.Text = "清零统计";
        clr.FlatStyle = FlatStyle.Flat;
        clr.FlatAppearance.BorderColor = Color.FromArgb(206, 214, 224);
        clr.BackColor = Color.White;
        clr.ForeColor = Color.FromArgb(52, 66, 82);
        clr.Font = new Font("Microsoft YaHei UI", 8.5f);
        clr.SetBounds(R(400), R(524), R(134), R(28));
        clr.Click += delegate
        {
            if (MessageBox.Show("清零后累计统计从今天重新开始，历史数字不保留。继续？", "清零统计",
                MessageBoxButtons.OKCancel, MessageBoxIcon.Question) == DialogResult.OK)
            {
                E.ResetFreed();
                RefreshStat();
            }
        };
        Controls.Add(clr);

        Button adv = new Button();
        adv.Text = "高级：直接编辑 config.json";
        adv.FlatStyle = FlatStyle.Flat;
        adv.FlatAppearance.BorderSize = 0;
        adv.BackColor = Color.FromArgb(246, 248, 251);
        adv.ForeColor = Color.FromArgb(120, 134, 150);
        adv.Font = new Font("Microsoft YaHei UI", 8.25f);
        adv.TextAlign = ContentAlignment.MiddleLeft;
        adv.SetBounds(R(18), R(560), R(240), R(26));
        adv.Click += delegate { try { Process.Start("notepad.exe", E.ConfigPath); } catch { } };
        Controls.Add(adv);

        Button save = new Button();
        save.Text = "保存";
        save.FlatStyle = FlatStyle.Flat;
        save.FlatAppearance.BorderSize = 0;
        save.BackColor = Color.FromArgb(47, 143, 99);
        save.ForeColor = Color.White;
        save.Font = new Font("Microsoft YaHei UI", 9.5f, FontStyle.Bold);
        save.SetBounds(R(348), R(558), R(96), R(34));
        save.Click += delegate { Save(); };
        Controls.Add(save);
        AcceptButton = save;

        Button cancel = new Button();
        cancel.Text = "取消";
        cancel.FlatStyle = FlatStyle.Flat;
        cancel.FlatAppearance.BorderColor = Color.FromArgb(206, 214, 224);
        cancel.BackColor = Color.White;
        cancel.ForeColor = Color.FromArgb(52, 66, 82);
        cancel.Font = new Font("Microsoft YaHei UI", 9.5f);
        cancel.SetBounds(R(452), R(558), R(82), R(34));
        cancel.Click += delegate { Close(); };
        Controls.Add(cancel);
        CancelButton = cancel;

        Button reset = new Button();
        reset.Text = "恢复默认";
        reset.FlatStyle = FlatStyle.Flat;
        reset.FlatAppearance.BorderSize = 0;
        reset.BackColor = Color.FromArgb(246, 248, 251);
        reset.ForeColor = Color.FromArgb(120, 134, 150);
        reset.Font = new Font("Microsoft YaHei UI", 8.25f);
        reset.SetBounds(R(240), R(560), R(90), R(26));
        reset.Click += delegate
        {
            NudIdle.Value = 15;
            NudRam.Value = RecMB;
            ChkNotify.Checked = true;
            for (int i = 0; i < Lst.Items.Count; i++) Lst.SetItemChecked(i, false);
        };
        Controls.Add(reset);
    }

    void LoadValues()
    {
        NudIdle.Value = Math.Max(NudIdle.Minimum, Math.Min(NudIdle.Maximum, E.Cfg.IdleMinutes));
        NudRam.Value = Math.Max(NudRam.Minimum, Math.Min(NudRam.Maximum, E.Cfg.MinRamMB));
        ChkNotify.Checked = E.Cfg.Notify;

        try { E.Collect(); } catch { }

        Lst.Items.Clear();
        List<string> shown = new List<string>();
        foreach (Group g in E.Rows)
        {
            string key = (g.Key ?? "").Trim().ToLower();
            if (key.Length == 0 || shown.Contains(key)) continue;
            // 系统进程（dwm/explorer 之类）默认不进列表，除非用户以前手动忽略过
            if (g.Tier == "protected" && !E.Cfg.Ignore.Contains(key)) continue;
            shown.Add(key);
            string text = g.Label + "  ·  " + key + (g.Count > 1 ? "  ·  " + g.Count + " 个进程" : "");
            Lst.Items.Add(new IgnItem(key, text), E.Cfg.Ignore.Contains(key));
        }
        foreach (string kk in E.Cfg.Ignore)
        {
            string t = (kk ?? "").Trim().ToLower();
            if (t.Length == 0 || shown.Contains(t)) continue;
            shown.Add(t);
            Lst.Items.Add(new IgnItem(t, t + "  ·  已忽略（本次未出现在列表）"), true);
        }
        RefreshStat();
        try
        {
            StringBuilder dbg = new StringBuilder();
            for (int i = 0; i < Lst.Items.Count; i++)
            {
                IgnItem it = Lst.Items[i] as IgnItem;
                dbg.Append(Lst.GetItemChecked(i) ? "[x]" : "[ ]").Append(it != null ? it.Key : "?").Append(" ");
            }
            E.LogLine("设置窗口：ignore=" + string.Join(",", E.Cfg.Ignore.ToArray()) + " | " + dbg);
        }
        catch { }
    }

    void RefreshStat()
    {
        if (E.Cfg.FreedCount <= 0)
            LblStat.Text = "还没有释放记录（从 " + E.Cfg.FreedSince + " 开始统计）";
        else
            LblStat.Text = "已累计释放 " + E.Cfg.FreedCount + " 次 · 内存 " + Engine.FmtSize(E.Cfg.FreedRam)
                         + " · 显存 " + Engine.FmtSize(E.Cfg.FreedVram) + "（自 " + E.Cfg.FreedSince + " 起）";
    }

    void Save()
    {
        int idle = (int)NudIdle.Value;
        int ram = (int)NudRam.Value;
        List<string> ign = new List<string>();
        foreach (object o in Lst.CheckedItems)
        {
            IgnItem it = o as IgnItem;
            if (it != null) ign.Add(it.Key);
        }
        E.ApplySettings(idle, ram, ChkNotify.Checked, ign);
        bool nt = ChkNotify.Checked;
        Close();
        try
        {
            Toast.Show("设置已保存", "空闲阈值 " + idle + " 分钟 · 最小展示 " + ram + " MB · 忽略 "
                       + ign.Count + " 项 · 提醒" + (nt ? "开" : "关"), E.Port);
        }
        catch { }
    }
}