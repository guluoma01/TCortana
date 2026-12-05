# TCortana

**TCortana** is a public Builder/Creator template for a local, on-demand Windows personal assistant (product UI name: **Cortana**).

Repository: https://github.com/guluoma01/TCortana

It is derived from a private local-agent architecture, **sanitized for public showcase**. It does **not** include anyone’s journals, memories, reports, API keys, signing certificates, or machine-specific paths.

## What you get

A Windows PowerShell 5.1 + optional signed-exe host that opens a **four-button panel**. Work runs **only when you click** a button; closing the window exits. No always-on Watch and no boot auto-generation are required for the showcase path.

| Button (UI) | Pipeline |
|---|---|
| Generate report | AI daily report from local journal materials (DeepSeek), only inside configured call windows |
| Update personal long-term memory | Append-only long-form personal memory (`data/memory/core.md`) from diaries |
| Update worldview | Append-only worldview memory (`data/memory/world.md`) from a sources folder |
| Generate body-management report | Optional vision report from `journal/picture` (Zhipu GLM flash-class model) |

Supporting modules also cover local observation, scoring/energy state, path policy, MCP client (default off), and SelfTest with synthetic fixtures.

## Requirements

- Windows 10/11
- Windows PowerShell **5.1** (.NET Framework)
- Optional: DeepSeek API key, Zhipu API key (only if you enable those features)
- Optional: a **code-signing certificate** you create yourself (recommended so antivirus is less likely to flag the launcher)

## Quick start (unsigned / developer)

1. Clone this repo to a non-system disk, for example `D:\TCortana` (C: is treated as the system disk; keep program data off C:).
2. Copy `config.example.json` → `config.json` and edit paths/windows for **your** machine.
3. Create empty secret files (see `secrets/README.md`). Put real keys only on your machine; never commit them.
4. Create folders: `journal`, `journal/picture`, `daily`, `reports`, `data`, `data/memory`, `data/sources`.
5. Run SelfTest (no network, no real journal scan):

```powershell
cd D:\TCortana
powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command SelfTest
```

6. Open the panel:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Panel
```

> For a friendlier antivirus posture, build and sign `Cortana.exe` (below) and prefer **AllSigned** over Bypass once your scripts are signed.

## Build the signed exe host (optional)

Source: `src/CortanaLauncher.cs`  
Helper: `tools/Build-CortanaExe.ps1`

The exe hosts PowerShell **in-process** (STA), defaults to `-Command Panel`, and accepts `Wake` as the first argument. It sets process-scope **AllSigned** (not Bypass).

You must supply **your own** code-signing certificate. This template does **not** ship a PFX, thumbprint, or private key.

```powershell
# After you created a cert in CurrentUser\My (see docs/SIGNING.md):
powershell -NoProfile -File .\tools\Build-CortanaExe.ps1
powershell -NoProfile -File .\tools\Sign-Tree.ps1 -Thumbprint <YOUR_CERT_THUMBPRINT>
```

## Config placeholders

See `config.example.json`. Important defaults for the public template:

- `model.enabled`: `false` until you confirm quota/cost
- `schedule.auto_daily_report`: `false` (on-demand panel; no silent auto reports)
- `privacy.*_api_consent`: `false` until you explicitly opt in
- `photo_score.enabled`: `false` until you add photos + a Zhipu key
- `schedule.deepseek_call_windows`: **EXAMPLE** half-open Asia/Shanghai windows — change them; they are not a personal requirement

## Layout

```
TCortana/
  agent.ps1              # entry (Panel / Wake / SelfTest / …)
  config.example.json    # copy to config.json
  src/CortanaLauncher.cs # WinForms host source
  lib/                   # PowerShell modules
  fixtures/              # synthetic SelfTest helpers
  launcher-c/            # optional thin forwarder (edit target path)
  tools/                 # build & sign helpers
  secrets/               # placeholders only (gitignored real keys)
  data/                  # runtime (gitignored contents)
  journal/ daily/ reports/
  PRINCIPLES.md          # hard product rules (sanitized)
  PRIVACY.md             # what must never be committed
  LICENSE                # MIT
```

## What is intentionally not included

- Real diaries, financial/work-note bodies, official report Markdown, photo-score reports
- `core.md` / `world.md` essays, stamps, `state.json`, event logs
- API keys, key hashes, PFX/CER private material, live cert thumbprints
- Absolute home paths from the author’s machine
- Always-on Watch registration or scheduled tasks as a default

## Principles

Read `PRINCIPLES.md` before changing behavior. Do not invent new product rules that contradict it.

## Privacy

Read `PRIVACY.md`. If you fork this for your own life, keep secrets and personal corpora out of git.

## License

MIT — see `LICENSE`. Confirm with the repository owner if you need a different license for a commercial fork.

## Trademark note

“Cortana” is also associated with other products. This template uses that UI name as the local assistant branding in-source; the public repository name is **TCortana**. Adjust naming in your fork if you need to avoid confusion.
