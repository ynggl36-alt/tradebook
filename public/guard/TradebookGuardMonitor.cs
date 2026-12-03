// Read-only account feed. No orders, flattening, lockout requests or network I/O.
// Paste this entire file into a NinjaScript AddOn named TradebookGuardMonitor.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Xml.Linq;
using NinjaTrader.Cbi;
using NinjaTrader.Gui;

namespace NinjaTrader.NinjaScript.AddOns
{
    public class TradebookGuardMonitor : AddOnBase
    {
        private readonly object lifecycleGate = new object();
        private GuardAccountFeed feed;
        private bool terminated;
        protected override void OnStateChange()
        {
            if (State == State.SetDefaults)
            {
                Name = "TradebookGuardMonitor";
                Description = "Read-only local account feed for the separate Tradebook guard.";
            }
            else if (State == State.Active) StartFeed("AddOn active");
            else if (State == State.Terminated)
            {
                lock (lifecycleGate) { terminated = true; StopFeed(); }
            }
        }
        protected override void OnWindowCreated(Window window)
        {
            if (window is ControlCenter) StartFeed("Control Center created");
        }
        private void StartFeed(string source)
        {
            lock (lifecycleGate)
            {
                if (terminated || feed != null) return;
                ReportStartup("Starting read-only monitor: " + source);
                try
                {
                    feed = new GuardAccountFeed();
                    feed.Start();
                    ReportStartup("Read-only monitor started. Check feed.xml for current samples; no automatic locks were enabled.");
                }
                catch (Exception error)
                {
                    try { StopFeed(); } catch { /* Preserve the original startup error. */ }
                    ReportStartup("Monitor startup failed: " + error.ToString());
                }
            }
        }
        protected override void OnWindowDestroyed(Window window)
        {
            if (window is ControlCenter) { lock (lifecycleGate) StopFeed(); }
        }
        private void StopFeed()
        {
            GuardAccountFeed previous = feed;
            feed = null;
            if (previous != null) previous.Dispose();
        }
        private static void ReportStartup(string message)
        {
            // Diagnostic only: the executor still requires its own fresh feed/process checks.
            try
            {
                string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TradebookGuard");
                Directory.CreateDirectory(folder);
                File.WriteAllText(Path.Combine(folder, "monitor-status.txt"), DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture)
                    + " | process " + Process.GetCurrentProcess().Id + Environment.NewLine + message);
            }
            catch { /* Output remains available when the diagnostic file cannot be written. */ }
            try { NinjaTrader.Code.Output.Process("Tradebook guard: " + message, PrintTo.OutputTab2); }
            catch { /* A closed Output window must not prevent monitor startup. */ }
        }
    }

    internal sealed class GuardAccountFeed : IDisposable
    {
        private sealed class Seen
        {
            internal Account Account;
            internal readonly HashSet<AccountItem> Items = new HashSet<AccountItem>();
            internal DateTime RealizedAt = DateTime.MinValue;
            internal DateTime UnrealizedAt = DateTime.MinValue;
            internal DateTime StructuralAt = DateTime.UtcNow;
            internal long Revision;
            internal long ExecutionRevision;
            internal string Epoch = Guid.NewGuid().ToString("N");
            internal string Session = "";
            internal bool HasR, HasU;
            internal double EventR, EventU;
            internal string Connection = "";
            internal string Provider = "";
            internal Connection NativeConnection;
        }
        private readonly object gate = new object();
        private readonly Dictionary<Account, Seen> accounts = new Dictionary<Account, Seen>();
        private readonly string instance = Guid.NewGuid().ToString("N");
        private readonly string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TradebookGuard");
        private readonly CultureInfo invariant = CultureInfo.InvariantCulture;
        private FileStream lease;
        private Timer timer;
        private int busy;
        private long sequence;
        private volatile bool stopped;
        private int cleaned;
        private static readonly TimeZoneInfo Central = TimeZoneInfo.FindSystemTimeZoneById("Central Standard Time");
        private static string Session(DateTime utc)
        {
            DateTime local = TimeZoneInfo.ConvertTimeFromUtc(utc, Central);
            return (local.Hour >= 17 ? local.Date.AddDays(1) : local.Date).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        }
        private static void Reset(Seen seen)
        {
            seen.Items.Clear(); seen.HasR = false; seen.HasU = false;
            seen.RealizedAt = DateTime.MinValue; seen.UnrealizedAt = DateTime.MinValue;
            seen.StructuralAt = DateTime.UtcNow; seen.Revision++;
            seen.Epoch = Guid.NewGuid().ToString("N"); seen.Session = Session(DateTime.UtcNow);
        }

        internal void Start()
        {
            Directory.CreateDirectory(folder);
            lease = new FileStream(Path.Combine(folder, "monitor.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
            Account.AccountStatusUpdate += OnStatus;
            Connection.ConnectionStatusUpdate += OnConnection;
            timer = new Timer(Tick, null, 0, 250);
        }
        private static bool Connected(Account account)
        {
            return account.Connection != null && account.Connection.Status == ConnectionStatus.Connected;
        }
        private static bool RealAccount(Account account)
        {
            return !String.IsNullOrWhiteSpace(account.Name)
                && !account.Name.StartsWith("Sim", StringComparison.OrdinalIgnoreCase)
                && !account.Name.StartsWith("Playback", StringComparison.OrdinalIgnoreCase);
        }
        private void OnStatus(object sender, AccountStatusEventArgs args)
        {
            lock (gate)
            {
                Seen seen;
                if (args.Account != null && accounts.TryGetValue(args.Account, out seen)) Reset(seen);
            }
        }
        private void OnConnection(object sender, ConnectionStatusEventArgs args)
        {
            Connection connection = args.Connection;
            lock (gate)
            {
                foreach (Seen seen in accounts.Values)
                    if (Object.ReferenceEquals(seen.NativeConnection, connection)) Reset(seen);
            }
        }
        private void OnValue(object sender, AccountItemEventArgs args)
        {
            if (stopped || args.Account == null || args.Currency != Currency.UsDollar
                || Double.IsNaN(args.Value) || Double.IsInfinity(args.Value)) return;
            lock (gate)
            {
                Seen seen;
                if (!accounts.TryGetValue(args.Account, out seen)) return;
                if (seen.Session != Session(DateTime.UtcNow)) Reset(seen);
                seen.Items.Add(args.AccountItem);
                if (args.AccountItem == AccountItem.RealizedProfitLoss)
                {
                    if (seen.HasR && seen.EventR != args.Value) { seen.Revision++; seen.StructuralAt = DateTime.UtcNow; }
                    seen.HasR = true; seen.EventR = args.Value; seen.RealizedAt = DateTime.UtcNow;
                }
                if (args.AccountItem == AccountItem.UnrealizedProfitLoss)
                { seen.HasU = true; seen.EventU = args.Value; seen.UnrealizedAt = DateTime.UtcNow; }
            }
        }
        private void Structural(Account account, bool execution)
        {
            if (stopped || account == null) return;
            lock (gate)
            {
                Seen seen;
                if (!accounts.TryGetValue(account, out seen)) return;
                seen.Revision++;
                if (execution) seen.ExecutionRevision++;
                seen.StructuralAt = DateTime.UtcNow;
            }
        }
        private void OnExecution(object sender, ExecutionEventArgs args)
        { Structural(args.Execution == null ? sender as Account : args.Execution.Account, true); }
        private void OnPosition(object sender, PositionEventArgs args) { Structural(sender as Account, false); }
        private void Detach(Account account)
        {
            account.AccountItemUpdate -= OnValue;
            account.ExecutionUpdate -= OnExecution;
            account.PositionUpdate -= OnPosition;
        }
        private string Stamp(DateTime value) { return value.ToUniversalTime().ToString("o", invariant); }
        private void Tick(object state)
        {
            if (stopped || Interlocked.Exchange(ref busy, 1) != 0) return;
            try
            {
                if (stopped) return;
                Account[] all;
                lock (Account.All) all = Account.All.Where(RealAccount).ToArray();
                List<Seen> current = new List<Seen>();
                // Platform collection access is outside the event-state lock.
                foreach (Account account in all)
                {
                    if (!Connected(account)) continue;
                    string connection = account.Connection.Options == null ? "" : account.Connection.Options.Name;
                    string provider = account.Connection.Options == null ? "" : account.Connection.Options.Provider.ToString();
                    lock (gate)
                    {
                        Seen seen;
                        if (accounts.TryGetValue(account, out seen) && (seen.Connection != connection || seen.Provider != provider))
                        {
                            Detach(account); accounts.Remove(account); seen = null;
                        }
                        if (!accounts.TryGetValue(account, out seen))
                        {
                            seen = new Seen { Account = account, Connection = connection, Provider = provider, NativeConnection = account.Connection };
                            Reset(seen);
                            accounts.Add(account, seen);
                            account.AccountItemUpdate += OnValue;
                            account.ExecutionUpdate += OnExecution;
                            account.PositionUpdate += OnPosition;
                        }
                        current.Add(seen);
                    }
                }
                lock (gate)
                {
                    foreach (Account old in accounts.Keys.Where(a => !current.Any(s => Object.ReferenceEquals(s.Account, a))).ToArray())
                    { Detach(old); accounts.Remove(old); }
                }
                DateTime captured = DateTime.UtcNow;
                XElement root = new XElement("TradebookGuardFeed", new XAttribute("version", "1"),
                    new XAttribute("instance", instance), new XAttribute("processId", Process.GetCurrentProcess().Id),
                    new XAttribute("sequence", Interlocked.Increment(ref sequence)), new XAttribute("running", "true"),
                    new XAttribute("capturedAtUtc", Stamp(captured)));
                // Use the installed exchange template for full closures; never assume every weekday trades.
                root.SetAttributeValue("calendarAvailable", "false");
                root.SetAttributeValue("calendarDay", Session(captured));
                try
                {
                    var hours = NinjaTrader.Data.TradingHours.Get("CME US Index Futures ETH");
                    DateTime day = DateTime.ParseExact(Session(captured), "yyyy-MM-dd", invariant);
                    if (hours != null && hours.Holidays != null && hours.Holidays.Keys.Any(d => d.Year == day.Year))
                    {
                        root.SetAttributeValue("calendarAvailable", "true");
                        root.SetAttributeValue("fullHoliday", hours.Holidays.ContainsKey(day) ? "true" : "false");
                    }
                }
                catch { /* A missing/outdated exchange calendar cannot authorize a new lock. */ }
                foreach (Seen seen in current)
                {
                    Account account = seen.Account;
                    XElement row = new XElement("Account", new XAttribute("name", account.Name),
                        new XAttribute("connection", seen.Connection), new XAttribute("provider", seen.Provider),
                        new XAttribute("currency", account.Denomination == Currency.UsDollar ? "USD" : account.Denomination.ToString()),
                        new XAttribute("connected", Connected(account) ? "true" : "false"));
                    try
                    {
                        long before;
                        lock (gate)
                        {
                            if (seen.Session != Session(DateTime.UtcNow)) Reset(seen);
                            before = seen.Revision;
                        }
                        double realized = account.Get(AccountItem.RealizedProfitLoss, account.Denomination);
                        double floating = account.Get(AccountItem.UnrealizedProfitLoss, account.Denomination);
                        bool flat;
                        string positionSignature;
                        lock (account.Positions)
                        {
                            var open = account.Positions.Where(p => p.Quantity != 0 && p.MarketPosition != MarketPosition.Flat).ToArray();
                            flat = open.Length == 0;
                            positionSignature = String.Join(";", open.Select(p => p.Instrument.FullName + ":" + p.MarketPosition + ":" + p.Quantity).OrderBy(s => s));
                        }
                        lock (gate)
                        {
                            // A current nonzero read is displayed but does not invent a post-session update.
                            bool finiteR = !Double.IsNaN(realized) && !Double.IsInfinity(realized);
                            bool finiteU = !Double.IsNaN(floating) && !Double.IsInfinity(floating);
                            bool rKnown = finiteR && (realized != 0 || seen.Items.Contains(AccountItem.RealizedProfitLoss));
                            bool uKnown = finiteU && (flat ? floating == 0 : floating != 0 || seen.Items.Contains(AccountItem.UnrealizedProfitLoss));
                            row.SetAttributeValue("realized", finiteR ? realized.ToString("R", invariant) : "");
                            row.SetAttributeValue("floating", finiteU ? floating.ToString("R", invariant) : "");
                            row.SetAttributeValue("realizedKnown", rKnown ? "true" : "false");
                            row.SetAttributeValue("floatingKnown", uKnown ? "true" : "false");
                            row.SetAttributeValue("realizedAtUtc", seen.HasR && seen.EventR == realized ? Stamp(seen.RealizedAt) : "");
                            row.SetAttributeValue("floatingAtUtc", seen.HasU && seen.EventU == floating ? Stamp(seen.UnrealizedAt) : "");
                            row.SetAttributeValue("structuralAtUtc", Stamp(seen.StructuralAt));
                            row.SetAttributeValue("revision", seen.Revision);
                            row.SetAttributeValue("executionRevision", seen.ExecutionRevision);
                            row.SetAttributeValue("epoch", seen.Epoch);
                            row.SetAttributeValue("stableRead", before == seen.Revision ? "true" : "false");
                            row.SetAttributeValue("flat", flat ? "true" : "false");
                            row.SetAttributeValue("positions", positionSignature);
                        }
                    }
                    catch (Exception error) { row.SetAttributeValue("error", error.GetType().Name); }
                    root.Add(row);
                }
                if (!stopped) AtomicSave(new XDocument(root));
            }
            catch (Exception error)
            {
                // A failed write/scan lets the executor's heartbeat expire; it never looks healthy.
                NinjaTrader.Code.Output.Process("Tradebook guard feed read failed: " + error.Message, PrintTo.OutputTab2);
            }
            finally { if (stopped) Cleanup(); Interlocked.Exchange(ref busy, 0); }
        }
        private void AtomicSave(XDocument document)
        {
            string path = Path.Combine(folder, "feed.xml"), temporary = path + ".tmp";
            using (FileStream stream = new FileStream(temporary, FileMode.Create, FileAccess.Write, FileShare.None))
            { document.Save(stream); stream.Flush(true); }
            if (File.Exists(path)) File.Replace(temporary, path, null); else File.Move(temporary, path);
        }
        public void Dispose()
        {
            stopped = true;
            Account.AccountStatusUpdate -= OnStatus;
            Connection.ConnectionStatusUpdate -= OnConnection;
            if (timer != null) { timer.Dispose(); timer = null; }
            // Do not block NinjaTrader's UI waiting for a provider read or file write.
            if (Interlocked.CompareExchange(ref busy, 1, 0) != 0) return;
            try { Cleanup(); } finally { Interlocked.Exchange(ref busy, 0); }
        }
        private void Cleanup()
        {
            if (Interlocked.Exchange(ref cleaned, 1) != 0) return;
            try
            {
                lock (gate) { foreach (Account account in accounts.Keys) Detach(account); accounts.Clear(); }
                if (lease != null) { lease.Dispose(); lease = null; }
            }
            catch { /* Keep an unavailable feed unavailable; never block platform shutdown. */ }
        }
    }
}
