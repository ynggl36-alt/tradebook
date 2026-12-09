# Tradebook Guard for Windows — launcher preview

The launcher hosts the existing controller inside a Windows executable, without a terminal window. It uses Windows PowerShell 5.1 internally. The existing NinjaTrader AddOn still supplies account data; the status viewer is still independent. No journal or browser is required.

From the source checkout, use normal **64-bit Windows PowerShell 5.1** to build in an empty folder:

```powershell
$stage = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ('TradebookGuardDesktop-' + [guid]::NewGuid()))
.\public\guard\desktop\Build-GuardDesktop.ps1 -OutputFolder $stage.FullName
.\public\guard\desktop\Use-GuardDesktop.ps1 -LauncherPath (Join-Path $stage.FullName 'TradebookGuardDesktop.exe') -WhatIf
```

The preview requires an existing guard installation and its managed logon task. The migration verifies the task definition and preserves Observe or Live. Remove `-WhatIf` only to replace the task action for the **next** sign-in. It does not change rules, acknowledge Live, or restart the running worker. Sign out while flat and with no working orders, then sign in, open NinjaTrader, and confirm the expected fresh report. Task state alone does not establish protection. Startup warnings and errors stay in bounded local `controller-launch.log` files; never post those files publicly. The status viewer startup task is independent and unchanged.

To restore the old startup action, use `.\public\guard\desktop\Use-GuardDesktop.ps1 -RestoreConsole`. It preserves the mode and takes effect at the next sign-in. The old installer expects the original action.

The build probe checks that the executable actually starts Windows PowerShell in its own process without loading guard configuration or opening NinjaTrader. Test next-sign-in startup on the target PC before relying on this build. The launcher does not change detection or lockout timing. Account assessment and lock execution remain in the existing worker until the separate queue/timing work in #49 is tested.

## Restarting the existing guard

While flat with no working orders, open Windows Task Scheduler and select
**Task Scheduler Library → Tradebook Guard → Run** if the task is stopped.
**Tradebook Guard Status** only opens the display. Restarting Live after your
configured cutoff can immediately request native locks. A fresh Live report
verifies that the controller is reporting; only accounts marked Ready are
eligible for a new loss-triggered lock. An unverified session P&L value is
independent of whether a position is open.
