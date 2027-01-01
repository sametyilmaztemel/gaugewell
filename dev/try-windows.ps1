# Installs the app on a test machine, runs it with made-up data, and takes pictures. Used by CI.
param([string]$Installer, [string]$Tools, [string]$Out)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'windows-tools.ps1')

Start-Process $Installer '/S' -Wait
$app = Join-Path $env:LOCALAPPDATA 'Gaugewell\gaugewell.exe'
Check 'installed for this user' (Test-Path $app)

$home1 = Join-Path $env:RUNNER_TEMP 'demo'
& "$Tools\fixture.exe" $home1
New-Item -ItemType Directory -Force "$home1\.local\bin", "$home1\tools" | Out-Null
Copy-Item "$Tools\fake_tool.exe" "$home1\.local\bin\claude.exe"
# Codex is often installed by npm, which makes a .cmd file.
Copy-Item "$Tools\fake_tool.exe" "$home1\tools\real.exe"
Set-Content "$home1\tools\codex.cmd" "@echo off`r`n`"%~dp0real.exe`" %*"
$env:GAUGEWELL_HOME = $home1
$env:PATH = "$home1\tools;$env:PATH"

$process = Start-Process $app '--pinned' -PassThru
Start-Sleep 20
Picture 'panel'
Check 'still running' (-not $process.HasExited)
$accounts = Get-Content "$home1\Gaugewell\accounts.json" -Raw | ConvertFrom-Json
$accounts.accounts | ForEach-Object { "$($_.kind) $($_.name) $($_.limits.windows.used -join '/') $($_.problem)" }
Check 'Claude limits' (($accounts.accounts | Where-Object kind -eq 'claude').limits.windows[0].used -eq 37)
Check 'Codex limits through a .cmd file' (($accounts.accounts | Where-Object kind -eq 'codex').limits.windows[0].used -eq 42)
Check 'history saved' (Test-Path "$home1\Gaugewell\history.bin")
Check 'no tool left behind' (-not (Get-Process claude, real -ErrorAction SilentlyContinue))
Stop-Process $process
Start-Sleep 2

# The first start on an empty computer shows the panel by itself. A second start opens the first one again.
$env:GAUGEWELL_HOME = Join-Path $env:RUNNER_TEMP 'empty'
New-Item -ItemType Directory -Force $env:GAUGEWELL_HOME | Out-Null
$process = Start-Process $app -PassThru
Start-Sleep 8
Picture 'first-start'
Check 'the first start shows the panel' (Is-Open $process)
$second = Start-Process $app -PassThru
Check 'only one copy runs' ($second.WaitForExit(10000) -and -not $process.HasExited)
Stop-Process $process
Start-Sleep 2

# Later starts stay in the tray until the icon is clicked. A click beside the panel closes it.
Set-Content "$env:GAUGEWELL_HOME\Gaugewell\settings.json" '{"knowsTray":true}'
$process = Start-Process $app -PassThru
Start-Sleep 8
Picture 'later-start'
Check 'a later start stays quiet' (-not (Is-Open $process))
$arrow = Find-Middle 'Show Hidden Icons'
if ($arrow) { Click $arrow[0] $arrow[1] }
Picture 'tray'
$icon = Find-Middle 'Gaugewell'
Check 'the tray icon is there' ($null -ne $icon)
Click $icon[0] $icon[1]
Picture 'tray-click'
Check 'a click on the icon opens the panel' (Is-Open $process)
Click 300 300
Check 'a click elsewhere closes it' (-not (Is-Open $process))
Stop-Process $process
Start-Sleep 2

# The first start after an update that nobody clicked for.
$version = (Get-Item $app).VersionInfo.ProductVersion
Set-Content "$env:GAUGEWELL_HOME\Gaugewell\settings.json" "{`"knowsTray`":true,`"lastVersion`":`"0.1.0`",`"quietUpdate`":`"$version`"}"
$process = Start-Process $app -PassThru
Start-Sleep 8
Picture 'notification'
Check 'after a quiet update no panel opens' (-not (Is-Open $process))
# PowerShell 7 cannot read the list of notifications, Windows' own one can.
$titles = powershell -NoProfile -Command "[void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType=WindowsRuntime]; [Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory('app.gaugewell.desktop') | ForEach-Object { `$_.Content.InnerText }"
"notifications: $titles"
Check 'a notification names the new version' ("$titles" -like "*Gaugewell was updated to $version*")
Stop-Process $process
Start-Sleep 2

Start-Process (Join-Path $env:LOCALAPPDATA 'Gaugewell\uninstall.exe') '/S' -Wait
Start-Sleep 5
Check 'uninstalled' (-not (Test-Path $app))
