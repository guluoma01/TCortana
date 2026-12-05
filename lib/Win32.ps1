#Requires -Version 5.1
# Windows foreground-window and idle detection (Add-Type / Win32). Degrades when the OS is not Windows or when NoWin32 is set.

$script:AgentWin32Loaded = $false

function Initialize-AgentWin32 {
    if ($script:AgentWin32Loaded) { return $true }
    if (-not (Test-AgentIsWindows)) { return $false }
    if ($script:AgentNoWin32) { return $false }
    $allow = [bool](Get-AgentProperty -Object $script:AgentConfig -Name 'allowWin32' -Default $true)
    if (-not $allow) { return $false }
    $src = @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class LocalAgentWin32 {
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
    [StructLayout(LayoutKind.Sequential)]
    public struct LASTINPUTINFO {
        public uint cbSize;
        public uint dwTime;
    }
    [DllImport("user32.dll")]
    public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
}
'@
    try {
        Add-Type -TypeDefinition $src -Language CSharp -ErrorAction Stop | Out-Null
        $script:AgentWin32Loaded = $true
        return $true
    } catch {
        # May already be loaded. The middle alternative is the localized "already exists" message.
        if ($_.Exception.Message -match 'already exists|已经存在|duplicate') {
            $script:AgentWin32Loaded = $true
            return $true
        }
        Write-AgentHost -Level 'WARN' -Message ('Win32 type failed to load. Window and idle capture will be skipped: {0}' -f $_.Exception.Message)
        return $false
    }
}

function Get-AgentIdleSeconds {
    if (-not (Initialize-AgentWin32)) { return $null }
    try {
        $info = New-Object LocalAgentWin32+LASTINPUTINFO
        $info.cbSize = [uint32][System.Runtime.InteropServices.Marshal]::SizeOf($info)
        $ok = [LocalAgentWin32]::GetLastInputInfo([ref]$info)
        if (-not $ok) { return $null }
        $tick = [Environment]::TickCount
        # TickCount wraps about every 49.7 days; use a uint difference
        $idleMs = [uint32]$tick - [uint32]$info.dwTime
        return [int]([math]::Floor($idleMs / 1000.0))
    } catch {
        return $null
    }
}

function Get-AgentForegroundSample {
    if (-not (Initialize-AgentWin32)) { return $null }
    try {
        $hwnd = [LocalAgentWin32]::GetForegroundWindow()
        if ($hwnd -eq [IntPtr]::Zero) { return $null }
        $procId = [uint32]0
        [void][LocalAgentWin32]::GetWindowThreadProcessId($hwnd, [ref]$procId)
        $procName = $null
        try {
            if ($procId -gt 0) {
                $p = Get-Process -Id ([int]$procId) -ErrorAction SilentlyContinue
                if ($null -ne $p) { $procName = $p.ProcessName }
            }
        } catch { }
        $title = $null
        $capTitle = [bool](Get-AgentProperty -Object $script:AgentConfig -Name 'captureWindowTitle' -Default $false)
        if ($capTitle) {
            $sb = New-Object System.Text.StringBuilder 1024
            [void][LocalAgentWin32]::GetWindowText($hwnd, $sb, $sb.Capacity)
            $title = $sb.ToString()
        }
        $idle = Get-AgentIdleSeconds
        $threshold = [int](Get-AgentProperty -Object $script:AgentConfig -Name 'idleThresholdSeconds' -Default 300)
        $isIdle = $false
        if ($null -ne $idle -and $idle -ge $threshold) { $isIdle = $true }
        return [ordered]@{
            process_name = $procName
            process_id   = $procId
            window_title = $title
            idle_seconds = $idle
            is_idle      = $isIdle
            hwnd         = $hwnd.ToInt64()
        }
    } catch {
        return $null
    }
}

