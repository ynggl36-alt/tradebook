// Compile-only API-shape fixture. This cannot certify NinjaTrader compatibility.
namespace System.Windows { public class Window {} }
namespace NinjaTrader.Gui { public class ControlCenter : System.Windows.Window {} }
namespace NinjaTrader.NinjaScript
{
    public enum State { SetDefaults, Active, Terminated }
    public enum PrintTo { OutputTab2 }
    public class AddOnBase
    {
        public State State; public string Name; public string Description;
        protected virtual void OnStateChange() {}
        protected virtual void OnWindowCreated(System.Windows.Window window) {}
        protected virtual void OnWindowDestroyed(System.Windows.Window window) {}
        public void EnterState(State state) { State = state; OnStateChange(); }
        public void CreateWindow(System.Windows.Window window) { OnWindowCreated(window); }
    }
}
namespace NinjaTrader.Code { public static class Output { public static void Process(string text, NinjaTrader.NinjaScript.PrintTo output) {} } }
namespace NinjaTrader.Data
{
    public class TradingHours
    {
        public System.Collections.Generic.Dictionary<System.DateTime,string> Holidays = new System.Collections.Generic.Dictionary<System.DateTime,string>();
        public static TradingHours Get(string name) { return new TradingHours(); }
    }
}
namespace NinjaTrader.Cbi
{
    public enum Currency { UsDollar, Other }
    public enum ConnectionStatus { Connected, Disconnected }
    public enum AccountItem { RealizedProfitLoss, UnrealizedProfitLoss }
    public enum MarketPosition { Flat, Long, Short }
    public class Options { public string Name="Synthetic"; public object Provider="Synthetic"; }
    public class ConnectionStatusEventArgs : System.EventArgs { public Connection Connection; }
    public class Connection
    {
        public ConnectionStatus Status; public Options Options = new Options();
        public static event System.EventHandler<ConnectionStatusEventArgs> ConnectionStatusUpdate { add {} remove {} }
    }
    public class Instrument { public string FullName="SYNTHETIC"; }
    public class Position { public int Quantity; public MarketPosition MarketPosition; public Instrument Instrument = new Instrument(); }
    public class Execution { public Account Account; }
    public class ExecutionEventArgs : System.EventArgs { public Execution Execution; }
    public class PositionEventArgs : System.EventArgs {}
    public class AccountStatusEventArgs : System.EventArgs { public Account Account; }
    public class AccountItemEventArgs : System.EventArgs { public Account Account; public Currency Currency; public double Value; public AccountItem AccountItem; }
    public class Account
    {
        public static System.Collections.Generic.List<Account> All = new System.Collections.Generic.List<Account>();
        public static event System.EventHandler<AccountStatusEventArgs> AccountStatusUpdate { add {} remove {} }
        public event System.EventHandler<AccountItemEventArgs> AccountItemUpdate { add {} remove {} }
        public event System.EventHandler<ExecutionEventArgs> ExecutionUpdate { add {} remove {} }
        public event System.EventHandler<PositionEventArgs> PositionUpdate { add {} remove {} }
        public string Name="EXAMPLE-A"; public Currency Denomination; public Connection Connection = new Connection();
        public System.Collections.Generic.List<Position> Positions = new System.Collections.Generic.List<Position>();
        public double Get(AccountItem item, Currency currency) { return 0; }
    }
}
