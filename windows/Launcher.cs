// Built on Windows x64 against the inbox .NET Framework, not .NET Core.
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

internal static class Launcher
{
    private static int Main(string[] args)
    {
        var name = Path.GetFileNameWithoutExtension(typeof(Launcher).Assembly.Location);
        bool studio = name.Equals("ChronosStudio", StringComparison.OrdinalIgnoreCase);
        bool support = name.Equals("ChronosSupport", StringComparison.OrdinalIgnoreCase);
        try { return Run(studio, support, args); }
        catch
        {
            if (support)
            {
                Console.WriteLine("{\"status\":\"rejected\",\"code\":\"support_runtime_unavailable\"}");
                return 5;
            }
            Console.Error.WriteLine(studio
                ? "chronos-studio: Cannot start the bundled Windows x64 runtime. Check that this is a complete local Chronos release."
                : "chronos-run: run_failed (runtime): Cannot start the bundled Windows x64 runtime.");
            return studio ? 1 : 5;
        }
    }

    private static int Run(bool studio, bool support, string[] args)
    {
        ushort processMachine, nativeMachine;
        using (var self = Process.GetCurrentProcess())
            if (!IsWow64Process2(self.Handle, out processMachine, out nativeMachine) ||
                processMachine != 0 || nativeMachine != 0x8664) throw new PlatformNotSupportedException();
        string root = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, ".."));
        Match versions = Regex.Match(File.ReadAllText(Path.Combine(root, "releases", "start_erl.data")),
            @"\A([0-9]+(?:\.[0-9]+)+) ([0-9]+(?:\.[0-9]+)+)\s*\z");
        if (!versions.Success) throw new InvalidDataException();
        string version = Path.Combine(root, "releases", versions.Groups[2].Value);
        string bin = Path.Combine(root, "erts-" + versions.Groups[1].Value, "bin");
        string lib = Path.Combine(root, "lib");
        string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
        if (support) return RunSupport(bin, version, lib, system, args);
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string helper = Directory.GetDirectories(lib, "chronos-*").Single();
        string scratch = PrivateScratch(system, helper);
        string stop = Path.Combine(scratch, "stop");
        string sys = Path.Combine(scratch, "sys");
        try
        {
            File.Copy(Path.Combine(version, "sys.config"), sys + ".config");
            var info = new ProcessStartInfo {
                FileName = Path.Combine(bin, "erl.exe"),
                WorkingDirectory = Directory.GetCurrentDirectory(),
                UseShellExecute = false,
                Arguments = Join(new[] { "-noshell", "-noinput", "+Bi", "+S", "2:2", "-start_epmd", "false",
                    "-boot", Path.Combine(version, "start_clean"), "-boot_var", "RELEASE_LIB", lib,
                    "-config", sys, "-setcookie", "chronos_no_distribution",
                    "-s", "elixir", "start_cli", "-extra", "-e",
                    studio ? "Chronos.Desktop.main(System.argv())" : "Chronos.CLI.main(System.argv())", "--" }.Concat(args))
            };
            // Do not pass local deployment secrets, Erlang flags, or a developer PATH to the release.
            info.EnvironmentVariables.Clear();
            info.EnvironmentVariables["OS"] = "Windows_NT";
            info.EnvironmentVariables["PROCESSOR_ARCHITECTURE"] = "AMD64";
            info.EnvironmentVariables["SystemRoot"] = Path.GetDirectoryName(system);
            info.EnvironmentVariables["WINDIR"] = Path.GetDirectoryName(system);
            info.EnvironmentVariables["PATH"] = bin + ";" + system;
            info.EnvironmentVariables["USERPROFILE"] = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            info.EnvironmentVariables["LOCALAPPDATA"] = local;
            info.EnvironmentVariables["TEMP"] = scratch;
            info.EnvironmentVariables["TMP"] = scratch;
            info.EnvironmentVariables["ERL_CRASH_DUMP_SECONDS"] = "0";
            info.EnvironmentVariables["RELEASE_ROOT"] = root;
            info.EnvironmentVariables["RELEASE_SYS_CONFIG"] = sys;
            info.EnvironmentVariables["CHRONOS_DESKTOP"] = studio ? "1" : "0";
            info.EnvironmentVariables["CHRONOS_HEADLESS"] = studio ? "0" : "1";
            info.EnvironmentVariables[studio ? "CHRONOS_DESKTOP_STOP_FILE" : "CHRONOS_CANCEL_FILE"] = stop;
            SetErrorMode(0x8003); // Keep missing app-local DLL failures in the foreground console.
            using (var job = NewJob())
            using (var process = new Process { StartInfo = info })
            {
                ConsoleCancelEventHandler cancel = (sender, e) => {
                    e.Cancel = true;
                    try { using (File.Open(stop, FileMode.OpenOrCreate, FileAccess.Write, FileShare.ReadWrite)) {} }
                    catch (IOException) {}
                    catch (UnauthorizedAccessException) {}
                };
                Console.CancelKeyPress += cancel;
                try
                {
                    if (!process.Start()) throw new InvalidOperationException();
                    if (!AssignProcessToJobObject(job, process.Handle))
                    {
                        // The process may have completed before assignment. Never leave it running unowned.
                        if (!process.HasExited) { process.Kill(); process.WaitForExit(); throw new InvalidOperationException(); }
                    }
                    process.WaitForExit();
                    int code = process.ExitCode;
                    if (studio && (code == 0 || code == 1 || code == 2)) return code;
                    if (!studio && new[] { 0, 2, 3, 4, 5, 130 }.Contains(code)) return code;
                    throw new InvalidOperationException();
                }
                finally { Console.CancelKeyPress -= cancel; }
            }
        }
        finally
        {
            try { Directory.Delete(scratch, true); }
            catch (IOException) {}
            catch (UnauthorizedAccessException) {}
        }
    }

    private static int RunSupport(string bin, string version, string lib, string system, string[] args)
    {
        // No runtime config, scratch directory, deployment environment or app start.
        var info = new ProcessStartInfo {
            FileName = Path.Combine(bin, "erl.exe"),
            WorkingDirectory = Directory.GetCurrentDirectory(),
            UseShellExecute = false,
            RedirectStandardError = true,
            Arguments = Join(new[] { "-noshell", "-noinput", "+Bi", "+S", "2:2", "-start_epmd", "false",
                "-boot", Path.Combine(version, "start_clean"), "-boot_var", "RELEASE_LIB", lib,
                "-s", "elixir", "start_cli", "-extra", "-e",
                "Chronos.DesktopSupport.main(System.argv(), :verified_windows_amd64)", "--" }.Concat(args))
        };
        info.EnvironmentVariables.Clear();
        info.EnvironmentVariables["OS"] = "Windows_NT";
        info.EnvironmentVariables["PROCESSOR_ARCHITECTURE"] = "AMD64";
        info.EnvironmentVariables["SystemRoot"] = Path.GetDirectoryName(system);
        info.EnvironmentVariables["WINDIR"] = Path.GetDirectoryName(system);
        info.EnvironmentVariables["PATH"] = bin + ";" + system;
        info.EnvironmentVariables["ERL_CRASH_DUMP_SECONDS"] = "0";
        SetErrorMode(0x8003);
        using (var job = NewJob())
        using (var process = new Process { StartInfo = info })
        {
            if (!process.Start()) throw new InvalidOperationException();
            if (!AssignProcessToJobObject(job, process.Handle) && !process.HasExited)
            {
                process.Kill();
                process.WaitForExit();
                throw new InvalidOperationException();
            }
            var discard = process.StandardError.BaseStream.CopyToAsync(Stream.Null);
            process.WaitForExit();
            discard.GetAwaiter().GetResult();
            int code = process.ExitCode;
            if (code == 0 || code == 2 || code == 3 || code == 4) return code;
            throw new InvalidOperationException();
        }
    }

    private static string PrivateScratch(string system, string app)
    {
        string script = Path.Combine(app, @"priv\windows\Platform.ps1");
        using (var process = Process.Start(new ProcessStartInfo {
            FileName = Path.Combine(system, @"WindowsPowerShell\v1.0\powershell.exe"),
            Arguments = Join(new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy",
                "RemoteSigned", "-File", script, "runtime-dir" }),
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true
        }))
        {
            var result = process.StandardOutput.ReadToEndAsync();
            var error = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(15000)) { process.Kill(); throw new TimeoutException(); }
            if (process.ExitCode != 0) throw new IOException();
            return Encoding.UTF8.GetString(Convert.FromBase64String(result.Result.Trim()));
        }
    }

    private static string Join(System.Collections.Generic.IEnumerable<string> args)
    {
        return string.Join(" ", args.Select(arg => "\"" +
            Regex.Replace(arg, "(\\\\*)\"|(\\\\+)$",
                match => new string('\\', match.Groups[1].Length * 2 + match.Groups[2].Length * 2) +
                    (match.Groups[1].Success ? "\\\"" : "")) + "\""));
    }

    private static Microsoft.Win32.SafeHandles.SafeFileHandle NewJob()
    {
        var job = CreateJobObject(IntPtr.Zero, null);
        var limits = new JobExtendedLimits();
        // The Erlang process belongs to this job. The OS browser must outlive it.
        limits.Basic.Flags = 0x2000 | 0x1000; // KILL_ON_JOB_CLOSE | SILENT_BREAKAWAY_OK.
        if (job.IsInvalid ||
            !SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf(typeof(JobExtendedLimits))))
        {
            job.Dispose();
            throw new InvalidOperationException();
        }
        return job;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JobBasicLimits
    {
        public long ProcessTime, JobTime;
        public uint Flags;
        public UIntPtr MinWorkingSet, MaxWorkingSet;
        public uint ProcessLimit;
        public UIntPtr Affinity;
        public uint Priority, Scheduling;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JobExtendedLimits
    {
        public JobBasicLimits Basic;
        public ulong ReadOp, WriteOp, OtherOp, ReadBytes, WriteBytes, OtherBytes;
        public UIntPtr ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateJobObject(IntPtr attributes, string name);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(Microsoft.Win32.SafeHandles.SafeFileHandle job,
        int infoClass, ref JobExtendedLimits limits, int length);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(Microsoft.Win32.SafeHandles.SafeFileHandle job, IntPtr process);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool IsWow64Process2(IntPtr process, out ushort processMachine, out ushort nativeMachine);
    [DllImport("kernel32.dll")]
    private static extern uint SetErrorMode(uint mode);
}
