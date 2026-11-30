<#
Optional base station control for the watcher (2.0 base stations only, off by default). Loaded by vr-backstage.ps1;
does nothing by itself.

It runs lhbase.exe, a separate program that talks to the base stations over this PC's Bluetooth (not included, see
README). Only the serials listed in config.json are ever passed to it, never "all in range" and never "the room".

  SteamVR starts   lhbase on <serials>       up to 3 runs, 20 s apart, until all report "on"
  SteamVR closed   lhbase sleep <serials>    (or standby) some minutes later, not if SteamVR starts again; one retry

One run at a time, started in the background; Update-BaseStations is called from the watcher's 5-second loop and never
waits for a run. A run that takes too long is ended (only that process).
#>

$BaseFile     = Join-Path $DataDir 'basestations-pending.json'   # the pending sleep and the run in progress, for a watcher restart
$BaseLogName  = 'basestations.log'                                # lhbase writes it and keeps it at 1 MB plus one .old
$BaseRuns     = 3                                                 # runs of the wake
$BaseRetrySec = 20
$BaseStaleMin = 30                                                # a pending sleep this much overdue is dropped
$BaseOffCapSec = 45                                               # a sleep in progress gets this long when SteamVR starts

$script:Base = $null                                              # see Initialize-BaseStations

# ---------------------------------------------------------------- settings
# The BaseStations section of config.json -> settings. Error is set when something is wrong with it; only this feature
# is off then. Looks at no files.
function ConvertTo-BaseConfig($Section, [string]$Folder) {
  $c = @{ Enabled = $false; Tool = [IO.Path]::Combine($Folder, 'lhbase.exe'); Stations = @(); WakeOnStart = $true; After = 'sleep'; Minutes = 2.0; Error = '' }
  if ($null -eq $Section) { return $c }
  try {
    # a section or an Enabled that can't be read counts as switched on, so that the mistake is said and not just ignored
    if ($Section -isnot [pscustomobject]) { $c.Enabled = $true; throw 'BaseStations must be a { } section' }
    if ($null -ne $Section.Enabled) {
      if ($Section.Enabled -isnot [bool]) { $c.Enabled = $true; throw 'Enabled must be true or false (without quotes)' }
      $c.Enabled = $Section.Enabled
    }
    if ($null -ne $Section.WakeOnStart) {
      if ($Section.WakeOnStart -isnot [bool]) { throw 'WakeOnStart must be true or false (without quotes)' }
      $c.WakeOnStart = $Section.WakeOnStart
    }
    if ($null -ne $Section.AfterSteamVR) {
      $c.After = ([string]$Section.AfterSteamVR).ToLowerInvariant()
      if (@('sleep', 'standby', 'none') -notcontains $c.After) { throw "AfterSteamVR is '$($Section.AfterSteamVR)'; it must be sleep, standby or none" }
    }
    $m = $Section.AfterMinutes
    if ($null -ne $m) {
      if (-not ($m -is [int] -or $m -is [long] -or $m -is [double] -or $m -is [decimal]) -or $m -lt 0 -or $m -gt 60) { throw 'AfterMinutes must be a number from 0 to 60 (without quotes)' }
      $c.Minutes = [double]$m
    }
    if ($Section.Tool) {
      $t = [Environment]::ExpandEnvironmentVariables([string]$Section.Tool).Replace('/', '\')
      if ($t -notmatch '(?i)\.exe$') { throw "Tool must be the path of lhbase.exe, not '$($Section.Tool)'" }
      try { $c.Tool = [IO.Path]::GetFullPath([IO.Path]::Combine($Folder, $t)) } catch { throw "Tool is not a usable path: '$($Section.Tool)'" }
    }
    $list = @()
    foreach ($s in @($Section.Stations | Where-Object { $null -ne $_ })) {
      if (-not (Test-BaseSerial ([string]$s))) { throw "'$s' is not a serial like LHB-1A2B3C4D" }
      $u = ([string]$s).ToUpperInvariant()
      if ($list -notcontains $u) { $list += $u }
    }
    $c.Stations = $list
    if (-not $list.Count) { throw 'Stations is empty; list the serials of your base stations' }
    if ($list.Count -gt 16) { throw 'Stations has more than 16 entries' }
    if (-not $c.WakeOnStart -and $c.After -eq 'none') { throw 'there is nothing to do (WakeOnStart is false and AfterSteamVR is none)' }
  } catch { $c.Error = $_.Exception.Message }
  return $c
}

function Test-BaseSerial([string]$Serial) { return $Serial -match '^(?i:LHB)-[0-9A-Fa-f]{8}\z' }

# Why the feature can't be used, '' if it can.
function Get-BaseProblem($Config) {
  if ($Config.Error) { return $Config.Error }
  if (-not [IO.File]::Exists($Config.Tool)) { return "$($Config.Tool) is missing" }
  return ''
}

# ---------------------------------------------------------------- running lhbase
# The only place that puts a command line together. Without a serial lhbase would pick base stations by itself, so this
# refuses an empty or malformed list.
function Get-BaseArguments([string]$Command, [string[]]$Serials, [string]$Log = '', [switch]$Force) {
  if (@('on', 'sleep', 'standby', 'status') -notcontains $Command) { throw "unknown command '$Command'" }
  if (-not @($Serials).Count) { throw 'no serials' }
  foreach ($s in $Serials) { if (-not (Test-BaseSerial $s)) { throw "'$s' is not a serial" } }
  $a = @($Command) + $Serials + '--json'
  if ($Command -eq 'status') { $a += @('--scan', '5') }
  else {
    $a += @('--wait', $(if ($Command -eq 'on') { '30' } else { '20' }), '--quiet')
    if ($Force) { $a += '--force' }
    if ($Log) { $a += @('--log', $Log) }
  }
  return ($a | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
}

# Seconds a run may take. lhbase waits up to 120 s for another lhbase to finish, listens 4 s, then works on 4 base
# stations at a time: two attempts of up to 20 s connecting plus the wait for the new state.
function Get-BaseTimeLimit([string]$Command, [int]$Count) {
  if ($Command -eq 'status') { return 20 }
  $wait = if ($Command -eq 'on') { 30 } else { 20 }
  return 125 + [int][Math]::Ceiling($Count / 4.0) * (2 * (25 + $wait) + 5)
}

# Starts lhbase without waiting. Throws when it can't be started.
function Start-BaseTool([string]$Tool, [string]$Arguments) {
  $psi = New-Object Diagnostics.ProcessStartInfo $Tool
  $psi.Arguments = $Arguments
  $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
  $p = [Diagnostics.Process]::Start($psi)
  return [pscustomobject]@{ Proc = $p; Out = $p.StandardOutput.ReadToEndAsync(); Err = $p.StandardError.ReadToEndAsync() }
}

# What a finished run printed. Never waits long: something else could still hold the output open.
function Read-BaseOutput($Run) {
  $get = { param($t) try { if ($t.Wait(1000)) { return [string]$t.Result } } catch { }; return '' }
  return [pscustomobject]@{ Out = & $get $Run.Out; Err = (& $get $Run.Err).Trim() }
}

# One run's JSON -> Failed (serial and why) and Shared (channels with more than one of these base stations).
function Get-BaseVerdict([string]$Json, [string]$ErrorText, [string[]]$Serials, [string]$Want) {
  $rows = $null
  try { $rows = ConvertFrom-Json $Json -ErrorAction Stop } catch { }
  $by = @{}
  foreach ($r in @($rows)) { if ($r -is [pscustomobject] -and $r.serial -and $Serials -contains $r.serial) { $by[([string]$r.serial).ToUpperInvariant()] = $r } }
  $short = ($ErrorText -replace '\s+', ' ').Trim()
  if ($short.Length -gt 200) { $short = $short.Substring(0, 200) + '...' }
  $failed = @()
  foreach ($s in $Serials) {
    $r = $by[$s]
    if (-not $r) { $failed += "$s ($(if ($short) { $short } else { 'no answer from lhbase' }))" }
    elseif ($r.ok -ne $true -or $r.power -ne $Want) {
      $why = if ([string]$r.error -like 'not found*') { "didn't answer: unplugged or out of Bluetooth range" } elseif ($r.error) { [string]$r.error } elseif ($r.power) { "still $($r.power)" } else { 'state unknown' }
      $failed += "$s ($why)"
    }
  }
  $shared = @()
  $groups = @{}
  foreach ($r in $by.Values) {
    $ch = $r.channel -as [int]
    if ($ch -gt 0) { $groups[$ch] = @($groups[$ch] | Where-Object { $_ }) + [string]$r.serial }
  }
  foreach ($ch in ($groups.Keys | Sort-Object)) { if ($groups[$ch].Count -gt 1) { $shared += "channel ${ch}: $(($groups[$ch] | Sort-Object) -join ' + ')" } }
  return [pscustomobject]@{ Failed = $failed; Shared = $shared }
}

function Show-Toast([string]$Title, [string]$Text) {
  try {
    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $t = [Security.SecurityElement]::Escape($Title); $b = [Security.SecurityElement]::Escape($Text)
    $xml.LoadXml("<toast><visual><binding template=`"ToastGeneric`"><text>$t</text><text>$b</text></binding></visual></toast>")
    $app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'      # Windows PowerShell's own id
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($app).Show([Windows.UI.Notifications.ToastNotification]::new($xml))
  } catch { Write-Event "notification failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- the file that survives a watcher restart
function Save-BaseFile {
  $b = $script:Base
  $o = [ordered]@{}
  if ($b.OffAt) { $o.OffAt = $b.OffAt.ToUniversalTime().ToString('o') }
  if ($b.Run -and $b.Run.Proc) { $o.Run = [ordered]@{ Pid = $b.Run.Proc.Id; Started = [string]$b.Run.Started; Tool = $b.Run.Tool; Command = $b.Run.Command } }
  elseif ($b.Orphan) { $o.Run = [ordered]@{ Pid = $b.Orphan.Proc.Id; Started = [string]$b.Orphan.Started; Tool = $b.Orphan.Tool; Command = $b.Orphan.Command } }
  try {
    if (-not $o.Count -and -not [IO.File]::Exists($BaseFile)) { return }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($BaseFile))
    [IO.File]::WriteAllText($BaseFile, (ConvertTo-Json -InputObject $o -Depth 3))
  } catch { Write-Event "base stations: could not write ${BaseFile}: $($_.Exception.Message)" }
}

# OffAt (local time or $null) and Orphan (a run of an earlier watcher that is still going, or $null).
function Read-BaseFile {
  $r = [pscustomobject]@{ OffAt = $null; Orphan = $null; Damaged = $false }
  if (-not [IO.File]::Exists($BaseFile)) { return $r }
  $j = $null
  try {
    $text = [IO.File]::ReadAllText($BaseFile)
    # read with a pattern: ConvertFrom-Json turns the time into different things in different PowerShell versions
    $m = [regex]::Match($text, '"OffAt"\s*:\s*"([^"]+)"')
    if ($m.Success) { $r.OffAt = [datetime]::ParseExact($m.Groups[1].Value, 'o', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() }
    $j = ConvertFrom-Json $text -ErrorAction Stop
  } catch { $r.OffAt = $null; $r.Damaged = $true }
  if ($j -and $j.Run) {
    try {
      $p = [Diagnostics.Process]::GetProcessById([int]$j.Run.Pid)
      # the same process only if number, exact start time and program name all match
      if ([string]$p.StartTime.ToFileTimeUtc() -eq [string]$j.Run.Started -and $p.ProcessName -eq [IO.Path]::GetFileNameWithoutExtension([string]$j.Run.Tool)) {
        $r.Orphan = [pscustomobject]@{ Proc = $p; Started = [string]$j.Run.Started; Tool = [string]$j.Run.Tool; Command = [string]$j.Run.Command; Deadline = $null }
      }
    } catch { }
  }
  return $r
}

# Ends exactly the process behind this object, if it still runs.
function Stop-BaseProcess($Proc) {
  try { if (-not $Proc.HasExited) { $Proc.Kill(); [void]$Proc.WaitForExit(2000) } } catch { }
}

# ---------------------------------------------------------------- the steps
# $Config = the result of ConvertTo-BaseConfig. Called once when the watcher starts.
function Initialize-BaseStations($Config, [datetime]$Now) {
  $problem = if ($Config.Enabled) { Get-BaseProblem $Config } else { '' }
  $script:Base = @{
    On = $Config.Enabled -and -not $problem; Config = $Config
    InVR = $false; Session = 0                        # Session counts SteamVR starts: an older run's result changes nothing
    Run = $null; Orphan = $null
    WakeAt = $null; WakeNo = 0; Force = $false
    OffAt = $null; OffNo = 0
    Warned = $false; ChannelWarned = $false
  }
  $b = $script:Base
  if ($problem) { Write-Event "base stations: off, $problem" }
  $f = Read-BaseFile
  if ($f.Damaged) { Write-Event 'base stations: the pending file is damaged, ignored' }
  if ($f.Orphan) {
    $b.Orphan = $f.Orphan
    $b.Orphan.Deadline = $Now.AddSeconds((Get-BaseTimeLimit $f.Orphan.Command 4))
    Write-Event "base stations: a '$($f.Orphan.Command)' command of an earlier watcher is still running"
  }
  if ($f.OffAt) {
    $late = ($Now - $f.OffAt).TotalMinutes
    if (-not $b.On -or $Config.After -eq 'none') { Write-Event 'base stations: a pending sleep was dropped, this is off now' }
    elseif ($late -gt $BaseStaleMin) { Write-Event "base stations: a pending $($Config.After) was dropped, it is $([int]$late) minutes late; they stay as they are" }
    else {
      $b.OffAt = if ($late -lt - ($Config.Minutes + 1)) { $Now.AddMinutes($Config.Minutes) } else { $f.OffAt }     # the clock was changed
      Write-Event "base stations: $($Config.After) was still pending, due at $($b.OffAt.ToString('HH:mm:ss'))"
    }
  }
  Save-BaseFile
}

# SteamVR started
function Enter-BaseSession([datetime]$Now) {
  $b = $script:Base
  $b.InVR = $true; $b.Session++
  $b.Warned = $false; $b.ChannelWarned = $false
  $busy = if ($b.Run) { $b.Run } else { $b.Orphan }
  $offRunning = $busy -and @('sleep', 'standby') -contains $busy.Command
  if ($offRunning) {
    # The wake has to be the last command they get: it waits for this one, but not long, and is sent even to a base
    # station that still looks like it is on.
    $cap = $Now.AddSeconds($BaseOffCapSec)
    if ($busy.Deadline -gt $cap) { $busy.Deadline = $cap }
    $b.Force = $true
    if ($b.On) { Write-Event "base stations: SteamVR started while the $($busy.Command) command was running, turning them back on after it" }
  }
  elseif ($b.OffAt) { Write-Event "base stations: pending $($b.Config.After) cancelled, SteamVR started again" }
  $b.OffAt = $null; $b.OffNo = 0
  if ($b.On -and ($b.Config.WakeOnStart -or $offRunning)) { $b.WakeAt = $Now; $b.WakeNo = 0 }
  Save-BaseFile
}

# SteamVR closed
function Exit-BaseSession([datetime]$Now) {
  $b = $script:Base
  $b.InVR = $false
  $b.WakeAt = $null; $b.Force = $false
  if ($b.On -and $b.Config.After -ne 'none') { $b.OffAt = $Now.AddMinutes($b.Config.Minutes); $b.OffNo = 0 }
  Save-BaseFile
}

function Start-BaseRun([string]$Command, [datetime]$Now) {
  $b = $script:Base; $c = $b.Config
  $run = [pscustomobject]@{ Command = $Command; Session = $b.Session; Proc = $null; Out = $null; Err = $null; Started = ''; Tool = $c.Tool
                            Deadline = $Now.AddSeconds((Get-BaseTimeLimit $Command $c.Stations.Count)); Problem = '' }
  try {
    [void][IO.Directory]::CreateDirectory($LogDir)
    $args1 = Get-BaseArguments $Command $c.Stations (Join-Path $LogDir $BaseLogName) -Force:($Command -eq 'on' -and $b.Force)
    $s = Start-BaseTool $c.Tool $args1
    $run.Proc = $s.Proc; $run.Out = $s.Out; $run.Err = $s.Err
    try { $run.Started = [string]$s.Proc.StartTime.ToFileTimeUtc() } catch { }
  } catch { $run.Problem = "lhbase did not start: $($_.Exception.Message)" }
  $b.Run = $run
  Save-BaseFile
}

function Complete-BaseRun($Run, [datetime]$Now) {
  $b = $script:Base; $c = $b.Config
  $b.Run = $null
  $want = @{ on = 'on'; sleep = 'sleeping'; standby = 'standby' }[$Run.Command]
  if ($Run.Problem) { $v = [pscustomobject]@{ Failed = @($Run.Problem); Shared = @() } }
  else {
    $o = Read-BaseOutput $Run
    $v = Get-BaseVerdict $o.Out $o.Err $c.Stations $want
  }
  if ($Run.Proc) { $Run.Proc.Dispose() }
  $ok = -not $v.Failed.Count
  $why = $v.Failed -join '; '
  $n = $c.Stations.Count
  $current = $Run.Session -eq $b.Session

  if ($v.Shared.Count -and $b.InVR -and -not $b.ChannelWarned) {
    Write-Event "base stations: same channel: $($v.Shared -join '; ')"
    Show-Toast 'Base stations share a channel' ($v.Shared -join "`n")
    $b.ChannelWarned = $true
  }

  if ($Run.Command -eq 'on') {
    $b.Force = $false
    if ($ok) { Write-Event "base stations: all $n on$(if ($b.WakeNo -gt 1) { " (run $($b.WakeNo))" })" }
    elseif (-not $b.InVR -or -not $current) { Write-Event "base stations: not on: $why (SteamVR was closed, no more tries)" }
    elseif ($b.WakeNo -lt $BaseRuns) {
      Write-Event "base stations: not on yet: $why - run $($b.WakeNo + 1) in $BaseRetrySec s"
      $b.WakeAt = $Now.AddSeconds($BaseRetrySec)
    } else {
      Write-Event "base stations: NOT ON after $BaseRuns runs: $why"
      if (-not $b.Warned) { Show-Toast 'Base station not on' ($v.Failed -join "`n") }
      $b.Warned = $true
    }
  }
  else {
    $word = if ($Run.Command -eq 'sleep') { 'asleep' } else { 'in standby' }
    if ($b.InVR -or -not $current) { Write-Event "base stations: the $($Run.Command) command ended after SteamVR had started again" }
    elseif ($ok) { Write-Event "base stations: all $n $word$(if ($b.OffNo -gt 1) { " (run $($b.OffNo))" })"; $b.OffAt = $null }
    elseif ($b.OffNo -lt 2) {
      Write-Event "base stations: not $word yet: $why - run 2 in $BaseRetrySec s"
      $b.OffAt = $Now.AddSeconds($BaseRetrySec)
    } else {
      Write-Event "base stations: NOT ${word}: $why"
      Show-Toast "Base station not $word" ($v.Failed -join "`n")
      $b.OffAt = $null
    }
  }
  Save-BaseFile
}

# Called every few seconds. Does not wait for anything.
function Update-BaseStations([datetime]$Now) {
  $b = $script:Base
  if ($b.Orphan) {
    if ($b.Orphan.Proc.HasExited) { $b.Orphan = $null; Save-BaseFile }
    elseif ($Now -ge $b.Orphan.Deadline) {
      Write-Event "base stations: the '$($b.Orphan.Command)' command of an earlier watcher took too long, ended"
      Stop-BaseProcess $b.Orphan.Proc
      $b.Orphan = $null; Save-BaseFile
    }
    else { return }
  }
  if ($b.Run) {
    $r = $b.Run
    if (-not $r.Problem -and -not $r.Proc.HasExited) {
      if ($Now -lt $r.Deadline) { return }
      Stop-BaseProcess $r.Proc
      $r.Problem = "lhbase $($r.Command) took too long and was ended"
    }
    Complete-BaseRun $r $Now
    return
  }
  if (-not $b.On) { return }
  if ($b.WakeAt) {
    if ($Now -ge $b.WakeAt) { $b.WakeAt = $null; $b.WakeNo++; Start-BaseRun 'on' $Now }
    return                                            # a sleep never overtakes a wake that is still due
  }
  if ($b.OffAt -and ($Now - $b.OffAt).TotalMinutes -gt $BaseStaleMin) {              # the PC was suspended in between
    Write-Event "base stations: a pending $($b.Config.After) was dropped, it is $([int]($Now - $b.OffAt).TotalMinutes) minutes late; they stay as they are"
    $b.OffAt = $null; Save-BaseFile
  }
  if ($b.OffAt -and $Now -ge $b.OffAt -and -not $b.InVR) { $b.OffNo++; Start-BaseRun $b.Config.After $Now }
}

# -TurnOff, after the watcher was stopped. Nothing new is sent: a pending sleep is dropped. A command already running gets
# some seconds to finish and is ended if it doesn't. Returns a line of text, '' if there was nothing.
function Stop-BaseStations([int]$WaitSec = 20) {
  $f = Read-BaseFile
  $said = @()
  if ($f.OffAt) { $said += 'a pending sleep was dropped, the base stations stay as they are' }
  if ($f.Orphan) {
    $done = $false
    try { $done = $f.Orphan.Proc.WaitForExit($WaitSec * 1000) } catch { }
    if ($done) { $said += "the '$($f.Orphan.Command)' command that was running finished, not checked" }
    else { Stop-BaseProcess $f.Orphan.Proc; $said += "the '$($f.Orphan.Command)' command that was running was ended after $WaitSec s" }
  }
  if ([IO.File]::Exists($BaseFile)) { try { [IO.File]::WriteAllText($BaseFile, '{}') } catch { } }
  if (-not $said.Count) { return '' }
  return 'base stations: ' + ($said -join '; ')
}

# -TestBaseStations: what the listed base stations report. Read-only.
function Test-BaseStations($Config) {
  $problem = Get-BaseProblem $Config
  if ($problem) { "Can't check: $problem."; return 1 }
  if (-not $Config.Enabled) { 'Base station control is off in config.json. Checking anyway; this changes nothing.' }
  try { $s = Start-BaseTool $Config.Tool (Get-BaseArguments 'status' $Config.Stations) }
  catch { "lhbase did not start: $($_.Exception.Message)"; return 1 }
  $limit = Get-BaseTimeLimit 'status' $Config.Stations.Count
  if (-not $s.Proc.WaitForExit($limit * 1000)) { Stop-BaseProcess $s.Proc; "No answer from lhbase after $limit s, ended it."; return 1 }
  $o = Read-BaseOutput $s
  $rows = $null
  try { $rows = ConvertFrom-Json $o.Out -ErrorAction Stop } catch { }
  $heard = 0
  foreach ($serial in $Config.Stations) {
    $r = @($rows) | Where-Object { $_ -is [pscustomobject] -and $_.serial -eq $serial } | Select-Object -First 1
    if ($r) { $heard++; '{0}  {1}, channel {2}, signal {3} dBm' -f $serial, $r.power, $r.channel, $r.rssi }
    else { "$serial  not heard" }
  }
  if ($heard -lt $Config.Stations.Count -and $o.Err) { $o.Err }
  if ($heard -eq $Config.Stations.Count) { return 0 }
  return 1
}

function Get-BaseStatusText($Config) {
  if (-not $Config.Enabled) { return "off$(if ($Config.Error -and $Config.Stations.Count) { " ($($Config.Error))" })" }
  $p = Get-BaseProblem $Config
  if ($p) { return "off, $p" }
  $f = Read-BaseFile
  $after = if ($Config.After -eq 'none') { 'nothing' } else { "$($Config.After) after $($Config.Minutes) min" }
  return "on; $($Config.Stations.Count) listed; wake at start: $(if ($Config.WakeOnStart) { 'yes' } else { 'no' }); after SteamVR: $after$(if ($f.OffAt) { "; pending for $($f.OffAt.ToString('HH:mm:ss'))" })"
}
