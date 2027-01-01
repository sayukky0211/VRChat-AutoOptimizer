// VRChat Auto Optimizer - single-file launcher.
// The PowerShell tool (src\) is embedded as resources. On start the launcher copies it to
// %LOCALAPPDATA%\VRChatAutoOptimizer\app and runs it with Windows PowerShell in this console.
// Build with build\Build-Exe.ps1 (uses the C# compiler that ships with Windows; no downloads).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;

[assembly: AssemblyTitle("VRChat Auto Optimizer")]
[assembly: AssemblyDescription("Scans this PC and tunes VRChat for the best picture at a stable, high frame rate.")]
[assembly: AssemblyProduct("VRChat Auto Optimizer")]
[assembly: AssemblyCopyright("MIT License")]
[assembly: AssemblyVersion(VRChatAutoOptimizer.Launcher.Version)]
[assembly: AssemblyFileVersion(VRChatAutoOptimizer.Launcher.Version)]

namespace VRChatAutoOptimizer
{
    internal static class Launcher
    {
        public const string Version = "1.0.0.0";
        private const string ResourcePrefix = "app/";

        private static bool ja;

        private static string T(string jaText, string enText) { return ja ? jaText : enText; }

        private static int Main(string[] args)
        {
            ja = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "ja";
            try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
            try { Console.Title = "VRChat Auto Optimizer"; } catch { }

            // With arguments the exe behaves like the script (CLI use); without, it shows a menu.
            bool interactive = args.Length == 0;
            int code;
            try
            {
                string[] scriptArgs = args;
                if (interactive)
                {
                    scriptArgs = ShowMenu();
                    if (scriptArgs == null) { return 0; }
                }
                string appDir = ExtractApp();
                code = RunScript(Path.Combine(appDir, "VRChatOptimizer.ps1"), scriptArgs);
            }
            catch (Exception ex)
            {
                Console.ForegroundColor = ConsoleColor.Red;
                Console.WriteLine(T("[エラー] ", "[ERROR] ") + ex.Message);
                Console.ResetColor();
                code = 1;
            }

            if (interactive)
            {
                Console.WriteLine();
                Console.Write(T("Enter キーを押すと閉じます...", "Press Enter to close..."));
                try { Console.ReadLine(); } catch { }
            }
            return code;
        }

        private static string[] ShowMenu()
        {
            Console.WriteLine();
            Console.WriteLine("  VRChat Auto Optimizer " + Version.Substring(0, Version.Length - 2));
            Console.WriteLine();
            Console.WriteLine(T("  1) 最適化する（おすすめ）", "  1) Optimize (recommended)"));
            Console.WriteLine(T("  2) 診断だけする（何も変更しません）", "  2) Scan only (changes nothing)"));
            Console.WriteLine(T("  3) 元に戻す（バックアップから復元）", "  3) Restore a backup"));
            Console.WriteLine(T("  0) 終了", "  0) Exit"));
            Console.WriteLine();
            while (true)
            {
                Console.Write(T("  番号を入力して Enter [1]: ", "  Enter a number [1]: "));
                string line = Console.ReadLine();
                if (line == null) { return null; }
                line = line.Trim();
                if (line == "" || line == "1") { return new string[0]; }
                if (line == "2") { return new[] { "-ScanOnly" }; }
                if (line == "3") { return new[] { "-Restore" }; }
                if (line == "0") { return null; }
            }
        }

        private static string ExtractApp()
        {
            string baseDir = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string appDir = Path.Combine(Path.Combine(baseDir, "VRChatAutoOptimizer"), "app");
            Assembly asm = Assembly.GetExecutingAssembly();
            int count = 0;
            foreach (string name in asm.GetManifestResourceNames())
            {
                if (!name.StartsWith(ResourcePrefix, StringComparison.Ordinal)) { continue; }
                string rel = name.Substring(ResourcePrefix.Length).Replace('/', Path.DirectorySeparatorChar);
                if (rel.Contains("..")) { continue; }
                string target = Path.Combine(appDir, rel);
                byte[] data;
                using (Stream s = asm.GetManifestResourceStream(name))
                using (MemoryStream ms = new MemoryStream())
                {
                    s.CopyTo(ms);
                    data = ms.ToArray();
                }
                // Rewrite only what differs, so an update of the exe always runs its own scripts.
                if (!File.Exists(target) || !SameBytes(File.ReadAllBytes(target), data))
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(target));
                    File.WriteAllBytes(target, data);
                }
                count++;
            }
            if (count == 0) { throw new InvalidOperationException("No embedded scripts were found in this exe."); }
            return appDir;
        }

        private static bool SameBytes(byte[] a, byte[] b)
        {
            if (a.Length != b.Length) { return false; }
            for (int i = 0; i < a.Length; i++) { if (a[i] != b[i]) { return false; } }
            return true;
        }

        private static int RunScript(string script, string[] scriptArgs)
        {
            string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
                @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(ps)) { ps = "powershell.exe"; }

            List<string> parts = new List<string>();
            parts.Add("-NoProfile");
            parts.Add("-ExecutionPolicy");
            parts.Add("Bypass");
            parts.Add("-File");
            parts.Add(Quote(script));
            foreach (string a in scriptArgs) { parts.Add(Quote(a)); }

            ProcessStartInfo psi = new ProcessStartInfo(ps, string.Join(" ", parts.ToArray()));
            psi.UseShellExecute = false; // share this console window
            using (Process p = Process.Start(psi))
            {
                p.WaitForExit();
                return p.ExitCode;
            }
        }

        // Quote one argument for the Windows command line (CommandLineToArgvW rules).
        private static string Quote(string arg)
        {
            if (arg.Length > 0 && arg.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) { return arg; }
            StringBuilder sb = new StringBuilder("\"");
            int backslashes = 0;
            foreach (char c in arg)
            {
                if (c == '\\') { backslashes++; continue; }
                if (c == '"') { sb.Append('\\', backslashes * 2 + 1); }
                else { sb.Append('\\', backslashes); }
                backslashes = 0;
                sb.Append(c);
            }
            sb.Append('\\', backslashes * 2);
            sb.Append('"');
            return sb.ToString();
        }
    }
}
