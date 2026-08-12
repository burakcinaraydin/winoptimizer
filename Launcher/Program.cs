// ===========================================================================
//  DSOptLauncher - the entry point of DSOpt.
//
//  Copyright 2026 burakcinaraydin
//  Licensed under the Apache License, Version 2.0. See LICENSE and NOTICE at
//  the root of this distribution, or http://www.apache.org/licenses/LICENSE-2.0
//  A modified copy of this file has to say plainly that it was changed (4b).
//
//  The entry point is a program rather than a batch file because a .bat cannot
//  be Authenticode-signed, and an unsigned file in the project root would be the
//  one part of this tool a user has no way to verify. Everything else here is
//  checked against Config\manifest.json; this is checked by Windows itself.
//
//  Build it with Launcher\Build.ps1 (or: dotnet publish Launcher) and leave the
//  resulting DSOptLauncher.exe in the project root, next to Core\ and Modules\.
//
//  It runs one line:
//      powershell -NoProfile -ExecutionPolicy Bypass
//                 -Command "& '<root>\Core\DSOpt.ps1' <args>
//                           ; exit $(if ($null -eq $LASTEXITCODE) { 1 }
//                                    else { $LASTEXITCODE })"
//
//  Three details in that line are not decoration:
//
//    -Command, NOT -File.  With -File, "-Only Cleanup,Disk" binds as the single
//    literal string "Cleanup,Disk" and fails DSOpt's parameter validation.
//    Core\DSOpt.ps1 relaunches itself elevated the same way, for the same
//    reason - keep the two in step.
//
//    "; exit $LASTEXITCODE".  powershell -Command does NOT pass the script's
//    own exit code back: a script that ends in "exit 2" makes powershell.exe
//    return 1. DSOpt returns 2 for "another instance holds the run lock", and
//    without this the caller can never tell that apart from a failed run.
//
//    The $null test around it.  $LASTEXITCODE is unset until something sets it,
//    and "exit $null" is "exit 0". The case that matters is "&" never managing
//    to run the script - the file has gone, or cannot be read: PowerShell
//    prints its own error, nothing sets $LASTEXITCODE, and the bare form hands
//    the caller a 0 for a run that did not happen. Unset is treated as failure
//    instead. Nothing else moves: a run that starts and then dies on an
//    unhandled error does set $LASTEXITCODE (to 1), a bare "exit" sets it to 0,
//    and Core\DSOpt.ps1 exits explicitly on every path, so it cannot fall off
//    the end into this.
//
//  Exit codes, straight through from the script: 0 success, 1 at least one
//  error, 2 the run lock is held, 3 this launcher could not start the script.
//
//  One caveat worth knowing before trusting that code in automation: when DSOpt
//  is started without administrator rights it relaunches ITSELF elevated, in a
//  separate window, and the copy this launcher waited on exits 0 immediately
//  (Core\DSOpt.ps1, "Administrator rights" section). The real result is then in
//  the elevated window, not in the exit code. Anything that reads the exit code
//  should already be running elevated - which a scheduled task registered by
//  option 9 does.
// ===========================================================================

using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

internal static class Program
{
    /// <summary>
    /// This launcher's own failure code. Deliberately outside the range
    /// Core\DSOpt.ps1 uses (0, 1, 2), so "the tool is installed wrong" or
    /// "there is no PowerShell on this machine" never looks like "the run
    /// failed" to whatever called it.
    /// </summary>
    private const int LauncherFailed = 3;

    private const uint Utf8 = 65001;

    private static int Main()
    {
        // Whether to hold the window open on failure has to be decided BEFORE
        // the child runs: once powershell.exe has attached to this console the
        // process count below no longer answers the question it is asked for.
        bool ownsConsole = OwnsConsole();

        // Only worth naming a window this program caused to exist - renaming the
        // shell someone is working in is rude.
        if (ownsConsole)
        {
            try { Console.Title = "DSOpt"; } catch { }
        }

        UseUtf8Console();
        try
        {
            return Run(ownsConsole);
        }
        finally
        {
            RestoreConsoleCodePages();
        }
    }

    private static int Run(bool ownsConsole)
    {
        // The .exe's own folder, not the current directory: a shortcut or a
        // scheduled task can start it from anywhere.
        string root = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(root, @"Core\DSOpt.ps1");
        string modules = Path.Combine(root, "Modules");

        if (!File.Exists(script))
        {
            return Fail(ownsConsole,
                        "Core\\DSOpt.ps1 was not found.",
                        "Expected: " + script,
                        "This program has to sit in the project root.");
        }

        // The script checks this too and exits 1, but it can only do so after
        // PowerShell has started and the banner has scrolled past. Saying it
        // here keeps an incomplete copy of the tool from looking like a crash.
        if (!Directory.Exists(modules))
        {
            return Fail(ownsConsole,
                        "The Modules folder was not found.",
                        "Expected: " + modules,
                        "This program has to sit in the project root.");
        }

        string tail = ForwardedArguments();
        string command = "& '" + script.Replace("'", "''") + "'"
                       + (tail.Length > 0 ? " " + tail : "")
                       + "; exit $(if ($null -eq $LASTEXITCODE) { 1 } else { $LASTEXITCODE })";

        ProcessStartInfo psi = new ProcessStartInfo
        {
            FileName = PowerShellPath(),
            Arguments = "-NoProfile -ExecutionPolicy Bypass -Command " + QuoteArgument(command),

            // Share this console rather than opening a second window.
            UseShellExecute = false,
            WorkingDirectory = root
        };

        // Ctrl+C is delivered to every process attached to the console, this one
        // included, and .NET's default handler would end it on the spot - while
        // the run it started is still going. The shell would get its prompt back
        // and the exit code would be lost, over a tool that was in the middle of
        // writing to the registry. The child owns the interrupt: PowerShell
        // decides what to abandon and how to unwind. All this process has to do
        // is outlive it and report what happened.
        Console.CancelKeyPress += delegate (object sender, ConsoleCancelEventArgs e)
        {
            e.Cancel = true;
        };

        int code;
        try
        {
            using (Process child = Process.Start(psi))
            {
                // Documented as possible, and it would mean no run happened at
                // all - which must not be reported as the run succeeding.
                if (child == null) { return Fail(ownsConsole, "PowerShell could not be started."); }

                child.WaitForExit();
                code = child.ExitCode;
            }
        }
        catch (Exception ex)
        {
            return Fail(ownsConsole,
                        "PowerShell could not be started - " + ex.Message,
                        "Tried: " + psi.FileName);
        }

        // DSOpt prompts on its own error paths, so most failures have already
        // been read by the time we get here. The ones that have not are the
        // reason this exists: a syntax error in what the user typed, which
        // powershell.exe reports and exits on, and -Silent runs of a machine
        // that turned out to be locked.
        if (code != 0)
        {
            Pause(ownsConsole && !IsUnattended(tail),
                  code == 2
                      ? "Another instance is already running. Nothing was changed."
                      : "The script exited with code " + code + ". See the Logs folder for details.");
        }

        return code;
    }

    /// <summary>
    /// Prints a launcher-level error, holds the window if there is a window to
    /// hold, and returns <see cref="LauncherFailed"/>.
    /// </summary>
    private static int Fail(bool ownsConsole, params string[] lines)
    {
        Console.Error.WriteLine();
        Console.Error.WriteLine("  ERROR: " + lines[0]);
        for (int i = 1; i < lines.Length; i++) { Console.Error.WriteLine("  " + lines[i]); }
        Console.Error.WriteLine();

        // No -Silent test here: this one never reached the script, so there is
        // no run for an unattended caller to be in the middle of.
        Pause(ownsConsole, null);
        return LauncherFailed;
    }

    /// <summary>
    /// Without this a double-clicked launcher closes its window the instant it
    /// fails, taking the only explanation with it.
    /// </summary>
    private static void Pause(bool wanted, string message)
    {
        if (message != null)
        {
            Console.WriteLine();
            Console.WriteLine("  " + message);
            Console.WriteLine();
        }

        // Redirected input is the other shape automation comes in: a pipe or a
        // file has no Enter to press, and ReadLine would either return at once
        // or block on something that never arrives.
        if (!wanted || Console.IsInputRedirected) { return; }

        Console.Write("  Press Enter to close... ");
        try { Console.ReadLine(); } catch { }   // no stdin: nothing to wait for
        Console.WriteLine();
    }

    // -----------------------------------------------------------------------
    //  Console
    // -----------------------------------------------------------------------

    /// <summary>
    /// True when this process is the only one attached to the console, i.e.
    /// the window was created for it - a double-click from Explorer or a
    /// shortcut. Started from an existing cmd/pwsh prompt the count includes
    /// that shell, and a caller with its own window does not want to be held.
    ///
    /// Unknown counts as "do not wait": a launcher that hangs a pipeline is a
    /// worse failure than one that closes a window too fast.
    /// </summary>
    private static bool OwnsConsole()
    {
        try
        {
            uint[] buffer = new uint[8];
            return GetConsoleProcessList(buffer, (uint)buffer.Length) == 1;
        }
        catch { return false; }
    }

    private static uint savedInputCodePage;
    private static uint savedOutputCodePage;

    /// <summary>
    /// Puts the console on UTF-8, both halves of it.
    ///
    /// Core\DSOpt.ps1 sets [Console]::OutputEncoding itself, which is the same
    /// SetConsoleOutputCP call by another name, so the output half would be
    /// covered even without this. The INPUT code page would not: nothing in the
    /// script touches it, and it stays at the machine's OEM default - 857 on a
    /// Turkish install, 866 on a Russian one - which is the page every Read-Host
    /// prompt is read through. A name or a path typed at one of those prompts
    /// that the OEM page cannot represent arrives mangled, and this is the only
    /// place left to fix it: by the time the script runs, the console it
    /// inherited is already configured.
    ///
    /// Doing it here also puts the output page in place BEFORE PowerShell
    /// starts rather than a few hundred milliseconds into it, which is the
    /// difference between reading and guessing at powershell.exe's own start-up
    /// errors - the ones the script never gets to handle.
    ///
    /// A code page belongs to the console, not to the process, so the change
    /// would outlive this program in any shell it was started from. The previous
    /// pages are restored on the way out.
    /// </summary>
    private static void UseUtf8Console()
    {
        try
        {
            uint input = GetConsoleCP();            // 0 when there is no console
            uint output = GetConsoleOutputCP();

            if (input != 0 && input != Utf8 && SetConsoleCP(Utf8)) { savedInputCodePage = input; }
            if (output != 0 && output != Utf8 && SetConsoleOutputCP(Utf8)) { savedOutputCodePage = output; }
        }
        catch { }   // an unusual console is not worth failing the run over
    }

    private static void RestoreConsoleCodePages()
    {
        try
        {
            if (savedInputCodePage != 0) { SetConsoleCP(savedInputCodePage); }
            if (savedOutputCodePage != 0) { SetConsoleOutputCP(savedOutputCodePage); }
        }
        catch { }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint GetConsoleProcessList(uint[] processList, uint processCount);

    [DllImport("kernel32.dll")]
    private static extern uint GetConsoleCP();

    [DllImport("kernel32.dll")]
    private static extern uint GetConsoleOutputCP();

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetConsoleCP(uint codePage);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetConsoleOutputCP(uint codePage);

    // -----------------------------------------------------------------------
    //  Arguments
    // -----------------------------------------------------------------------

    /// <summary>
    /// -Silent and -Quiet are DSOpt's "nobody is watching" switches, so a run
    /// carrying either is automation even when it was given a fresh console -
    /// which is exactly what a scheduled task or an installer gets.
    /// </summary>
    private static bool IsUnattended(string arguments)
    {
        foreach (string token in arguments.Split(new[] { ' ', '\t', '"', '\'' },
                                                 StringSplitOptions.RemoveEmptyEntries))
        {
            if (token.Equals("-Silent", StringComparison.OrdinalIgnoreCase) ||
                token.Equals("-Quiet", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }
        return false;
    }

    /// <summary>
    /// Everything the user typed after the program name, VERBATIM - the
    /// equivalent of %* in a batch file.
    ///
    /// Deliberately not string[] args: the runtime has already stripped the
    /// quotes from those, and here the quoting IS the meaning. DSOpt takes both
    ///     -Only Cleanup,Disk        (a list: the comma must reach PowerShell bare)
    ///     -Dns "1.1.1.1,1.0.0.1"    (one string: the comma must stay quoted)
    /// and nothing but the user's own quotes can tell the two apart.
    ///
    /// It is also not Environment.CommandLine, which LOOKS like the raw line and
    /// is not. On .NET Framework that property returned GetCommandLineW; on
    /// .NET 5 and later the managed host rebuilds it from the parsed argv, so
    /// the quotes are already gone by the time it is read and
    ///     -Dns "1.1.1.1,1.0.0.1"
    /// arrives as a bare comma list - the exact confusion this method exists to
    /// prevent. Only the Win32 call still answers the question honestly.
    /// </summary>
    private static string ForwardedArguments()
    {
        string line = (Marshal.PtrToStringUni(GetCommandLineW()) ?? string.Empty).TrimStart();
        if (line.Length == 0) { return string.Empty; }

        int i;
        if (line[0] == '"')
        {
            i = line.IndexOf('"', 1);
            i = (i < 0) ? line.Length : i + 1;
        }
        else if (!string.IsNullOrEmpty(Environment.ProcessPath) &&
                 line.StartsWith(Environment.ProcessPath, StringComparison.OrdinalIgnoreCase))
        {
            // Unquoted, and the program name contains a space - "C:\Program
            // Files\DSOpt\DSOptLauncher.exe" written without its quotes. Rare,
            // because Explorer and cmd both quote, but a caller assembling its
            // own command line can produce it, and then the first space below
            // would cut the path in half and forward the rest of it as an
            // argument.
            i = Environment.ProcessPath.Length;
        }
        else
        {
            i = line.IndexOf(' ');
            if (i < 0) { i = line.Length; }
        }

        return line.Substring(i).Trim();
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetCommandLineW();

    /// <summary>
    /// Wraps one argument for a Windows command line, by the rules
    /// CommandLineToArgvW actually parses by.
    ///
    /// Escaping the quotes alone is not enough: a backslash run is only special
    /// when a quote follows it, and then EVERY backslash in it doubles. Without
    /// that, an argument ending in a separator - -Dns "C:\path\" - turns its own
    /// closing quote into a literal one and swallows the rest of the line.
    /// </summary>
    private static string QuoteArgument(string value)
    {
        StringBuilder sb = new StringBuilder(value.Length + 16);
        int slashes = 0;

        sb.Append('"');
        foreach (char c in value)
        {
            if (c == '\\')
            {
                slashes++;
            }
            else if (c == '"')
            {
                sb.Append('\\', slashes * 2 + 1).Append('"');
                slashes = 0;
            }
            else
            {
                sb.Append('\\', slashes).Append(c);
                slashes = 0;
            }
        }

        // The wrapper's own closing quote counts as a following quote.
        sb.Append('\\', slashes * 2).Append('"');
        return sb.ToString();
    }

    // -----------------------------------------------------------------------
    //  Finding PowerShell
    // -----------------------------------------------------------------------

    /// <summary>
    /// PowerShell 7 when it is installed, Windows PowerShell 5.1 otherwise.
    ///
    /// Every branch of this is pinned to a real path. A bare "powershell.exe" is
    /// resolved by CreateProcess, and its search order begins with the directory
    /// this program is in: the folder the user unzipped DSOpt into, quite
    /// possibly Downloads. Anything named powershell.exe sitting there would be
    /// run - and then run AGAIN elevated by the relaunch in Core\DSOpt.ps1,
    /// behind a UAC prompt the user reads as DSOpt asking. Preferring the
    /// install directory over PATH closes the same hole one entry further out.
    /// </summary>
    private static string PowerShellPath()
    {
        string installed = InstalledPwsh();
        if (installed != null) { return installed; }

        string onPath = PwshOnPath();
        if (onPath != null) { return onPath; }

        // Windows PowerShell 5.1, returned whether or not the file is there:
        // on a Windows missing its own PowerShell the point is to fail naming
        // the path that should have existed, and never to hand CreateProcess a
        // bare name it would go looking for next to this .exe.
        string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
        return string.IsNullOrEmpty(system)
            ? "powershell.exe"
            : Path.Combine(system, @"WindowsPowerShell\v1.0\powershell.exe");
    }

    /// <summary>
    /// The newest PowerShell under %ProgramFiles%\PowerShell - the location
    /// both the MSI and winget install to.
    ///
    /// Enumerated rather than hard-coded as "7", so that the day PowerShell 8
    /// ships this picks it up without a rebuild. Only whole numbers count:
    /// side-by-side previews install as "7-preview", and a preview build is not
    /// something a maintenance tool should quietly start running on somebody's
    /// machine.
    /// </summary>
    private static string InstalledPwsh()
    {
        string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        if (string.IsNullOrEmpty(programFiles)) { return null; }

        string versions = Path.Combine(programFiles, "PowerShell");
        string best = null;
        int bestVersion = 0;

        try
        {
            foreach (string dir in Directory.EnumerateDirectories(versions))
            {
                int version;
                if (!int.TryParse(Path.GetFileName(dir), out version) || version <= bestVersion) { continue; }

                string candidate = Path.Combine(dir, "pwsh.exe");
                if (File.Exists(candidate))
                {
                    best = candidate;
                    bestVersion = version;
                }
            }
        }
        catch { }   // no PowerShell folder at all, or no rights to read it

        return best;
    }

    /// <summary>
    /// Installed somewhere else - Scoop, a portable copy, a build from source.
    /// The MSI puts itself on PATH, so anything found here was put there on
    /// purpose.
    /// </summary>
    private static string PwshOnPath()
    {
        string path = Environment.GetEnvironmentVariable("PATH");
        if (string.IsNullOrEmpty(path)) { return null; }

        foreach (string entry in path.Split(';'))
        {
            // Quoted PATH entries are legal and cmd's own "where" accepts them;
            // Path.Combine would treat the quote as a path character.
            string dir = entry.Trim().Trim('"');
            if (dir.Length == 0) { continue; }

            try
            {
                // A relative PATH entry - "." or "bin" - resolves against the
                // current directory, which for a double-clicked launcher is the
                // folder DSOpt was unzipped into. That is the one directory this
                // method exists to keep out of the search.
                if (!Path.IsPathRooted(dir)) { continue; }

                string candidate = Path.Combine(dir, "pwsh.exe");
                if (File.Exists(candidate)) { return candidate; }
            }
            catch { }   // an unusable PATH entry is not worth failing over
        }

        return null;
    }
}
