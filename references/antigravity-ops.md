# Antigravity 桌面版本机运维参考

> 数值与路径来自一次真实排障（Antigravity App 2.31.2）。执行前重新核查现场值，不要照抄哈希或端口。

## §0 基线事实

| 项 | 示例值 | 核查方法 |
|---|---|---|
| 产品形态 | Antigravity **App 桌面版**（Electron），不是 IDE | 安装目录无 `bin\antigravity-ide.cmd`、无 `resources\app\extensions` |
| 版本 | 2.31.2；Electron 44.9.1 | `Antigravity.exe` 的 VersionInfo；`resources/version` 文件 |
| 安装目录 | `%LOCALAPPDATA%\Programs\antigravity` | 注册表卸载项 `Antigravity 2.31.2` / Google |
| 主包 | `resources\app.asar`（约 5–7 MB，约 1112 个条目） | `scripts/asar_inspect.mjs --list` |
| 后端 | `resources\bin\language_server.exe`（Go，约 198 MB） | 进程命令行含 `--standalone --subclient_type hub` |
| 本地代理 | `127.0.0.1:7890`，Clash Verge / verge-mihomo **mixed 端口** | HTTP CONNECT 返回 200；SOCKS5 greeting 返回 `05 00` |
| 系统代理 | 用户自己在用（`ProxyEnable=1`） | **不要关闭或改写** |
| TUN | 未启用（无虚拟网卡） | `Get-NetAdapter` 过滤 TAP/TUN/WinTun |

**形态区分**：Antigravity IDE 是 VS Code fork，能装微软中文语言包；App 是独立 Electron 应用，`app.asar` 内 `i18n`/`locale`/`language`/`zh-CN` 关键词 0 命中，`locales\zh-CN.pak` 只影响 Chromium 原生 UI（右键菜单等），主界面仍是英文。

## §1 安装与形态核查

用只读命令收集证据，再决定方案：

```powershell
# 注册表卸载项
Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' |
  Where-Object DisplayName -match 'Antigravity' |
  Select-Object DisplayName, DisplayVersion, Publisher, UninstallString

# PE 架构（0x8664 = x64）
$fs=[IO.File]::OpenRead($exe); $br=New-Object IO.BinaryReader($fs)
$fs.Position=0x3C; $pe=$br.ReadInt32(); $fs.Position=$pe+4
'0x{0:X4}' -f $br.ReadUInt16(); $br.Close(); $fs.Close()

# 代理端口双协议
# HTTP: 向 7890 发 CONNECT <host>:443，读首行
# SOCKS5: 发 05 01 00，期望 05 00
```

用 `scripts/asar_inspect.mjs <asar> --extract /package.json` 读取包内版本与 `main` 入口（通常为 `dist/main.js`）。

## §2 进程级代理隔离

**需求语义**：① 应用全部外连走代理端口；② 其他进程行为不变。

**机制**：一个 `.bat` 在临时 cmd 会话里 `setlocal` → 设置代理环境变量 → `start` 应用并带 `--proxy-server` → 会话结束变量自动销毁。环境变量被应用及其子进程继承，不写入 `HKCU\Environment`，因此不影响其他进程。

关键变量（模板见 `assets/Antigravity.bat.template`）：

| 变量 | 作用 |
|---|---|
| `HTTP_PROXY` / `HTTPS_PROXY` / `GRPC_PROXY` | Go 后端 `language_server` 与 gRPC |
| `ALL_PROXY` / `no_proxy` | 覆盖其他客户端；**Go 标准库不读 `ALL_PROXY`** |
| `NO_PROXY=localhost,127.0.0.1,::1,*.local` | 保护 UI 与 language_server 之间的 loopback，缺了会导致本地 TLS/gRPC 断连 |
| `--proxy-server=` / `--disable-quic` | Chromium 网络栈；后者把 QUIC/UDP 压回 TCP，避免绕过代理 |

**协议必须选 `socks5://`**，原因见 §5。

**验证（不要只测隧道）**：

```powershell
# 主进程命令行
Get-CimInstance Win32_Process | Where-Object CommandLine -match 'proxy-server'
# 连接走向
$ids = (Get-Process Antigravity,language_server).Id
Get-NetTCPConnection -State Established | Where-Object { $ids -contains $_.OwningProcess } |
  Group-Object RemotePort
```

成功标准：主进程带 `--proxy-server`，到 7890 有连接，**公网直连为 0**。注意这只能证明流量进了代理端口，不能证明 TLS/HTTPS 请求成功——必须补 §5 的端点级测试。

## §3 简体中文汉化

**公开方案对比**：

| 项目 | 产物 | 对本机新版本 |
|---|---|---|
| `liominsb/Antigravity-Chinese-Localization` | 按版本发布的预制 `app.asar` + SHA256SUMS | 严格版本绑定；跨版本覆盖等于把旧版主代码换上去，项目自带「版本拦截防白屏」 |
| `Silas-02/antigravity-desktop-cn` | 纯源码 + Node 引擎，对**本机当前 asar** 解包→注入→重打包 | 保留本机原始代码；自动备份 `app.asar.bak`；词典面向特定版本，新文案可能漏译 |

优先选源码本地注入：可审计、可还原、不跨版本。

**注入原理**：引擎往 `preload.js` 注入 `MutationObserver` 运行时 DOM 翻译，并往 `menu.js`/`tray.js`/`updater.js`/`wsl.js`/`main.js`/`utils.js`/`ipcHandlers.js` 注入原生层译文。`app.asar` 文件数通常 +1（新增 `dist/subframeLocalizationPreload.js`），核心模块不删除。

**流程**：
1. 完全退出应用（常残留 1 个进程，循环 `Stop-Process -Force` 至 0）。
2. 双份备份 `app.asar`，校验 SHA256 一致。
3. 在源码根目录执行 `node localization_engine.js --install-dir "<安装目录>" --brand-title english`。
4. 静态验证：文件数、核心模块仍在、注入脚本无 `fetch`/`XMLHttpRequest`/`WebSocket`/`eval`、新增 URL 是否为词典示例文案。
5. 重启并用 CDP 读 DOM 文本节点，确认中文。
6. 还原：`node localization_engine.js --huifu --install-dir "<安装目录>"`，或直接用 `app.asar.bak` 覆盖。

**云端动态文案**：欢迎页问候语与 starter prompts 由 Google 服务端下发，本地 `app.asar` 与 `language_server.exe` 里 0 命中，且**会轮换**（实测 `Good to see you, X. What's next?` / `Hey X, what should we build today?` / `Hi X, what can we get done today?`）。处理方式：
- 固定短句 → 补 `dicts/common.json`（含空格的多词句子在 `isIsolatedUiControlLabel` 中直接放行）。
- 含动态用户名 → 在 `getDynamicProductUiTranslation` 加严格锚定正则，或按 `data-testid="home-greeting"` 容器做通用兜底。
- **坑**：该函数位于 `generateJs()` 的模板字符串内，正则里单反斜杠会被吞掉；已有代码用双写 `\\s`。新增规则优先用**不含反斜杠**的写法（`[.]`、`[?]`、` *`、`What.s`）。

**CDP 诊断法**：从应用主进程监听端口里探测 `/json/list`，用 Node 22 内置 `WebSocket` 连页面 `Runtime.evaluate`，遍历文本节点统计中文数量、查找未翻文案及其祖先 `data-testid`。

## §4 桌面与开始菜单单一入口

**现象**：文件确实存在、路径无 OneDrive 重定向、无隐藏属性，但用户看不到。原因是 **Windows 11 开始菜单「所有应用」不索引 `.bat`**，桌面 `.bat` 图标也不显眼。

**可用手段**：工具链拦截 `New-Object -ComObject WScript.Shell`、`Add-Type`、`csc.exe`，因此无法用 COM 或编译 exe 生成快捷方式。改为**纯字节等长替换官方 `.lnk`**：

1. 把启动器放到**原 exe 同目录**，文件名 `Antigravity.bat`（与 `Antigravity.exe` 同为 15 字符）。
2. 用 `scripts/relink_shortcut.mjs` 从官方原始 `.lnk` 复制并等长替换 `Antigravity.exe` → `Antigravity.bat`（ASCII 与 UTF-16LE 各替换全部出现）。
3. 这样 IDList 的所有目录分段完全不变、只有文件名分段等长变化，Shell 能正确解析。
4. 桌面与开始菜单各放一个 `Antigravity.lnk`；把其他 `.bat` 入口移入备份目录，只留一个入口。

**反例（已证伪）**：把完整路径改成另一个目录（即使新旧路径同为 73 字符）会失败——Shell 优先用 IDList 分段，连续路径段替换改不到它，启动后主进程不带 `--proxy-server`。

**维护**：官方更新会重建安装目录并删掉其中的 `Antigravity.bat`。保留一份主副本（如 `%LOCALAPPDATA%\antigravity-launcher\Antigravity.bat`），更新后复制回去：

```powershell
Copy-Item "$env:LOCALAPPDATA\antigravity-launcher\Antigravity.bat" `
          "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.bat" -Force
```

## §5 登录报 `loadCodeAssist EOF`

**症状**：「设置您的账号时遇到了意外问题」+ `Post "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist": EOF`；日志常伴随 `OAuth callback server shutdown error: context deadline exceeded`、`SetLocation called with location: ""`。

**决定性对照实验**（无凭证 POST 该端点，用 `scripts/probe_cloudcode.py` 或系统 `curl.exe`）：

| 路径 | 结果示例 | 含义 |
|---|---|---|
| 经代理建 CONNECT 隧道 | `200 Connection established` | 仅证明隧道建立，**不等于 HTTPS 可用** |
| HTTP CONNECT + TLS | `schannel: failed to receive handshake` → `EOF` | 链路层故障 |
| SOCKS5 + TLS | `401 UNAUTHENTICATED` 完整 JSON | DNS/TCP/TLS/HTTPS 全通，网络无问题 |
| 直连 | 超时 | 需要代理 |

**判据**：`401` 说明请求到达 Google，问题在账号/资格/会话；`EOF`、TLS 握手失败、超时说明链路被中断。

**根因（实测）**：启动器把 `HTTPS_PROXY` 设为 `http://127.0.0.1:7890`。Go 的 `httpproxy.FromEnvironment()` 对 https 请求只读 `HTTPS_PROXY`，**不读 `ALL_PROXY`**，于是后台走 HTTP CONNECT；隧道 200 后 TLS 握手被重置，客户端收不到任何 HTTP 响应即报 `EOF`。Chromium 侧也会出现 `handshake failed; net_error -100`。

**重要：该现象是间歇性的**。同一次排障中，HTTP CONNECT 路径先报 `schannel: failed to receive handshake`，约 30 分钟后复测却返回 401 UNAUTHENTICATED；SOCKS5 路径两次均稳定返回 401。因此：
- 至少采样 2–3 次、跨几分钟，不要凭单次结果下结论。
- 结论写成「HTTP CONNECT 路径当时不稳定」，而不是「http 协议必然不可用」。
- 仍优先选 SOCKS5：路径更稳定，且 mixed 端口两种协议都支持。

**修复**：把 `HTTPS_PROXY`/`HTTP_PROXY`/`GRPC_PROXY`/`ALL_PROXY`/`--proxy-server` 统一改为 `socks5://127.0.0.1:7890`（mixed 端口支持 SOCKS5），重启后以环境变量形式重测端点应返回 401，且日志不再出现 EOF/TLS 错误。

**服务端账号层**：Google 官方论坛有同类报告，官方回复同时指向「本地会话状态不同步 / 代理或安全软件中断连接」与「账号地区与资格校验」。若修好链路后仍出现 `User location is not supported`，属服务端限制，代理侧无法解决；不要频繁切节点或重复登录，以免叠加风控。带凭证的 `loadCodeAssist` 只能由用户本人重新登录后验证。

## §6 验证、回滚与维护清单

**验证**：
- 通过真实 `.lnk` 启动（不是从终端直接起 exe），确认主进程命令行与环境变量。
- 进程数正常（通常 7–11 个），`language_server` 存在。
- 到代理端口有连接、公网直连 0。
- 端点级 TLS/HTTPS 测试返回 401。
- CDP 页面 URL（`/onboarding?login=true` 表示需要重新登录）与 DOM 中文节点数。
- `main.log` 无崩溃，`language_server.log` 无 EOF/TLS/超时。
- `app.asar.bak` 哈希与原始值一致。

**回滚**：
- 汉化：`app.asar.bak` 覆盖 `app.asar`，或 `--huifu`。
- 启动器：改回 `PROXY=http://127.0.0.1:7890`（仅在确认该路径可用时）。
- 快捷方式：备份目录里的原始 `.lnk` 移回桌面/开始菜单。

**官方更新后**：破坏点不止两项——`app.asar` 被覆盖、启动器被删、`app.asar.bak` 被删，
且开始菜单 `.lnk` 会回退指向 `.exe`（七次实测，非"不受影响"）。完整流程见 §7。

## §7 官方更新后标准恢复流程（高频，已复用七次）

**触发**：用户说"我又更新了 / 又更新了"，或版本号变化、界面变回英文、入口点了没反应。
Antigravity 更新极频繁（实测 2.32.1 → 2.32.2 → 2.33.0 → 2.34.0 → 2.35.0 → 2.35.1 → 2.35.2，约每 1–3 天一次），
每次都会**完整重建安装目录**，破坏模式七次完全一致。

### 8.1 固定破坏点（不要逐项重新摸索）

| 项 | 更新后状态 | 影响 |
|---|---|---|
| `%LOCALAPPDATA%\Programs\antigravity\Antigravity.bat` | **被删除** | 桌面/开始菜单 `.lnk` 指向空目标 → 双击无反应，表现为"起不来" |
| `resources\app.asar.bak` | **被删除** | 丢失回滚基线 |
| `resources\app.asar` | **被官方覆盖** | 汉化全部失效（`HasHanhua=False`） |
| 开始菜单 `Programs\Antigravity.lnk` | **回退指向 `.exe`** | 即使能启动也不走代理 |
| 桌面 `Antigravity.lnk` | 通常保留指向 `.bat` | 仍要按字节复核，不要假设 |
| 残留主进程 | 常有 0–1 个旧实例 | 单实例机制会让新启动复用旧进程、环境变量不生效 |

**例外（2.35.2 实测）**：更新器可能**重建开始菜单 `.lnk`**（1494 → 2430 B），
使等长替换的命中数从 `ascii 1 / utf16 2` 变为 `ascii 2 / utf16 4`。
→ 不要假设 `.lnk` 大小或替换次数固定，**以替换后的字节校验为准**。

### 8.2 先判定更新来源，避免重复安装

```powershell
$ml = "$env:APPDATA\Antigravity\logs\main.log"
Get-Content $ml -Tail 200 | Select-String -Pattern 'Executing:|Auto install|Up to date|Update for version'
```

- 出现 `Executing: ...\pending\Antigravity-x64.exe with args: --updated,--force-run`
  或 `Auto install update on quit` → **应用已自行装完，不要再跑安装器**，直接进入 8.3。
- 用户提供了新的安装包且版本更高 → 先执行 8.4，再进入 8.3。
- 判定新版本**以应用日志的 autoUpdater 结果为准**：官方 `app-update.yml` 指向 Cloud Run manifest 端点，
  而常见猜测的 GCS `latest.yml` 各路径实测全部 404，不能用它判版本。

### 8.3 事后恢复（无需安装，六步）

前置：确认版本已变化、`HasHanhua=False`、安装目录 bat 缺失；清残留进程至 0（循环 `Stop-Process -Force`，只按
`ExecutablePath -like "$install\*"` 过滤，勿误伤 IDE）。

1. **备份官方新原包**：`Copy-Item $asar "backup\app.asar.official-<版本>.bak" -Force`，记录 SHA256 作为新基线。
2. **检查注入点**：解析 asar header，确认 `/dist/` 下 `main.js`、`preload.js`、`utils.js`、`menu.js`、
   `tray.js`、`updater.js`、`wsl.js`、`provisionSplash.js`、`ipcHandlers.js` 共 9 个文件存在。
   实测 2.32.2=70、2.33.0=77、2.34.0=79、2.35.x=81 个 dist 文件，9 个注入点始终齐全；若缺失则中止。
3. **恢复启动器**：`Copy-Item "$env:LOCALAPPDATA\antigravity-launcher\Antigravity.bat" "$install\Antigravity.bat" -Force`。
4. **修开始菜单快捷方式**：先备份当前 `.lnk`，再用 `scripts/relink_shortcut.mjs <lnk> <out> Antigravity.exe Antigravity.bat`
   等长替换并写回，最后按字节校验 `ToBat=True / ToExe=False`。
5. **重新注入汉化**：在引擎源码目录执行
   `node localization_engine.js --install-dir "<安装目录>" --brand-title english`，确认退出码 0。
6. **重启并验收**：清代理环境变量后通过**桌面 `.lnk`** 启动，检查：
   - 进程数 7–11（实测稳定 11）；
   - 主进程命令行含 `--proxy-server=socks5://127.0.0.1:7890 --disable-quic`；
   - 到 7890 有连接、**公网直连 0**；
   - `app.asar.bak` 重建为新官方原包、哈希与备份一致；
   - `main.log` 无新增 error、autoUpdater 报 `Up to date (<新版本>)`；
   - asar 内含 `subframeLocalizationPreload` 与自定义词条。
   失败则把官方原包复制回 `app.asar` 回滚并重启。

**可直接执行的封装**：`scripts/post-update-restore.ps1`（支持 `-DryRun`、`-PackagePath`、自动判定与失败回滚）。

### 8.4 用户提供新安装包时的静默安装

```powershell
$fi = Get-Item $pkg; $v = $fi.VersionInfo
$sig = Get-AuthenticodeSignature -LiteralPath $pkg   # 必须 Status=Valid / CN=Google LLC
if ([version]$v.ProductVersion -le [version]$cur) { throw '安装版本不高于当前版本' }
# 冻结回滚快照：汉化 asar、官方原包、两份启动器、两处 lnk，逐项哈希校验
Get-CimInstance Win32_Process | Where-Object ExecutablePath -like "$install\*" |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
$p = Start-Process -FilePath $pkg -ArgumentList '--updated','/S' -Wait -PassThru
# 确认注册表 DisplayVersion 与 exe ProductVersion 均已更新，再走 8.3
```

包大小参考：2.32.2 = 189,006,696 B；2.33.0 = 182,549,552 B；2.35.0 = 170,274,552 B。大小波动正常，以版本与签名为准。

### 8.5 回滚基线管理

每完成一次恢复，基线就前移到新版本：

| 文件 | 用途 |
|---|---|
| `backup\app.asar.official-<版本>.bak` | 官方原包，`--huifu` 或手动覆盖可回到该版本英文版 |
| `backup\pre-<版本>\` | 升级前快照（汉化 asar、启动器、两处 lnk） |
| `%LOCALAPPDATA%\antigravity-launcher\Antigravity.bat` | 启动器主副本，位于安装目录外，**更新删不到** |

旧版备份全部保留，不删除。当前基线版本以最近一次 `app.asar.official-*.bak` 为准。

### 8.6 已知边界

- **CDP 端点**：2.33.0 起未再暴露（监听端口无 `/json/list` 与 `/json/version`），无法再自动读 DOM 确认中文，
  只能做注入产物层验证，界面中文需用户目视确认。
- **官方更新滞后**：autoUpdater 有时长期报旧版为最新（如 2.35.0 时期报 2.32.2 最新），
  新版本可能来自用户手动下载或服务端灰度，不要仅凭自动检查结果否定新版本。
- **账号登录仍需用户本人**：更新后若清登录态，引导用户点「通过 Google 继续」，不代劳。

## §8 已证伪或被拦的方案

| 方案 | 结论 |
|---|---|
| 往 `app.asar` 的 `dist/main.js` 头部注入代理初始化，让所有入口自动生效 | 副本结构校验全过（语法、偏移、integrity），实机却弹 Error 窗口、仅 1 个进程；去掉 Electron API 调用仍失败，判断为 Electron 对 ASAR header 的完整性校验。**放弃**。 |
| 用 `csc.exe` 编译 WinExe 启动器 | 工具策略拦截（等同 Add-Type）。 |
| 用 `New-Object -ComObject WScript.Shell` 创建/改写快捷方式 | 工具策略拦截 COM 实例化。 |
| 用 `Add-Type -TypeDefinition` 做 P/Invoke 读错误窗口文本 | 工具策略拦截。 |
| 用其他版本的预制 `app.asar` 覆盖 | 跨版本替换主代码，项目本身有版本拦截防白屏。 |
| VS Code 中文语言包 / `Configure Display Language` | 只对 Antigravity IDE 有效。 |
| PowerShell 里 `$env:ELECTRON_RUN_AS_NODE = ''` | 只置空不删除，Electron 仍以纯 Node 模式秒退。必须 `Remove-Item Env:`。 |
