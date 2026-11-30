<#
VR Backstage watcher. Runs hidden in the background while you are signed in. No admin rights.

  - While SteamVR is not running: keeps vrdashboard.exe on the GPU that drives the monitors (GpuPreference=2), so the
    built-in desktop view can work. Same checks and same undo record as fix-steamvr-gpu.ps1.
  - Off unless you switch them on in config.json:
      E-cores      while SteamVR runs, the background apps you list run on the efficiency cores at Below Normal
                   priority; everything goes back when SteamVR closes. Only on CPUs with two kinds of cores.
      Close apps   closes apps that stay open after SteamVR (politely first, by force only after a wait).
      CPU log      writes which programs used the CPU during the session, to a file on this PC.
      Base stations  wakes your 2.0 base stations when SteamVR starts and puts them to sleep after it. Needs lhbase.exe,
                   which is not included (base-stations.ps1, README).

  vr-backstage.ps1                     show settings and state (changes nothing)
  vr-backstage.ps1 -TurnOn             start with Windows, and start now
  vr-backstage.ps1 -TurnOff            stop, don't start with Windows, put everything on the E-cores back
                                       (the GPU setting stays; fix-steamvr-gpu.ps1 undo puts that back; base stations
                                       stay as they are, a pending sleep is dropped)
  vr-backstage.ps1 -TestECores 20      do the E-core step for 20 s, print what changed, put it back
  vr-backstage.ps1 -TestBaseStations   print what the listed base stations report (changes nothing)
  vr-backstage.ps1 -Watch              the watcher itself (start-hidden.vbs runs this)

Exit code of -TurnOn / -TurnOff: 0 = done, 1 = something didn't stick.
Settings: config.json next to this file (see config.example.json). Logs: %LOCALAPPDATA%\VRBackstage\logs
#>
param([switch]$Watch, [switch]$TurnOn, [switch]$TurnOff, [int]$TestECores = 0, [switch]$TestBaseStations, [string]$By = 'by hand')

$LoadedAsLibrary = $MyInvocation.InvocationName -eq '.'
. (Join-Path $PSScriptRoot 'fix-steamvr-gpu.ps1')      # GPU functions, $DataDir, $WatcherMutex

$SelfPath   = Join-Path $PSScriptRoot 'vr-backstage.ps1'
$ConfigFile = Join-Path $PSScriptRoot 'config.json'
$LogDir     = Join-Path $DataDir 'logs'
$EventLog   = Join-Path $LogDir 'watcher.log'
$StateFile  = Join-Path $DataDir 'state.json'
$RunName    = 'VRBackstageWatcher'
$RunPath    = 'Software\Microsoft\Windows\CurrentVersion\Run'
$ApprovedPath = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
$RunCommand = "`"$env:SystemRoot\System32\wscript.exe`" //B //Nologo `"$(Join-Path $PSScriptRoot 'start-hidden.vbs')`""
$KeepTask   = 'VR Backstage Keepalive'
$Invariant  = [Globalization.CultureInfo]::InvariantCulture

function Write-Event([string]$Message) {
  try {
    [void][IO.Directory]::CreateDirectory($LogDir)
    # keep the log small: past 1 MB only the newer half stays
    if ([IO.File]::Exists($EventLog) -and (New-Object IO.FileInfo $EventLog).Length -gt 1MB) {
      $all = [IO.File]::ReadAllLines($EventLog)
      [IO.File]::WriteAllLines($EventLog, [string[]]($all[[int]($all.Length / 2)..($all.Length - 1)]))
    }
    [IO.File]::AppendAllText($EventLog, (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', $Invariant) + "  $Message`r`n")
  } catch { }
}

# ---------------------------------------------------------------- settings
function Get-DefaultConfig {
  @{
    SteamVRPath = ''
    GpuMode     = 'auto'                                  # auto, force or off
    ECores      = $false
    ECoreApps   = @()
    CloseApps   = $false
    CloseNames  = @('VRCFaceTracking')
    CloseHelpers = @('VRCFaceTracking.ModuleProcess')
    CloseGraceSeconds = 30
    CpuLog      = $false
    Base        = ConvertTo-BaseConfig $null $PSScriptRoot
  }
}

# Text of config.json -> settings. A file that can't be read switches everything off instead of guessing.
function ConvertTo-WatcherConfig([string]$Text) {
  $c = Get-DefaultConfig
  if (-not $Text.Trim()) { return @{ Config = $c; Error = '' } }
  try {
    $j = ConvertFrom-Json $Text -ErrorAction Stop
    if ($j.SteamVRPath) { $c.SteamVRPath = [string]$j.SteamVRPath }
    if ($j.GpuFix -and $j.GpuFix.Mode) { $c.GpuMode = ([string]$j.GpuFix.Mode).ToLowerInvariant() }
    if (@('auto', 'force', 'off') -notcontains $c.GpuMode) { throw "GpuFix.Mode is '$($c.GpuMode)'; it must be auto, force or off" }
    foreach ($name in 'EfficiencyCores', 'CloseAfterSteamVR', 'CpuLog') {
      $v = $j.$name.Enabled
      if ($null -ne $v -and $v -isnot [bool]) { throw "$name.Enabled must be true or false (without quotes)" }
    }
    $c.ECores    = $j.EfficiencyCores.Enabled -eq $true
    $c.CloseApps = $j.CloseAfterSteamVR.Enabled -eq $true
    $c.CpuLog    = $j.CpuLog.Enabled -eq $true
    $strip = { param($l) , @($l | Where-Object { $_ } | ForEach-Object { ([string]$_ -replace '(?i)\.exe$', '').ToLowerInvariant() }) }
    if ($null -ne $j.EfficiencyCores.BackgroundApps) { $c.ECoreApps = & $strip $j.EfficiencyCores.BackgroundApps }
    if ($null -ne $j.CloseAfterSteamVR.Apps) { $c.CloseNames = & $strip $j.CloseAfterSteamVR.Apps }
    if ($null -ne $j.CloseAfterSteamVR.Helpers) { $c.CloseHelpers = & $strip $j.CloseAfterSteamVR.Helpers }
    if ($null -ne $j.CloseAfterSteamVR.GraceSeconds) { $c.CloseGraceSeconds = [Math]::Max(1, [Math]::Min(300, [int]$j.CloseAfterSteamVR.GraceSeconds)) }
    $c.Base = ConvertTo-BaseConfig $j.BaseStations $PSScriptRoot          # a mistake in there only affects that part
    return @{ Config = $c; Error = '' }
  } catch {
    $off = Get-DefaultConfig
    $off.GpuMode = 'off'
    return @{ Config = $off; Error = "config.json can't be used, everything is off until it is fixed: $($_.Exception.Message)" }
  }
}

function Read-WatcherConfig {
  if (-not [IO.File]::Exists($ConfigFile)) { return ConvertTo-WatcherConfig '' }
  try { return ConvertTo-WatcherConfig ([IO.File]::ReadAllText($ConfigFile)) }
  catch { return ConvertTo-WatcherConfig "unreadable: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- which logical processors are efficiency cores
$CpuProbeSource = @'
using System;
using System.Runtime.InteropServices;
public static class VrbCpuProbe
{
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetSystemCpuSetInformation(byte[] info, uint length, out uint needed, IntPtr process, uint flags);
    public static byte[] Read()
    {
        uint n;
        GetSystemCpuSetInformation(null, 0, out n, IntPtr.Zero, 0);
        if (n == 0) return null;
        byte[] b = new byte[n];
        return GetSystemCpuSetInformation(b, n, out n, IntPtr.Zero, 0) ? b : null;
    }
}
'@

# SYSTEM_CPU_SET_INFORMATION records -> Group, Index, Class (EfficiencyClass: higher = faster core)
function ConvertFrom-CpuSetBuffer([byte[]]$Buffer) {
  $list = @()
  for ($o = 0; $o + 20 -le $Buffer.Length; ) {
    $size = [BitConverter]::ToInt32($Buffer, $o)
    if ($size -lt 20) { break }
    if ([BitConverter]::ToInt32($Buffer, $o + 4) -eq 0) {
      $list += [pscustomobject]@{ Group = [int][BitConverter]::ToUInt16($Buffer, $o + 12); Index = [int]$Buffer[$o + 14]; Class = [int]$Buffer[$o + 18] }
    }
    $o += $size
  }
  return , $list
}

# Mask with one bit per logical processor. Works up to and including 64 (a plain 1 -shl n is a 32-bit shift in
# PowerShell, and (1 -shl 64) - 1 would come out as 0).
function Get-ProcessorMask([int[]]$Indexes) {
  [int64]$m = 0
  foreach ($i in $Indexes) { $m = $m -bor ([int64]1 -shl $i) }
  return $m
}

# Returns EMask, FullMask, Reason. EMask 0 = the feature can't be used here.
function Get-ECoreMasks($CpuSets) {
  $no = { param($why) [pscustomobject]@{ EMask = [int64]0; FullMask = [int64]0; Reason = $why } }
  $sets = @($CpuSets | Where-Object { $_ })
  if (-not $sets.Count) { return & $no 'the CPU layout could not be read' }
  if ($sets.Count -gt 64 -or @($sets | Where-Object { $_.Group -ne 0 -or $_.Index -gt 63 }).Count) { return & $no 'this PC has more than 64 logical processors or more than one processor group' }
  if (@($sets | Select-Object -ExpandProperty Index -Unique).Count -ne $sets.Count) { return & $no 'the CPU layout makes no sense (a processor is listed twice)' }
  $top = ($sets | Measure-Object Class -Maximum).Maximum
  $e = @($sets | Where-Object { $_.Class -lt $top })
  if (-not $e.Count) { return & $no 'all cores of this CPU are of the same kind' }
  if ($e.Count -lt 4) { return & $no "this CPU has only $($e.Count) efficiency core(s), too few for background apps" }
  return [pscustomobject]@{
    EMask = Get-ProcessorMask @($e | ForEach-Object { $_.Index }); FullMask = Get-ProcessorMask @($sets | ForEach-Object { $_.Index })
    Reason = "$($e.Count) of $($sets.Count) logical processors are efficiency cores"
  }
}

function Find-ECores {
  if (-not [Environment]::Is64BitProcess) { return [pscustomobject]@{ EMask = [int64]0; FullMask = [int64]0; Reason = 'this is a 32-bit PowerShell' } }
  try {
    if (-not ('VrbCpuProbe' -as [type])) { Add-Type -TypeDefinition $CpuProbeSource -ErrorAction Stop }
    $b = [VrbCpuProbe]::Read()
    if ($null -eq $b) { return Get-ECoreMasks @() }
    return Get-ECoreMasks (ConvertFrom-CpuSetBuffer $b)
  } catch { return [pscustomobject]@{ EMask = [int64]0; FullMask = [int64]0; Reason = "the CPU check failed: $($_.Exception.Message)" } }
}

# ---------------------------------------------------------------- E-core step
$MySession = (Get-Process -Id $PID).SessionId
$Touched   = @{}                       # "pid:start" -> what the process had before
$script:SessionTicks = [int64]0        # when this VR session's E-core step began
$script:EMask = [int64]0; $script:FullMask = [int64]0

function Save-State {
  [void][IO.Directory]::CreateDirectory($DataDir)
  $s = [pscustomobject]@{ SessionTicks = $script:SessionTicks; EMask = $script:EMask; FullMask = $script:FullMask; Processes = @($Touched.Values) }
  [IO.File]::WriteAllText($StateFile, (ConvertTo-Json -InputObject $s -Depth 4))
}

function Clear-State {
  $Touched.Clear()
  $script:SessionTicks = [int64]0
  if ([IO.File]::Exists($StateFile)) { [IO.File]::WriteAllText($StateFile, '{}') }
}

# Loads what an earlier run left. Returns $true if something still has to be put back.
function Restore-State {
  if (-not [IO.File]::Exists($StateFile)) { return $false }
  try { $s = ConvertFrom-Json ([IO.File]::ReadAllText($StateFile)) } catch { Write-Event "state.json is damaged, ignored: $($_.Exception.Message)"; return $false }
  if (-not $s.SessionTicks) { return $false }
  $script:SessionTicks = [int64]$s.SessionTicks; $script:EMask = [int64]$s.EMask; $script:FullMask = [int64]$s.FullMask
  foreach ($o in @($s.Processes | Where-Object { $_ })) { $Touched["$($o.Pid):$($o.Ticks)"] = $o }
  return $true
}

function Limit-BackgroundApps([string[]]$Apps) {
  if (-not $script:SessionTicks) { $script:SessionTicks = (Get-Date).Ticks }
  $n = 0
  foreach ($p in Get-Process) {
    if ($p.SessionId -ne $MySession -or $p.Id -eq $PID) { continue }
    if ($Apps -notcontains $p.ProcessName) { continue }
    try {
      $ticks = $p.StartTime.Ticks
      $key = "$($p.Id):$ticks"
      if ($Touched.ContainsKey($key)) { continue }
      $prio = [string]$p.PriorityClass
      $aff  = [int64]$p.ProcessorAffinity
      # started during the session and already there = inherited from an app put there; its own defaults are the target
      if ($aff -eq $script:EMask -and $ticks -ge $script:SessionTicks) { $prio = 'Normal'; $aff = $script:FullMask }
      $Touched[$key] = [pscustomobject]@{ Pid = $p.Id; Ticks = $ticks; Name = $p.ProcessName; Prio = $prio; Aff = $aff }
      if (@('Normal', 'AboveNormal', 'High') -contains [string]$p.PriorityClass) { $p.PriorityClass = 'BelowNormal' }
      $p.ProcessorAffinity = [IntPtr]$script:EMask
      $n++
    } catch { }
  }
  if ($n) { Save-State }
  return $n
}

function Restore-Apps {
  if (-not $script:SessionTicks) { return 0 }
  $n = 0
  foreach ($o in @($Touched.Values)) {
    try {
      $p = Get-Process -Id ([int]$o.Pid) -ErrorAction Stop
      if ($p.StartTime.Ticks -ne [int64]$o.Ticks) { continue }
      $p.ProcessorAffinity = [IntPtr][int64]$o.Aff
      $p.PriorityClass = [string]$o.Prio
      $n++
    } catch { }
  }
  # Programs started during the session by an app on the E-cores inherited its settings. Anything older than the
  # session was put on those cores by something else and is left alone.
  foreach ($p in @(if ($Touched.Count) { Get-Process })) {
    if ($p.SessionId -ne $MySession -or $p.Id -eq $PID) { continue }
    try {
      if ([int64]$p.ProcessorAffinity -ne $script:EMask -or $p.StartTime.Ticks -lt $script:SessionTicks) { continue }
      if ($Touched.ContainsKey("$($p.Id):$($p.StartTime.Ticks)")) { continue }
      $p.ProcessorAffinity = [IntPtr]$script:FullMask
      if ([string]$p.PriorityClass -eq 'BelowNormal') { $p.PriorityClass = 'Normal' }
      $n++
    } catch { }
  }
  Clear-State
  return $n
}

# ---------------------------------------------------------------- CPU log (off by default)
$script:PrevCpu = @{}
$script:PrevTime = Get-Date
function Get-CpuSample {
  $now = Get-Date
  $dt = ($now - $script:PrevTime).TotalSeconds
  $script:PrevTime = $now
  $cur = @{}; $byName = @{}
  foreach ($p in Get-Process) {
    try { $c = $p.TotalProcessorTime.TotalSeconds } catch { continue }
    if ($null -eq $c) { continue }
    $cur[$p.Id] = $c
    if ($script:PrevCpu.ContainsKey($p.Id)) {
      $d = $c - $script:PrevCpu[$p.Id]
      if ($d -gt 0) { $byName[$p.ProcessName] = [double]$byName[$p.ProcessName] + $d }
    }
  }
  $script:PrevCpu = $cur
  if ($dt -le 0) { return }
  foreach ($k in $byName.Keys) { [pscustomobject]@{ Name = $k; Pct = 100 * $byName[$k] / ($dt * [Environment]::ProcessorCount) } }
}

function Write-CpuLog([string]$File) {
  $rows = @(Get-CpuSample)
  if (-not $rows.Count) { return }
  $t = (Get-Date).ToString('HH:mm:ss', $Invariant)
  $lines = @([string]::Format($Invariant, '{0},_TOTAL,{1:F2}', $t, ($rows | Measure-Object Pct -Sum).Sum))
  foreach ($r in ($rows | Sort-Object Pct -Descending | Select-Object -First 15)) { $lines += [string]::Format($Invariant, '{0},"{1}",{2:F2}', $t, $r.Name, $r.Pct) }
  [IO.File]::AppendAllLines($File, [string[]]$lines)
}

# Rows of the CSV -> text of the summary
function Get-CpuSummary($Rows, [string]$Title, [int]$Processors) {
  $samples = @($Rows | Where-Object { $_.Name -eq '_TOTAL' }).Count
  if (-not $samples) { return , @() }
  $out = @("$Title, $samples samples (30 s apart)", "Average share of the whole CPU (all $Processors logical processors = 100 %):", '')
  $Rows | Group-Object Name | ForEach-Object {
    $sum = 0.0
    foreach ($x in $_.Group) { $sum += [double]::Parse($x.Pct, $Invariant) }
    [pscustomobject]@{ Name = $_.Name; Avg = $sum / $samples }
  } | Sort-Object Avg -Descending | Select-Object -First 25 | ForEach-Object { $out += [string]::Format($Invariant, '{0,7:F2} %  {1}', $_.Avg, $_.Name) }
  return , $out
}

function Write-CpuSummary([string]$File, [string]$Start) {
  if (-not $File -or -not [IO.File]::Exists($File)) { return }
  $text = Get-CpuSummary @(Import-Csv -LiteralPath $File) "SteamVR session $Start to $((Get-Date).ToString('yyyy-MM-dd HH:mm', $Invariant))" ([Environment]::ProcessorCount)
  if ($text.Count) { [IO.File]::WriteAllLines(($File -replace '\.csv$', '-summary.txt'), [string[]]$text) }
}

# ---------------------------------------------------------------- close apps that stay open after SteamVR (off by default)
function Close-Apps([string[]]$Names, [string[]]$Helpers, [int]$Grace) {
  $find = { param($n) [Diagnostics.Process]::GetProcessesByName($n) | Where-Object { $_.SessionId -eq $MySession } }
  $procs = @(foreach ($n in $Names) { & $find $n })
  if (-not $procs.Count) { return $null }
  $asked = 0
  foreach ($p in $procs) { if ($p.CloseMainWindow()) { $asked++ } }
  $deadline = (Get-Date).AddSeconds($Grace)
  while ((Get-Date) -lt $deadline -and @($procs | Where-Object { -not $_.HasExited }).Count) { Start-Sleep -Milliseconds 500 }
  $left = @($procs | Where-Object { -not $_.HasExited })
  $killed = 0
  foreach ($p in $left) { try { $p.Kill(); $killed++ } catch { } }
  if ($left.Count) { foreach ($n in $Helpers) { foreach ($p in @(& $find $n)) { try { $p.Kill(); $killed++ } catch { } } } }
  $list = ($procs | ForEach-Object { "$($_.ProcessName) ($($_.Id))" }) -join ', '
  if ($left.Count) { return "$list still open after $Grace s, ended $killed process(es)" }
  return "$list closed (asked $asked of $($procs.Count))"
}

. (Join-Path $PSScriptRoot 'base-stations.ps1')        # base station functions (off by default)

# ---------------------------------------------------------------- GPU step of the watcher
$script:LastGpuNote = ''
function Update-DashboardGpu($Config) {
  if ($Config.GpuMode -eq 'off' -or (Test-SteamVRRunning)) { return }
  $plan = Get-GpuPlan $Config.SteamVRPath
  $note = ''
  if ($plan.Code -eq 'Apply' -or ($Config.GpuMode -eq 'force' -and @('AlreadySet', 'NotFound') -notcontains $plan.Code)) {
    $r = Set-DashboardGpu -Exe $plan.Exe
    if ($r.Changed -and $r.Ok) { Write-Event "vrdashboard.exe GPU setting was '$($r.Before)', set to '$($r.After)'" }
    elseif (-not $r.Ok) { $note = "could not set the vrdashboard.exe GPU setting: $($r.Error)" }
  }
  elseif ($plan.Code -ne 'AlreadySet') { $note = "GPU setting left alone: $($plan.Reason)" }
  if ($note -and $note -ne $script:LastGpuNote) { Write-Event $note }
  $script:LastGpuNote = $note
}

function Get-DashboardGpuText($Config) {
  $f = Find-SteamVRDashboard $Config.SteamVRPath
  if (-not $f.Exe) { return 'SteamVR not found' }
  $v = Get-GpuValue $f.Exe
  if ($v.Exists) { return "'$($v.Value)'" }
  return 'not set'
}

# ---------------------------------------------------------------- on / off
# This copy's watcher = a PowerShell running exactly this file with -Watch. Copies in other folders never match.
function Test-WatcherCommandLine([string]$CommandLine, [string]$Script) {
  return $CommandLine -match ('(?i)\s-File\s+"?' + [regex]::Escape($Script) + '"?\s+-Watch\s*$')
}

function Get-WatcherProcs {
  @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" |
    Where-Object { $_.ProcessId -ne $PID -and (Test-WatcherCommandLine $_.CommandLine $SelfPath) })
}

# The keepalive task belongs to this copy only if it runs this folder's keepalive.vbs.
function Get-KeepTaskState {
  $t = Get-ScheduledTask -TaskName $KeepTask -TaskPath '\' -ErrorAction SilentlyContinue
  if (-not $t) { return 'absent' }
  $mine = ([string]$t.Actions[0].Arguments).IndexOf((Join-Path $PSScriptRoot 'keepalive.vbs'), [StringComparison]::OrdinalIgnoreCase) -ge 0
  if (-not $mine) { return 'foreign' }
  if ([string]$t.State -eq 'Disabled') { return 'disabled' }
  return 'enabled'
}

function Get-RunValue {
  $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($RunPath)
  if (-not $k) { return $null }
  try { return $k.GetValue($RunName) } finally { $k.Dispose() }
}

# Did the switch stick? The keepalive task is optional: not having one is fine both ways.
function Test-SwitchResult([bool]$On, [bool]$RunSet, [string]$Task, [bool]$Running) {
  if ($On) { return $RunSet -and $Running -and $Task -ne 'disabled' }
  return -not $RunSet -and -not $Running -and $Task -ne 'enabled'
}

function Invoke-TurnOn {
  if ((Test-WatcherMutex) -and -not @(Get-WatcherProcs).Count) {
    'A watcher from another folder is already running. Turn that one off first. Nothing was changed.'
    return 1
  }
  $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($RunPath)           # opens it; only creates it if it is missing
  try { $k.SetValue($RunName, $RunCommand) } finally { $k.Dispose() }
  # a "disabled" mark left in Task Manager > Startup apps would silently win over the value
  $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($ApprovedPath, $true)
  if ($k) { try { $k.DeleteValue($RunName, $false) } finally { $k.Dispose() } }
  if ((Get-KeepTaskState) -eq 'disabled') { Enable-ScheduledTask -TaskName $KeepTask -TaskPath '\' -ErrorAction SilentlyContinue | Out-Null }
  Write-Event "watcher turned ON ($By)"
  if (-not @(Get-WatcherProcs).Count) { Start-Process "$env:SystemRoot\System32\wscript.exe" -ArgumentList "//B //Nologo `"$(Join-Path $PSScriptRoot 'start-hidden.vbs')`"" }
  $running = $false
  for ($i = 0; $i -lt 30 -and -not $running; $i++) { Start-Sleep -Milliseconds 500; $running = (Test-WatcherMutex) -and @(Get-WatcherProcs).Count -gt 0 }
  $run = (Get-RunValue) -eq $RunCommand
  $task = Get-KeepTaskState
  $ok = Test-SwitchResult $true $run $task $running
  if ($task -eq 'absent') { $task = 'none (optional)' }
  "starts with Windows: $run; watcher running: $running; keepalive task: $task"
  if ($ok) { return 0 }
  Write-Event "turn ON incomplete: run=$run task=$task running=$running"
  return 1
}

function Invoke-TurnOff {
  # task first, so it can't start the watcher again between the steps
  if ((Get-KeepTaskState) -eq 'enabled') { Disable-ScheduledTask -TaskName $KeepTask -TaskPath '\' -ErrorAction SilentlyContinue | Out-Null }
  $other = $false
  $v = Get-RunValue
  if ($v -and $v -ne $RunCommand) { $other = $true }                              # set by a copy in another folder: not ours
  elseif ($v) {
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($RunPath, $true)
    try { $k.DeleteValue($RunName, $false) } finally { $k.Dispose() }
  }
  $w = @(Get-WatcherProcs)
  foreach ($x in $w) { Stop-Process -Id $x.ProcessId -Force -ErrorAction SilentlyContinue }
  foreach ($x in $w) { Wait-Process -Id $x.ProcessId -Timeout 10 -ErrorAction SilentlyContinue }
  $n = 0
  if (-not $other -and (Restore-State)) { $n = Restore-Apps }
  $bases = if ($other) { '' } else { Stop-BaseStations }
  if ($bases) { Write-Event $bases }
  if ($w.Count -or $v) { Write-Event "watcher turned OFF ($By): stopped $($w.Count), put back $n program(s)" }
  $run = ((Get-RunValue) -eq $RunCommand)
  $task = Get-KeepTaskState
  $running = @(Get-WatcherProcs).Count -gt 0
  $ok = Test-SwitchResult $false $run $task $running
  if ($task -eq 'absent') { $task = 'none' }
  "starts with Windows: $run; watcher running: $running; keepalive task: $task; programs put back: $n"
  if ($bases) { $bases }
  if ($other) { "Another copy of this tool is set to start with Windows ($v). It was left alone." }
  if ($ok) { return 0 }
  Write-Event "turn OFF incomplete: run=$run task=$task running=$running"
  return 1
}

if ($LoadedAsLibrary) { return }

# The functions above return text lines plus a final exit code; print the text, use the code.
if ($TurnOn -or $TurnOff) {
  $lines = @(if ($TurnOn) { Invoke-TurnOn } else { Invoke-TurnOff })
  $lines | Select-Object -SkipLast 1
  exit [int]$lines[-1]
}

# ---------------------------------------------------------------- E-core test
if ($TestECores -gt 0) {
  if (Test-WatcherMutex) { 'The watcher is running. Turn it off first.'; exit 1 }
  $cfg = (Read-WatcherConfig).Config
  $m = Find-ECores
  if (-not $m.EMask) { "E-core step not possible: $($m.Reason)."; exit 1 }
  if (-not $cfg.ECoreApps.Count) { 'No apps listed under EfficiencyCores.BackgroundApps in config.json.'; exit 1 }
  if (Restore-State) { "Put back $(Restore-Apps) program(s) left over from an earlier run." }
  $script:EMask = $m.EMask; $script:FullMask = $m.FullMask
  try {
    "$($m.Reason). Changed $(Limit-BackgroundApps $cfg.ECoreApps) program(s):"
    $Touched.Values | Sort-Object Name | Format-Table Name, Pid, Prio, @{ n = 'CoresBefore'; e = { '0x{0:X}' -f $_.Aff } } -AutoSize | Out-String -Width 160
    Start-Sleep -Seconds $TestECores
  } finally { "Put back $(Restore-Apps) program(s)." }
  exit 0
}

# ---------------------------------------------------------------- base station check (read-only)
if ($TestBaseStations) {
  $r = Read-WatcherConfig
  if ($r.Error) { $r.Error; exit 1 }
  $lines = @(Test-BaseStations $r.Config.Base)
  $lines | Select-Object -SkipLast 1
  exit [int]$lines[-1]
}

# ---------------------------------------------------------------- status
if (-not $Watch) {
  $r = Read-WatcherConfig
  $cfg = $r.Config
  if ($r.Error) { $r.Error }
  $v = Get-RunValue
  "Settings file:        $ConfigFile$(if (-not [IO.File]::Exists($ConfigFile)) { ' (not there, defaults are used)' })"
  "Starts with Windows:  $(if (-not $v) { 'no' } elseif ($v -eq $RunCommand) { 'yes' } else { "another copy: $v" })"
  "Watcher running:      $(if (@(Get-WatcherProcs).Count) { 'yes' } elseif (Test-WatcherMutex) { 'yes, from another folder' } else { 'no' })"
  "Keepalive task:       $(Get-KeepTaskState)"
  "GPU fix:              $($cfg.GpuMode); vrdashboard.exe now: $(Get-DashboardGpuText $cfg)"
  $m = Find-ECores
  "E-core step:          $(if ($cfg.ECores) { 'on' } else { 'off' }); $($m.Reason)$(if ($m.EMask) { ', mask 0x{0:X}' -f $m.EMask })"
  "Close after SteamVR:  $(if ($cfg.CloseApps) { $cfg.CloseNames -join ', ' } else { 'off' })"
  "CPU log:              $(if ($cfg.CpuLog) { 'on' } else { 'off' })"
  "Base stations:        $(Get-BaseStatusText $cfg.Base)"
  exit 0
}

# ---------------------------------------------------------------- watcher
$mutex = New-Object Threading.Mutex($false, $WatcherMutex)
try { if (-not $mutex.WaitOne(0)) { exit 0 } } catch [Threading.AbandonedMutexException] { }   # the last owner was stopped; it is ours now

$r = Read-WatcherConfig
$cfg = $r.Config
Write-Event "watcher started (pid $PID)"
if ($r.Error) { Write-Event $r.Error }

$leftover = Restore-State
if ($leftover -and -not [Diagnostics.Process]::GetProcessesByName('vrserver').Length) {
  Write-Event "put back $(Restore-Apps) program(s) left over from an earlier run"
  $leftover = $false
}

$eOn = $false
if ($cfg.ECores) {
  $m = Find-ECores
  if (-not $m.EMask) { Write-Event "E-core step is off: $($m.Reason)" }
  elseif (-not $cfg.ECoreApps.Count) { Write-Event 'E-core step is off: no apps listed under EfficiencyCores.BackgroundApps' }
  else {
    $eOn = $true
    $script:EMask = $m.EMask; $script:FullMask = $m.FullMask
    try { $me = Get-Process -Id $PID; $me.PriorityClass = 'BelowNormal'; $me.ProcessorAffinity = [IntPtr]$m.EMask } catch { }
    Write-Event "E-core step is on: $($m.Reason), mask 0x$('{0:X}' -f $m.EMask)"
  }
}
if ($leftover -and -not $eOn) { Write-Event "put back $(Restore-Apps) program(s): the E-core step is off now" }

Initialize-BaseStations $cfg.Base (Get-Date)

$inVR = $false; $missing = 0; $csv = $null; $vrStart = ''; $lastError = ''
$lastApply = $lastLog = $lastGpu = [datetime]::MinValue

while ($true) {
  try {
    $vr = [Diagnostics.Process]::GetProcessesByName('vrserver').Length -gt 0
    $now = Get-Date
    if ($vr -and -not $inVR) {
      $inVR = $true; $missing = 0
      $vrStart = $now.ToString('yyyy-MM-dd HH:mm', $Invariant)
      $lastApply = $lastLog = $now
      Enter-BaseSession $now
      $moved = if ($eOn) { "; $(Limit-BackgroundApps $cfg.ECoreApps) background program(s) on the E-cores" } else { '' }
      Write-Event "SteamVR started; vrdashboard.exe GPU setting: $(Get-DashboardGpuText $cfg)$moved"
      if ($cfg.CpuLog) {
        $csv = Join-Path $LogDir ('cpu-' + $now.ToString('yyyyMMdd-HHmmss', $Invariant) + '.csv')
        [IO.File]::WriteAllText($csv, "Time,Name,Pct`r`n")
        [void]@(Get-CpuSample)
      }
    }
    elseif ($vr) {
      $missing = 0
      if ($eOn -and ($now - $lastApply).TotalSeconds -ge 15) { [void](Limit-BackgroundApps $cfg.ECoreApps); $lastApply = $now }
      if ($csv -and ($now - $lastLog).TotalSeconds -ge 30) { Write-CpuLog $csv; $lastLog = $now }
    }
    elseif ($inVR) {
      $missing++
      if ($missing -ge 3) {                                        # about 15 s without SteamVR: a restart doesn't count
        $inVR = $false; $missing = 0
        Exit-BaseSession $now
        $back = if ($eOn) { "; $(Restore-Apps) program(s) put back" } else { '' }
        Write-Event "SteamVR closed; vrdashboard.exe GPU setting: $(Get-DashboardGpuText $cfg)$back"
        if ($csv) { Write-CpuSummary $csv $vrStart; $csv = $null }
        if ($cfg.CloseApps) {
          $c = Close-Apps $cfg.CloseNames $cfg.CloseHelpers $cfg.CloseGraceSeconds
          if ($c) { Write-Event "close after SteamVR: $c" }
        }
      }
    }
    elseif (($now - $lastGpu).TotalSeconds -ge 60) { $lastGpu = $now; Update-DashboardGpu $cfg }
    Update-BaseStations (Get-Date)
  } catch {
    if ($_.Exception.Message -ne $lastError) { $lastError = $_.Exception.Message; Write-Event "error: $lastError (at line $($_.InvocationInfo.ScriptLineNumber))" }
  }
  Start-Sleep -Seconds 5
}
