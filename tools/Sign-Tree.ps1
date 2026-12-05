#Requires -Version 5.1
<#
.SYNOPSIS
  Sign agent.ps1, lib\*.ps1, and Cortana.exe with YOUR certificate thumbprint.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Thumbprint,
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [string]$TimestampServer = 'http://timestamp.digicert.com'
)
$ErrorActionPreference = 'Stop'
$tp = ($Thumbprint -replace '\s', '').ToUpperInvariant()
$cert = Get-ChildItem -Path Cert:\CurrentUser\My | Where-Object { $_.Thumbprint -eq $tp } | Select-Object -First 1
if (-not $cert) { throw "Certificate not found in CurrentUser\\My for thumbprint $tp" }
if (-not $cert.HasPrivateKey) { throw 'Certificate has no private key in this profile.' }

$targets = @()
$targets += (Join-Path $Root 'agent.ps1')
$targets += Get-ChildItem -LiteralPath (Join-Path $Root 'lib') -Filter '*.ps1' | ForEach-Object { $_.FullName }
$exe = Join-Path $Root 'Cortana.exe'
if (Test-Path -LiteralPath $exe) { $targets += $exe }

foreach ($t in $targets) {
    if (-not (Test-Path -LiteralPath $t)) { continue }
    $sig = Set-AuthenticodeSignature -FilePath $t -Certificate $cert -HashAlgorithm SHA256 -TimestampServer $TimestampServer
    Write-Host ('{0} => {1}' -f $t, $sig.Status)
}
