using System.Diagnostics;
using Microsoft.Win32;

namespace SteamVRModeTray;

/// <summary>What the tray shows. "On" = the watcher's autostart (HKCU Run "SteamVRModeWatcher") exists;
/// "Running" = the watcher holds its single-instance mutex right now.</summary>
public readonly record struct WatcherStatus(bool On, bool Running, bool SteamVR);

/// <summary>Reads the watcher's state and switches it through steamvr-watcher.ps1 -TurnOn / -TurnOff,
/// so the tray and a command line do exactly the same thing.</summary>
public sealed class Watcher
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string RunName = "SteamVRModeWatcher";              // $RunName in steamvr-watcher.ps1
    const string MutexName = @"Local\SteamVRModeWatcher";     // $WatcherMutex in fix-steamvr-gpu.ps1

    public string ScriptPath { get; }
    public string FolderPath => Path.GetDirectoryName(ScriptPath)!;
    public static string LogPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SteamVRModeWatcher", "logs", "watcher.log");

    public Watcher(string scriptPath) => ScriptPath = scriptPath;

    public WatcherStatus Read()
    {
        bool on;
        using (var k = Registry.CurrentUser.OpenSubKey(RunKey)) on = k?.GetValue(RunName) is not null;

        bool running = Mutex.TryOpenExisting(MutexName, out var m);
        m?.Dispose();

        var vr = Process.GetProcessesByName("vrserver");
        bool steamVR = vr.Length > 0;
        foreach (var p in vr) p.Dispose();

        return new WatcherStatus(on, running, steamVR);
    }

    /// <summary>Runs steamvr-watcher.ps1 -TurnOn/-TurnOff hidden; returns its exit code (0 = everything stuck) and output.</summary>
    public async Task<(int Code, string Output)> SwitchAsync(bool on)
    {
        var psi = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"))
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        foreach (var a in new[] { "-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", ScriptPath,
                                  on ? "-TurnOn" : "-TurnOff", "-By", "tray app" })
            psi.ArgumentList.Add(a);

        using var p = Process.Start(psi) ?? throw new InvalidOperationException("powershell.exe did not start");
        var outTask = p.StandardOutput.ReadToEndAsync();
        var errTask = p.StandardError.ReadToEndAsync();
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        // Only the switch itself is ended on a timeout, not the watcher it may have started.
        try { await p.WaitForExitAsync(cts.Token); }
        catch (OperationCanceledException) { try { p.Kill(); } catch { } return (-1, "timed out after 60 s"); }
        // A watcher started by the switch may hold the output open; don't wait for that.
        await Task.WhenAny(Task.WhenAll(outTask, errTask), Task.Delay(2000));
        string text = ((outTask.IsCompletedSuccessfully ? outTask.Result : "") + (errTask.IsCompletedSuccessfully ? errTask.Result : "")).Trim();
        return (p.ExitCode, text);
    }
}
