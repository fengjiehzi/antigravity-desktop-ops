---
name: antigravity-desktop-ops
description: 在 Windows 上运维 Google Antigravity 桌面版（Electron App）——进程级代理隔离、简体中文汉化、app.asar 包解析与补丁、桌面与开始菜单单一入口、以及登录报 loadCodeAssist EOF 或白屏启动失败的根因诊断。This skill should be used when a task involves Antigravity 本机安装核查、只让该应用走代理、汉化补丁、app.asar 修改或还原、快捷方式不可见、language_server 连接 Google 超时，或需要区分链路层与服务端账号层故障。触发词包括 Antigravity、agy、app.asar、汉化、loadCodeAssist、EOF、language_server、ELECTRON_RUN_AS_NODE、单一入口。
agent_created: true
---

# Antigravity 桌面版本机运维

## 目的

把一台 Windows 机器上的 Google Antigravity App 配置成：只有该应用进程树走本地代理、界面简体中文、桌面与开始菜单统一入口，并在登录或启动失败时按证据定位根因。

## 适用与不适用

- 适用：Antigravity **App 桌面版**——`%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe`、`resources/app.asar`、`resources/bin/language_server.exe`。
- 不适用：**Antigravity IDE**（VS Code fork）。微软中文语言包、`Configure Display Language` 只解决 IDE，不要套用到 App。
- 不适用：全局 TUN 或系统代理改造。默认假定用户自己在使用系统代理，不要关闭或改写它。

## 核心原则

1. 先只读诊断，再改文件；任何改动前备份并校验哈希。
2. 把「链路层」与「账号/服务端层」分开归因，不用含糊的换节点建议代替证据。
3. 用可验证的成功标准：外网连接目标、主进程命令行、页面 DOM 文本、端点 HTTP 状态码。
4. 所有入口统一到一份启动脚本，不要同时存在「走代理」和「不走代理」两个图标。
5. 遵守本机工具链限制（见 `references/toolchain-pitfalls.md`），不要尝试用被拦截的通道绕行。
6. 账号登录、OAuth、扫码由用户本人完成，不代劳。

## 分诊表

| 症状 | 首选检查 | 详细流程 |
|---|---|---|
| 打不开 / 白屏 / 弹 Error | 进程数、`main.log`、主进程命令行、`app.asar` 哈希与备份比对 | `references/antigravity-ops.md` §1、§6 |
| 界面英文或部分英文未翻 | CDP 读取 DOM 文本节点，区分本地静态文案与云端下发 | §3 |
| 桌面或开始菜单找不到入口 | 文件类型：`.bat` 不被 Win11 开始菜单索引，必须用 `.lnk` | §4 |
| 登录报 `loadCodeAssist EOF` | 三路 curl 对照（HTTP CONNECT / SOCKS5 / 直连） | §5、`scripts/probe_cloudcode.py` |
| 提示 `User location is not supported` | 服务端账号/地区资格限制，代理侧无法解决 | §5 |
| 官方更新后汉化或入口失效 / 「又更新了」 | 更新会重建安装目录、覆盖 `app.asar`、删启动器、回退开始菜单快捷方式 | §7、`scripts/post-update-restore.ps1` |

## 标准流程

1. **核查现状**：版本、PE 架构、`app.asar` 内 `package.json.version`、代理端口协议（HTTP CONNECT 与 SOCKS5 握手都测）。
2. **代理隔离**：用 `assets/Antigravity.bat.template` 生成启动脚本；代理变量只在该进程树内生效；协议优先 `socks5://`（HTTP CONNECT 路径出现过间歇性 TLS 失败，且故障会波动，见 §5，需多次采样）。
3. **汉化**：优先用源码引擎对**当前本机** `app.asar` 解包、注入、重打包；不要用别的版本的预制 `app.asar` 直接覆盖。
4. **单一入口**：用 `scripts/relink_shortcut.mjs` 对官方 `.lnk` 做等长字节替换，指向启动器。
5. **验证**：通过真实 `.lnk` 启动，检查主进程命令行、到代理端口连接数、公网直连数、CDP 页面 URL 与 DOM 文本。
6. **更新后恢复**：官方每次更新都会破坏四项配置，按 §7 的固定流程恢复（或用 `scripts/post-update-restore.ps1` 一键执行），不要逐项重新摸索。

## 资源

- `references/antigravity-ops.md` —— 本机事实、四个 playbook、验证与回滚清单、已证伪的方案。执行任何改动前加载。
- `references/toolchain-pitfalls.md` —— WorkBuddy / Windows 工具链限制与语法陷阱。命令被拦、bat 乱码、Electron 秒退时加载。
- `scripts/probe_cloudcode.py` —— 三路代理链路对照，判定 EOF 属于链路还是账号侧。
- `scripts/asar_inspect.mjs` —— 解析、列出、提取、校验 `app.asar`，无需第三方依赖。
- `scripts/relink_shortcut.mjs` —— 等长替换 `.lnk` 目标（纯字节，不用 COM）。
- `scripts/post-update-restore.ps1` —— **官方更新后一键恢复**：判定更新来源、备份官方原包、恢复启动器与快捷方式、重注入汉化、重启验收，失败自动回滚。
- `assets/Antigravity.bat.template` —— 进程级代理启动器模板（SOCKS5 版）。

## 硬性约束

- `.bat` 内容必须纯 ASCII 注释加 CRLF，否则 cmd 按 GBK 解析会破坏行结构。
- 启动 Electron 前必须 `Remove-Item Env:\ELECTRON_RUN_AS_NODE`；`$env:X = ''` 只是置空，Electron 仍判定变量存在并以纯 Node 模式秒退（`bad option`）。
- 不要修改 `app.asar` 的 header 来注入主进程初始化：本机 2.31.2 实测会触发完整性校验并弹 Error 窗口。代理初始化放在启动脚本里。
- 任何跨版本覆盖 `app.asar` 前，先确认版本严格一致并保留 `app.asar.bak`。
