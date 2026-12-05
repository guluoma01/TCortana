#Requires -Version 5.1
<#
.SYNOPSIS
  薄启动器：只把参数转发到 D:\TCortana\agent.ps1。
.DESCRIPTION
  这是唯一允许放在 C 盘用户目录的程序文件。本身不在 C 盘写入数据，
  也不把本目录当作程序根目录。若 D 盘入口不存在，则明确失败。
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
    Write-Host ('[ERROR] 找不到 D 盘程序入口：{0}。完整程序应安装在 D:\TCortana\，本文件只是转发启动器，不会在 C 盘写入数据。' -f $target)
    exit 1
}

$forward = @{}
foreach ($k in $PSBoundParameters.Keys) {
    $forward[$k] = $PSBoundParameters[$k]
}
& $target @forward
exit $LASTEXITCODE
