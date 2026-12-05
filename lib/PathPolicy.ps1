#Requires -Version 5.1
# Path policy: whitelist, exclusions, secret files, symlinks and reparse points, case, and boundaries.

function Get-AgentPathComparer {
    # Windows is case-insensitive by default. Other systems are case-sensitive by default. An environment variable can override this.
    if (Test-AgentIsWindows) { return $true }
    if ($env:LocalAgentPathCaseInsensitive -eq '1') { return $true }
    return $false
}

function Normalize-AgentPath {
    param([string]$PathText, [string]$BaseDir)
    if ([string]::IsNullOrWhiteSpace($PathText)) { return $null }
    $full = Resolve-AgentMaybeRelativePath -PathText $PathText -BaseDir $BaseDir
    $full = $full.TrimEnd('\', '/')
    # Keep a drive root such as C:\
    if ($full.Length -eq 2 -and $full[1] -eq ':') {
        $full = $full + [System.IO.Path]::DirectorySeparatorChar
    }
    if (Get-AgentPathComparer) {
        return $full.ToLowerInvariant()
    }
    return $full
}

function Get-AgentPathSepNormalized {
    param([string]$Normalized)
    if ([string]::IsNullOrWhiteSpace($Normalized)) { return $Normalized }
    $sep = [string][System.IO.Path]::DirectorySeparatorChar
    $alt = [string][System.IO.Path]::AltDirectorySeparatorChar
    $s = $Normalized.Replace($alt, $sep)
    return $s
}

function Test-AgentPathEquals {
    param([string]$A, [string]$B)
    $na = Get-AgentPathSepNormalized (Normalize-AgentPath -PathText $A -BaseDir $script:AgentRoot)
    $nb = Get-AgentPathSepNormalized (Normalize-AgentPath -PathText $B -BaseDir $script:AgentRoot)
    return ($na -eq $nb)
}

function Test-AgentPathUnder {
    param([string]$Child, [string]$Parent)
    if ([string]::IsNullOrWhiteSpace($Child) -or [string]::IsNullOrWhiteSpace($Parent)) { return $false }
    $c = Get-AgentPathSepNormalized (Normalize-AgentPath -PathText $Child -BaseDir $script:AgentRoot)
    $p = Get-AgentPathSepNormalized (Normalize-AgentPath -PathText $Parent -BaseDir $script:AgentRoot)
    if ([string]::IsNullOrWhiteSpace($c) -or [string]::IsNullOrWhiteSpace($p)) { return $false }
    $sep = [string][System.IO.Path]::DirectorySeparatorChar
    if ($p.EndsWith($sep)) {
        $prefix = $p
        $pTrim = $p.TrimEnd([char]$sep[0])
    } else {
        $prefix = $p + $sep
        $pTrim = $p
    }
    if ($c -eq $pTrim -or $c -eq $p) { return $true }
    # Boundary: C:\work must not match C:\work2
    if ($c.StartsWith($prefix)) { return $true }
    return $false
}

function Test-AgentIsReparsePoint {
    param([string]$PathText)
    try {
        if (-not (Test-Path -LiteralPath $PathText)) { return $false }
        $attr = [System.IO.File]::GetAttributes($PathText)
        return (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch {
        return $false
    }
}

function Get-AgentSecretNamePatterns {
    return @(
        '^\.env($|\.)',
        '^id_rsa$',
        '^id_dsa$',
        '^id_ecdsa$',
        '^id_ed25519$',
        '.*\.pem$',
        '.*\.key$',
        '.*\.pfx$',
        '.*\.p12$',
        '.*\.ppk$',
        '.*\.kdbx$',
        '^wallet\.dat$',
        '^secrets?\.(json|ya?ml|txt|xml)$',
        '^credentials?\.(json|ya?ml|txt|xml|csv)$',
        '^\.npmrc$',
        '^\.pypirc$',
        '^\.netrc$',
        '^\.git-credentials$',
        '.*password.*\.(txt|json|ya?ml|xml)$',
        '.*token.*\.(txt|json|ya?ml|xml)$',
        '.*secret.*\.(txt|json|ya?ml|xml)$',
        '.*api[_-]?key$',
        '^DEEPSEEK_API_KEY$',
        '^ZHIPU_API_KEY$'
    )
}

function Get-AgentSecretDirNames {
    return @('.ssh', '.gnupg', '.aws', '.azure', '.gcloud', '.kube', 'secrets')
}

function Test-AgentIsSecretPath {
    param([string]$PathText)
    if ([string]::IsNullOrWhiteSpace($PathText)) { return $false }
    $name = [System.IO.Path]::GetFileName($PathText)
    $opts = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    foreach ($pat in (Get-AgentSecretNamePatterns)) {
        if ([System.Text.RegularExpressions.Regex]::IsMatch($name, $pat, $opts)) {
            return $true
        }
    }
    $parts = $PathText.Split([char[]]@('\', '/'))
    $secretDirs = Get-AgentSecretDirNames
    foreach ($part in $parts) {
        foreach ($sd in $secretDirs) {
            if ([string]::Equals($part, $sd, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
        if ([string]::Equals($part, 'Credentials', [System.StringComparison]::OrdinalIgnoreCase)) {
            # Microsoft\Credentials is a common credential directory
            return $true
        }
    }
    # Secret exclusions from config
    $cfg = $script:AgentConfig
    $extra = @()
    if ($null -ne $cfg) {
        $extra = @((Get-AgentProperty -Object $cfg -Name 'secretExclude' -Default @()))
    }
    foreach ($x in $extra) {
        if ([string]::IsNullOrWhiteSpace([string]$x)) { continue }
        if (Test-AgentPathUnder -Child $PathText -Parent ([string]$x)) { return $true }
    }
    return $false
}

function Test-AgentIsOwnDataDir {
    param([string]$PathText)
    if ([string]::IsNullOrWhiteSpace($script:AgentDataDir)) { return $false }
    return (Test-AgentPathUnder -Child $PathText -Parent $script:AgentDataDir)
}

function Test-AgentIsExcluded {
    param([string]$PathText)
    if (Test-AgentIsOwnDataDir -PathText $PathText) { return $true }
    if (Test-AgentIsOwnOutputPath -PathText $PathText) { return $true }
    if (Test-AgentIsSecretPath -PathText $PathText) { return $true }
    $cfg = $script:AgentConfig
    $ex = @()
    if ($null -ne $cfg) {
        $ex = @((Get-AgentProperty -Object $cfg -Name 'exclude' -Default @()))
    }
    foreach ($x in $ex) {
        if ([string]::IsNullOrWhiteSpace([string]$x)) { continue }
        if (Test-AgentPathUnder -Child $PathText -Parent ([string]$x)) { return $true }
    }
    return $false
}

function Get-AgentWhitelistDirs {
    $cfg = $script:AgentConfig
    $raw = @((Get-AgentProperty -Object $cfg -Name 'whitelistDirs' -Default @()))
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($x in $raw) {
        $s = [string]$x
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        $full = Resolve-AgentMaybeRelativePath -PathText $s -BaseDir $script:AgentRoot
        [void]$list.Add($full)
    }
    return ,$list.ToArray()
}

function Test-AgentIsWhitelisted {
    param([string]$PathText)
    $dirs = Get-AgentWhitelistDirs
    if ($dirs.Count -eq 0) { return $false }
    foreach ($d in $dirs) {
        if (Test-AgentPathUnder -Child $PathText -Parent $d) { return $true }
    }
    return $false
}

function Test-AgentMayReadFullText {
    param([string]$PathText)
    $cfg = $script:AgentConfig
    $enabled = [bool](Get-AgentProperty -Object $cfg -Name 'readFullText' -Default $false)
    if (-not $enabled) { return $false }
    if (-not (Test-AgentIsWhitelisted -PathText $PathText)) { return $false }
    if (Test-AgentIsExcluded -PathText $PathText) { return $false }
    if (Test-AgentIsReparsePoint -PathText $PathText) { return $false }
    $ext = [System.IO.Path]::GetExtension($PathText)
    $allow = @((Get-AgentProperty -Object $cfg -Name 'readFullTextExtensions' -Default @('.txt', '.md')))
    $okExt = $false
    foreach ($e in $allow) {
        if ([string]::Equals($ext, [string]$e, [System.StringComparison]::OrdinalIgnoreCase)) {
            $okExt = $true
            break
        }
    }
    if (-not $okExt) { return $false }
    return $true
}

function Assert-AgentPathAuthorized {
    param([string]$PathText, [string]$Action)
    if (-not (Test-AgentIsWhitelisted -PathText $PathText)) {
        throw ('Refused an unauthorized path (not on the whitelist): {0} action={1}' -f $PathText, $Action)
    }
    if (Test-AgentIsExcluded -PathText $PathText) {
        throw ('Refused an excluded or secret path: {0} action={1}' -f $PathText, $Action)
    }
}

function Test-AgentSafeTextExcerpt {
    param([string]$PathText)
    if (-not (Test-AgentMayReadFullText -PathText $PathText)) { return $null }
    $max = [int](Get-AgentProperty -Object $script:AgentConfig -Name 'readFullTextMaxBytes' -Default 32768)
    try {
        $info = New-Object System.IO.FileInfo $PathText
        if ($info.Length -gt $max) {
            return [ordered]@{ truncated = $true; size = $info.Length; excerpt = $null; reason = 'Over the read-only excerpt limit' }
        }
        $bytes = [System.IO.File]::ReadAllBytes($PathText)
        # Reject obvious binary (contains NUL)
        foreach ($b in $bytes) {
            if ($b -eq 0) {
                return [ordered]@{ truncated = $false; size = $bytes.Length; excerpt = $null; reason = 'Looks like binary; body skipped' }
            }
        }
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        return [ordered]@{ truncated = $false; size = $bytes.Length; excerpt = $text; reason = $null }
    } catch {
        return [ordered]@{ truncated = $false; size = 0; excerpt = $null; reason = $_.Exception.Message }
    }
}


function Get-AgentFileKey {
    param([string]$PathText)
    return (Get-AgentPathSepNormalized (Normalize-AgentPath -PathText $PathText -BaseDir $script:AgentRoot))
}

function Get-AgentConfiguredDir {
    param([string]$Key)
    $v = [string](Get-AgentProperty -Object $script:AgentConfig -Name $Key -Default '')
    if ([string]::IsNullOrWhiteSpace($v)) { return $null }
    return (Resolve-AgentMaybeRelativePath -PathText $v -BaseDir $script:AgentRoot)
}

function Get-AgentDocumentsDir {
    $d = [string](Get-AgentProperty -Object $script:AgentConfig -Name 'documentsDir' -Default '')
    if ([string]::IsNullOrWhiteSpace($d)) {
        $docs = Get-AgentProperty -Object $script:AgentConfig -Name 'documents' -Default $null
        $d = [string](Get-AgentProperty -Object $docs -Name 'directory' -Default '')
    }
    if ([string]::IsNullOrWhiteSpace($d)) { return $null }
    return (Resolve-AgentMaybeRelativePath -PathText $d -BaseDir $script:AgentRoot)
}

function Test-AgentIsDocumentsDropPath {
    param([string]$PathText)
    $dir = Get-AgentDocumentsDir
    if ([string]::IsNullOrWhiteSpace($dir)) { return $false }
    return (Test-AgentPathUnder -Child $PathText -Parent $dir)
}

function Test-AgentDocumentsExtractEnabled {
    $docs = Get-AgentProperty -Object $script:AgentConfig -Name 'documents' -Default $null
    $flag = Get-AgentProperty -Object $docs -Name 'extractContent' -Default $null
    if ($null -eq $flag) {
        # If documentsDir is set, extract body text and metadata from that drop directory by default
        $dir = Get-AgentDocumentsDir
        return -not [string]::IsNullOrWhiteSpace($dir)
    }
    return [bool]$flag
}

function Test-AgentIsUnsafeWalkRoot {
    param([string]$PathText)
    if ([string]::IsNullOrWhiteSpace($PathText)) { return $true }
    $full = $null
    try { $full = [System.IO.Path]::GetFullPath($PathText) } catch { return $true }
    $n = Get-AgentPathSepNormalized (Normalize-AgentPath -PathText $full -BaseDir $script:AgentRoot)
    if ([string]::IsNullOrWhiteSpace($n)) { return $true }
    # Windows drive root, such as C:\ or D:\
    if ($n -match '^[a-z]:\\?$') { return $true }
    if ($n -eq '/' -or $n -eq '\') { return $true }
    $profiles = New-Object System.Collections.Generic.List[string]
    foreach ($cand in @($env:USERPROFILE, $env:HOME)) {
        if (-not [string]::IsNullOrWhiteSpace($cand)) { [void]$profiles.Add($cand) }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:HOMEDRIVE) -and -not [string]::IsNullOrWhiteSpace($env:HOMEPATH)) {
        [void]$profiles.Add((Join-Path $env:HOMEDRIVE $env:HOMEPATH))
    }
    foreach ($p in $profiles) {
        if (Test-AgentPathEquals -A $full -B $p) { return $true }
    }
    return $false
}

function Test-AgentIsOwnOutputPath {
    param([string]$PathText)
    if (Test-AgentIsOwnDataDir -PathText $PathText) { return $true }
    $reports = Get-AgentConfiguredDir -Key 'reports_dir'
    if ($null -ne $reports -and (Test-AgentPathUnder -Child $PathText -Parent $reports)) { return $true }
    $daily = Get-AgentConfiguredDir -Key 'machine_logs_dir'
    if ($null -ne $daily -and (Test-AgentPathUnder -Child $PathText -Parent $daily)) { return $true }
    return $false
}

