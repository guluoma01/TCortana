# Architecture (short)

```
Cortana.exe (optional STA host)
    └─ powershell runspace (AllSigned, in-process)
         └─ agent.ps1 -Command Panel|Wake|SelfTest|...
              └─ dotsource lib\*.ps1 in a fixed order
                   └─ ControlPanel.ps1 shows four buttons
                        ├─ Generate report   → DailyReportAi + DeepSeekClient
                        ├─ Personal memory   → Memory.ps1 (core.md)
                        ├─ World memory      → Memory.ps1 (world.md) + data/sources
                        └─ Photo / body report → PhotoScore.ps1 + Zhipu
```

Cross-cutting: `PathPolicy.ps1` (allow/deny), `Schedule.ps1` (windows), `StateMachine.ps1` (energy), `Storage.ps1` / `Util.ps1`, optional `McpClient.ps1` (default off).

Entry command list is printed by `agent.ps1 -Command Help`.
