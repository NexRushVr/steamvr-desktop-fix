<#
Fixes a blank SteamVR desktop view on PCs with two GPUs, by letting SteamVR's dashboard (vrdashboard.exe) run on the
GPU that drives the monitors. It changes one setting: the GpuPreference number Windows stores for vrdashboard.exe.
Nothing needs to be installed and no admin rights are needed.

  fix-steamvr-gpu.ps1                  show what is set and what would be done (changes nothing)
  fix-steamvr-gpu.ps1 apply            set it to 2 (high performance GPU), if that is right on this PC
  fix-steamvr-gpu.ps1 apply -WhatIf    show what apply would write, write nothing
  fix-steamvr-gpu.ps1 apply -Force     set it although the check says no
  fix-steamvr-gpu.ps1 undo             put back exactly what was there before the first apply

  -SteamVRPath <folder>                where SteamVR is, if it is not found by itself

Exit code: 0 = done or nothing to do, 1 = something failed, 2 = not done on purpose (the text says why).

The watcher (steamvr-watcher.ps1) loads this file for its functions.
#>
param(
  [Parameter(Position = 0)][ValidateSet('status', 'apply', 'undo')][string]$Action = 'status',
  [string]$SteamVRPath = '',
  [switch]$Force,
  [switch]$WhatIf
)

$GpuKeyPath    = 'Software\Microsoft\DirectX\UserGpuPreferences'   # under HKEY_CURRENT_USER
$DataDir       = Join-Path $env:LOCALAPPDATA 'SteamVRModeWatcher'
$GpuRecordFile = Join-Path $DataDir 'gpu-undo.json'                 # what was there before the first change
$WatcherMutex  = 'Local\SteamVRModeWatcher'

# ---------------------------------------------------------------- finding SteamVR
$DashRelative = 'bin\win64\vrdashboard.exe'

function Get-SteamLibrariesFromVdf([string]$Text) {
  $found = @()
  foreach ($m in [regex]::Matches($Text, '(?im)^\s*"(?:path|\d+)"\s+"([^"]+)"')) {
    $p = $m.Groups[1].Value -replace '\\\\', '\'
    if ($p -match '^[A-Za-z]:\\|^\\\\') { $found += $p }          # skips the "app id" "size" lines
  }
  return , $found
}

function Get-RuntimesFromVrpath([string]$Text) {
  try { $j = ConvertFrom-Json $Text } catch { return , @() }
  return , @($j.runtime | Where-Object { $_ })
}

function Test-DashboardIn([string]$Folder) {
  if (-not $Folder) { return $null }
  try { $exe = [IO.Path]::GetFullPath([IO.Path]::Combine($Folder.Replace('/', '\'), $DashRelative)) } catch { return $null }
  if ([IO.File]::Exists($exe)) { return $exe }
  return $null
}

# Returns Exe ($null when not found) and Source (where it was found, or what was tried).
function Find-SteamVRDashboard([string]$Override = '') {
  if ($Override) {
    # An explicit path is the only place to look: a typo must not silently fall back to another copy.
    $o = $Override.Trim('"').Replace('/', '\')
    if ($o -match '\\vrdashboard\.exe$') { $o = $o -replace '\\bin\\win64\\vrdashboard\.exe$', '' }
    $exe = Test-DashboardIn $o
    $src = if ($exe) { 'the path you gave' } else { "the path you gave ('$Override') has no $DashRelative" }
    return [pscustomobject]@{ Exe = $exe; Source = $src }
  }
  $tried = @()
  $vrpath = Join-Path $env:LOCALAPPDATA 'openvr\openvrpaths.vrpath'
  if ([IO.File]::Exists($vrpath)) {
    # More than one runtime can be listed, and one of them can be something other than SteamVR.
    foreach ($r in (Get-RuntimesFromVrpath ([IO.File]::ReadAllText($vrpath)))) {
      $exe = Test-DashboardIn $r
      if ($exe) { return [pscustomobject]@{ Exe = $exe; Source = 'openvrpaths.vrpath' } }
    }
    $tried += 'openvrpaths.vrpath (no SteamVR folder in it)'
  } else { $tried += 'openvrpaths.vrpath (missing)' }

  $steam = @()
  foreach ($q in @(@('HKEY_CURRENT_USER\Software\Valve\Steam', 'SteamPath'),
                   @('HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Valve\Steam', 'InstallPath'),
                   @('HKEY_LOCAL_MACHINE\SOFTWARE\Valve\Steam', 'InstallPath'))) {
    $v = [Microsoft.Win32.Registry]::GetValue($q[0], $q[1], $null)
    if ($v) { $steam += ([string]$v).Replace('/', '\') }
  }
  $libs = @()
  foreach ($s in $steam) {
    $libs += $s
    $vdf = [IO.Path]::Combine($s, 'steamapps\libraryfolders.vdf')
    if ([IO.File]::Exists($vdf)) { $libs += (Get-SteamLibrariesFromVdf ([IO.File]::ReadAllText($vdf))) }
  }
  foreach ($l in $libs) {
    $exe = Test-DashboardIn ([IO.Path]::Combine($l, 'steamapps\common\SteamVR'))
    if ($exe) { return [pscustomobject]@{ Exe = $exe; Source = 'the Steam library folders' } }
  }
  $tried += if ($steam.Count) { 'the Steam library folders (no SteamVR there)' } else { 'Steam itself (not found in the registry)' }
  return [pscustomobject]@{ Exe = $null; Source = 'looked in: ' + ($tried -join '; ') }
}

function Test-SteamVRRunning {
  foreach ($n in 'vrserver', 'vrmonitor', 'vrdashboard') {
    if ([Diagnostics.Process]::GetProcessesByName($n).Length) { return $true }
  }
  return $false
}

# ---------------------------------------------------------------- the "key=value;" text in the registry value
$PrefPattern = '(?i)(^|;)\s*GpuPreference\s*=\s*([^;]*)'

function Get-PrefToken([string]$Text) {
  $m = [regex]::Match([string]$Text, $PrefPattern)
  if ($m.Success) { return $m.Groups[2].Value.Trim() }
  return $null
}

function Set-PrefToken([string]$Text, [string]$Number) {
  if ($null -ne (Get-PrefToken $Text)) { return [regex]::Replace($Text, $PrefPattern, ('${1}GpuPreference=' + $Number)) }
  if ($Text -and -not $Text.EndsWith(';')) { $Text += ';' }
  return $Text + "GpuPreference=$Number;"
}

function Remove-PrefToken([string]$Text) {
  return ([regex]::Replace([string]$Text, $PrefPattern, '${1}') -replace ';{2,}', ';').TrimStart(';')
}

# ---------------------------------------------------------------- registry
function Get-GpuValue([string]$Exe, [string]$KeyPath = $GpuKeyPath) {
  $r = [pscustomobject]@{ KeyExists = $false; Name = $Exe; Exists = $false; Value = $null; Kind = 'String' }
  $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($KeyPath)
  if (-not $k) { return $r }
  try {
    $r.KeyExists = $true
    foreach ($n in $k.GetValueNames()) {
      if ([string]::Equals($n, $Exe, [StringComparison]::OrdinalIgnoreCase)) {
        $r.Name = $n; $r.Exists = $true
        $r.Kind = [string]$k.GetValueKind($n)
        $r.Value = $k.GetValue($n, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        break
      }
    }
  } finally { $k.Dispose() }
  return $r
}

function Read-GpuRecords([string]$File = $GpuRecordFile) {
  if (-not [IO.File]::Exists($File)) { return , @() }
  $j = ConvertFrom-Json ([IO.File]::ReadAllText($File))             # throws if the file is damaged; callers stop then
  return , @($j | Where-Object { $_ })
}

function Write-GpuRecords($Records, [string]$File = $GpuRecordFile) {
  $dir = [IO.Path]::GetDirectoryName($File)
  # nothing on record = an empty list in the file; uninstall.ps1 takes the file away
  if (-not @($Records).Count -and -not [IO.File]::Exists($File)) { return }
  [void][IO.Directory]::CreateDirectory($dir)
  [IO.File]::WriteAllText($File, (ConvertTo-Json -InputObject @($Records) -Depth 3))
}

# Sets GpuPreference to $Number and leaves every other part of the value alone. The old value is recorded first;
# without that record nothing is written. Returns Ok, Changed, Before, After, Error.
function Set-DashboardGpu {
  param([string]$Exe, [string]$Number = '2', [string]$KeyPath = $GpuKeyPath, [string]$RecordFile = $GpuRecordFile, [switch]$DryRun)
  $cur = Get-GpuValue $Exe $KeyPath
  $out = [pscustomobject]@{ Ok = $false; Changed = $false; Before = $cur.Value; After = $null; Error = '' }
  if ($cur.Exists -and $cur.Kind -ne 'String') { $out.Error = "the value has an unexpected type ($($cur.Kind)), left alone"; return $out }
  $out.After = Set-PrefToken ([string]$cur.Value) $Number
  if ($cur.Exists -and $out.After -ceq $cur.Value) { $out.Ok = $true; return $out }
  if ($DryRun) { $out.Ok = $true; $out.Changed = $true; return $out }
  try {
    $records = Read-GpuRecords $RecordFile
    if (-not @($records | Where-Object { $_.Name -eq $cur.Name }).Count) {   # the first record is the original; keep it
      $records = @($records) + [pscustomobject]@{
        Name = $cur.Name; KeyExisted = $cur.KeyExists; HadValue = $cur.Exists; Prior = [string]$cur.Value
        Written = $out.After; Time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
      }
      Write-GpuRecords $records $RecordFile
    }
    $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($KeyPath)      # opens it; only creates it if it is missing
    try { $k.SetValue($cur.Name, $out.After, [Microsoft.Win32.RegistryValueKind]::String) } finally { $k.Dispose() }
    $now = Get-GpuValue $Exe $KeyPath
    $out.Ok = $out.Changed = ($now.Value -ceq $out.After)
    if (-not $out.Ok) { $out.Error = "wrote it, but it reads back as '$($now.Value)'" }
  } catch { $out.Error = $_.Exception.Message }
  return $out
}

# Puts every recorded value back. Returns one line of text per value; throws if something could not be restored.
function Undo-DashboardGpu {
  param([string]$KeyPath = $GpuKeyPath, [string]$RecordFile = $GpuRecordFile, [switch]$DryRun)
  $records = Read-GpuRecords $RecordFile
  foreach ($r in $records) {
    $cur = Get-GpuValue $r.Name $KeyPath
    # Parts of the value other than GpuPreference that changed since then belong to someone else: keep those.
    $othersChanged = $cur.Exists -and ((Remove-PrefToken $cur.Value) -cne (Remove-PrefToken $r.Written))
    if ($r.HadValue -and -not $othersChanged) { $target = [string]$r.Prior }
    elseif ($r.HadValue) {
      $old = Get-PrefToken $r.Prior
      $target = if ($null -ne $old) { Set-PrefToken $cur.Value $old } else { Remove-PrefToken $cur.Value }
    }
    elseif ($othersChanged) { $target = Remove-PrefToken $cur.Value }
    else { $target = $null }                                               # there was no value: remove it again

    if (-not $DryRun) {
      $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($KeyPath)
      try {
        if ($null -eq $target) { $k.DeleteValue($cur.Name, $false) }
        else { $k.SetValue($cur.Name, $target, [Microsoft.Win32.RegistryValueKind]::String) }
        $empty = ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0)
      } finally { $k.Dispose() }
      if (-not $r.KeyExisted -and $empty) { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKey($KeyPath, $false) }
      $check = Get-GpuValue $r.Name $KeyPath
      if (($null -eq $target -and $check.Exists) -or ($null -ne $target -and $check.Value -cne $target)) {
        throw "could not restore '$($r.Name)': it reads '$($check.Value)' now. The undo record was kept."
      }
    }
    $was = if ($cur.Exists) { "'$($cur.Value)'" } else { 'no value' }
    $to  = if ($null -eq $target) { 'no value' } else { "'$target'" }
    "$($r.Name): $was -> $to$(if ($othersChanged) { ' (other parts changed since, kept)' })"
  }
  if (-not $DryRun) { Write-GpuRecords @() $RecordFile }
}

# ---------------------------------------------------------------- which GPU drives the monitors
# Two separate questions to Windows:
#  - EnumAdapterByGpuPreference: which GPU do "2" (high performance) and "1" (power saving) stand for on this PC?
#  - QueryDisplayConfig: which GPU does each active monitor hang off? (Used instead of DXGI's output list, because on
#    hybrid laptops DXGI can report the outputs under the GPU the asking program runs on.)
$GpuProbeSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class SvmAdapter { public string Name; public string Luid; public string Key; public bool Software; }
public class SvmDisplay { public string Luid; public long Technology; }

public static class SvmGpuProbe
{
    [DllImport("dxgi.dll")] static extern int CreateDXGIFactory1(ref Guid riid, out IntPtr factory);
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint nPaths, byte[] paths, ref uint nModes, byte[] modes, IntPtr topology);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int EnumByPreference(IntPtr self, uint index, int preference, ref Guid riid, out IntPtr adapter);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetDesc1(IntPtr self, IntPtr desc);

    static T Method<T>(IntPtr obj, int slot) where T : class
    {
        IntPtr table = Marshal.ReadIntPtr(obj);
        return (T)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(table, slot * IntPtr.Size), typeof(T));
    }

    static string Luid(int high, int low) { return high.ToString("X8") + ":" + low.ToString("X8"); }

    // preference: 1 = minimum power, 2 = high performance. Best match first. null = this Windows can't answer.
    public static List<SvmAdapter> Adapters(int preference)
    {
        Guid factory6 = new Guid("c1b6694f-ff09-44a9-b03c-77900a0a1d17");
        Guid adapter1 = new Guid("29038f61-3839-4626-91fd-086879011a05");
        IntPtr factory;
        if (CreateDXGIFactory1(ref factory6, out factory) != 0) return null;
        List<SvmAdapter> list = new List<SvmAdapter>();
        try
        {
            EnumByPreference next = Method<EnumByPreference>(factory, 29);
            IntPtr a;
            for (uint i = 0; i < 32 && next(factory, i, preference, ref adapter1, out a) == 0; i++)
            {
                IntPtr d = Marshal.AllocHGlobal(512);
                try
                {
                    if (Method<GetDesc1>(a, 10)(a, d) != 0) continue;
                    int ids = 256, luid = 272 + 3 * IntPtr.Size;   // after the name; after three SIZE_T
                    SvmAdapter x = new SvmAdapter();
                    x.Name = Marshal.PtrToStringUni(d).Trim();
                    int vendor = Marshal.ReadInt32(d, ids);
                    x.Key = vendor.ToString("X") + "-" + Marshal.ReadInt32(d, ids + 4).ToString("X") + "-" +
                            Marshal.ReadInt32(d, ids + 8).ToString("X") + "-" + Marshal.ReadInt32(d, ids + 12).ToString("X");
                    x.Luid = Luid(Marshal.ReadInt32(d, luid + 4), Marshal.ReadInt32(d, luid));
                    x.Software = (Marshal.ReadInt32(d, luid + 8) & 2) != 0 || vendor == 0x1414;
                    list.Add(x);
                }
                finally { Marshal.FreeHGlobal(d); Marshal.Release(a); }
            }
        }
        finally { Marshal.Release(factory); }
        return list;
    }

    // One entry per active monitor. null = the query failed.
    public static List<SvmDisplay> Displays()
    {
        const uint OnlyActivePaths = 2;
        for (int attempt = 0; attempt < 3; attempt++)
        {
            uint np, nm;
            if (GetDisplayConfigBufferSizes(OnlyActivePaths, out np, out nm) != 0) return null;
            byte[] p = new byte[np * 72], m = new byte[nm * 64];
            int rc = QueryDisplayConfig(OnlyActivePaths, ref np, p, ref nm, m, IntPtr.Zero);
            if (rc == 122) continue;                                // the monitors changed in between; ask again
            if (rc != 0) return null;
            List<SvmDisplay> list = new List<SvmDisplay>();
            for (int i = 0; i < np; i++)
            {
                int t = i * 72 + 20;                                // the target (monitor) half of the path
                SvmDisplay x = new SvmDisplay();
                x.Luid = Luid(BitConverter.ToInt32(p, t + 4), BitConverter.ToInt32(p, t));
                x.Technology = BitConverter.ToUInt32(p, t + 16);
                list.Add(x);
            }
            return list;
        }
        return null;
    }
}
'@

# Returns Ok, High, Low (the two GPUs, $null if none), Displays.
function Get-GpuTopology {
  $t = [pscustomobject]@{ Ok = $false; High = $null; Low = $null; Displays = @(); Error = '' }
  try {
    if (-not ('SvmGpuProbe' -as [type])) { Add-Type -TypeDefinition $GpuProbeSource -ErrorAction Stop }
    $high = [SvmGpuProbe]::Adapters(2); $low = [SvmGpuProbe]::Adapters(1); $disp = [SvmGpuProbe]::Displays()
    if ($null -eq $high -or $null -eq $low) { $t.Error = 'this Windows version cannot say which GPU is which (needs Windows 10 1803 or newer)'; return $t }
    if ($null -eq $disp) { $t.Error = 'Windows did not return the list of active monitors'; return $t }
    $t.High = $high | Where-Object { -not $_.Software } | Select-Object -First 1
    $t.Low  = $low  | Where-Object { -not $_.Software } | Select-Object -First 1
    $t.Displays = @($disp)
    $t.Ok = $true
  } catch { $t.Error = "the GPU check failed: $($_.Exception.Message)" }
  return $t
}

# Code: Apply (2 is right here), Single, OnPowerSaving, Mixed or Unknown.
function Get-GpuVerdict($Topology) {
  function V($c, $r) { [pscustomobject]@{ Code = $c; Reason = $r } }
  $t = $Topology
  if (-not $t.Ok) { return V 'Unknown' "Can't tell which GPU drives the monitors: $($t.Error)." }
  if (-not $t.High -or -not $t.Low) { return V 'Unknown' "Can't tell which GPU drives the monitors: Windows listed no usable GPU." }
  if ($t.High.Luid -eq $t.Low.Luid -or $t.High.Key -eq $t.Low.Key) {
    return V 'Single' "Windows has only one GPU to choose from here ($($t.High.Name)). This problem needs two, so there is nothing to fix."
  }
  # 16 / 17 = monitors made by software (virtual displays) or by a USB display adapter. They don't hang off a GPU port.
  $real = @($t.Displays | Where-Object { @(16, 17) -notcontains $_.Technology })
  if (-not $real.Count) { return V 'Unknown' "Can't tell which GPU drives the monitors: no active monitor on a GPU port (remote session, virtual display only, or monitors off)." }
  $nHigh = @($real | Where-Object { $_.Luid -eq $t.High.Luid }).Count
  $nLow  = @($real | Where-Object { $_.Luid -eq $t.Low.Luid }).Count
  if ($nHigh -eq $real.Count) { return V 'Apply' "All $($real.Count) active monitor(s) hang off the high performance GPU ($($t.High.Name)). GpuPreference=2 is right here." }
  if ($nLow -eq $real.Count) { return V 'OnPowerSaving' "All $($real.Count) active monitor(s) hang off the power saving GPU ($($t.Low.Name)). GpuPreference=2 would be wrong here." }
  if ($nHigh + $nLow -eq $real.Count) { return V 'Mixed' "The monitors are split: $nHigh on $($t.High.Name), $nLow on $($t.Low.Name). Either setting can only show some of them." }
  return V 'Unknown' "Can't tell which GPU drives the monitors: $($real.Count - $nHigh - $nLow) of $($real.Count) hang off a GPU that is neither choice."
}

# Everything status / apply / the watcher need to decide. Reads only. Code: NotFound, AlreadySet, Custom or a verdict code.
function Get-GpuPlan([string]$Override = '', [switch]$AlwaysCheckGpus, [string]$KeyPath = $GpuKeyPath) {
  $p = [pscustomobject]@{ Code = ''; Reason = ''; Exe = $null; Source = ''; Value = $null; Topology = $null; Verdict = $null }
  $f = Find-SteamVRDashboard $Override
  $p.Exe = $f.Exe; $p.Source = $f.Source
  if (-not $f.Exe) { $p.Code = 'NotFound'; $p.Reason = "SteamVR was not found ($($f.Source)). Give its folder with -SteamVRPath, or SteamVRPath in config.json."; return $p }
  $p.Value = Get-GpuValue $f.Exe $KeyPath
  $number = Get-PrefToken $p.Value.Value
  if ($number -eq '2' -and -not $AlwaysCheckGpus) { $p.Code = 'AlreadySet'; $p.Reason = 'Already set to 2 (high performance GPU).'; return $p }
  $p.Topology = Get-GpuTopology
  $p.Verdict = Get-GpuVerdict $p.Topology
  $p.Code = $p.Verdict.Code; $p.Reason = $p.Verdict.Reason
  if ($number -eq '2') { $p.Code = 'AlreadySet'; $p.Reason = 'Already set to 2 (high performance GPU).' }
  elseif ($p.Code -eq 'Apply' -and $number -and @('0', '1') -notcontains $number) {
    $p.Code = 'Custom'; $p.Reason = "A specific GPU was picked for vrdashboard.exe in Windows Settings ('$($p.Value.Value)'). Left alone."
  }
  return $p
}

function Test-WatcherMutex {
  $m = $null
  $there = [Threading.Mutex]::TryOpenExisting($WatcherMutex, [ref]$m)
  if ($m) { $m.Dispose() }
  return $there
}

# loaded by another script: functions only
if ($MyInvocation.InvocationName -eq '.') { return }

# ---------------------------------------------------------------- command line
$ErrorActionPreference = 'Stop'
try {
  if ($Action -eq 'undo') {
    if (-not (Read-GpuRecords).Count) { 'Nothing to undo: no change by this tool is on record.'; exit 0 }
    if ((Test-WatcherMutex) -and -not $Force -and -not $WhatIf) {
      'The watcher is running and would set the value again within a minute. Turn it off first (steamvr-watcher.ps1 -TurnOff).'
      exit 2
    }
    if ($WhatIf) { 'Would restore (nothing written):'; Undo-DashboardGpu -DryRun; exit 0 }
    Undo-DashboardGpu
    'Restored. SteamVR picks it up the next time it starts.'
    exit 0
  }

  $plan = Get-GpuPlan $SteamVRPath -AlwaysCheckGpus
  if ($plan.Code -eq 'NotFound') { $plan.Reason; 'Nothing was changed.'; exit $(if ($Action -eq 'status') { 0 } else { 2 }) }

  $names = @{ '0' = 'let Windows decide'; '1' = 'power saving GPU'; '2' = 'high performance GPU' }
  $number = Get-PrefToken $plan.Value.Value
  "SteamVR dashboard:    $($plan.Exe)  (found through $($plan.Source))"
  "Set now:              " + $(if (-not $plan.Value.Exists) { 'nothing (Windows decides)' } else { "$($plan.Value.Value)" + $(if ($number -and $names[$number]) { "  ($($names[$number]))" }) })
  if ($plan.Topology.High) { "High performance GPU: $($plan.Topology.High.Name)" }
  if ($plan.Topology.Low) { "Power saving GPU:     $($plan.Topology.Low.Name)" }
  "Check:                $($plan.Verdict.Reason)"
  "Undo record:          " + $(if ((Read-GpuRecords).Count) { 'yes' } else { 'none' })
  ''

  if ($Action -eq 'status') {
    switch ($plan.Code) {
      'AlreadySet' {
        if ($plan.Verdict.Code -eq 'Apply') { 'Already set to 2. Nothing to do.' }
        elseif ($plan.Verdict.Code -eq 'Single') { 'Already set to 2, which makes no difference with one GPU. Nothing to do.' }
        else { 'It is set to 2, but the check above does not say that is right. If the desktop view is blank, try undo, or pick "Power saving" for vrdashboard.exe in Windows Settings > System > Display > Graphics.' }
      }
      'Apply'  {
        if ($number -eq '1') { 'This is the known problem. "apply" would set it to 2.' }
        else { 'Not the known problem (that is a value of 1), but the desktop view can still be tried with 2: "apply" would set it.' }
      }
      'Single' { 'Nothing to do.' }
      default  { $(if ($plan.Code -eq 'Custom') { "$($plan.Reason) " }) + '"apply" would not change anything here. "apply -Force" would.' }
    }
    exit 0
  }

  # apply
  if ($plan.Code -eq 'AlreadySet') { 'Already set to 2. Nothing to do.'; exit 0 }
  if ($plan.Code -ne 'Apply' -and -not $Force) {
    if ($plan.Code -eq 'Custom') { $plan.Reason }
    if ($plan.Code -eq 'Single') { 'Nothing to do, nothing was changed.'; exit 0 }
    'Not applied, nothing was changed. If you know better, run: apply -Force'
    exit 2
  }
  if ((Test-SteamVRRunning) -and -not $WhatIf) { 'SteamVR is running and may write its own setting over this one. Close SteamVR, then run apply again. Nothing was changed.'; exit 2 }
  $r = Set-DashboardGpu -Exe $plan.Exe -DryRun:$WhatIf
  $before = if ($plan.Value.Exists) { "'$($r.Before)'" } else { 'no value' }
  if (-not $r.Ok) { "Failed: $($r.Error)"; exit 1 }
  if ($WhatIf) { "Would change $before to '$($r.After)' (nothing written)."; exit 0 }
  "Changed $before to '$($r.After)'. Start SteamVR and look at the desktop view. To go back: undo"
  exit 0
} catch {
  "Failed: $($_.Exception.Message)"
  exit 1
}
