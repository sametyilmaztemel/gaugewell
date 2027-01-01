# What the scripts beside this one share: pictures, clicks and checks. Expects $Out, the folder for the pictures.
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
function Find-Text($text) {
    foreach ($one in [System.Windows.Automation.AutomationElement]::RootElement.FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition)) { if ($one.Current.Name -like "$text*") { return $true } }
    return $false
}
