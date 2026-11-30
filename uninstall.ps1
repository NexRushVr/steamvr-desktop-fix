<#
Removes everything install.ps1 set up for the signed-in user. Only files this tool made are deleted, by name; a folder
goes only when it is empty after that.

  powershell -ExecutionPolicy Bypass -File uninstall.ps1               asks about the GPU setting if it was changed
  ... -RestoreGpu                                                      put the GPU setting back to what it was
  ... -KeepGpu                                                         leave the GPU setting as it is
#>
param([switch]$RestoreGpu, [switch]$KeepGpu)
$ErrorActionPreference = 'Stop'
if ($RestoreGpu -and $KeepGpu) { 'Choose one: -RestoreGpu or -KeepGpu.'; exit 1 }
$AppDir  = Join-Path $env:LOCALAPPDATA 'Programs\VRBackstage'
$DataDir = Join-Path $env:LOCALAPPDATA 'VRBackstage'
$PS      = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$HKCU    = [Microsoft.Win32.Registry]::CurrentUser
$RunPath = 'Software\Microsoft\Windows\CurrentVersion\Run'
$ApprovedPath = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
# install.ps1 has the same list
$Files = @('vr-backstage.ps1', 'base-stations.ps1', 'fix-steamvr-gpu.ps1', 'gpu-fix.cmd', 'start-hidden.vbs', 'keepalive.vbs',
           'install-keepalive.ps1', 'uninstall.ps1', 'config.example.json', 'README.md', 'LICENSE')
$TrayFiles = @('VRBackstageTray.exe', 'VRBackstageTray.dll', 'VRBackstageTray.deps.json', 'VRBackstageTray.runtimeconfig.json', 'VRBackstageTray.pdb')
$left = @()

function Test-Link([string]$Path) {
  $i = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  return [bool]($i -and ($i.Attributes -band [IO.FileAttributes]::ReparsePoint))
}
function Remove-Known([string]$Dir, [string[]]$Names) {
  foreach ($n in $Names) {
    $p = Join-Path $Dir $n
    if (Test-Path -LiteralPath $p -PathType Leaf) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
  }
}
# not recursive: a folder with anything left in it stays
function Remove-Empty([string]$Dir) {
  if (-not (Test-Path -LiteralPath $Dir)) { return }
  if (-not @(Get-ChildItem -LiteralPath $Dir -Force).Count) { try { [IO.Directory]::Delete($Dir) } catch { } }
  if (Test-Path -LiteralPath $Dir) { $script:left += "folder $Dir (not empty, or in use)" }
}
function Remove-RunValue([string]$Name, [string]$MustContain) {
  $k = $HKCU.OpenSubKey($RunPath, $true)
  $gone = $true
  if ($k) {
    try {
      $v = $k.GetValue($Name)
      if ($v) {
        if (([string]$v).IndexOf($MustContain, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $k.DeleteValue($Name, $false) }
        else { $gone = $false; $script:left += "startup entry '$Name': it belongs to another copy ($v)" }
      }
    } finally { $k.Dispose() }
  }
  if ($gone) {
    $k = $HKCU.OpenSubKey($ApprovedPath, $true)
    if ($k) { try { $k.DeleteValue($Name, $false) } finally { $k.Dispose() } }
  }
}

# nothing (no change on record), restore, keep, ask, or stuck (there is a record but it can't be used).
# Lines = lines of "undo -WhatIf": one heading plus one per recorded value.
function Get-GpuUninstallStep([bool]$Record, [bool]$Fix, [bool]$UndoBad, [int]$Lines, [bool]$Restore, [bool]$Keep) {
  if (-not $Record) { return 'nothing' }
  if (-not $Fix -or $UndoBad) { return 'stuck' }
  if ($Lines -lt 2) { return 'nothing' }
  if ($Restore) { return 'restore' }
  if ($Keep) { return 'keep' }
  return 'ask'
}

foreach ($d in $AppDir, (Join-Path $AppDir 'tray'), $DataDir, (Join-Path $DataDir 'logs')) {
  if (Test-Link $d) { "$d is a link. Not touching it; remove it by hand."; exit 1 }
}
Set-Location -LiteralPath $env:SystemRoot      # so this window doesn't hold the folder open

# ---- tray app
$trayExe = Join-Path $AppDir 'tray\VRBackstageTray.exe'
foreach ($p in @(Get-Process VRBackstageTray -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $trayExe })) {
  Stop-Process -Id $p.Id -Force; Wait-Process -Id $p.Id -Timeout 10 -ErrorAction SilentlyContinue
}
Remove-RunValue 'VRBackstageTray' $trayExe

# ---- watcher off, programs back on their cores
$watcher = Join-Path $AppDir 'vr-backstage.ps1'
if (Test-Path -LiteralPath $watcher) {
  & $PS -NoProfile -ExecutionPolicy Bypass -File $watcher -TurnOff -By 'uninstall.ps1'
  if ($LASTEXITCODE) { 'The watcher could not be switched off. Nothing was deleted. Sign out and in, then run this again.'; exit 1 }
}
$before = $left.Count
Remove-RunValue 'VRBackstageWatcher' (Join-Path $AppDir 'start-hidden.vbs')
$otherCopy = $left.Count -gt $before          # a copy in another folder is in use; it needs the data folder

$keep = Join-Path $AppDir 'install-keepalive.ps1'
if (Test-Path -LiteralPath $keep) {
  & $PS -NoProfile -ExecutionPolicy Bypass -File $keep -Remove
  if ($LASTEXITCODE) { $left += "the scheduled task 'VR Backstage Keepalive' (it belongs to another folder, or could not be removed)" }
}

# ---- GPU setting
$fix = @($AppDir, $PSScriptRoot | ForEach-Object { Join-Path $_ 'fix-steamvr-gpu.ps1' } | Where-Object { Test-Path -LiteralPath $_ }) | Select-Object -First 1
$record = Join-Path $DataDir 'gpu-undo.json'
$undoLines = @(); $undoBad = $false
if ((Test-Path -LiteralPath $record) -and $fix) { $undoLines = @(& $PS -NoProfile -ExecutionPolicy Bypass -File $fix undo -WhatIf); $undoBad = $LASTEXITCODE -ne 0 }
$state = @{ Record = (Test-Path -LiteralPath $record); Fix = [bool]$fix; UndoBad = $undoBad; Lines = $undoLines.Count; Restore = [bool]$RestoreGpu; Keep = [bool]$KeepGpu }
$todo = if ($otherCopy) { 'nothing' } else { Get-GpuUninstallStep @state }
if ($todo -ne 'nothing') { $undoLines }
if ($todo -eq 'ask') {
  $answer = ''
  try { $answer = Read-Host 'Put the GPU setting back to what it was before? (y/n)' } catch { }
  $state.Restore = $answer -match '^\s*y'
  $state.Keep    = $answer -match '^\s*n'
  $todo = Get-GpuUninstallStep @state
}
$keepRecord = $false
switch ($todo) {
  'restore' {
    & $PS -NoProfile -ExecutionPolicy Bypass -File $fix undo -Force
    if ($LASTEXITCODE) { $keepRecord = $true; 'The GPU setting could not be put back; the undo record stays.' }
  }
  'keep'  { 'The GPU setting stays. Its undo record is deleted (what it was before is in the lines above).' }
  'ask'   { 'No answer: the GPU setting and its undo record stay.'; $keepRecord = $true }
  'stuck' { 'The GPU setting can''t be put back (no fix-steamvr-gpu.ps1, or the undo record is damaged). The record stays.'; $keepRecord = $true }
}

# ---- files
Remove-Known (Join-Path $AppDir 'tray') $TrayFiles
if (Test-Path -LiteralPath (Join-Path $AppDir 'tray')) { Remove-Empty (Join-Path $AppDir 'tray') }
Remove-Known $AppDir ($Files + 'config.json')
Remove-Empty $AppDir

if ($otherCopy) {
  $left += "the data folder $DataDir (the other copy uses it)"
  if ($RestoreGpu) { 'The GPU setting was not restored: the other copy would set it again.' }
  'Uninstalled. Still there:'; $left | ForEach-Object { "  - $_" }
  exit 0
}
$logs = Join-Path $DataDir 'logs'
if (Test-Path -LiteralPath $logs) {
  $made = @(Get-ChildItem -LiteralPath $logs -File -Force | Where-Object { $_.Name -match '^(watcher\.log|basestations\.log(\.old)?|cpu-\d{8}-\d{6}(-summary)?\.(csv|txt))$' } | ForEach-Object { $_.Name })
  Remove-Known $logs $made
  Remove-Empty $logs
}
Remove-Known $DataDir @('state.json', 'basestations-pending.json')
if ($keepRecord) { $left += "the undo record $record (kept on purpose)" }
else { Remove-Known $DataDir @('gpu-undo.json'); Remove-Empty $DataDir }

if ($left.Count) { 'Uninstalled. Still there:'; $left | ForEach-Object { "  - $_" } } else { 'Uninstalled, nothing left behind.' }
exit 0
