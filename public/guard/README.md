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
- `Install-GuardStartup.ps1`: optional current-user Windows logon-task installer.
  It defaults to Observe, requires explicit Live mode plus the existing private
  acknowledgement, and never rewrites personal rules or grants acknowledgement.
- `GuardStatus.psm1`: best-effort structured status publication and a read-only
  view model. It consumes the existing controller assessments; it does not make
  a second account assessment or authorize a lock.
- `TradebookGuardStatus.ps1`: a separate read-only Windows tray/window process.
- `Install-GuardStatus.ps1` and `Update-GuardStatus.ps1`: optional display startup
  and verified source installation. Neither starts or stops the controller.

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
   update. Start the monitor before trading and inspect readiness messages.
   Reconnecting can reset native counters; it does not establish trading
   continuity. New accounts, reconnects and session rollover invalidate old
   source evidence.

If `feed.xml` is missing, inspect `monitor-status.txt` and Control Center's Log
tab. No status file means startup has not been established; confirm that the
complete AddOn compiled and loaded, rather than creating an empty feed manually.
The status file is diagnostic evidence only; it never satisfies the controller's
fresh account/process checks or enables Live mode.

`-Mode Live` remains blocked until an explicit private validation acknowledgement
matches this build. The initial delivery intentionally leaves it empty. Actual
NinjaTrader compilation, account observation and the combined executor/readback
require private desktop validation. Passing synthetic tests is not a replacement
for that work; personal validation results do not belong in this repository.

## Optional automatic startup

Run the installer from a normal, non-administrator Windows PowerShell window;
NinjaTrader must also run without administrator elevation. Copy it alongside the
existing helper files in the canonical local guard folder:

```powershell
.\Install-GuardStartup.ps1 -Mode Observe -StartNow
```

The default mode is Observe. Live startup requires explicit `-Mode Live`
and the matching private validation acknowledgement already in the rules file.
The installer does not grant that acknowledgement or change account rules.
`-StartNow` also starts the controller immediately; without it, the task first
starts at the next Windows sign-in. Publishing source never creates a task.

The root task `Tradebook Guard` uses only the current user's interactive,
limited token. It has one logon trigger, no runtime timeout, one running instance,
battery operation and up to three failure restarts at one-minute intervals.
It stores no password and installs no service. Windows must stay awake with an
interactive session and the NinjaTrader monitor running.

An existing task is reused only when its exported XML matches the expected SID,
limited interactive principal, action, logon trigger and lifecycle settings.
Unknown or conflicting tasks are left untouched. Matching running/queued tasks
are not restarted, and registration never forces replacement. An intentional
mode change requires stopping and replacing the managed task deliberately.

Immediate startup waits for a fresh report in the requested mode. Old status
files cannot establish startup health. A fresh report can still describe missing
data or unavailable protection; read those readiness messages. Task registration
alone does not establish enforcement. If immediate start fails or no fresh report
arrives, the message states that the logon task remains installed. Inspect Task
Scheduler and the current report before assuming protection.

## Behavior and limits

### Read-only status window

The optional window separates controller reporting from each account's actual
loss readiness. Its rows show reported net P&L, room to the configured loss
trigger, readiness/reason and the last recorded native lock result. Observe,
missing totals, stale native inputs and unsupported calendar/session state never
display loss protection ready. Native lock records remain separate: no record is
not evidence of unlocked; time-only expiry readback stays explicitly unverified.
Old unresolved outcomes remain in the bounded action list.

The controller publishes `status.json` about every three seconds from the same
assessments used by enforcement, after processing native results. Publication,
assessment and native-feed timestamps are independent. The viewer refreshes once
per second, rejects account input older than five seconds and controller reports
older than eight seconds, and handles a one-shot/graceful stop explicitly. A JSON
write or optional module failure does not stop enforcement. CPU/latency impact on
an actual trading desktop has not been benchmarked.

The window's X hides it to the tray. Double-click its icon to reopen it; the tray
menu's Exit status display only ends that viewer. Closing or crashing the viewer
does not stop the independent controller. The viewer uses an STA Windows process,
a separate per-desktop-session lease and a limited interactive logon task. It
reads local status only; there are no account-rule, pause or trading controls.
Error notifications are rate-limited, and recovery re-arms them.

The source updater checks the pinned source manifest before loading prerequisites,
preserves private settings/state, skips the unchanged enforcement modules, stages
verified temporary siblings and atomically replaces changed source with backups.
The controller file is the final activation point. Running processes keep their
already-loaded code. While flat, sign out and back in or restart Windows once to
load the new reporting through an existing controller logon task in its existing
mode. Manually launched controllers require their original launch command/mode.
The display update never creates a controller task or enables Live mode. Until an
upgraded controller reports, unavailable status is expected; it does not prove
that a separately running older controller stopped.

For a source installation whose files are already present, viewer startup is:

```powershell
.\Install-GuardStatus.ps1 -StartNow
```

If viewer registration fails, its source may already be installed. A manual
read-only launch from PowerShell is shown below. This never activates enforcement.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "$env:LOCALAPPDATA\TradebookGuard\TradebookGuardStatus.ps1"
```

### Controller behavior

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
- Automatic startup is optional and requires explicitly running its installer
  after private Windows validation. Run one controller per interactive desktop
  session. A singleton file lease rejects concurrent controllers. Both the
  monitor and controller must remain running; the local setup is not tamper-proof.

## Validation and handoff

Run `pwsh -NoProfile -File tests/guard/Run.ps1` from the repository. The synthetic
tests exercise policy/session/reset/persistence/feed parsing and compile the C#
monitor against clearly labeled API-shape stubs. Startup checks use synthetic
scheduled-task definitions and the actual controller report producer; they never
register a real task. They do not certify actual
NinjaTrader signatures, event sequencing, UI scrolling, native requests or
platform performance. Those remain installation checks.

No journal schema, stored execution, cash record, accounting, recorder or Site
publication changes are part of this integration. Personal settings are kept
outside this public source.
