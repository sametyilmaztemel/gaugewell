# Installs an older release, lets it update itself to the newest one, and checks the result. Used by CI after a release.
param([string]$Installer, [string]$Version, [string]$Out)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'windows-tools.ps1')

Start-Process $Installer '/S' -Wait
$app = Join-Path $env:LOCALAPPDATA 'Gaugewell\gaugewell.exe'
$old = (Get-Item $app).VersionInfo.ProductVersion
"installed: $old"
Check 'the older version is another one' ($old -ne $Version)

$data = Join-Path $env:LOCALAPPDATA 'app.gaugewell.desktop'
New-Item -ItemType Directory -Force $data | Out-Null
Set-Content "$data\settings.json" "{`"knowsTray`":true,`"lastVersion`":`"0.0.1`"}"
# The panel opens by itself, because the version of the last start is another one.
$process = Start-Process $app -PassThru
$button = $null
foreach ($try in 1..20) { Start-Sleep 3; $button = Find-Middle 'Update'; if ($button) { break } }
Picture 'update-found'
Check 'the panel offers the update' ($null -ne $button)
Click $button[0] $button[1]
Picture 'update-clicked'
foreach ($try in 1..40) { Start-Sleep 3; if ((Test-Path $app) -and (Get-Item $app).VersionInfo.ProductVersion -eq $Version) { break } }
Start-Sleep 10
Picture 'updated'
Check "version $Version is installed" ((Get-Item $app).VersionInfo.ProductVersion -eq $Version)
$now = Get-Process gaugewell -ErrorAction SilentlyContinue
Check 'the new version runs' ($null -ne $now -and $process.HasExited)
Check 'it says that it was updated' (Find-Text "Gaugewell was updated to $Version")
Check 'the settings were kept' ((Get-Content "$data\settings.json" -Raw | ConvertFrom-Json).knowsTray)
