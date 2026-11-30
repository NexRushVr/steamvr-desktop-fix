' Starts the watcher in this folder with no window. Used at logon (HKCU Run "SteamVRModeWatcher") and by keepalive.vbs.
Option Explicit
Dim sh, fso, here
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
here = fso.GetParentFolderName(WScript.ScriptFullName)
sh.Run """" & sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"" -NoProfile" & _
       " -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & fso.BuildPath(here, "steamvr-watcher.ps1") & """ -Watch", 0, False
