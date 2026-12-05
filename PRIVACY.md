# Privacy — what must never be committed

This repository is a **public** template. Treat the following as permanently out-of-bounds for git, PRs, screenshots in issues, and CI logs.

## Never commit

- API keys, tokens, `.env` files, contents of `secrets/` (except empty placeholders / README)
- PFX/P12/CER private keys, certificate passwords, live thumbprints from a private CA/cert
- Personal diaries under `journal/` (including `Financial` / work-note bodies and photos)
- Generated reports under `reports/` or `data/reports/`
- Long-form memory essays: `data/memory/core.md`, `data/memory/world.md`
- Runtime state: `state.json`, stamps, `events.jsonl`, feedback logs, snapshots
- Absolute paths that identify a real person (`C:\Users\<realname>\...`), real machine names, emails, phone numbers
- Real bank/ledger exports or transaction dumps

## Safe to commit

- Program sources under `lib/`, `agent.ps1`, `src/`
- `config.example.json` (placeholders only)
- Synthetic `fixtures/`
- Documentation (`README.md`, `PRINCIPLES.md`, this file)
- Empty directory placeholders (`.gitkeep`)

## Operator checklist before every push

1. `git status` shows no `config.json`, `secrets/*KEY*`, `*.pfx`, reports, or memory files
2. Search the diff for `sk-`, `api_key`, `BEGIN `, and your home username
3. If an antivirus quarantines a helper script, fix packaging/signing — do not publish bypass droppers aimed at evading AV

See also `.gitignore`.
