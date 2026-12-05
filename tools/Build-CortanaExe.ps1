#Requires -Version 5.1
<#
.SYNOPSIS
  Compile src\CortanaLauncher.cs into Cortana.exe beside agent.ps1 (unsigned).
#>
[CmdletBinding()]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot)
)
$ErrorActionPreference = 'Stop'
$cs = Join-Path $Root 'src\CortanaLauncher.cs'
$out = Join-Path $Root 'Cortana.exe'
if (-not (Test-Path -LiteralPath $cs)) { throw "Missing $cs" }

$framework64 = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$framework32 = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
$csc = $null
if (Test-Path -LiteralPath $framework64) { $csc = $framework64 }
elseif (Test-Path -LiteralPath $framework32) { $csc = $framework32 }
if (-not $csc) { throw 'csc.exe not found (requires .NET Framework 4.x on Windows).' }

$psHomeRef = Join-Path $PSHOME 'System.Management.Automation.dll'
$refArgs = @(
    '/r:System.dll',
    '/r:System.Core.dll',
    '/r:System.Windows.Forms.dll',
    '/r:System.Drawing.dll'
)
if (Test-Path -LiteralPath $psHomeRef) {
    $refArgs += '/r:' + $psHomeRef
} else {
    $refArgs += '/r:System.Management.Automation.dll'
}

$argList = @('/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', ('/out:' + $out)) + $refArgs + @($cs)
Write-Host ('Running: {0} {1}' -f $csc, ($argList -join ' '))
& $csc @argList
if ($LASTEXITCODE -ne 0) { throw "csc failed: $LASTEXITCODE" }
Write-Host ('Built unsigned {0} ({1} bytes)' -f $out, (Get-Item -LiteralPath $out).Length)
Write-Host 'Next: tools\Sign-Tree.ps1 -Thumbprint <YOUR_CERT_THUMBPRINT>'
