# antigravity-desktop-ops

Windows 上 Google Antigravity **App 桌面版**（Electron）的本机运维工具集：进程级代理隔离、简体中文汉化、单一启动入口，以及登录/启动故障的证据化诊断。

> **适用范围**：Antigravity App 桌面版（`%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe`）。
> **不适用**：Antigravity IDE（VS Code fork）——微软中文语言包与 `Configure Display Language` 只对 IDE 有效，不要套用到 App。

## 解决什么问题

| 症状 | 处理手段 |
|---|---|
| 打不开 / 白屏 / 弹 Error | 进程数、日志、主进程命令行、`app.asar` 哈希与备份比对 |
| 界面英文或部分未翻 | 源码引擎对当前 `app.asar` 本地注入；区分本地文案与云端下发 |
| 桌面或开始菜单找不到入口 | 用 `.lnk` 等长字节替换指向启动器（Win11 开始菜单不索引 `.bat`） |
| 登录报 `loadCodeAssist EOF` | 三路代理链路对照，判定是链路层还是账号/服务端层 |
| 提示 `User location is not supported` | 服务端账号/地区资格限制，代理侧无法解决 |
| 官方更新后汉化或入口失效 | 一键恢复脚本，按固定六步重建配置 |

## 目录结构

```
.
├── SKILL.md                          # 主入口：分诊表、标准流程、硬性约束
├── references/
│   ├── antigravity-ops.md            # 本机事实、playbook、验证与回滚、已证伪方案
│   └── toolchain-pitfalls.md         # Windows 工具链拦截与语法陷阱
├── scripts/
│   ├── probe_cloudcode.py            # 三路代理链路探测（HTTP CONNECT / SOCKS5 / 直连）
│   ├── asar_inspect.mjs              # 无第三方依赖解析、提取、校验 app.asar
│   ├── relink_shortcut.mjs           # 纯字节等长替换 .lnk 目标
│   └── post-update-restore.ps1       # 官方更新后一键恢复（含 -DryRun、失败回滚）
└── assets/
    └── Antigravity.bat.template      # 进程级 SOCKS5 代理启动器模板
```

## 快速开始

### 前置条件

- Windows + Antigravity App 桌面版
- 本机代理软件，mixed 端口同时支持 HTTP CONNECT 与 SOCKS5（下文示例端口 `7890`，按实际修改）
- Node.js（运行 `.mjs` 脚本）
- PowerShell 7（运行 `.ps1` 脚本）

### 1. 只读核查

```powershell
# 版本与安装信息
Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' |
  Where-Object DisplayName -match 'Antigravity' |
  Select-Object DisplayName, DisplayVersion, Publisher

# 代理端口双协议握手（HTTP CONNECT 期望 200；SOCKS5 期望 05 00）
```

查看包内版本与入口：

```bash
node scripts/asar_inspect.mjs "$LOCALAPPDATA/Programs/antigravity/resources/app.asar" --extract /package.json
```

### 2. 诊断登录 EOF

```bash
python scripts/probe_cloudcode.py --proxy 127.0.0.1:7890
```

判读原则：

- `SOCKS5` 返回 `401 UNAUTHENTICATED` 而 `HTTP_CONNECT` 为 TLS/EOF → 把代理协议统一改为 `socks5://`
- 两路均返回 401 → 网络已通，转向账号 / 资格 / 会话排查
- 全部失败 → 代理软件或上游链路问题

**注意**：HTTP CONNECT 路径存在间歇性故障，至少跨几分钟采样 2–3 次再下结论。

### 3. 配置进程级代理

复制 `assets/Antigravity.bat.template`，修改 `PROXY` 和 `AG_EXE` 后放到 Antigravity 安装目录，命名为 `Antigravity.bat`（与 `Antigravity.exe` 等长，便于 `.lnk` 替换）。该脚本只在该进程树内设置代理变量，不修改系统代理、不开 TUN、不写注册表。

用等长字节替换生成单一入口：

```bash
node scripts/relink_shortcut.mjs <原始.lnk> <输出.lnk> Antigravity.exe Antigravity.bat
```

### 4. 官方更新后恢复

```powershell
# 先只读诊断，不改动任何文件
.\scripts\post-update-restore.ps1 -DryRun

# 确认无误后执行恢复
.\scripts\post-update-restore.ps1
```

脚本会备份官方原包、恢复启动器与快捷方式、重新注入汉化、重启验收；任一项不达标自动回滚到官方原包。

## 关键约束

1. **先只读诊断，再改文件**；任何改动前备份并校验哈希。
2. **链路层与账号层分开归因**，不用含糊的换节点建议代替证据。
3. `.bat` 注释必须纯 ASCII + CRLF，否则 cmd 按 GBK 解析会破坏行结构。
4. 启动 Electron 前必须 `Remove-Item Env:\ELECTRON_RUN_AS_NODE`；置空变量无效。
5. 不要修改 `app.asar` header 注入主进程初始化——实测会触发完整性校验并弹 Error；代理初始化放在启动脚本里。
6. 跨版本覆盖 `app.asar` 前，确认版本严格一致并保留 `app.asar.bak`。
7. 账号登录、OAuth、扫码由用户本人完成，脚本不代劳。

## 验证清单

- 通过真实 `.lnk` 启动（非终端直接运行 exe）
- 进程数 7–11，`language_server` 存在
- 主进程命令行含 `--proxy-server=socks5://... --disable-quic`
- 到代理端口有连接，公网直连为 0
- 端点级 HTTPS 测试返回 `401 UNAUTHENTICATED`
- `main.log` / `language_server.log` 无 EOF、TLS、超时错误
- `app.asar.bak` 哈希与官方原包一致

## 说明

本项目是排障经验整理，非 Google 官方项目。文中数值与端口均为现场示例，执行前请重新核查本机实际值。工具链限制与已证伪方案见 `references/`，避免重复踩坑。
