#Requires -Version 5.1
# Local read-only extract: body text of .txt / .docx / .xlsx / .pdf / .doc, and metadata of common images.
# PDF and legacy .doc use the system IFilter (Windows.Data.Pdf.dll / OffFilt.dll). The source is lib\AgentIFilter.cs.
# Never writes back to the source file, does not run macros or formulas, and does not call DeepSeek or any network or cloud vision API.
# When local OCR is not configured, an image records only path, size, and dimensions. The analysis result is "not analyzed".

function Initialize-AgentCodePages {
    if ($script:AgentCodePagesInit) { return }
    $script:AgentCodePagesInit = $true
    try {
        $t = [type]::GetType('System.Text.CodePagesEncodingProvider, System.Text.Encoding.CodePages', $false)
        if ($null -eq $t) {
            $t = [type]::GetType('System.Text.CodePagesEncodingProvider, System.Text.Encoding.Extensions', $false)
        }
        if ($null -eq $t) {
            foreach ($asm in [AppDomain]::CurrentDomain.GetAssemblies()) {
                try {
                    $cand = $asm.GetType('System.Text.CodePagesEncodingProvider', $false)
                    if ($null -ne $cand) { $t = $cand; break }
                } catch { }
            }
        }
        if ($null -ne $t) {
            $instProp = $t.GetProperty('Instance', [System.Reflection.BindingFlags]::Public -bor [System.Reflection.BindingFlags]::Static)
            if ($null -ne $instProp) {
                $inst = $instProp.GetValue($null, $null)
                [System.Text.Encoding]::RegisterProvider($inst)
            }
        }
    } catch { }
}

function Initialize-AgentCompression {
    if ($script:AgentCompressionInit) { return }
    $script:AgentCompressionInit = $true
    try { Add-Type -AssemblyName System.IO.Compression | Out-Null } catch { }
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null } catch { }
}

function Open-AgentReadOnlyFile {
    param([string]$PathText)
    return [System.IO.File]::Open($PathText, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
}

function Get-AgentFileSha256 {
    param([string]$PathText)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $fs = Open-AgentReadOnlyFile -PathText $PathText
        try {
            $hash = $sha.ComputeHash($fs)
            return ([BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
        } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
}

function Get-AgentFileFingerprint {
    param([string]$PathText)
    $info = New-Object System.IO.FileInfo $PathText
    return [ordered]@{
        sha256             = (Get-AgentFileSha256 -PathText $PathText)
        size               = [int64]$info.Length
        mtime_utc          = $info.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        last_write_ticks   = $info.LastWriteTimeUtc.Ticks
    }
}

function Get-AgentExtractMaxChars {
    $n = [int](Get-AgentProperty -Object $script:AgentConfig -Name 'extractMaxBytes' -Default 65536)
    if ($n -le 0) { $n = 65536 }
    return $n
}

function Get-AgentImageMaxBytes {
    $n = [int64](Get-AgentProperty -Object $script:AgentConfig -Name 'imageMaxBytes' -Default 40000000)
    if ($n -le 0) { $n = 40000000 }
    return $n
}

function Get-AgentSupportedDocumentExtensions {
    $docs = Get-AgentProperty -Object $script:AgentConfig -Name 'documents' -Default $null
    $exts = @((Get-AgentProperty -Object $docs -Name 'extensions' -Default @('.txt', '.docx', '.xlsx')))
    if ($exts.Count -eq 0) { $exts = @('.txt', '.docx', '.xlsx') }
    return ,@($exts)
}

function Get-AgentSupportedImageExtensions {
    $imgs = Get-AgentProperty -Object $script:AgentConfig -Name 'images' -Default $null
    $exts = @((Get-AgentProperty -Object $imgs -Name 'extensions' -Default @('.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp')))
    if ($exts.Count -eq 0) { $exts = @('.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp') }
    return ,@($exts)
}

function Test-AgentExtensionInList {
    param([string]$PathText, [string[]]$Extensions)
    $ext = [System.IO.Path]::GetExtension($PathText)
    foreach ($e in @($Extensions)) {
        if ([string]::Equals($ext, [string]$e, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Convert-AgentBytesToText {
    param([byte[]]$Bytes)
    $result = [ordered]@{ ok = $false; encoding = $null; text = $null; reason = $null }
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) {
        $result['ok'] = $true
        $result['encoding'] = 'utf-8'
        $result['text'] = ''
        return $result
    }
    $offset = 0
    $encName = $null
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        $encName = 'utf-8-bom'
        $offset = 3
    } elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        $encName = 'utf-16le-bom'
        $offset = 2
    } elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        $encName = 'utf-16be-bom'
        $offset = 2
    }

    if ($encName -eq 'utf-16le-bom') {
        try {
            $text = [System.Text.Encoding]::Unicode.GetString($Bytes, $offset, $Bytes.Length - $offset)
            $result['ok'] = $true
            $result['encoding'] = $encName
            $result['text'] = $text
            return $result
        } catch {
            $result['reason'] = 'UTF-16LE decode failed'
            return $result
        }
    }
    if ($encName -eq 'utf-16be-bom') {
        try {
            $text = [System.Text.Encoding]::BigEndianUnicode.GetString($Bytes, $offset, $Bytes.Length - $offset)
            $result['ok'] = $true
            $result['encoding'] = $encName
            $result['text'] = $text
            return $result
        } catch {
            $result['reason'] = 'UTF-16BE decode failed'
            return $result
        }
    }

    # UTF-8 (with or without a BOM)
    $utf8Strict = New-Object System.Text.UTF8Encoding $false, $true
    try {
        $text = $utf8Strict.GetString($Bytes, $offset, $Bytes.Length - $offset)
        $result['ok'] = $true
        $result['encoding'] = $(if ($null -ne $encName) { $encName } else { 'utf-8' })
        $result['text'] = $text
        return $result
    } catch { }

    # UTF-16 without a BOM: even length and many zero bytes
    if (($Bytes.Length % 2) -eq 0 -and $Bytes.Length -ge 4) {
        $oddZero = 0
        $evenZero = 0
        $n = $Bytes.Length
        for ($i = 0; $i -lt $n; $i += 2) {
            if ($Bytes[$i] -eq 0) { $evenZero++ }
            if ($Bytes[$i + 1] -eq 0) { $oddZero++ }
        }
        $pairs = [double]($n / 2)
        if (($oddZero / $pairs) -ge 0.3 -and ($evenZero / $pairs) -le 0.05) {
            try {
                $text = [System.Text.Encoding]::Unicode.GetString($Bytes)
                $result['ok'] = $true
                $result['encoding'] = 'utf-16le'
                $result['text'] = $text
                return $result
            } catch { }
        }
        if (($evenZero / $pairs) -ge 0.3 -and ($oddZero / $pairs) -le 0.05) {
            try {
                $text = [System.Text.Encoding]::BigEndianUnicode.GetString($Bytes)
                $result['ok'] = $true
                $result['encoding'] = 'utf-16be'
                $result['text'] = $text
                return $result
            } catch { }
        }
    }

    Initialize-AgentCodePages
    foreach ($cp in @(54936, 936)) {
        try {
            $enc = [System.Text.Encoding]::GetEncoding(
                $cp,
                [System.Text.EncoderFallback]::ExceptionFallback,
                [System.Text.DecoderFallback]::ExceptionFallback
            )
            $text = $enc.GetString($Bytes)
            $result['ok'] = $true
            $result['encoding'] = $(if ($cp -eq 54936) { 'gb18030' } else { 'gbk' })
            $result['text'] = $text
            return $result
        } catch { }
    }

    $result['reason'] = 'Unknown encoding'
    $result['encoding'] = 'unknown'
    return $result
}

function Get-AgentTxtExtract {
    param([string]$PathText, [int]$MaxChars = 0)
    $result = [ordered]@{
        ok        = $false
        kind      = 'txt'
        path      = $PathText
        encoding  = $null
        text      = $null
        truncated = $false
        reason    = $null
    }
    if ($MaxChars -le 0) { $MaxChars = Get-AgentExtractMaxChars }
    try {
        $fs = Open-AgentReadOnlyFile -PathText $PathText
        try {
            $ms = New-Object System.IO.MemoryStream
            $fs.CopyTo($ms)
            $bytes = $ms.ToArray()
            $ms.Dispose()
        } finally { $fs.Dispose() }
        $got = Convert-AgentBytesToText -Bytes $bytes
        $result['encoding'] = $got.encoding
        $result['reason'] = $got.reason
        $result['text'] = $got.text
        $result['ok'] = [bool]$got.ok
        if ($result['ok'] -and $MaxChars -gt 0 -and $result['text'].Length -gt $MaxChars) {
            $result['text'] = $result['text'].Substring(0, $MaxChars)
            $result['truncated'] = $true
        }
    } catch {
        $result['reason'] = $_.Exception.Message
    }
    return $result
}

function Get-AgentZipEntryByName {
    param($Archive, [string]$Name)
    foreach ($e in $Archive.Entries) {
        $full = ([string]$e.FullName).Replace('\', '/')
        if ([string]::Equals($full, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $e
        }
    }
    return $null
}

function Get-AgentZipEntryText {
    param($Archive, [string]$Name, [int64]$MaxBytes = 8388608)
    $entry = Get-AgentZipEntryByName -Archive $Archive -Name $Name
    if ($null -eq $entry) { return $null }
    if ($entry.Length -gt $MaxBytes) {
        throw ('Zip entry is too large: {0} size={1}' -f $Name, $entry.Length)
    }
    if ($entry.CompressedLength -gt 0 -and $entry.Length -gt 1048576) {
        $ratio = ([double]$entry.Length) / ([double]$entry.CompressedLength)
        if ($ratio -gt 100) {
            throw ('Refused an abnormal compression ratio: {0}' -f $Name)
        }
    }
    $s = $entry.Open()
    try {
        $enc = New-Object System.Text.UTF8Encoding $false, $false
        $sr = New-Object System.IO.StreamReader($s, $enc, $true)
        try { return $sr.ReadToEnd() } finally { $sr.Dispose() }
    } finally { $s.Dispose() }
}

function Get-AgentOpenXmlWordText {
    param([string]$Xml)
    if ([string]::IsNullOrWhiteSpace($Xml)) { return '' }
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    $doc.PreserveWhitespace = $true
    $doc.LoadXml($Xml)
    $nsmgr = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
    $nsmgr.AddNamespace('w', 'http://schemas.openxmlformats.org/wordprocessingml/2006/main')
    $sb = New-Object System.Text.StringBuilder
    $paras = $doc.SelectNodes('//w:p', $nsmgr)
    if ($null -eq $paras -or $paras.Count -eq 0) {
        $nodes = $doc.SelectNodes('//w:t', $nsmgr)
        if ($null -ne $nodes) {
            foreach ($n in $nodes) { [void]$sb.Append($n.InnerText) }
        }
        return $sb.ToString()
    }
    $first = $true
    foreach ($p in $paras) {
        if (-not $first) { [void]$sb.Append("`n") }
        $first = $false
        $texts = $p.SelectNodes('.//w:t', $nsmgr)
        if ($null -ne $texts) {
            foreach ($t in $texts) { [void]$sb.Append($t.InnerText) }
        }
    }
    return $sb.ToString()
}

function Get-AgentDocxExtract {
    param([string]$PathText, [int]$MaxChars = 0)
    if ($MaxChars -le 0) { $MaxChars = Get-AgentExtractMaxChars }
    $result = [ordered]@{
        ok        = $false
        kind      = 'docx'
        path      = $PathText
        text      = $null
        truncated = $false
        reason    = $null
        parts     = @()
    }
    $ext = [System.IO.Path]::GetExtension($PathText)
    if ([string]::Equals($ext, '.doc', [System.StringComparison]::OrdinalIgnoreCase)) {
        $result['reason'] = 'Legacy .doc is not supported; recorded as a gap'
        return $result
    }
    Initialize-AgentCompression
    try {
        $fs = Open-AgentReadOnlyFile -PathText $PathText
        try {
            $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Read, $true)
            try {
                foreach ($e in $zip.Entries) {
                    $n = ([string]$e.FullName).Replace('\', '/')
                    if ($n -match '(?i)EncryptionInfo|EncryptedPackage') {
                        $result['reason'] = 'Encrypted or protected document; cannot unpack it read-only'
                        return $result
                    }
                }
                $bodyXml = Get-AgentZipEntryText -Archive $zip -Name 'word/document.xml'
                if ($null -eq $bodyXml) {
                    $result['reason'] = 'Missing word/document.xml; this may not be a valid .docx'
                    return $result
                }
                $chunks = New-Object System.Collections.Generic.List[string]
                $bodyText = Get-AgentOpenXmlWordText -Xml $bodyXml
                [void]$chunks.Add($bodyText)
                $extraNames = New-Object System.Collections.Generic.List[string]
                foreach ($e in $zip.Entries) {
                    $n = ([string]$e.FullName).Replace('\', '/')
                    if ($n -match '(?i)^word/(header|footer|footnotes|endnotes|comments)[^/]*\.xml$') {
                        [void]$extraNames.Add($n)
                    }
                }
                foreach ($n in $extraNames) {
                    try {
                        $x = Get-AgentZipEntryText -Archive $zip -Name $n
                        if (-not [string]::IsNullOrWhiteSpace($x)) {
                            $tx = Get-AgentOpenXmlWordText -Xml $x
                            if (-not [string]::IsNullOrWhiteSpace($tx)) {
                                [void]$chunks.Add(('[{0}]' -f $n))
                                [void]$chunks.Add($tx)
                            }
                        }
                    } catch { }
                }
                $text = [string]::Join("`n", $chunks.ToArray())
                if ($MaxChars -gt 0 -and $text.Length -gt $MaxChars) {
                    $text = $text.Substring(0, $MaxChars)
                    $result['truncated'] = $true
                }
                $result['text'] = $text
                $result['ok'] = $true
                $result['parts'] = @('word/document.xml') + @($extraNames)
            } finally { $zip.Dispose() }
        } finally { $fs.Dispose() }
    } catch {
        $result['reason'] = $_.Exception.Message
    }
    return $result
}

function Get-AgentXmlNamespaceManager {
    param([System.Xml.XmlDocument]$Doc, [string]$Prefix, [string]$Uri)
    $nsmgr = New-Object System.Xml.XmlNamespaceManager($Doc.NameTable)
    $nsmgr.AddNamespace($Prefix, $Uri)
    return $nsmgr
}

function Get-AgentXlsxSharedStrings {
    param([string]$Xml)
    $list = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($Xml)) { return ,$list.ToArray() }
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    $doc.LoadXml($Xml)
    $nsmgr = Get-AgentXmlNamespaceManager -Doc $doc -Prefix 'm' -Uri 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
    $sis = $doc.SelectNodes('//m:si', $nsmgr)
    if ($null -eq $sis) { return ,$list.ToArray() }
    foreach ($si in $sis) {
        $sb = New-Object System.Text.StringBuilder
        $ts = $si.SelectNodes('.//m:t', $nsmgr)
        if ($null -ne $ts) {
            foreach ($t in $ts) { [void]$sb.Append($t.InnerText) }
        }
        [void]$list.Add($sb.ToString())
    }
    return ,$list.ToArray()
}

function Get-AgentXlsxExtract {
    param([string]$PathText, [int]$MaxChars = 0)
    if ($MaxChars -le 0) { $MaxChars = Get-AgentExtractMaxChars }
    $result = [ordered]@{
        ok        = $false
        kind      = 'xlsx'
        path      = $PathText
        text      = $null
        truncated = $false
        reason    = $null
        sheets    = @()
    }
    $ext = [System.IO.Path]::GetExtension($PathText)
    if ([string]::Equals($ext, '.xls', [System.StringComparison]::OrdinalIgnoreCase)) {
        $result['reason'] = 'Legacy .xls is not supported; recorded as a gap'
        return $result
    }
    Initialize-AgentCompression
    try {
        $fs = Open-AgentReadOnlyFile -PathText $PathText
        try {
            $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Read, $true)
            try {
                foreach ($e in $zip.Entries) {
                    $n = ([string]$e.FullName).Replace('\', '/')
                    if ($n -match '(?i)EncryptionInfo|EncryptedPackage') {
                        $result['reason'] = 'Encrypted or protected workbook; cannot unpack it read-only'
                        return $result
                    }
                }
                $wbXml = Get-AgentZipEntryText -Archive $zip -Name 'xl/workbook.xml'
                if ($null -eq $wbXml) {
                    $result['reason'] = 'Missing xl/workbook.xml; this may not be a valid .xlsx'
                    return $result
                }
                $shared = @()
                $sstXml = Get-AgentZipEntryText -Archive $zip -Name 'xl/sharedStrings.xml'
                if ($null -ne $sstXml) { $shared = @(Get-AgentXlsxSharedStrings -Xml $sstXml) }

                $ridToTarget = @{}
                $relsXml = Get-AgentZipEntryText -Archive $zip -Name 'xl/_rels/workbook.xml.rels'
                if ($null -ne $relsXml) {
                    $rdoc = New-Object System.Xml.XmlDocument
                    $rdoc.XmlResolver = $null
                    $rdoc.LoadXml($relsXml)
                    $rn = New-Object System.Xml.XmlNamespaceManager($rdoc.NameTable)
                    $rn.AddNamespace('r', 'http://schemas.openxmlformats.org/package/2006/relationships')
                    $rels = $rdoc.SelectNodes('//r:Relationship', $rn)
                    if ($null -eq $rels) { $rels = $rdoc.DocumentElement.ChildNodes }
                    foreach ($rel in $rels) {
                        if ($null -eq $rel.Attributes) { continue }
                        $idAttr = $rel.Attributes['Id']
                        $tgAttr = $rel.Attributes['Target']
                        if ($null -eq $idAttr -or $null -eq $tgAttr) { continue }
                        $tg = [string]$tgAttr.Value
                        $tg = $tg.Replace('\', '/')
                        if ($tg.StartsWith('/')) { $tg = $tg.TrimStart('/') }
                        elseif (-not $tg.StartsWith('xl/')) { $tg = ('xl/{0}' -f $tg.TrimStart('/')) }
                        $ridToTarget[[string]$idAttr.Value] = $tg
                    }
                }

                $wbDoc = New-Object System.Xml.XmlDocument
                $wbDoc.XmlResolver = $null
                $wbDoc.LoadXml($wbXml)
                $wn = New-Object System.Xml.XmlNamespaceManager($wbDoc.NameTable)
                $wn.AddNamespace('m', 'http://schemas.openxmlformats.org/spreadsheetml/2006/main')
                $wn.AddNamespace('r', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships')
                $sheetNodes = $wbDoc.SelectNodes('//m:sheet', $wn)
                $sheetInfos = New-Object System.Collections.Generic.List[object]
                if ($null -ne $sheetNodes) {
                    foreach ($sh in $sheetNodes) {
                        $name = [string]$sh.GetAttribute('name')
                        $rid = [string]$sh.GetAttribute('id', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships')
                        if ([string]::IsNullOrWhiteSpace($rid)) { $rid = [string]$sh.GetAttribute('r:id') }
                        $target = $null
                        if (-not [string]::IsNullOrWhiteSpace($rid) -and $ridToTarget.ContainsKey($rid)) {
                            $target = $ridToTarget[$rid]
                        }
                        [void]$sheetInfos.Add([ordered]@{ name = $name; rid = $rid; target = $target })
                    }
                }
                if ($sheetInfos.Count -eq 0) {
                    [void]$sheetInfos.Add([ordered]@{ name = 'Sheet1'; rid = ''; target = 'xl/worksheets/sheet1.xml' })
                }

                $allSheets = New-Object System.Collections.Generic.List[object]
                $textLines = New-Object System.Collections.Generic.List[string]
                foreach ($info in $sheetInfos) {
                    $target = [string](Get-AgentProperty -Object $info -Name 'target' -Default '')
                    $sname = [string](Get-AgentProperty -Object $info -Name 'name' -Default 'Sheet')
                    if ([string]::IsNullOrWhiteSpace($target)) { continue }
                    $sxml = $null
                    try { $sxml = Get-AgentZipEntryText -Archive $zip -Name $target } catch { $sxml = $null }
                    if ($null -eq $sxml) { continue }
                    $sdoc = New-Object System.Xml.XmlDocument
                    $sdoc.XmlResolver = $null
                    $sdoc.LoadXml($sxml)
                    $sn = New-Object System.Xml.XmlNamespaceManager($sdoc.NameTable)
                    $sn.AddNamespace('m', 'http://schemas.openxmlformats.org/spreadsheetml/2006/main')
                    $cells = $sdoc.SelectNodes('//m:c', $sn)
                    $cellList = New-Object System.Collections.Generic.List[object]
                    if ($null -ne $cells) {
                        foreach ($c in $cells) {
                            $addr = [string]$c.GetAttribute('r')
                            $t = [string]$c.GetAttribute('t')
                            $fNode = $c.SelectSingleNode('m:f', $sn)
                            $vNode = $c.SelectSingleNode('m:v', $sn)
                            $isNode = $c.SelectSingleNode('m:is', $sn)
                            $formula = $null
                            if ($null -ne $fNode) { $formula = $fNode.InnerText }
                            $rawV = $null
                            if ($null -ne $vNode) { $rawV = $vNode.InnerText }
                            $display = $null
                            if ($t -eq 's') {
                                $idx = 0
                                if ([int]::TryParse($rawV, [ref]$idx) -and $idx -ge 0 -and $idx -lt $shared.Count) {
                                    $display = $shared[$idx]
                                } else {
                                    $display = $null
                                }
                            } elseif ($t -eq 'inlineStr') {
                                if ($null -ne $isNode) { $display = $isNode.InnerText }
                            } elseif ($t -eq 'b') {
                                $display = $rawV
                            } elseif ($t -eq 'e') {
                                $display = $rawV
                            } elseif ($t -eq 'str') {
                                $display = $rawV
                            } else {
                                $display = $rawV
                            }
                            $cellObj = [ordered]@{
                                address      = $addr
                                value        = $display
                                formula      = $formula
                                cached_value = $(if ($null -ne $formula) { $rawV } else { $null })
                                type         = $t
                            }
                            [void]$cellList.Add($cellObj)
                            $line = $addr
                            if (-not [string]::IsNullOrWhiteSpace($sname)) { $line = ('{0}!{1}' -f $sname, $addr) }
                            if ($null -ne $formula) {
                                $line = ('{0} formula={1} cached={2}' -f $line, $formula, $rawV)
                            } else {
                                $line = ('{0}={1}' -f $line, $display)
                            }
                            [void]$textLines.Add($line)
                        }
                    }
                    [void]$allSheets.Add([ordered]@{ name = $sname; path = $target; cells = $cellList.ToArray() })
                }
                $text = [string]::Join("`n", $textLines.ToArray())
                if ($MaxChars -gt 0 -and $text.Length -gt $MaxChars) {
                    $text = $text.Substring(0, $MaxChars)
                    $result['truncated'] = $true
                }
                $result['text'] = $text
                $result['sheets'] = $allSheets.ToArray()
                $result['ok'] = $true
            } finally { $zip.Dispose() }
        } finally { $fs.Dispose() }
    } catch {
        $result['reason'] = $_.Exception.Message
    }
    return $result
}

function Read-AgentFilePrefixBytes {
    param([string]$PathText, [int]$Count)
    $fs = Open-AgentReadOnlyFile -PathText $PathText
    try {
        $buf = New-Object byte[] $Count
        $n = $fs.Read($buf, 0, $Count)
        if ($n -lt $Count) {
            $out = New-Object byte[] $n
            [Array]::Copy($buf, $out, $n)
            return $out
        }
        return $buf
    } finally { $fs.Dispose() }
}

function Get-AgentUInt16BE {
    param([byte[]]$Bytes, [int]$Offset)
    return (($Bytes[$Offset] * 256) + $Bytes[$Offset + 1])
}
function Get-AgentUInt16LE {
    param([byte[]]$Bytes, [int]$Offset)
    return ($Bytes[$Offset] + (256 * $Bytes[$Offset + 1]))
}
function Get-AgentUInt32BE {
    param([byte[]]$Bytes, [int]$Offset)
    return ([int64]$Bytes[$Offset] * 16777216 + [int64]$Bytes[$Offset+1] * 65536 + [int64]$Bytes[$Offset+2] * 256 + [int64]$Bytes[$Offset+3])
}
function Get-AgentInt32LE {
    param([byte[]]$Bytes, [int]$Offset)
    return [BitConverter]::ToInt32($Bytes, $Offset)
}

function Get-AgentImageHeaderInfo {
    param([byte[]]$Bytes, [string]$FileName)
    $info = [ordered]@{ format = $null; width = $null; height = $null; reason = $null }
    if ($null -eq $Bytes -or $Bytes.Length -lt 4) {
        $info['reason'] = 'File is too short to identify the image format'
        return $info
    }
    $ext = ''
    if (-not [string]::IsNullOrWhiteSpace($FileName)) {
        $ext = [System.IO.Path]::GetExtension($FileName).ToLowerInvariant()
    }

    # PNG
    if ($Bytes.Length -ge 24 -and $Bytes[0] -eq 0x89 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x4E -and $Bytes[3] -eq 0x47) {
        $info['format'] = 'png'
        $info['width'] = [int](Get-AgentUInt32BE -Bytes $Bytes -Offset 16)
        $info['height'] = [int](Get-AgentUInt32BE -Bytes $Bytes -Offset 20)
        return $info
    }
    # GIF
    if ($Bytes.Length -ge 10 -and $Bytes[0] -eq 0x47 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46) {
        $info['format'] = 'gif'
        $info['width'] = [int](Get-AgentUInt16LE -Bytes $Bytes -Offset 6)
        $info['height'] = [int](Get-AgentUInt16LE -Bytes $Bytes -Offset 8)
        $info['reason'] = 'GIF: only the header dimensions are parsed, and frame contents are not decoded. If it is animated, only the overall width and height are recorded.'
        return $info
    }
    # BMP
    if ($Bytes.Length -ge 26 -and $Bytes[0] -eq 0x42 -and $Bytes[1] -eq 0x4D) {
        $info['format'] = 'bmp'
        $w = Get-AgentInt32LE -Bytes $Bytes -Offset 18
        $h = Get-AgentInt32LE -Bytes $Bytes -Offset 22
        $info['width'] = [math]::Abs($w)
        $info['height'] = [math]::Abs($h)
        return $info
    }
    # JPEG
    if ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xD8) {
        $info['format'] = 'jpeg'
        $i = 2
        $n = $Bytes.Length
        while (($i + 8) -lt $n) {
            if ($Bytes[$i] -ne 0xFF) { $i++; continue }
            $marker = $Bytes[$i + 1]
            $i += 2
            if ($marker -eq 0xD8 -or $marker -eq 0xD9 -or ($marker -ge 0xD0 -and $marker -le 0xD7)) { continue }
            if (($i + 1) -ge $n) { break }
            $seglen = Get-AgentUInt16BE -Bytes $Bytes -Offset $i
            if ($marker -eq 0xC0 -or $marker -eq 0xC1 -or $marker -eq 0xC2 -or $marker -eq 0xC3) {
                if (($i + 6) -lt $n) {
                    $info['height'] = [int](Get-AgentUInt16BE -Bytes $Bytes -Offset ($i + 3))
                    $info['width'] = [int](Get-AgentUInt16BE -Bytes $Bytes -Offset ($i + 5))
                }
                return $info
            }
            if ($seglen -lt 2) { break }
            $i += $seglen
        }
        $info['reason'] = 'No SOF was found in the JPEG header; dimensions are unknown'
        return $info
    }
    # WebP
    if ($Bytes.Length -ge 16 -and $Bytes[0] -eq 0x52 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46 -and $Bytes[3] -eq 0x46 -and
        $Bytes[8] -eq 0x57 -and $Bytes[9] -eq 0x45 -and $Bytes[10] -eq 0x42 -and $Bytes[11] -eq 0x50) {
        $info['format'] = 'webp'
        $tag = [System.Text.Encoding]::ASCII.GetString($Bytes, 12, 4)
        if ($tag -eq 'VP8X' -and $Bytes.Length -ge 30) {
            $cw = $Bytes[24] + (256 * $Bytes[25]) + (65536 * $Bytes[26])
            $ch = $Bytes[27] + (256 * $Bytes[28]) + (65536 * $Bytes[29])
            $info['width'] = $cw + 1
            $info['height'] = $ch + 1
            return $info
        }
        if ($tag -eq 'VP8 ' -and $Bytes.Length -ge 30) {
            # lossy: 10-byte payload header after chunk size; start code 0x9d 0x01 0x2a then 14-bit width/height
            $off = 20
            if (($off + 9) -lt $Bytes.Length -and $Bytes[$off + 3] -eq 0x9D -and $Bytes[$off + 4] -eq 0x01 -and $Bytes[$off + 5] -eq 0x2A) {
                $info['width'] = (Get-AgentUInt16LE -Bytes $Bytes -Offset ($off + 6)) -band 0x3FFF
                $info['height'] = (Get-AgentUInt16LE -Bytes $Bytes -Offset ($off + 8)) -band 0x3FFF
                return $info
            }
        }
        if ($tag -eq 'VP8L' -and $Bytes.Length -ge 25) {
            $off = 21
            if ($Bytes.Length -gt ($off + 3) -and $Bytes[$off] -eq 0x2F) {
                $b0 = $Bytes[$off + 1]; $b1 = $Bytes[$off + 2]; $b2 = $Bytes[$off + 3]; $b3 = $Bytes[$off + 4]
                $info['width'] = 1 + ((($b1 -band 0x3F) -shl 8) -bor $b0)
                $info['height'] = 1 + ((($b3 -band 0x0F) -shl 10) -bor ($b2 -shl 2) -bor (($b1 -band 0xC0) -shr 6))
                return $info
            }
        }
        $info['reason'] = 'Recognized as WebP, but dimensions could not be parsed from this variant'
        return $info
    }

    if ($ext -eq '.png' -or $ext -eq '.jpg' -or $ext -eq '.jpeg' -or $ext -eq '.gif' -or $ext -eq '.bmp' -or $ext -eq '.webp') {
        $info['reason'] = 'The extension looks like an image, but the file header was not recognized; dimensions are unknown'
    } else {
        $info['reason'] = 'Unrecognized image format'
    }
    return $info
}

function Get-AgentImageMetadata {
    param([string]$PathText)
    $info = New-Object System.IO.FileInfo $PathText
    $max = Get-AgentImageMaxBytes
    $result = [ordered]@{
        ok                   = $true
        kind                 = 'image'
        path                 = $PathText
        size                 = [int64]$info.Length
        format               = $null
        width                = $null
        height               = $null
        analysis             = 'not analyzed'
        ocr                  = $false
        ocr_available        = $false
        reason               = 'Local OCR is not configured. Only metadata is recorded. DeepSeek and any cloud vision API are not called.'
        exif_orientation     = $null
        orientation_applied  = $false
    }
    if ($info.Length -gt $max) {
        $result['ok'] = $false
        $result['reason'] = 'Over the image byte limit; dimensions were not parsed'
        return $result
    }
    try {
        $prefixLen = 131072
        if ($info.Length -lt $prefixLen) { $prefixLen = [int]$info.Length }
        $bytes = Read-AgentFilePrefixBytes -PathText $PathText -Count $prefixLen
        $hdr = Get-AgentImageHeaderInfo -Bytes $bytes -FileName $PathText
        $result['format'] = $hdr.format
        $result['width'] = $hdr.width
        $result['height'] = $hdr.height
        if (-not [string]::IsNullOrWhiteSpace([string]$hdr.reason)) {
            $result['reason'] = (([string]$result['reason']) + '; ' + [string]$hdr.reason)
        }
        if ($null -eq $result['format']) { $result['ok'] = $false }
    } catch {
        $result['ok'] = $false
        $result['reason'] = $_.Exception.Message
    }
    return $result
}


function Initialize-AgentIFilter {
    if ($script:AgentIFilterInit) { return [bool]$script:AgentIFilterReady }
    $script:AgentIFilterInit = $true
    $script:AgentIFilterReady = $false
    $script:AgentIFilterAddTypeError = $null
    $already = $false
    try { if ($null -ne [AgentExtract.FilterText]) { $already = $true } } catch { $already = $false }
    if ($already) {
        $script:AgentIFilterReady = $true
        return $true
    }
    $csPath = $null
    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        $csPath = Join-Path $PSScriptRoot 'AgentIFilter.cs'
    }
    if ([string]::IsNullOrWhiteSpace($csPath) -or -not (Test-Path -LiteralPath $csPath)) {
        $root = $script:AgentRoot
        if ([string]::IsNullOrWhiteSpace($root)) { $root = 'D:\TCortana' }
        $csPath = Join-Path $root 'lib\AgentIFilter.cs'
    }
    if (-not (Test-Path -LiteralPath $csPath)) {
        $script:AgentIFilterAddTypeError = 'Missing lib\AgentIFilter.cs'
        return $false
    }
    try {
        Add-Type -Path $csPath -ErrorAction Stop
        $script:AgentIFilterReady = $true
    } catch {
        $msg = [string]$_.Exception.Message
        # The middle alternative is the localized "already exists" message.
        if ($msg -match 'already exists|已存在|duplicate') {
            $script:AgentIFilterReady = $true
        } else {
            $script:AgentIFilterAddTypeError = $msg
        }
    }
    return [bool]$script:AgentIFilterReady
}

function Get-AgentIFilterExtract {
    param([string]$PathText, [int]$MaxChars = 0, [string]$Kind = 'ifilter')
    if ($MaxChars -le 0) { $MaxChars = Get-AgentExtractMaxChars }
    $result = [ordered]@{
        ok        = $false
        kind      = $Kind
        path      = $PathText
        text      = $null
        truncated = $false
        reason    = $null
    }
    if (-not (Initialize-AgentIFilter)) {
        $why = [string]$script:AgentIFilterAddTypeError
        if ([string]::IsNullOrWhiteSpace($why)) { $why = 'Could not initialize IFilter' }
        $result['reason'] = $why
        return $result
    }
    try {
        $text = [AgentExtract.FilterText]::Extract($PathText, $MaxChars)
        $err = [string][AgentExtract.FilterText]::LastError
        $trunc = $false
        try { $trunc = [bool][AgentExtract.FilterText]::LastTruncated } catch { $trunc = $false }
        if ($null -eq $text) {
            if ([string]::IsNullOrWhiteSpace($err)) { $err = 'Could not extract text' }
            $result['reason'] = $err
            return $result
        }
        if ($MaxChars -gt 0 -and $text.Length -gt $MaxChars) {
            $text = $text.Substring(0, $MaxChars)
            $trunc = $true
        }
        $result['truncated'] = $trunc
        if ([string]::IsNullOrWhiteSpace($text)) {
            if ([string]::Equals($Kind, 'pdf', [System.StringComparison]::OrdinalIgnoreCase)) {
                $result['reason'] = 'Could not extract text from the PDF (it may be a scan, an image-only PDF, or a file that cannot be parsed)'
            } else {
                $result['reason'] = 'Could not extract text (the file may have no searchable text layer)'
            }
            $result['text'] = $text
            return $result
        }
        $result['text'] = $text
        $result['ok'] = $true
    } catch {
        $result['reason'] = $_.Exception.Message
    }
    return $result
}

function Get-AgentPdfExtract {
    param([string]$PathText, [int]$MaxChars = 0)
    return (Get-AgentIFilterExtract -PathText $PathText -MaxChars $MaxChars -Kind 'pdf')
}

function Get-AgentDocExtract {
    param([string]$PathText, [int]$MaxChars = 0)
    return (Get-AgentIFilterExtract -PathText $PathText -MaxChars $MaxChars -Kind 'doc')
}
function Get-AgentLocalFileExtract {
    param([string]$PathText)
    $ext = [System.IO.Path]::GetExtension($PathText)
    if ([string]::Equals($ext, '.txt', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Get-AgentTxtExtract -PathText $PathText)
    }
    if ([string]::Equals($ext, '.docx', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Get-AgentDocxExtract -PathText $PathText)
    }
    if ([string]::Equals($ext, '.xlsx', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Get-AgentXlsxExtract -PathText $PathText)
    }
    if ([string]::Equals($ext, '.pdf', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Get-AgentPdfExtract -PathText $PathText)
    }
    if ([string]::Equals($ext, '.doc', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Get-AgentDocExtract -PathText $PathText)
    }
    if ([string]::Equals($ext, '.xls', [System.StringComparison]::OrdinalIgnoreCase)) {
        return [ordered]@{ ok = $false; kind = 'xls'; path = $PathText; text = $null; reason = 'Legacy .xls is not supported; recorded as a gap' }
    }
    if (Test-AgentExtensionInList -PathText $PathText -Extensions (Get-AgentSupportedImageExtensions)) {
        return (Get-AgentImageMetadata -PathText $PathText)
    }
    return [ordered]@{ ok = $false; kind = 'other'; path = $PathText; text = $null; reason = 'Unsupported extension; skipped' }
}

