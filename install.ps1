<#
Installs the watcher for the signed-in user. No admin rights needed.

  powershell -ExecutionPolicy Bypass -File install.ps1              copy, set up the keepalive task, switch on
  ... -NoKeepalive                                                  without the scheduled task
  ... -NoStart                                                      copy only, don't switch it on
  ... -BuildTray                                                    also build the tray app (needs the .NET 9 SDK)

A prebuilt tray app in a folder named "tray" next to this file is installed too.
Running it again updates the files and keeps your config.json.

Program:  %LOCALAPPDATA%\Programs\VRBackstage
Data:     %LOCALAPPDATA%\VRBackstage  (logs, undo record)
Remove:   uninstall.ps1
#>
param([switch]$NoKeepalive, [switch]$NoStart, [switch]$BuildTray)
$ErrorActionPreference = 'Stop'
$AppDir = Join-Path $env:LOCALAPPDATA 'Programs\VRBackstage'
$PS     = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
# uninstall.ps1 has the same list
$Files = @('vr-backstage.ps1', 'base-stations.ps1', 'fix-steamvr-gpu.ps1', 'gpu-fix.cmd', 'start-hidden.vbs', 'keepalive.vbs',
           'install-keepalive.ps1', 'uninstall.ps1', 'config.example.json', 'README.md', 'LICENSE')

function Test-Link([string]$Path) {
  $i = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  return [bool]($i -and ($i.Attributes -band [IO.FileAttributes]::ReparsePoint))
}

# A short-lived first version used other names. $RunValue = its startup entry, $Folder = its program folder exists.
function Test-OldVersion([string]$RunValue, [bool]$Folder) { return [bool]$RunValue -or $Folder }

foreach ($f in $Files) {
  if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $f))) { "'$f' is missing next to install.ps1. Unpack the whole zip first."; exit 1 }
}
if ($PSScriptRoot.TrimEnd('\') -eq $AppDir) { 'Run install.ps1 from the unpacked download, not from the installed folder.'; exit 1 }
if ((Test-Link $AppDir) -or (Test-Link (Join-Path $AppDir 'tray'))) { "$AppDir (or its tray folder) is a link. Not installing there."; exit 1 }
if (-not (Test-Path "$env:SystemRoot\System32\vbscript.dll")) {
  'VBScript is missing on this PC (it can be added under Settings > System > Optional features). The watcher needs it to'
  'start without a window. fix-steamvr-gpu.ps1 works without it.'
  exit 1
}

# the old names: removed by that version's own uninstall.ps1, not by this one
$oldRun = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Run', 'SteamVRModeWatcher', $null)
if (Test-OldVersion ([string]$oldRun) (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs\SteamVRModeWatcher'))) {
  'An earlier version of this tool (under its old name) is installed. Remove it first with its own uninstall.ps1:'
  '  powershell -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\Programs\SteamVRModeWatcher\uninstall.ps1"'
  'or the uninstall.ps1 in the folder you unpacked it to. If only that Programs folder is left over, delete it.'
  'Then run install.ps1 again. Nothing was changed.'
  exit 1
}

# another copy running or set to start: that one first
$watcher = Join-Path $AppDir 'vr-backstage.ps1'
$run = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Run', 'VRBackstageWatcher', $null)
if ($run -and ([string]$run).IndexOf((Join-Path $AppDir 'start-hidden.vbs'), [StringComparison]::OrdinalIgnoreCase) -lt 0) {
  "Another copy is set to start with Windows: $run"
  'Turn that one off first (vr-backstage.ps1 -TurnOff in its folder), then install again. Nothing was changed.'
  exit 1
}

# update: stop the installed one before its files change
if (Test-Path -LiteralPath $watcher) {
  'Stopping the installed watcher ...'
  & $PS -NoProfile -ExecutionPolicy Bypass -File $watcher -TurnOff -By 'install.ps1'
  if ($LASTEXITCODE) { 'It could not be stopped. Nothing was changed.'; exit 1 }
}

[void][IO.Directory]::CreateDirectory($AppDir)
foreach ($f in $Files) {
  $to = Join-Path $AppDir $f
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination $to -Force
  Unblock-File -LiteralPath $to
}
$config = Join-Path $AppDir 'config.json'
if (-not (Test-Path -LiteralPath $config)) {
  $own = Join-Path $PSScriptRoot 'config.json'
  $from = if (Test-Path -LiteralPath $own) { $own } else { Join-Path $PSScriptRoot 'config.example.json' }
  Copy-Item -LiteralPath $from -Destination $config
}
"Files are in $AppDir"

# ---- tray app (optional)
$trayDir = Join-Path $AppDir 'tray'
$trayExe = Join-Path $trayDir 'VRBackstageTray.exe'
$prebuilt = Join-Path $PSScriptRoot 'tray'
if ($BuildTray -or (Test-Path -LiteralPath (Join-Path $prebuilt 'VRBackstageTray.exe'))) {
  $open = @(Get-Process VRBackstageTray -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $trayExe })
  foreach ($p in $open) { Stop-Process -Id $p.Id -Force; Wait-Process -Id $p.Id -Timeout 10 -ErrorAction SilentlyContinue }
  if ($BuildTray) {
    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { 'The tray app was not built: the .NET 9 SDK is not installed. The watcher works without it.' }
    else {
      & dotnet publish (Join-Path $PSScriptRoot 'VRBackstageTray') -c Release -o $trayDir
      if ($LASTEXITCODE) { 'The tray app did not build (see above). The watcher works without it.' } else { "Tray app: $trayExe" }
    }
  } else {
    [void][IO.Directory]::CreateDirectory($trayDir)
    foreach ($f in 'VRBackstageTray.exe', 'VRBackstageTray.dll', 'VRBackstageTray.deps.json', 'VRBackstageTray.runtimeconfig.json') {
      $from = Join-Path $prebuilt $f
      if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination $trayDir -Force; Unblock-File -LiteralPath (Join-Path $trayDir $f) }
    }
    "Tray app: $trayExe  (needs the .NET 9 Desktop Runtime)"
  }
}

if ($NoStart) { "Not switched on (-NoStart). Later: powershell -ExecutionPolicy Bypass -File `"$watcher`" -TurnOn"; exit 0 }
if (-not $NoKeepalive) {
  & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $AppDir 'install-keepalive.ps1')
  if ($LASTEXITCODE) { 'The keepalive task could not be set up. The watcher works without it.' }
}
& $PS -NoProfile -ExecutionPolicy Bypass -File $watcher -TurnOn -By 'install.ps1'
$ok = $LASTEXITCODE -eq 0
if ($ok) { 'Done. The watcher is on.' } else { 'Installed, but switching on did not fully work (see the line above).' }
exit $(if ($ok) { 0 } else { 1 })
