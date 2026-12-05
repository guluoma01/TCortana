# Code signing (your cert only)

This template ships **unsigned**. To run under process-scope `AllSigned` with `Cortana.exe`:

1. Create a self-signed code-signing cert in `Cert:\CurrentUser\My` (or import one you own).
2. Note **your** thumbprint — never reuse a thumbprint copied from someone else’s private machine write-up.
3. Sign `agent.ps1`, every `lib\*.ps1`, and `Cortana.exe` with `Set-AuthenticodeSignature` (SHA256) and a public timestamp server such as `http://timestamp.digicert.com`.
4. Use `tools/Sign-Tree.ps1 -Thumbprint <YOUR_CERT_THUMBPRINT>`.

PowerShell 5.1 scripts that contain CJK should be saved as **UTF-8 with BOM** before signing.
