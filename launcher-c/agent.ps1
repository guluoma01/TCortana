#Requires -Version 5.1
<#
.SYNOPSIS
  Thin launcher: forward arguments to D:\TCortana\agent.ps1 only.
.DESCRIPTION
  This is the only program file allowed in a user directory on the system disk.
  It does not write data on C:, and it does not treat this directory as the program root.
  If the entry script on D: is missing, it fails explicitly.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = 'Help',

    [object]$Scores,
    [string]$ReportId,
    [string]$Text,
    [string]$MemoryId,
    [string]$Type = 'fact',
    [string]$DataDir,
    [string]$ConfigPath,
    [string]$Date,
    [string[]]$Whitelist,
    [int]$IntervalSeconds = 0,
    [switch]$NoWin32,
    [switch]$ReadFullText,
    [string]$Name
)

$ErrorActionPreference = 'Stop'
$target = 'D:\TCortana\agent.ps1'
if (-not (Test-Path -LiteralPath $target)) {
    Write-Host ('[ERROR] Program entry on D: was not found: {0}. Install the full program at D:\TCortana\. This file is only a forwarder and does not write data on C:.' -f $target)
    exit 1
}

$forward = @{}
foreach ($k in $PSBoundParameters.Keys) {
    $forward[$k] = $PSBoundParameters[$k]
}
& $target @forward
exit $LASTEXITCODE
