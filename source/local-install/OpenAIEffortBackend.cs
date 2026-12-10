using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

internal static class OpenAIEffortBackend
{
    private static string Quote(string value)
    {
        if (value.Length != 0 && !Regex.IsMatch(value, "[\\s\"]")) return value;
        return "\"" + Regex.Replace(value, "(\\\\*)\"|(\\\\+)$", match =>
            match.Groups[1].Success ? match.Groups[1].Value + match.Groups[1].Value + "\\\"" : match.Value + match.Value) + "\"";
    }

    private static async Task Forward(Stream source, Stream target)
    {
        var buffer = new byte[8192];
        int size;
        while ((size = await source.ReadAsync(buffer, 0, buffer.Length)) != 0)
        {
            await target.WriteAsync(buffer, 0, size);
            await target.FlushAsync();
        }
    }

    private static string FindRunningOfficialCli()
    {
        // Computer Use starts the CLI in a restricted child environment. The
        // Dream Skin launcher's environment variable is not forwarded there.
        var windowsApps = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "WindowsApps");
        var pattern = new Regex("^" + Regex.Escape(windowsApps) +
            @"\\OpenAI\.Codex_[0-9.]+_x64__2p2nqsd0c76g0\\app\\resources\\codex\.exe$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        string candidate = null;
        foreach (var process in Process.GetProcessesByName("codex"))
        {
            using (process)
            {
                string path;
                try { path = process.MainModule.FileName; }
                catch (Win32Exception) { continue; }
                catch (InvalidOperationException) { continue; }
                if (!pattern.IsMatch(path) || !File.Exists(path)) continue;
                if (candidate != null && !String.Equals(candidate, path, StringComparison.OrdinalIgnoreCase))
                    return null;
                candidate = path;
            }
        }
        return candidate;
    }

    private static int Main(string[] args)
    {
        var root = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, ".."));
        var native = Environment.GetEnvironmentVariable("DREAMSKIN_OFFICIAL_CLI");
        if (String.IsNullOrEmpty(native)) native = FindRunningOfficialCli();
        if (String.IsNullOrEmpty(native) || !Path.IsPathRooted(native) || !File.Exists(native))
        {
            Console.Error.WriteLine("Dream Skin could not locate the official Codex CLI.");
            return 2;
        }
        var node = Environment.GetEnvironmentVariable("DREAMSKIN_NODE_EXE");
        if (String.IsNullOrWhiteSpace(node)) node = Path.Combine(root, "Dependencies", "Node", "node.exe");
        var source = Environment.GetEnvironmentVariable("DREAMSKIN_DESKTOP_SOURCE");
        if (String.IsNullOrWhiteSpace(source)) source = Path.Combine(root, "source", "local-install");
        var bridge = Path.Combine(source, "openai-effort.mjs");
        var manifest = Path.Combine(root, "App", "DreamSkin.OpenAIEffort.json");
        var server = args.Contains("app-server") &&
            !args.Any(arg => arg == "--print-startup-config" || arg == "--help" || arg == "proxy" || arg == "daemon");
        var adaptive = server && File.Exists(node) && File.Exists(bridge) && File.Exists(manifest);
        var parameters = adaptive ? new[] { bridge, "--server", manifest, native }.Concat(args) : args;
        var start = new ProcessStartInfo(adaptive ? node : native, String.Join(" ", parameters.Select(Quote)));
        start.UseShellExecute = false;
        start.CreateNoWindow = true;
        start.RedirectStandardInput = true;
        start.RedirectStandardOutput = true;
        start.RedirectStandardError = true;
        using (var child = Process.Start(start))
        {
            var input = Forward(Console.OpenStandardInput(), child.StandardInput.BaseStream);
            input.ContinueWith(task => { try { child.StandardInput.Close(); } catch (IOException) {} });
            var output = Forward(child.StandardOutput.BaseStream, Console.OpenStandardOutput());
            var errors = Forward(child.StandardError.BaseStream, Console.OpenStandardError());
            child.WaitForExit();
            Task.WaitAll(output, errors);
            return child.ExitCode;
        }
    }
}
