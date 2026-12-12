# ToolLog.ps1 - errors of the tool itself are written to a small log, and a self-check tells what works on this device.
# The log never contains passwords or keys, and names of the device, the user and the company are masked.

$script:ToolLogMax = 512KB
$script:ToolLogFile = ''

function Get-ToolLogFile {
    # Logs\IntuneAppWatch-errors.log in the tool folder, or in the profile when the tool folder is write-protected.
    # Only -Create makes the folder, so reading never leaves an empty Logs folder behind.
    param([switch]$Create)
    if ($script:ToolLogFile) { return $script:ToolLogFile }
    if (-not $Create) {
        foreach ($base in (Split-Path $PSScriptRoot -Parent), (Join-Path $env:LOCALAPPDATA 'IntuneAppWatch')) {
            $f = Join-Path $base 'Logs\IntuneAppWatch-errors.log'; if (Test-Path -LiteralPath $f) { return $f }
        }
        return $null
    }
    $dir = $null
    try { $dir = Get-WritableFolder 'Logs' } catch { $dir = $env:TEMP }
    $script:ToolLogFile = Join-Path $dir 'IntuneAppWatch-errors.log'
    return $script:ToolLogFile
}

function Write-ToolError {
    # One line per error: time, where it happened and the message. Never throws, because it is called from catch blocks.
    param([string]$Where, $Problem)
    try {
        $msg = if ($Problem -is [Management.Automation.ErrorRecord]) { "$($Problem.Exception.GetBaseException().Message) (line $($Problem.InvocationInfo.ScriptLineNumber) of $([IO.Path]::GetFileName($Problem.InvocationInfo.ScriptName)))" }
        elseif ($Problem -is [Exception]) { $Problem.GetBaseException().Message } else { "$Problem" }
        $words = if ($script:DbWords) { $script:DbWords } else { Get-RedactionList @() '' }
        $line = "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  $Where  $((Protect-Text ($msg -replace '\s+', ' ') $words -KeepId).Trim())"
        if ($line.Length -gt 1200) { $line = $line.Substring(0, 1200) + '...' }
        $f = Get-ToolLogFile -Create
        # Limited in size: the old part is kept once as .old.log.
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt $script:ToolLogMax) { Move-Item -LiteralPath $f -Destination ($f -replace '\.log$', '.old.log') -Force }
        [IO.File]::AppendAllText($f, "$line`r`n", (New-Object Text.UTF8Encoding $false))
    } catch { Write-Verbose 'The error log cannot be written.' }
}

function New-NotChecked {
    # A source that failed: shown as "not checked" with the reason, never as "nothing found".
    param([string]$Area, [string]$Reason)
    [pscustomobject]@{ Area = $Area; Reason = $Reason }
}

function Invoke-Source {
    # Runs one source of evidence. When it fails, the rest of the analysis goes on: the failure is noted and written to the error log.
    param($Analysis, [string]$Area, [scriptblock]$Work, $Default = $null)
    try { return (& $Work) }
    catch {
        $why = $_.Exception.GetBaseException().Message
        if ($Analysis -and $Analysis.PSObject.Properties['NotChecked']) { $Analysis.NotChecked += New-NotChecked $Area $why }
        Write-ToolError "Analysis: $Area" $_
        return $Default
    }
}

function Get-SelfCheck {
    # Short check of everything the tool needs. Returns one line per part: Ok, Warn or Bad, and what to do.
    param([string]$LogPath, [string]$Folder, [switch]$NoInternet)
    $out = [System.Collections.Generic.List[object]]::new()
    $add = { param($part, $state, $text, $todo = '') $out.Add([pscustomobject]@{ Part = $part; State = $state; Text = $text; Todo = $todo }) }
    # Intune logs
    if (-not (Test-Path -LiteralPath $LogPath)) { & $add 'Intune logs' 'Bad' "Folder not found: $LogPath" 'Is the Intune Management Extension installed? Sync the device in the Company Portal.' }
    else {
        $f = Join-Path $LogPath 'AppWorkload.log'; $ok = $false
        try { $s = [IO.File]::Open($f, 'Open', 'Read', 'ReadWrite, Delete'); $s.Dispose(); $ok = $true } catch { $ok = $false }
        if ($ok) { & $add 'Intune logs' 'Ok' "Readable: $LogPath" } else { & $add 'Intune logs' $(if (Test-Path -LiteralPath $f) { 'Bad' } else { 'Warn' }) $(if (Test-Path -LiteralPath $f) { 'AppWorkload.log is not readable.' } else { 'AppWorkload.log does not exist yet. Intune writes it after the first app check-in.' }) 'Start the tool as administrator, or wait for the next sync.' }
    }
    # Administrator rights
    if (Test-Admin) { & $add 'Administrator' 'Ok' 'The tool runs as administrator.' } else { & $add 'Administrator' 'Warn' 'Not administrator. Some event logs and the Intune registry keys cannot be read.' 'Start-IntuneAppWatch.cmd starts the tool as administrator.' }
    # Event logs
    $bad = @(); $none = @(); $seen = @()
    foreach ($e in $script:EventSources) {
        if ($seen -contains $e.Log) { continue }; $seen += $e.Log
        try { [void](Get-WinEvent -LogName $e.Log -MaxEvents 1 -ErrorAction Stop) }
        catch { $k = Get-EventProblemKind $_; if ($k -eq 'Missing') { $none += $e.Label } elseif ($k -eq 'Unreadable') { $bad += $e.Label } }
    }
    $bad = @($bad | Select-Object -Unique); $none = @($none | Select-Object -Unique)
    $more = if ($none.Count) { " Not on this device: $($none -join ', ')." } else { '' }
    if ($bad.Count) { & $add 'Event logs' 'Warn' "Not readable: $($bad -join ', ').$more" 'Start the tool as administrator.' } else { & $add 'Event logs' 'Ok' "The event logs are readable.$more" }
    # Internet for the article search
    if ($NoInternet) { & $add 'Internet' 'Warn' 'Not tested (-NoWeb).' }
    else {
        try {
            $c = Get-HttpClient 6; $r = $c.GetAsync('https://learn.microsoft.com/api/search?search=intune&locale=en-us&$top=1').Result; $c.Dispose()
            if ($r.IsSuccessStatusCode) { & $add 'Internet' 'Ok' 'Microsoft Learn answers. The article search works.' } else { & $add 'Internet' 'Warn' "Microsoft Learn answered with status $([int]$r.StatusCode)." 'Check the proxy.' }
        } catch { & $add 'Internet' 'Warn' "No connection to Microsoft Learn: $($_.Exception.GetBaseException().Message)" 'The tool works without internet, but finds no articles. Check the proxy.' }
    }
    # AI
    try {
        $cop = Get-CopilotSetting; $local = Get-LocalAiState
        $txt = @("Local AI: $($local.Text)", "Copilot: $(if ($cop.On) { 'signed in' } else { 'not signed in' })") -join '. '
        if ($local.Ready -or $cop.On) { & $add 'AI' 'Ok' $txt } else { & $add 'AI' 'Warn' $txt 'Optional. Menu ... > AI help sets up the free local AI.' }
    } catch { & $add 'AI' 'Warn' "Not checked: $($_.Exception.GetBaseException().Message)" }
    # Database
    if ($script:DbPath -and (Test-Path -LiteralPath $script:DbPath)) {
        try { $n = @(Invoke-Db { param($sql) & $sql 'SELECT COUNT(*) AS N FROM App' })[0].N; & $add 'Database' 'Ok' "$n apps in $script:DbPath" } catch { & $add 'Database' 'Bad' "Not readable: $($_.Exception.GetBaseException().Message)" 'Close other copies of the tool and try again.' }
    } else { & $add 'Database' 'Warn' 'Not open. Results are not saved.' 'Check that the tool folder can be written, or start without -NoDatabase.' }
    # Signature of the scripts
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -Recurse -File)
        $bads = @($files | Where-Object { (Get-AuthenticodeSignature -LiteralPath $_.FullName).Status -in 'NotSigned', 'HashMismatch', 'NotTrusted' -and -not (Test-SignedLikeTool $_.FullName) } | ForEach-Object { $_.Name })
        if ($bads.Count) { & $add 'Signature' 'Bad' "Changed or not signed: $(($bads | Select-Object -First 5) -join ', ')" 'Copy the tool again, then run Setup-IntuneAppWatch.cmd.' } else { & $add 'Signature' 'Ok' "$($files.Count) scripts are signed and unchanged." }
    } catch { & $add 'Signature' 'Warn' "Not checked: $($_.Exception.GetBaseException().Message)" }
    # The error log of the tool
    $log = Get-ToolLogFile
    if ($log -and (Test-Path -LiteralPath $log)) { $n = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue).Count; & $add 'Tool errors' $(if ($n) { 'Warn' } else { 'Ok' }) "$n lines in $log" $(if ($n) { 'Download logs adds this file. Send it with your feedback.' }) } else { & $add 'Tool errors' 'Ok' 'No errors of the tool so far.' }
    return $out.ToArray()
}

function Get-EventProblemKind {
    # "No events" is an answer, "log does not exist" is not the same as "not readable".
    param($ErrorRecord)
    $id = "$($ErrorRecord.FullyQualifiedErrorId)"; $ex = $ErrorRecord.Exception.GetBaseException()
    if ($id -match 'NoMatching(Events|Providers)Found') { return 'Empty' }
    if ($ex -is [Diagnostics.Eventing.Reader.EventLogNotFoundException] -or $id -match 'NoMatchingLogsFound') { return 'Missing' }
    return 'Unreadable'
}

function Test-SignedLikeTool {
    # Self-signed scripts are "not trusted" until Setup-IntuneAppWatch.cmd trusts the certificate. Unchanged is what counts here.
    param([string]$Path)
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    return ($s.Status -eq 'UnknownError' -or ($s.Status -eq 'NotTrusted' -and $s.SignerCertificate -and $s.SignerCertificate.Subject -like '*Intune App Watch*'))
}

function Write-SelfCheck {
    # The self-check in the console.
    param([object[]]$List)
    Write-Host ''; Write-Host '  SELF-CHECK' -ForegroundColor Cyan
    foreach ($x in $List) {
        $c = switch ($x.State) { 'Ok' { 'Green' } 'Warn' { 'Yellow' } default { 'Red' } }
        Write-Host ("  {0,-14} " -f $x.Part) -NoNewline -ForegroundColor $c; Write-Wrapped $x.Text '' '' 'White'
        if ($x.Todo) { Write-Wrapped $x.Todo '                 ' '' 'DarkGray' }
    }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDXQ/KLZhbCdxHC
# R5UBlXZ6skvaQT+qLE9g5Fz8D2k2g6CCBBEwggQNMIICdaADAgECAgkAzciEtX5Q
# eekwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMTE4MTU1MFoXDTMxMTIxMjE4MTU1MFowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAqkgfRIbOam2IkDj3V8ZdS0dt8fFoJH88
# 30ahNvgMrce0VeqyOnEXdZwo/yoQ27kF7xSeLhazevFXqGPHuFDs7nm4gw7IHwkP
# tZQ/osBE8L6MKOpslqyE51+IZ98PIGQa9tXplS7foy1vrt1k3KBRPneWevpSOElK
# ywHbMxFRKGnmbq9PkozAmDknBxREhuJlIsnBvUlNNZM0ne+ITL9jvgCkFWcygs2F
# edate1QgIS2UICXyYdXmftZC1kB58ceSIEf2YbEMNDOUQcU6y2kDawPZUxJHDjfx
# pUKw/5lIn5GDpOewMtL20BmDtJB1CTqfPUWQGpyg5p9sGIlE/44lQTTbyJZj81wy
# QljqsNLBydtpAjonKSBd3u6yWuJx/kYJLgXiehSWs48wAtNKwZCzX4+ch0Q8XRR9
# 79sxuqa7dYFtxDM8FqLg2Mm9y3a2+blhLTMG6vCRngkl1ncCT9JaVXc7x6j85D8n
# Z3fHDqnpTM+GAhXL0+s+YdKc0jTaxZj1AgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQCiFOtE9+phlaEivnsVfOilFnW8lN5Dgx+50jRCrNW77s4+7qFZ
# XEIYrvKgblkLstHMOttRLT1pTXY4pvPP8XEOwBnX5pQqrxXLD8S4hIVMDCKgq/1W
# 67EUHiRrATyLn8kXq5lzeUYKqN5HIAa/12McxqccNbMY5DpoT0FSOV9bOL1RnXDx
# 9GuGgNzeJAL//uRjVZxUFPoasBMYHNLX8ucaGekiAegKM9CUnfln3KiLz64p3vjG
# 4CKbpjvLtMV9lPebQE42IcVXDcQaKnIoN3S9eiEkHdbqLMRYT16Y3dywF32DkwJP
# tHyoUJ5LfJ6TXVdNZT4wvgttFQ9dhZTewithr8QqLNbjWTjxRB97W+zBJpAzY/Zz
# O6MwfIOCmq1K3WnBg65/sj6zdt614vU0ur/Pom67w5tPFzgYJvEYNxVx91u0jzHH
# HCWfw/nRJaSm9a6VSs70x5O6amih7zQ4nXO5Iojb0M+pfJGrGHfkWG6IDTl9e4P/
# RZNJms3tr5A1bMYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAM3IhLV+UHnpMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEILQ3ZMpEQTJwQYEA8sOiSJDW5Fp4EvIf+jikrslMyAq0MA0GCSqGSIb3DQEB
# AQUABIIBgJ8YzdDYlIIdyZpx6jnRkHH0sYO7CdN0P1gBMWYjlTrKM3DXQ86KLzej
# 71u/KCyspePanFdrp3aFCwV4X61AzCJPfRe79f9oM6tDf3vermwblXpaOxBTeB+1
# rrUWm+zxZnDWlvtO7P5BiQh36YkumVXWBhtlcV1qzOUugUKowbIIwb7fb0X6B08D
# 46mDrT6dliyYcNIVUKzda+9kIxGeze5oMwxgFSSc5vxPCszM8eTMYB+HsKr5oaq1
# SzsWtwdDwj9w/i072GamdGYVOM6jIIXnFPkD7jaG+A3ORYLjgFiVccSj7o2FD5JW
# 9YV4WuqGxIJqtvNwWxHdRcKonc7A/Ky5B1GQZaKdIvsk0Xj08xkwkfKCvV6SjVUW
# awbb2YhKfa128X090EOzPlzlv+FMs5+XMzIqQEilXbKfbL7BIm0IprJd6x8U75wP
# qGGSiSQhckORO5UnhNq4VqNHib5j7IQaiOKz9XoCDFtHqs7sB9tK2QnvSw701nWG
# QwGBenbqUw==
# SIG # End signature block
