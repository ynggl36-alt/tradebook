using System;
using System.Globalization;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Threading;

// Windows-subsystem host. The worker runs inside this process; there is no
// console child to flash, or orphaned worker if the scheduled task is ended.
internal static class GuardDesktop
{
    private static readonly object LogGate = new object();

    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length != 1) return 64;
        string mode = args[0];
        if (mode != "Live" && mode != "Observe" && mode != "Status" && mode != "--probe") return 64;

        string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TradebookGuard");
        string log = Path.Combine(folder, mode == "Status" ? "viewer-launch.log" : "controller-launch.log");
        try
        {
            var session = InitialSessionState.CreateDefault();
            session.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass; // this runspace only
            using (var runspace = RunspaceFactory.CreateRunspace(session))
            {
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();
                using (var engine = PowerShell.Create())
                {
                    engine.Runspace = runspace;
                    if (mode == "--probe")
                    {
                        engine.AddScript("[System.Threading.Thread]::CurrentThread.ApartmentState.ToString()");
                        var result = engine.Invoke();
                        return !engine.HadErrors && result.Count == 1 && result[0].ToString() == "STA" ? 0 : 1;
                    }
                    Record(log, "Starting " + mode);
                    engine.Streams.Error.DataAdded += (sender, e) =>
                        Record(log, engine.Streams.Error[e.Index].ToString());
                    engine.Streams.Warning.DataAdded += (sender, e) =>
                        Record(log, engine.Streams.Warning[e.Index].ToString());
                    // The existing worker writes its own private status files.
                    // Discard pipeline output as it arrives instead of buffering it forever.
                    var output = new PSDataCollection<PSObject>();
                    output.DataAdded += (sender, e) => output.Clear();
                    string entry = Path.Combine(folder, mode == "Status" ? "TradebookGuardStatus.ps1" : "TradebookGuard.ps1");
                    if (!File.Exists(entry)) throw new FileNotFoundException("The installed guard script is missing.", entry);
                    engine.AddCommand(entry);
                    if (mode != "Status")
                        engine.AddParameter("Mode", mode).AddParameter("ConfigPath", Path.Combine(folder, "rules.json"));
                    engine.Invoke<PSObject, PSObject>(null, output, null);
                    Record(log, "Ended: " + mode);
                    return engine.HadErrors || mode != "Status" ? 1 : 0;
                }
            }
        }
        catch (Exception error)
        {
            if (mode != "--probe") Record(log, error.ToString());
            return 1;
        }
    }

    private static void Record(string path, string message)
    {
        lock (LogGate)
        {
            try
            {
                var info = new FileInfo(path);
                if (info.Exists && info.Length > 262144)
                {
                    string previous = path + ".previous";
                    if (File.Exists(previous)) File.Delete(previous);
                    File.Move(path, previous);
                }
                File.AppendAllText(path, DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture) +
                    " " + message + Environment.NewLine);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
