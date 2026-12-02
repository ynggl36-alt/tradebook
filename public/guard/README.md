# Local account lockout helper — validation build 0.1.0

This integration runs on the same Windows desktop as NinjaTrader. It is separate
from the journal, browser and existing read-only recorder. Nothing is installed
or armed merely by publishing these source files.

The personal configuration, account identifiers, `feed.xml`, `state.json` and
`status.txt` and `monitor-status.txt` belong only in
`%LOCALAPPDATA%\TradebookGuard`. Never commit them.

## Components

- `TradebookGuardMonitor.cs`: a read-only NinjaScript AddOn. It automatically
  starts at `State.Active`, with an idempotent Control Center callback fallback,
  and publishes a compact local account feed.
  There are no order or lockout calls in this component.
- `TradebookGuard.ps1`: the Windows controller. It defaults to **Observe** and
  displays each covered account, reported native total and readiness state.
- `GuardPolicy.psm1`: session/cutoff/loss policy and durable-write helpers.
- `NativeLockout.psm1`: the serialized native UI automation adapter. It checks the
  account and built-in end-of-trading-day choice before the sole final click.

The controller reads an explicit private `rules.json` containing a positive
`DailyLossLimit`, a `CutoffLocal` in `HH:mm`, and `AccountPrefixes`. It uses US
Central time with daylight-saving changes. The example below is synthetic:

```json
{"DailyLossLimit":100,"CutoffLocal":"13:00","AccountPrefixes":["EXAMPLE"],"ValidatedFor":""}
```

## Installation and observation

1. Keep the three PowerShell files together in the local guard folder. Put the
   C# file under the NinjaTrader user's `bin\Custom\AddOns` directory, or paste
   it into a new NinjaScript AddOn with the matching name. Compile in NinjaTrader.
2. Start while flat. Compile errors appear in the editor; monitor startup
   messages/errors appear in NinjaScript Output tab 2 and the private
   `monitor-status.txt`. An empty Output window does not establish startup.
   On updates, restart NinjaTrader while flat if a prior instance still owns its
   monitor lease.
3. Create the private rules file with the owner's chosen settings. Run
   `TradebookGuard.ps1 -Mode Observe -ReportOnce` in Windows PowerShell. The
   default path is the local guard folder. This reads for five seconds and exits
   without opening lockout windows or sending any request.
4. Compare the reported total to NinjaTrader **Total PnL** for every covered
   account. This uses native realized plus floating P&L; it does not subtract fees
   again, infer cash from balance changes or use journal P&L.
5. A nonzero cached read can be displayed but cannot establish a fresh native
   update. If the report waits for updates, reconnect while flat and retry. New
   accounts, reconnects and session rollover invalidate old source evidence.

If `feed.xml` is missing, inspect `monitor-status.txt` and Control Center's Log
tab. No status file means startup has not been established; confirm that the
complete AddOn compiled and loaded, rather than creating an empty feed manually.
The status file is diagnostic evidence only; it never satisfies the controller's
fresh account/process checks or enables Live mode.

`-Mode Live` remains blocked until an explicit private validation acknowledgement
matches this build. The initial delivery intentionally leaves it empty. Actual
NinjaTrader compilation and observation, and the combined executor/readback,
have not yet been validated on the owner's Windows installation. Passing the
included cross-platform tests is not a replacement for that work.

## Behavior and limits

- Each covered account has its own loss trigger. The time cutoff applies to all
  covered accounts, even with missing P&L or no executions. New matching account
  names are discovered automatically. Names beginning `Sim` or `Playback` are
  excluded by the monitor and controller; prefixes must explicitly name the
  intended real prop accounts. Other accounts are outside coverage.
- Evening sessions start at 17:00 Central. Daytime cutoff attempts stop then.
  Confirmed or ambiguous native actions stay handled for their saved session;
  the maintenance break cannot cause another lock for the following session.
- The installed **CME US Index Futures ETH** template supplies full closures.
  A missing template/year or a full closure blocks new requests. This initial
  calendar scope fits CME equity-index accounts; other market calendars need
  separate validation. Native end-of-day labels are used, not custom times.
- The label's clock is interpreted only to reject expired/near-expiry attempts
  and check readback. No final click starts within 30 seconds of expected expiry.
  No shorter manual lock is mistaken for end-of-day protection.
- An accepted native action cancels/ flattens according to NinjaTrader's own
  confirmation. Already locked accounts are never unlocked or shortened. A
  clock-only readback reports an active native lock with unverified expiry date;
  it does not invent a date or send a second request.
- A final-click intent is flushed to disk **before** invocation. A crash or
  inconclusive result resumes verify-only; it cannot blindly submit twice.
  Missing/corrupt initialized state stops the controller. Do not delete state to
  reset warnings. Inspect native status and preserve the evidence first.
- Loss sampling uses matching per-field event evidence, execution/position/
  realized-change settling (750 ms) and repeated threshold samples. These are
  conservative timing heuristics, **not an atomic broker P&L snapshot**. Delayed
  native publication beyond that window remains a limitation. Floating evidence
  older than 10 seconds, missing currency/values and contradictory positions are
  unavailable. An observed nonzero-to-zero realized reset poisons continuity for
  that account/session across executor restarts and reconnects.
- Loss, sampling and serialized UI latency can overshoot a configured trigger.
  An amount is not a guaranteed maximum liquidation loss. Native UI changes,
  modal dialogs, desktop permission differences, disconnects or stopped local
  processes can prevent new requests. Windows must use US Central time and the
  native displayed expiry must be validated in that zone. Both local processes
  must remain running. Before native acceptance the computer's owner can disable
  the monitor; this is not tamper-proof or server-side scheduled enforcement.
- There is no auto-start task or hidden service installed by these files. Enable
  startup only after Windows validation; run the controller once per desktop
  session, with an interactive desktop available. A singleton file lease rejects
  concurrent controllers.

## Validation and handoff

Run `pwsh -NoProfile -File tests/guard/Run.ps1` from the repository. The synthetic
tests exercise policy/session/reset/persistence/feed parsing and compile the C#
monitor against clearly labeled API-shape stubs. They do not certify actual
NinjaTrader signatures, event sequencing, UI scrolling, native requests or
platform performance. Those remain installation checks.

No journal schema, stored execution, cash record, accounting, recorder or Site
publication changes are part of this integration. Personal settings are kept
outside this public source.
