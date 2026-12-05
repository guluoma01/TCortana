# TCortana principles (sanitized public summary)

These are the hard product rules carried into the public Builder template. They are generalized from the original local-agent design. **Do not invent conflicting rules** when extending the tree.

## Product posture

1. **On-demand by default.** The showcase path is a four-button window. Work runs on click; closing the window exits. Do not require always-on Watch or boot auto-generation for the default experience.
2. **Local-first.** During a calendar month, file reads (text/Office/images) stay local. Do not upload journal/document/image bodies to an external model unless the user has explicitly enabled the adapter **and** the matching consent flags.
3. **External brain is opt-in.** DeepSeek (and Zhipu for photos) stay disabled until the operator confirms keys/quota and turns the feature on. Prefer a flash-class model for routine work; reserve heavier models for rare hard cases.
4. **Models do not own life-cycle.** External models must not decide energy, death/wake, pause, or permissions. Those stay in the local state machine / operator controls.
5. **Three directories stay separate.**
   - `journal/` — user-authored diaries and optional work notes (read-only to the agent unless a pipeline is explicitly invoked)
   - `daily/` — machine-side observation logs
   - `reports/` — generated recaps only (never write reports back into `journal/`)
6. **Program vs system disk.** Prefer installing the full tree on a non-system disk (example: `D:\TCortana`). Do not use the system disk as the default writable data root. A thin forwarder on the user profile is optional and must not create data on C:.
7. **Path policy beats convenience.** Whitelist / exclude / secret-exclude still apply. MCP (default off) must not bypass PathPolicy.
8. **Consents are explicit.** `document_content_api_consent`, `image_content_api_consent`, and related flags default to false in the public example.
9. **Concise operator-facing output.** Short labeled feedback for UI/messages; long forms may live as local report files the user opened on purpose.
10. **SelfTest stays synthetic.** SelfTest uses temp dirs and fixtures; it must not scan real journals or call paid APIs.

## Four-button pipelines (showcase)

- **Generate report** — official AI daily report path; respect configured DeepSeek windows; no raw-dump substitute when outside a window.
- **Update personal long-term memory** — diaries → `data/memory/core.md` (topic headings such as Personality, Habits, Ambitions and ideas, Physical condition, Dreams, Recent activity, Future goals).
- **Update worldview** — `data/sources` → `data/memory/world.md`.
- **Generate body-management report** — `journal/picture` via configured vision model; keep image count/size limits; cooldown after API errors.

## Schedule windows

Example DeepSeek windows in `config.example.json` are **examples only** (half-open, Asia/Shanghai). Fork operators must set their own. Weekend-unrestricted and auto-report flags are configuration, not obligations.

## Signing

Public scripts are shipped **unsigned**. Operators who want AllSigned + a signed `Cortana.exe` must create and use **their own** certificate. Never commit PFX/password/thumbprints from a private deployment.
