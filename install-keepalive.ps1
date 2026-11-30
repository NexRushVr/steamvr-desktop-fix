<#
Sets up the scheduled task "SteamVR Mode Keepalive" for the signed-in user (no admin needed). It runs keepalive.vbs in
this folder every 5 minutes, and 15 s after a cancelled restart or shutdown (System event 1073). Only while you are
signed in. install.ps1 calls this; you don't have to.

  install-keepalive.ps1            create or update the task
  install-keepalive.ps1 -Remove    delete the task (only if it belongs to this folder)
#>
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
$Name = 'SteamVR Mode Keepalive'
$vbs  = Join-Path $PSScriptRoot 'keepalive.vbs'

$old = Get-ScheduledTask -TaskName $Name -TaskPath '\' -ErrorAction SilentlyContinue
$oldIsOurs = $old -and ([string]$old.Actions[0].Arguments).IndexOf($vbs, [StringComparison]::OrdinalIgnoreCase) -ge 0
if ($old -and -not $oldIsOurs) { "The task '$Name' belongs to another folder. Left alone."; exit 1 }

if ($Remove) {
  if ($old) { Unregister-ScheduledTask -TaskName $Name -TaskPath '\' -Confirm:$false; "Removed the task '$Name'." }
  else { "There is no task '$Name'." }
  exit 0
}

function X([string]$s) { [Security.SecurityElement]::Escape($s) }
$sid   = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$start = (Get-Date).Date.ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
$query = "<QueryList><Query Id='0' Path='System'><Select Path='System'>*[System[Provider[@Name='User32'] and EventID=1073]]</Select></Query></QueryList>"
$event1073 = @"
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>$(X $query)</Subscription>
      <Delay>PT15S</Delay>
    </EventTrigger>
"@

function Get-TaskXml([string]$ExtraTrigger) { @"
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Starts the SteamVR mode watcher again if it was stopped, for example by a cancelled restart. Set up by install-keepalive.ps1.</Description>
  </RegistrationInfo>
  <Triggers>
    <TimeTrigger>
      <Repetition>
        <Interval>PT5M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <StartBoundary>$start</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
$ExtraTrigger
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$sid</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT1M</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>%SystemRoot%\System32\wscript.exe</Command>
      <Arguments>//B //Nologo "$(X $vbs)"</Arguments>
      <WorkingDirectory>$(X $PSScriptRoot)</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"@ }

# -Force here only replaces a task of the same name, checked above to be ours
try { Register-ScheduledTask -TaskName $Name -Xml (Get-TaskXml $event1073) -Force | Out-Null }
catch {
  # some accounts may not be allowed to use an event trigger; the 5-minute check alone still works
  Register-ScheduledTask -TaskName $Name -Xml (Get-TaskXml '') -Force | Out-Null
}
"Task '$Name' is set up."
exit 0
