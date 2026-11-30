namespace SteamVRModeTray;

static class Program
{
    /// <summary>
    ///   SteamVRModeTray.exe                     tray icon (one instance)
    ///   SteamVRModeTray.exe --on | --off        switch once without the tray, exit code 0 = done
    ///   --script &lt;path to steamvr-watcher.ps1&gt; default: next to the exe, or one folder up
    /// </summary>
    [STAThread]
    static int Main(string[] args)
    {
        string? given = null;
        bool? once = null;
        for (int i = 0; i < args.Length; i++)
        {
            switch (args[i].ToLowerInvariant())
            {
                case "--on": once = true; break;
                case "--off": once = false; break;
                case "--script" when i + 1 < args.Length: given = Path.GetFullPath(args[++i]); break;
            }
        }
        string script = given ?? FindScript();

        if (once is bool on)
            return File.Exists(script) ? new Watcher(script).SwitchAsync(on).GetAwaiter().GetResult().Code : 1;

        using var single = new Mutex(true, @"Local\SteamVRModeTray", out bool first);
        if (!first) return 0;

        if (!File.Exists(script))
        {
            MessageBox.Show($"steamvr-watcher.ps1 not found:\n{script}\n\nInstall with install.ps1, or start this with --script <path>.",
                "SteamVR Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }

        ApplicationConfiguration.Initialize();
        Application.Run(new TrayApp(new Watcher(script), given));
        return 0;
    }

    static string FindScript()
    {
        const string name = "steamvr-watcher.ps1";
        string here = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, name));
        if (File.Exists(here)) return here;
        return Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", name));   // <install folder>\tray\SteamVRModeTray.exe
    }
}
