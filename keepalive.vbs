' Starts the watcher in this folder if it is not running. Run by the scheduled task "SteamVR Mode Keepalive" every
' 5 minutes and 15 s after a cancelled restart or shutdown (a restart attempt ends hidden programs even when it is
' cancelled, and there is no new logon then to start them again).
' Does nothing while SteamVRModeWatcher is disabled in Task Manager > Startup apps. Never shows a window.
Option Explicit
On Error Resume Next

Dim sh, fso, here, flag, disabled, procs, p, line, running
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
here = fso.GetParentFolderName(WScript.ScriptFullName)

' Task Manager's switch: a value whose first byte is odd = disabled. No value = enabled.
disabled = False
flag = sh.RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run\SteamVRModeWatcher")
If Err.Number = 0 And IsArray(flag) Then disabled = ((flag(0) And 1) = 1)
Err.Clear
If disabled Then WScript.Quit 0

' Only a PowerShell running this folder's script counts. If WMI fails, start it anyway: the watcher allows one copy only.
running = False
Set procs = GetObject("winmgmts:\\.\root\cimv2").ExecQuery("SELECT CommandLine FROM Win32_Process WHERE Name = 'powershell.exe' OR Name = 'pwsh.exe'")
If Err.Number = 0 Then
  For Each p In procs
    line = ""
    line = LCase("" & p.CommandLine)
    If InStr(line, LCase(fso.BuildPath(here, "steamvr-watcher.ps1"))) > 0 Then
      If InStr(line, " -watch") > 0 Then running = True
    End If
  Next
End If
Err.Clear
If running Then WScript.Quit 0

sh.Run """" & sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\wscript.exe"" //B //Nologo """ & fso.BuildPath(here, "start-hidden.vbs") & """", 0, False
