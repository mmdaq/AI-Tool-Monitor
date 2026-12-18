# AI-Tool-Monitor / AI 进程监控台

一款面向 AI 从业者的本地进程监控与释放工具，单 exe，无需安装，所有数据仅在本机处理，不联网、不上传。

它告诉你“现在谁在偷偷占内存和显存、关了会不会出事”，并帮你一键关掉那些白占用资源的 AI 工具进程（ComfyUI、Ollama、LM Studio、SD WebUI、vLLM、llama.cpp 等）。

## 主要特性

| 特性 | 说明 |
|------|------|
| **人话界面** | 不需要懂 PID、句柄、工作集，每一行都写了中文理由 |
| **四维实时监控** | GPU 利用率、显存、CPU、系统内存，带最近 40 次采集走势曲线 |
| **按应用分组** | 同一应用的多个进程合并为一行，可展开查看子进程 |
| **三档安全保护** | 受保护（系统进程，永不关）/ 谨慎（浏览器、Office 等，需你确认）/ 安全（AI 工具，空闲才建议清理） |
| **一键释放** | 只结束“建议清理”的批次，受保护和正在跑任务的一律不动 |
| **托盘常驻** | 后台静默运行，空闲超阈值弹气泡提醒，支持“免打扰”（离开电脑 3 分钟后不弹） |
| **极轻资源** | 单次采集 ≈65 ms，自身 ≈3% 单核 CPU、≈63 MB 内存 |
| **单实例** | 同一时间只有一个面板运行，端口被占用自动找下一个 |
| **累计统计** | 记录累计释放次数与内存/显存，写入 config.json，重启不丢 |
| **可自定义规则** | rules.json 定义哪些进程算 AI 工具、哪些绝对不能关、显示名如何命名 |
| **命令行支持** | 支持 -Report、-CleanIdle、-SelfTest、-Port、-Interval 等参数 |

## 一分钟上手

1. **下载**：从 [Releases](https://github.com/mmdaq/AI-Tool-Monitor/releases) 获取最新版压缩包，解压到任意文件夹。
2. **首次运行**：双击 `AI-Monitor.exe`。如果是从压缩包解压，Windows 可能提示来源未知，右键文件 → 属性 → 勾选“解除锁定”后再运行。
3. **打开面板**：右下角托盘出现绿色圆点图标后，面板网页会自动打开（本机地址，默认端口 8765，被占用则自动顺延，实际端口见 `panel-port.txt`）。
4. **开机自启**：右键托盘图标 → 勾选「开机自启」，或双击 `开机自启-安装.bat`。

平时无需管它，有应用空转超过阈值（默认 15 分钟）且可安全关闭时，托盘会弹出提醒。

## 界面怎么看

**顶部结论条**（最重要）：
- 🟢 绿：有明确可关的，写着“可一键释放 N 个，合计 ≈ X GB”
- 🟡 黄：没有能直接关的，但有闲置应用，写着“N 个应用闲着，合计 X GB”
- 🔘 灰：一切正常

**四张卡**：GPU 利用率 / 显存 / CPU / 系统内存，右上角是真实数值，曲线是走势。

**表格**（按应用分组）：
- 应用：合并同一应用的多个进程，括号内为进程数
- 状态：运行中 / 工作中 / 空闲 / 系统（受保护）
- 调用来源：谁在派活（网页界面 / 外部脚本客户端 ID）
- 内存 / 显卡内存：占用量
- 建议：建议清理 / 占显存·可考虑关 / 占内存·可考虑关 / 疑似空闲·请确认 / 正在用·保留 / 受保护·别动
- 操作：忽略 / 结束

## 它凭什么说“可以关”

三档保护，先分级再看空闲：

| 档 | 例子 | 能不能关 |
|----|------|----------|
| 受保护 | dwm、explorer、svchost、lsass、MsMpEng、nvcontainer 等 | 永远不给关，按钮置灰 |
| 谨慎 | 浏览器、Office、微信/QQ、编辑器、PowerShell 等 | 只提示“可考虑关”，由你决定 |
| 安全 | ComfyUI、Ollama、llama.cpp、LM Studio、SD WebUI、vLLM | 空闲够久才给“建议清理” |

**空闲判定**（三个条件同时满足）：
1. 接口确认没在干活（ComfyUI 查 `/queue`，Ollama 查 `/api/ps`，LM Studio 查 `/slots` 等）
2. 没有活动迹象（GPU 利用率 < 3% 且 CPU < 5%）
3. 持续时间 ≥ 阈值（默认 15 分钟，可在面板设置中调整）

接口未响应时，绝不会冒充“建议清理”，只会降级为“疑似空闲·请确认”并写明理由。

## 快速入门（命令行）

```powershell
# 默认：托盘常驻 + 打开面板
AI-Monitor.exe

# 托盘常驻，不自动打开浏览器
AI-Monitor.exe -NoBrowser

# 指定端口
AI-Monitor.exe -Port 8799

# 采集间隔秒（最小 2）
AI-Monitor.exe -Interval 3

# 空闲阈值（分钟）
AI-Monitor.exe -IdleMinutes 10

# 打印一次控制台报表后退出
AI-Monitor.exe -Report

# 列出可清理项，询问 y/N 后结束
AI-Monitor.exe -CleanIdle

# 15 项环境自检
AI-Monitor.exe -SelfTest

# 立即弹一次提醒（验证提醒渠道）
AI-Monitor.exe -TestBalloon
```

## 配置文件

### config.json
```json
{
  "idleMinutes": 15,
  "minRamMB": 300,
  "ignore": ["dwm", "explorer"],
  "notify": true,
  "freed": { "count": 0, "ramMB": 0, "vramMB": 0, "since": "2026-11-26" }
}
```
面板里改阈值、点“忽略”都会立即写回，无需重启。

### rules.json
程序“认人”的判断（哪些算 AI 工具、哪些绝对不能关、哪些是你常用程序、显示成什么中文名）都从 `rules.json` 读取，不写死在代码里。首次运行自动生成，改完保存后**重启程序生效**。

自定义示例（让程序认识你自己的推理服务）：
```json
{ "tag": "我的服务", "defaultPort": 9000, "process": ["myserver"], "pathContains": [], "portAny": [9000], "needPathOrPort": false }
```

`rules.json` 写坏了程序不会崩溃，会自动回退到内置默认表。

## 文件清单

| 文件 | 说明 |
|------|------|
| `AI-Monitor.exe` | 主程序（单文件，推荐） |
| `dashboard.html` | 面板界面（exe 已内嵌，外部这份可自行修改） |
| `rules.json` | 规则表：AI 工具识别、保护名单、谨慎名单、显示名 |
| `config.json` | 配置 + 累计释放统计 |
| `monitor-log.txt` | 操作日志（谁被结束了、释放了多少） |
| `panel-port.txt` | 当前实际端口 |
| `src/AI-Monitor.cs` | C# 主程序源码 |
| `src/HttpServer.cs` | 本地面板 HTTP 服务源码 |
| `build.ps1` / `重新编译.bat` | 编译脚本 |
| `AI-Monitor.ps1` | Step 3 PowerShell 版（保留作回退） |
| `启动监控面板.bat` 等 | 双击入口脚本（优先走 exe） |

## 重新编译（可选）

本机使用 Windows 自带的 csc（.NET Framework 4.x），无需额外安装 SDK：

```powershell
powershell -NoProfile -File build.ps1
# 或双击
重新编译.bat
```

源码在 `src/AI-Monitor.cs`（主程序）和 `src/HttpServer.cs`（面板服务）。目标机需要 .NET Framework 4.x（Win10/11 自带）。

## 常见问题

**Q：为什么 GPU 卡片是空的 / 不可用？**  
只有系统找不到 `nvidia-smi.exe` 时才会这样（非 N 卡或驱动未带该工具）。其它功能不受影响。

**Q：“疑似空闲·请确认”能不能关？**  
说明接口没问到（端口改了或服务未响应），建议你自己判断，宁可不动。

**Q：关了会影响下次使用吗？**  
不会。安全档应用（ComfyUI、Ollama 等）关掉只是退出后台，模型文件不丢，下次照常打开。

**Q：安全吗？**  
面板只监听 `127.0.0.1`，修改设置/结束进程需带一次性口令且为 POST 请求，外部网页请求会被 Origin 校验拦截。受保护进程在接口层也会被拒绝。

## 项目结构

```
AI-Tool-Monitor/
├── AI-Monitor.exe              # 主程序
├── dashboard.html              # 面板界面
├── rules.json                  # 规则表
├── config.json                 # 配置与累计统计
├── monitor-log.txt             # 操作日志
├── panel-port.txt              # 实际端口
├── README-使用说明.md          # 详细使用说明（中文）
├── build.ps1                   # PowerShell 编译脚本
├── 重新编译.bat                 # 一键编译
├── 启动监控面板.bat             # 启动入口
├── 开机自启-安装.bat            # 开机自启安装
├── 开机自启-取消.bat            # 取消开机自启
├── 看一眼控制台报表.bat         # 控制台报表
├── 一键清理空闲工具.bat         # 一键清理
├── 预览截图-*.png              # 界面截图
├── src/
│   ├── AI-Monitor.cs            # 主程序源码
│   └── HttpServer.cs            # 面板服务源码
├── tools/
│   ├── fit-long.ps1
│   ├── gen-icon.ps1
│   └── gen-promo.ps1
├── packaging/                  # 打包相关
├── release/                    # 发布交付包
└── promo/                      # 宣传素材
```

## 许可证

本项目仅供个人学习与交流使用，如需商用请联系作者。

---

**GitHub**：https://github.com/mmdaq/AI-Tool-Monitor
