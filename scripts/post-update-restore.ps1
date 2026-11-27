<#
.SYNOPSIS
  Antigravity App 官方更新后一键恢复：备份官方原包、恢复启动器与快捷方式、重注入汉化、重启验收。

.DESCRIPTION
  针对七次实测一致的四项破坏：安装目录 Antigravity.bat 被删、app.asar.bak 被删、
  app.asar 被官方覆盖（汉化失效）、开始菜单 lnk 回退指向 exe。
  默认只做事后恢复（用户已自行更新）；传 -PackagePath 时先校验并静默安装新包。
  失败自动回滚到官方原包。遵守 WorkBuddy 工具链限制：不删文件（归档）、不用 COM、
  不用 Remove-Item Env:（用 .NET API 清变量）。

.PARAMETER PackagePath
  可选。用户提供的新安装包路径。版本须高于已安装版本且 Authenticode 签名 Valid。

.PARAMETER DryRun
  只做只读诊断，不改任何文件。

.PARAMETER EngineDir
  汉化引擎源码目录（含 localization_engine.js 与 dicts/）。
  默认取 $env:LOCALAPPDATA\antigravity-cn\src\antigravity-desktop-cn-main，可用本参数覆盖。

.EXAMPLE
  .\post-update-restore.ps1
  .\post-update-restore.ps1 -DryRun
  .\post-update-restore.ps1 -PackagePath "$env:USERPROFILE\Downloads\Antigravity-x64.exe"
  .\post-update-restore.ps1 -EngineDir 'C:\tools\antigravity-desktop-cn-main'
#>
param(
  [string]$PackagePath,
  [switch]$DryRun,
  [string]$EngineDir = "$env:LOCALAPPDATA\antigravity-cn\src\antigravity-desktop-cn-main"
)

$ErrorActionPreference = 'Stop'
$InstallDir = "$env:LOCALAPPDATA\Programs\antigravity"
$Asar = Join-Path $InstallDir 'resources\app.asar'
$MasterBat = "$env:LOCALAPPDATA\antigravity-launcher\Antigravity.bat"
$InstallBat = Join-Path $InstallDir 'Antigravity.bat'
$LnkDesktop = "$env:USERPROFILE\Desktop\Antigravity.lnk"
$LnkStart = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Antigravity.lnk"
$BackupRoot = Join-Path $env:LOCALAPPDATA 'antigravity-cn\backup'
$Relink = Join-Path $PSScriptRoot 'relink_shortcut.mjs'
# 使用 PATH 中的 node；若未找到则给出可执行指引，不写死本机绝对路径
$Node = (Get-Command node -ErrorAction SilentlyContinue).Source
if (-not $Node) { throw 'node 不在 PATH 中，请先安装 Node.js 或传入本机 node.exe 路径后修改 $Node 变量' }
$Targets = @('main.js','preload.js','utils.js','menu.js','tray.js','updater.js','wsl.js','provisionSplash.js','ipcHandlers.js')

function Get-Version { (Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' |
  Where-Object DisplayName -match 'Antigravity' | Select-Object -First 1).DisplayVersion }
function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Stop-App {
  for ($i=1; $i -le 5; $i++) {
    $ps = @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like "$InstallDir\*" })
    if ($ps.Count -eq 0) { break }
    foreach ($x in $ps) { Stop-Process -Id $x.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 800
  }
  return @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like "$InstallDir\*" }).Count
}
function Clear-ProxyEnv {
  foreach ($v in @('ELECTRON_RUN_AS_NODE','NODE_OPTIONS','HTTP_PROXY','HTTPS_PROXY','GRPC_PROXY','ALL_PROXY','NO_PROXY','no_proxy')) {
    [Environment]::SetEnvironmentVariable($v, $null, 'Process')
  }
}

'=== 0. BEFORE ==='
$verBefore = Get-Version
$txt0 = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($Asar))
$diag = [pscustomobject]@{
  Version=$verBefore
  AsarBytes=(Get-Item $Asar).Length
  HasHanhua=$txt0.Contains('subframeLocalizationPreload')
  InstallBat=(Test-Path $InstallBat)
  MasterBat=(Test-Path $MasterBat)
  AsarBak=(Test-Path ($Asar+'.bak'))
  AppProcesses=@(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like "$InstallDir\*" }).Count
  Proxy7890=[bool](Get-NetTCPConnection -LocalPort 7890 -State Listen)
}
$diag | Format-List
if ($DryRun) { 'DRYRUN: no changes made'; exit 0 }
if (-not $diag.Proxy7890) { throw '代理端口 7890 未监听，请先启动代理软件' }
if (-not (Test-Path $MasterBat)) { throw "启动器主副本缺失：$MasterBat" }
if (-not (Test-Path (Join-Path $EngineDir 'localization_engine.js'))) { throw "汉化引擎缺失：$EngineDir" }

# --- 可选：安装用户提供的新包 ---
if ($PackagePath) {
  if (-not (Test-Path -LiteralPath $PackagePath)) { throw "安装包不存在：$PackagePath" }
  $fi = Get-Item -LiteralPath $PackagePath; $pv = $fi.VersionInfo.ProductVersion
  $sig = Get-AuthenticodeSignature -LiteralPath $PackagePath
  if ($sig.Status -ne 'Valid') { throw "安装包签名无效：$($sig.Status)" }
  if ([version]$pv -le [version]$verBefore) { throw "安装包版本 $pv 不高于当前 $verBefore" }
  "=== 1. INSTALL $pv (sha $(Get-Sha $PackagePath)) ==="
  $snap = Join-Path $BackupRoot ("pre-" + $pv)
  New-Item -ItemType Directory -Path $snap -Force | Out-Null
  foreach ($f in @($Asar, ($Asar+'.bak'), $InstallBat, $MasterBat, $LnkDesktop, $LnkStart)) {
    if (Test-Path -LiteralPath $f) { Copy-Item -LiteralPath $f -Destination (Join-Path $snap (Split-Path -Leaf $f)) -Force }
  }
  $null = Stop-App
  $p = Start-Process -FilePath $PackagePath -ArgumentList '--updated','/S' -Wait -PassThru
  if ($p.ExitCode -ne 0) { throw "安装器退出码 $($p.ExitCode)" }
  Start-Sleep -Seconds 5
  if ((Get-Version) -ne $pv) { throw "安装后版本不符：期望 $pv，实际 $(Get-Version)" }
} else {
  $ml = "$env:APPDATA\Antigravity\logs\main.log"
  $auto = @(Get-Content $ml -Tail 200 | Select-String -Pattern 'Executing:|Auto install update on quit' )
  if ($auto.Count -eq 0) { 'WARN: 日志未见自动安装记录；若版本未变化，请先更新再运行本脚本' }
}

$ver = Get-Version
'=== 2. BACKUP OFFICIAL ASAR ==='
$official = Join-Path $BackupRoot ("app.asar.official-$ver.bak")
Copy-Item -LiteralPath $Asar -Destination $official -Force
$offHash = Get-Sha $official
[pscustomobject]@{ Version=$ver; OfficialBackup=$official; SHA256=$offHash } | Format-List

'=== 3. CHECK INJECTION TARGETS ==='
$raw = [IO.File]::ReadAllBytes($Asar)
$hs = [BitConverter]::ToUInt32($raw,4); $jl = [BitConverter]::ToUInt32($raw,12)
$tree = [Text.Encoding]::UTF8.GetString($raw,16,[int]$jl) | ConvertFrom-Json
$names = @($tree.files.dist.files.PSObject.Properties.Name)
$missing = @($Targets | Where-Object { $names -notcontains $_ })
if ($missing.Count -gt 0) { throw "注入点缺失：$($missing -join ', ')" }
"dist files=$($names.Count); targets=$($Targets.Count)/$($Targets.Count) OK"

'=== 4. RESTORE LAUNCHER + SHORTCUT ==='
$null = Stop-App
Copy-Item -LiteralPath $MasterBat -Destination $InstallBat -Force
Copy-Item -LiteralPath $LnkStart -Destination (Join-Path $BackupRoot "startmenu-$ver-before-relink.lnk.bak") -Force
& $Node $Relink $LnkStart (Join-Path $BackupRoot "relink-$ver.lnk") 'Antigravity.exe' 'Antigravity.bat' | Out-Null
Copy-Item -LiteralPath (Join-Path $BackupRoot "relink-$ver.lnk") -Destination $LnkStart -Force
$b = [IO.File]::ReadAllBytes($LnkStart); $t = [Text.Encoding]::ASCII.GetString($b) + [Text.Encoding]::Unicode.GetString($b)
if (-not ($t.Contains('Antigravity.bat') -and -not $t.Contains('Antigravity.exe'))) { throw '开始菜单快捷方式改写校验失败' }
'launcher restored; start-menu lnk -> .bat OK'

'=== 5. INJECT HANHUA ==='
Push-Location -LiteralPath $EngineDir
try {
  & $Node (Join-Path $EngineDir 'localization_engine.js') --install-dir $InstallDir --brand-title english 2>&1 | Out-Null
  $exit = $LASTEXITCODE
} finally { Pop-Location }
if ($exit -ne 0) { throw "汉化注入失败，退出码 $exit（官方原包已备份于 $official）" }
$txt = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($Asar))
if (-not ($txt.Contains('subframeLocalizationPreload') -and $txt.Contains('帮我做一个网页应用'))) { throw '注入产物校验失败' }
"hanhua asar $((Get-Item $Asar).Length) bytes / $((Get-Sha $Asar).Substring(0,16))"

'=== 6. RESTART + VERIFY ==='
Clear-ProxyEnv
try { Start-Process -FilePath $LnkDesktop -ErrorAction Stop } catch { throw "启动失败：$($_.Exception.Message)" }
Start-Sleep -Seconds 15
$ids = @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like "$InstallDir\*" } | Select-Object -ExpandProperty ProcessId)
$cmd = Get-CimInstance Win32_Process | Where-Object { $ids -contains $_.ProcessId -and $_.Name -eq 'Antigravity.exe' -and $_.CommandLine -notmatch '--type=' } | Select-Object -First 1 -ExpandProperty CommandLine
$conns = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $ids -contains $_.OwningProcess })
$result = [pscustomobject]@{
  Processes=$ids.Count
  HasSocks5Arg=($cmd -match 'proxy-server=socks5://')
  ToProxy7890=@($conns | Where-Object { $_.RemotePort -eq 7890 }).Count
  PublicDirect=@($conns | Where-Object { $_.RemoteAddress -notmatch '^(127\.|::1$|0\.0\.0\.0)' }).Count
  HasBak=(Test-Path ($Asar+'.bak'))
  BakIsOfficial=((Test-Path ($Asar+'.bak')) -and ((Get-Sha ($Asar+'.bak')) -eq $offHash))
}
$result | Format-List

if ($result.Processes -lt 5 -or -not $result.HasSocks5Arg -or $result.PublicDirect -gt 0) {
  'VERDICT: FAILED -> ROLLBACK TO OFFICIAL'
  $null = Stop-App
  Copy-Item -LiteralPath $official -Destination $Asar -Force
  if ((Get-Sha $Asar) -ne $offHash) { throw '回滚失败：官方原包哈希不匹配' }
  Clear-ProxyEnv
  Start-Process -FilePath $LnkDesktop -ErrorAction SilentlyContinue
  throw "恢复未达标，已回滚到 $ver 官方原包。启动器与快捷方式仍为修复后状态。"
}
'SUCCESS: 更新后恢复完成'
"回滚基线：$official （--huifu 可回到 $ver 英文版）"
