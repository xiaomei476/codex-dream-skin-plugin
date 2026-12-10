using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Windows.Forms;

// A GUI-subsystem entry point: Explorer/browser handoffs must not allocate a terminal.
internal static class Launcher
{
    private static string Quote(string value)
    {
        if (value.IndexOfAny(new[] { '"', '\r', '\n', '\0' }) >= 0 || value.EndsWith("\\"))
            throw new ArgumentException("Unsafe process argument.");
        return "\"" + value + "\"";
    }

    [STAThread]
    private static int Main(string[] args)
    {
        string action = args.Length == 0 ? "Tray" : args[0];
        bool desktop = action == "OpenAI" || action == "Magpie" || action == "OpenAIEffort";
        string uri = null;
        if (args.Length > 1) return 2;
        if (Regex.IsMatch(action, @"\Adreamskin://apply/?\?version=ver_[a-z0-9]{8,64}\z"))
        {
            uri = action;
            action = "Community";
        }
        else if (!desktop && action != "Tray" && action != "Start" && action != "Verify" && action != "Restore" && action != "Status")
            return 2;

        string root = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, ".."));
        string wrapper = Path.Combine(root, "source", "local-install",
            desktop ? "Start-ParallelDesktop.ps1" : "Invoke-LocalDreamSkin.ps1");
        try
        {
            if (!File.Exists(wrapper)) throw new FileNotFoundException("The local Dream Skin launcher is missing.");
            var info = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
                WorkingDirectory = root,
                UseShellExecute = false,
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden
            };
            info.Arguments = "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File " + Quote(wrapper)
                + (desktop ? " -Mode " : " -Action ") + action;
            if (uri != null) info.Arguments += " -Uri " + Quote(uri);
            using (var child = Process.Start(info))
            {
                if (child == null) throw new InvalidOperationException("The launcher did not start.");
            }
            return 0;
        }
        catch (Exception error)
        {
            try
            {
                Directory.CreateDirectory(Path.Combine(root, "work"));
                File.WriteAllText(Path.Combine(root, "work", "launcher-error.log"), error.GetType().Name + ": " + error.Message);
            }
            catch { }
            MessageBox.Show("Dream Skin could not start. See the product's work/launcher-error.log.", "Codex Dream Skin", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
