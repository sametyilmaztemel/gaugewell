# Installs the app on a test machine, runs it with made-up data, and takes pictures. Used by CI.
param([string]$Installer, [string]$Tools, [string]$Out)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Out | Out-Null

function Picture($name) {
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
    [System.Drawing.Graphics]::FromImage($image).CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
    $image.Save((Join-Path $Out "$name.png"))
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace Win -Name Mouse -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
'@
[Win.Mouse]::SetProcessDPIAware() | Out-Null
function Click($x, $y) {
    [Win.Mouse]::SetCursorPos($x, $y) | Out-Null
    Start-Sleep -Milliseconds 300
    [Win.Mouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [Win.Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep 2
}
# The middle of the first thing on the screen whose name starts like this.
function Find-Middle($name) {
    $all = [System.Windows.Automation.AutomationElement]::RootElement.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))
    foreach ($one in $all) { if ($one.Current.Name -like "$name*" -and $one.Current.BoundingRectangle.Width -gt 0) { $box = $one.Current.BoundingRectangle; return @([int]($box.X + $box.Width / 2), [int]($box.Y + $box.Height / 2)) } }
}
# Only the panel counts: the process also has small helper windows.
function Is-Open($process) {
    $mine = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)
    foreach ($one in [System.Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $mine)) {
        $box = $one.Current.BoundingRectangle
        Write-Host "window '$($one.Current.Name)' $box"
        if (-not $box.IsEmpty -and $box.Width -gt 200 -and $box.Height -gt 100) { return $true }
    }
    return $false
}
function Check($what, $ok) { if ($ok) { "ok: $what" } else { throw "FAILED: $what" } }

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

Start-Process (Join-Path $env:LOCALAPPDATA 'Gaugewell\uninstall.exe') '/S' -Wait
Start-Sleep 5
Check 'uninstalled' (-not (Test-Path $app))
