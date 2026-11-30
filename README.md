# VR Backstage

Things that run in the background for SteamVR on Windows. Use any of them.

1. **VR mode:** while SteamVR runs, background programs (browser, chat and so on) move to the CPU's efficiency cores at
   lower priority, so VR has the performance cores to itself. Everything goes back when SteamVR closes. It can also close
   apps that stay open after SteamVR, and log what used the CPU. All of this is off until you switch it on.
2. **Desktop view fix:** for PCs with two GPUs (an integrated one in the CPU and a dedicated graphics card) where the
   built-in desktop view in SteamVR's dashboard is blank. Works on its own, nothing to install.
3. **Base stations (optional):** wakes your 2.0 base stations when SteamVR starts and puts them to sleep after it. Off
   until you set it up, and it needs a program that is not included.

No admin rights are needed. A small tray app to switch the watcher on and off is included as source (optional).

## Desktop view fix

### What is wrong

SteamVR's dashboard is a program called `vrdashboard.exe`. Windows can be told which GPU a program runs on. If
`vrdashboard.exe` is set to "power saving", it runs on the integrated GPU. When your monitors are plugged into the
graphics card, it then can't copy their picture, and the desktop view stays blank. SteamVR's log says:

    Failed to duplicate output. The specified device interface or feature level is not supported

The setting is in the registry: `HKEY_CURRENT_USER\Software\Microsoft\DirectX\UserGpuPreferences`, under the full path
of `vrdashboard.exe`. `GpuPreference=1;` means power saving, `GpuPreference=2;` means high performance.

SteamVR manages this value itself, so a change made once in Windows Settings may not stay. That is why there is also a
watcher (below).

### Quick fix (nothing to install)

1. Download the repository as a zip and unpack it.
2. Close SteamVR.
3. Double-click `gpu-fix.cmd`. (Windows may warn about a downloaded file; it is a plain text script you can read
   first.) It first shows what is set and what it would do. Nothing is changed yet.
4. Type `apply` and press Enter. To go back later: run it again and type `undo`.
5. Start SteamVR and look at the desktop view.

No admin rights are needed. You need Windows 10 (1803 or newer) or Windows 11.

It only changes the setting if all your active monitors hang off the high performance GPU. It tells you and changes
nothing when

- the monitors hang off the integrated GPU (many laptops). Power saving is the right choice there.
- the monitors are split over both GPUs, or it can't tell (remote session, only a virtual display).
- you picked a specific GPU for `vrdashboard.exe` in Windows Settings.
- the PC has one GPU. Then this is not your problem.

The same from a command line:

    powershell -ExecutionPolicy Bypass -File fix-steamvr-gpu.ps1                 (show only)
    powershell -ExecutionPolicy Bypass -File fix-steamvr-gpu.ps1 apply -WhatIf   (show what apply would write)
    powershell -ExecutionPolicy Bypass -File fix-steamvr-gpu.ps1 apply
    powershell -ExecutionPolicy Bypass -File fix-steamvr-gpu.ps1 apply -Force    (set it although the check says no)
    powershell -ExecutionPolicy Bypass -File fix-steamvr-gpu.ps1 undo

If SteamVR is not found, add `-SteamVRPath "D:\SteamLibrary\steamapps\common\SteamVR"` (your folder).

### If SteamVR sets it back

The watcher (below) checks the setting once a minute while SteamVR is **not** running, with the same rules as above, and
sets it to 2 when it is something else. That includes when nothing is set. To use the watcher only for VR mode, set
`GpuFix.Mode` to `off` in its `config.json`.

## Install the watcher

The watcher is a small hidden script. VR mode and base station control need it. Run this from the unpacked folder, without admin rights:

    powershell -ExecutionPolicy Bypass -File install.ps1

If you installed an earlier version named SteamVRModeWatcher, run that version's `uninstall.ps1` first.

To switch it off and on later:

    cd "%LOCALAPPDATA%\Programs\VRBackstage"
    powershell -ExecutionPolicy Bypass -File vr-backstage.ps1             (show settings and state)
    powershell -ExecutionPolicy Bypass -File vr-backstage.ps1 -TurnOff
    powershell -ExecutionPolicy Bypass -File vr-backstage.ps1 -TurnOn

(These are for the Command Prompt. In PowerShell, write `$env:LOCALAPPDATA` instead of `%LOCALAPPDATA%`.)

Switching the watcher off does not change the GPU setting. `gpu-fix.cmd` in the same folder does (`undo`).

## VR mode

It is off after installing. To switch it on:

1. Install the watcher (above).
2. Open `%LOCALAPPDATA%\Programs\VRBackstage\config.json` in Notepad. Under `EfficiencyCores`, change
   `"Enabled": false` to `"Enabled": true`, and list the programs you want moved in `BackgroundApps`. Leave out SteamVR,
   your game, your streaming app, overlays, audio and recording programs.
3. Switch the watcher off and on (above). Its status shows whether your CPU has efficiency cores.

All settings are in that file. Switch the watcher off and on after a change. If the file has a mistake in it, the watcher
switches everything off and says so in its log. (A wrong value under `BaseStations` only switches that part off.)

| Setting | What it does |
|---|---|
| `SteamVRPath` | SteamVR's folder, if it isn't found by itself. Write `\\` for each `\`. |
| `GpuFix.Mode` | `auto` (default), `force` (skip the monitor check), `off` |
| `EfficiencyCores` | While SteamVR runs, the programs in `BackgroundApps` use only the efficiency cores, at Below Normal priority. They go back when SteamVR closes. Only on CPUs with performance and efficiency cores (at least 4 of them) and up to 64 logical processors. |
| `CloseAfterSteamVR` | Closes the listed apps after SteamVR closes. Some apps SteamVR starts can miss it quitting, and then Steam keeps showing SteamVR as running. It asks the window to close first and ends the program only if it is still open after `GraceSeconds`. |
| `CpuLog` | Writes which programs used the CPU while SteamVR ran, every 30 seconds, plus a summary. |
| `BaseStations` | See "Base stations (optional)". |

Program names are written without `.exe`. To try the efficiency-core step for 20 seconds:
`vr-backstage.ps1 -TestECores 20`.

Efficiency-core limits: if another tool (Process Lasso, for example) also sets CPU cores, a program it starts on exactly
the same cores during a session is set to all cores when SteamVR closes. Programs that were already there are left alone.
Programs running as administrator can't be changed.

## Base stations (optional)

When SteamVR starts, the watcher wakes the base stations you list and checks that each one reports "on" (up to 3 tries,
20 seconds apart). Some minutes after SteamVR closed, it puts them to sleep and checks that too (one more try if
needed). If SteamVR starts again before that, nothing is sent. You get a Windows notification if a base station doesn't
get there, or if two of yours share a channel.

You don't need this if SteamVR already does it, as it can through the Bluetooth radio of some headsets. Use only one of the two.

### What it needs

- **2.0 base stations.** It does not work with 1.0.
- **A Bluetooth adapter** in the PC, in range of the base stations.
- **`lhbase.exe`.** It is not part of this download. It is the base station tool of
  [openhouse](https://github.com/YusufOzmen01/openhouse) (by YusufOzmen01, MIT license), in this fork and branch:
  [`lh2-basestation-power`](https://github.com/NexRushVr/openhouse/tree/lh2-basestation-power), folder `apps/lhbase`. Build
  it yourself (see that branch's README). It is another project's program and sends commands to your hardware, so use one
  built from source you can look at, not one from here.

### Set it up

1. Run `lhbase.exe` with no arguments. It lists the 2.0 base stations in range with their serials (`LHB-` and 8
   characters). It may also hear a neighbour's, so check which ones are yours.
2. Fill in `BaseStations` in `config.json` (the serials here are placeholders):

        "BaseStations": {
          "Enabled": true,
          "Tool": "C:\\Tools\\lhbase.exe",
          "Stations": ["LHB-1A2B3C4D", "LHB-1A2B3C4E"],
          "WakeOnStart": true,
          "AfterSteamVR": "sleep",
          "AfterMinutes": 2
        }

3. Check it, without changing anything: `vr-backstage.ps1 -TestBaseStations`. It shows what the listed base stations
   report.
4. Switch the watcher off and on.

| Setting | What it does |
|---|---|
| `Tool` | Path of `lhbase.exe`. Empty = next to `vr-backstage.ps1`. |
| `Stations` | The serials. Only these are ever passed to `lhbase.exe`. |
| `WakeOnStart` | `true` or `false` |
| `AfterSteamVR` | `sleep` (lasers and motor off, about 12 seconds to spin up again), `standby` (lasers off, the motor keeps running) or `none` |
| `AfterMinutes` | 0 to 60 |

### Good to know

- **PC shut down or suspended before the sleep was sent:** it is sent when the watcher runs again, but only up to 30
  minutes late. After that it is dropped and the base stations stay on.
- **Switching the watcher off** drops a pending sleep; the base stations stay as they are. A command already running
  gets 20 seconds to finish and is ended if it doesn't.
- **SteamVR starts while a sleep is being sent:** the wake is sent after it, even if `WakeOnStart` is `false`.
- **`lhbase.exe` hangs:** it is ended after a time limit (4 minutes for up to 4 base stations) and counts as a failed try.
- Don't use it for base stations that another PC uses too. It can put them to sleep while that PC needs them.

## Tray app (optional)

A tray icon to switch the watcher on and off: green = on, grey = off, amber = on but not running. Left click switches,
right click shows a menu. It is not needed for anything else.

The scripts work without it and need no extra software. The tray app must be built, unless the download you have
contains a `tray` folder with `VRBackstageTray.exe` in it (`install.ps1` then installs that one):

- **Prebuilt:** needs the .NET 9 Desktop Runtime.
- **Build it yourself:** install the .NET 9 SDK, then `powershell -ExecutionPolicy Bypass -File install.ps1 -BuildTray`.

It ends up in `%LOCALAPPDATA%\Programs\VRBackstage\tray`. Start it once and tick "Start this app with Windows" in
its menu if you want it at every logon. The icons are drawn by `VRBackstageTray/tools/make_icons.py`.

## What each part changes on your PC

| Part | Changes |
|---|---|
| `gpu-fix.cmd`, `fix-steamvr-gpu.ps1` | `apply`: the `GpuPreference` number in the one registry value for `vrdashboard.exe` (other parts of that value stay), and a note of the old value in `%LOCALAPPDATA%\VRBackstage\gpu-undo.json`. `undo` restores the registry exactly and empties the note. |
| `install.ps1` | Copies the files to `%LOCALAPPDATA%\Programs\VRBackstage`, adds the startup entry `VRBackstageWatcher` (`HKCU\...\Run`) and the scheduled task `VR Backstage Keepalive`, and starts the watcher. |
| Keepalive task | Every 5 minutes, and after a cancelled restart, starts the watcher if it is not running. A restart that gets cancelled ends the watcher without a new logon. Leave it out with `install.ps1 -NoKeepalive`. |
| Watcher | The same registry value. Writes `%LOCALAPPDATA%\VRBackstage\logs\watcher.log`. The VR mode parts only if you switch them on. |
| Base stations | Only if you switch it on: the power state of the base stations you listed, through `lhbase.exe`. Writes `basestations-pending.json` and `logs\basestations.log` (plus `.old`, about 1 MB each) in `%LOCALAPPDATA%\VRBackstage`; they contain the serials. `lhbase.exe` itself remembers Bluetooth addresses in `%APPDATA%\lh`. |
| Tray app | The startup entry `VRBackstageTray`, only if you tick it in its menu. |

Everything is for your Windows account only. No admin rights, no services, no internet access. Logs stay on your PC.

## Remove it

    powershell -ExecutionPolicy Bypass -File uninstall.ps1

It asks whether to put the GPU setting back. `-RestoreGpu` or `-KeepGpu` answers that in advance. It removes the startup
entries, the task, the files, the logs, the undo record and the base station files. Only files this tool made are
deleted. If you put your own files in its folders (`lhbase.exe`, for example), they stay and it tells you. What
`lhbase.exe` keeps in `%APPDATA%\lh` stays too. Uninstalling sends nothing to base stations.

If you only used `gpu-fix.cmd`: choose `undo`, then delete the unpacked folder and `%LOCALAPPDATA%\VRBackstage`.

## How far this is tested

- On one PC (integrated GPU plus graphics card, monitors on the graphics card) the value was 1. A watcher doing the same
  thing set it to 2, and it read 2 at every logged SteamVR start and stop after that, in dozens of sessions over about a
  month. Some of those sessions were short tests.
- It was not recorded whether the desktop view itself came back on that PC.
- This version is a rewrite of that watcher for other PCs. On that same PC, these were run: install, update, switching on
  and off (script and tray app), the keepalive task restarting a stopped watcher, `apply`, `undo` and the watcher
  correcting a wrong value (with a stand-in SteamVR folder), and uninstall. The startup entries and the GPU settings were identical before and after.
- VR mode was run on that PC with stand-in programs, including a stand-in for SteamVR: the efficiency-core step, programs
  started during the session, switching off during the session, ending an app that stays open, and the CPU log. An
  earlier version of it ran in real SteamVR sessions.
- Base station control: this code was tested only with a stand-in for `lhbase.exe`, which answers like it (also failing,
  slow, hanging and answering nonsense) and talks to nothing. It has not been run with real base stations, with the real
  `lhbase.exe`, or in a real session, and the notification was not shown.
- After the rename to VR Backstage, these were run again: install, switching on and off (script and tray app), a stand-in
  SteamVR session with the efficiency-core and base station steps, and uninstall. The keepalive restart, `apply`, `undo`
  and the CPU log were last run before it.
- Not run yet: this version during a real SteamVR session, closing an app through its window, and clicking the tray
  icon.
- No other PC has been tested. The rules for laptops, one GPU, split monitors and other CPUs were only tested with made-up
  data.

A value of 1 is one known cause of a blank desktop view. There can be others, and then this won't help.

## Other limits

- A laptop that is sometimes docked: the check looks at the monitors connected at that moment. A value set to 2 is not
  set back when you undock. Use `undo`, or don't use the watcher there.
- The watcher starts through VBScript, which Microsoft plans to remove from Windows some day. `fix-steamvr-gpu.ps1` does
  not need it.
- Two Windows accounts on one PC can't both have the keepalive task. The watcher works without it.

## License

MIT, see `LICENSE`.
