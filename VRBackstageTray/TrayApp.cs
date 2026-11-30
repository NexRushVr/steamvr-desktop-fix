using System.Diagnostics;
using System.Reflection;
using Microsoft.Win32;

namespace VRBackstageTray;

/// <summary>Tray icon: left click switches the watcher on/off, right click = menu. Green = on and running,
/// grey = off, amber = on but the watcher isn't running (starting, or something stopped it).</summary>
public sealed class TrayApp : ApplicationContext
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string SelfRunName = "VRBackstageTray";

    readonly Watcher _watcher;
    readonly string? _scriptArgument;
    readonly NotifyIcon _tray;
    readonly Icon _on, _off, _warn;
    readonly ToolStripMenuItem _header, _vrLine, _switch, _autostart;
    readonly System.Windows.Forms.Timer _poll;
    bool _busy;
    WatcherStatus _last;

    /// <param name="watcher">the watcher to show and switch</param>
    /// <param name="scriptArgument">the --script path this was started with, kept for the autostart entry</param>
    public TrayApp(Watcher watcher, string? scriptArgument)
    {
        _watcher = watcher;
        _scriptArgument = scriptArgument;
        _on = LoadIcon("on"); _off = LoadIcon("off"); _warn = LoadIcon("warn");

        _header = new ToolStripMenuItem { Enabled = false };
        _vrLine = new ToolStripMenuItem { Enabled = false };
        _switch = new ToolStripMenuItem("", null, async (_, _) => await ToggleAsync());
        _switch.Font = new Font(_switch.Font, FontStyle.Bold);
        _autostart = new ToolStripMenuItem("Start this app with Windows");
        _autostart.Click += (_, _) => SetAutostart(!_autostart.Checked);

        var menu = new ContextMenuStrip();
        menu.Items.AddRange(new ToolStripItem[]
        {
            _header, _vrLine, new ToolStripSeparator(), _switch, new ToolStripSeparator(),
            new ToolStripMenuItem("Open watcher log", null, (_, _) => Open(Watcher.LogPath)),
            new ToolStripMenuItem("Open program folder", null, (_, _) => Open(_watcher.FolderPath)),
            _autostart, new ToolStripSeparator(),
            new ToolStripMenuItem("Exit (the watcher stays as it is)", null, (_, _) => ExitThread()),
        });
        menu.Opening += (_, _) => { Refresh(); _autostart.Checked = AutostartOn(); };

        _tray = new NotifyIcon { ContextMenuStrip = menu, Visible = true, Icon = _off, Text = "VR Backstage" };
        _tray.MouseClick += async (_, e) => { if (e.Button == MouseButtons.Left) await ToggleAsync(); };

        _poll = new System.Windows.Forms.Timer { Interval = 3000 };
        _poll.Tick += (_, _) => Refresh();
        _poll.Start();
        Refresh();
    }

    void Refresh()
    {
        if (_busy) return;
        var s = _watcher.Read();
        _last = s;
        var (icon, text) = (s.On, s.Running) switch
        {
            (true, true) => (_on, "VR Backstage ON - watcher running"),
            (true, false) => (_warn, "VR Backstage ON - watcher NOT running"),
            (false, true) => (_warn, "VR Backstage OFF - but a watcher is still running"),
            _ => (_off, "VR Backstage OFF"),
        };
        if (_tray.Icon != icon) _tray.Icon = icon;
        _tray.Text = text + (s.SteamVR ? " (SteamVR on)" : "");   // NotifyIcon text limit 127; this stays short
        _header.Text = text;
        _vrLine.Text = s.SteamVR ? "SteamVR is running" : "SteamVR is not running";
        _switch.Text = s.On ? "Turn OFF" : "Turn ON";
    }

    async Task ToggleAsync()
    {
        if (_busy) return;
        bool turnOn = !_last.On;
        _busy = true;
        _tray.Icon = _warn;
        _tray.Text = turnOn ? "VR Backstage: turning on..." : "VR Backstage: turning off...";
        try
        {
            var (code, output) = await _watcher.SwitchAsync(turnOn);
            if (code == 0)
                Balloon(turnOn ? "VR Backstage ON" : "VR Backstage OFF",
                    turnOn ? "The watcher runs and starts with Windows."
                           : "The watcher is stopped and won't start with Windows.", ToolTipIcon.Info);
            else
                Balloon(turnOn ? "Turn on incomplete" : "Turn off incomplete",
                    Trim(output) + "\nDetails in the watcher log.", ToolTipIcon.Warning);
        }
        catch (Exception ex)
        {
            Balloon("Switch failed", Trim(ex.Message), ToolTipIcon.Error);
        }
        finally
        {
            _busy = false;
            Refresh();
        }
    }

    void Balloon(string title, string text, ToolTipIcon icon) => _tray.ShowBalloonTip(5000, title, text, icon);

    static string Trim(string s) => s.Length <= 200 ? s : s[..200] + "...";

    static bool AutostartOn()
    {
        using var k = Registry.CurrentUser.OpenSubKey(RunKey);
        return k?.GetValue(SelfRunName) is not null;
    }

    void SetAutostart(bool on)
    {
        // CreateSubKey opens the key, and only makes it if it is missing (it can be on a new account)
        using var k = Registry.CurrentUser.CreateSubKey(RunKey, writable: true);
        if (on) k.SetValue(SelfRunName, $"\"{Environment.ProcessPath}\"" + (_scriptArgument is null ? "" : $" --script \"{_scriptArgument}\""));
        else k.DeleteValue(SelfRunName, throwOnMissingValue: false);
    }

    static void Open(string path)
    {
        try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })?.Dispose(); }
        catch { /* missing log etc. - nothing useful to do from a tray menu */ }
    }

    static Icon LoadIcon(string name)
    {
        using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream($"VRBackstageTray.{name}.ico")
                      ?? throw new InvalidOperationException($"icon {name} missing");
        return new Icon(s, SystemInformation.SmallIconSize);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            _poll.Dispose();
            _tray.Visible = false;
            _tray.Dispose();
            _on.Dispose(); _off.Dispose(); _warn.Dispose();
        }
        base.Dispose(disposing);
    }
}
