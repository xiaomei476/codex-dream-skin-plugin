using System;
using System.Diagnostics;
using System.IO;

internal static class DesktopLauncher
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length != 1 || (args[0] != "OpenAI" && args[0] != "Magpie"))
            return 2;
        string source;
        try
        {
            string app = AppDomain.CurrentDomain.BaseDirectory;
            source = File.ReadAllText(Path.Combine(app, "DreamSkin.Desktop.source.txt")).Trim();
            string script = Path.Combine(source, "Start-ParallelDesktop.ps1");
            if (!File.Exists(script)) return 3;
            string powershell = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.System),
                @"WindowsPowerShell\v1.0\powershell.exe");
            var start = new ProcessStartInfo(powershell,
                "-NoProfile -ExecutionPolicy RemoteSigned -File \"" + script + "\" -Mode " + args[0]);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.EnvironmentVariables["DREAMSKIN_PRODUCT_ROOT"] = Directory.GetParent(app.TrimEnd('\\')).FullName;
            using (var child = Process.Start(start))
                return child == null ? 4 : 0;
        }
        catch (IOException) { return 3; }
        catch (UnauthorizedAccessException) { return 4; }
        catch (System.ComponentModel.Win32Exception) { return 4; }
    }
}
