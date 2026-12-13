# ConfigMgr.ps1 - apps that Configuration Manager installs. On co-managed devices the Company Portal shows them next to the Intune apps,
# but the Intune logs know nothing about them. The installation is in AppEnforce.log. Every app becomes a normal app of the session, so list, result, changes and report work the same.

$script:CmLogPath = Join-Path $env:windir 'CCM\Logs'
$script:CmStartRx = New-Object System.Text.RegularExpressions.Regex ('\+\+\+ Starting (?<a>\w+) enforcement for App DT "(?<n>.*?)" ApplicationDeliveryType - [^,]*_(?<id>[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}),', 'Singleline, Compiled')

# Who installs this app? The word for all texts.
function Get-AppSource { param($Policy) if ($Policy -and $Policy.Source) { "$($Policy.Source)" } else { 'Intune' } }
function Get-IntentText { param($Policy) if ($Policy -and $Policy.Source) { "$($Policy.Source)" } else { $script:IntentNames[[int]$Policy.Intent] } }

function Open-CmLog {
    # Prepares the reader and reads the last days, also from the older parts of the log.
    param($Session, [int]$Days)
    $dir = if ($Session.Live) { $script:CmLogPath } else { $Session.Path }; $from = if ($Session.Live) { (Get-Date).Date.AddDays(-$Days) } else { [datetime]::MinValue }
    $Session.Cm = [pscustomobject]@{ Reader = (New-LogReader (Join-Path $dir 'AppEnforce.log')); From = $from; Open = @{}; Skip = @{}; Folder = $dir }
    $old = @(Get-ChildItem -LiteralPath $dir -Filter 'AppEnforce*' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^AppEnforce(-\d{8}-\d{6}\.log|\.lo_)$' -and $_.LastWriteTime -ge $from } | Sort-Object LastWriteTime)
    foreach ($f in $old) { [void](Read-CmText $Session (Read-SharedText $f.FullName)) }
    [void](Update-CmSession $Session)
}

function Update-CmSession {
    # Reads new lines. Returns the IDs of the apps they belong to.
    param($Session)
    if (-not $Session.Cm) { return }
    $text = Read-NewText $Session.Cm.Reader; if ($text) { return (Read-CmText $Session $text) }
}

function Read-CmText {
    # The lines of one installation have the same thread. Only the first and last one name the app.
    param($Session, [string]$Text)
    $cm = $Session.Cm; $all = $cm.Reader.Carry + $Text; $ids = @{}; $last = 0
    foreach ($m in $script:EntryRx.Matches($all)) {
        $last = $m.Index + $m.Length; $day = $m.Groups['d'].Value
        if (-not $cm.Skip.ContainsKey($day)) { $d = ConvertTo-LogTime $day '00:00:00'; $cm.Skip[$day] = -not $d -or $d -lt $cm.From }
        if ($cm.Skip[$day]) { continue }
        $msg = $m.Groups['m'].Value; if ($msg.Length -gt 60000) { continue }
        $thread = if ($m.Value -match 'thread="(\d+)"[^"]*(file="[^"]*")?>$') { $Matches[1] } else { '' }
        $s = $script:CmStartRx.Match($msg)
        if ($s.Success) {
            $id = $s.Groups['id'].Value.ToLowerInvariant(); $cm.Open[$thread] = $id
            if (-not $Session.Policies.ContainsKey($id)) {
                $Session.Policies[$id] = [pscustomobject]@{ Id = $id; Name = $s.Groups['n'].Value; Intent = 1; Source = 'Configuration Manager'; InstallCommandLine = ''; UninstallCommandLine = ''; RepairCommandLine = ''; DetectionRule = ''; SetUpFilePath = ''; InstallEx = ''; ReturnCodes = ''; FlatDependencies = $null; Named = $false }
                $Session.States[$id] = New-AppState $Session.Policies[$id]
            }
        }
        elseif (-not $cm.Open[$thread]) {
            # After a restart of the client the installation goes on in another thread.
            $g = $script:GuidRx.Matches($msg); $hit = @($g | Where-Object { $p = $Session.Policies[$_.Value]; $p -and $p.Source -and $Session.States[$_.Value.ToLowerInvariant()].Open } | Select-Object -First 1)
            if ($hit.Count) { $cm.Open[$thread] = $hit[0].Value.ToLowerInvariant() }
            elseif ($msg -match '(?:Reconnecting to - Process Id: |Waiting for process )(\d+)') { $n = $Matches[1]; $st = $Session.States.Values | Where-Object { $_.Open -and $_.Policy.Source -and $_.Open.ProcessId -eq $n } | Select-Object -First 1; if ($st) { $cm.Open[$thread] = $st.Id } }
        }
        $id = $cm.Open[$thread]; if (-not $id) { continue }
        # Install commands can contain passwords. They are hidden before anything is kept.
        $e = [pscustomobject]@{ Seq = ($Session.Seq++); Time = (ConvertTo-LogTime $day $m.Groups['t'].Value); Day = $day; Clock = $m.Groups['t'].Value; Type = [int]("0" + $m.Groups['y'].Value); Source = 'AppEnforce.log'; Message = (Hide-Secret $msg) }
        Update-CmState $Session.States[$id] $e; $Session.Active[$id] = $true; $ids[$id] = $true
        if ($e.Time -and $e.Time -gt $Session.LastTime) { $Session.LastTime = $e.Time }
        if ($msg -match 'App enforcement completed') { $cm.Open.Remove($thread) }
    }
    $rest = $all.Substring($last); $open = $rest.IndexOf('<![LOG[', [StringComparison]::Ordinal)
    $cm.Reader.Carry = if ($open -ge 0) { $rest.Substring($open) } else { '' }
    return @($ids.Keys)
}

function Update-CmState {
    # Turns one line of AppEnforce.log into facts about the app. Wording of the client 5.00.9xxx and of the Microsoft troubleshooting articles.
    param($State, $Entry)
    $m = $Entry.Message; $t = $Entry.Time; $p = $State.Policy; $a = $State.Open
    $State.LastEntry = $t; $State.Active = $t
    if ($State.Evidence.Count -gt 3000) { $State.Evidence.RemoveRange(0, 500) }; $State.Evidence.Add($Entry)
    if ($m -match '\+\+\+ Starting (\w+) enforcement') {
        $action = $Matches[1]; $State.Intent = if ($action -eq 'Uninstall') { 4 } else { 1 }; $p.Intent = $State.Intent
        $State.CycleStart = $t; $State.Detection = $null; $State.DetectionTime = $null
        $a = Start-Attempt $State $t; $a.Action = $action; $a.NoContent = $m -match 'ContentPath - ,'
        Add-Story $State $t $action "Configuration Manager started the $(switch ($action) { 'Uninstall' { 'uninstallation' } 'Repair' { 'repair' } default { 'installation' } })"
        return
    }
    if (-not $a) { return }
    $run = if ($a.Runs.Count) { $a.Runs[$a.Runs.Count - 1] } else { $null }
    switch -Regex ($m) {
        '(?s)App enforcement environment:.*?Command line:[ \t]*(.*?)\s*Allow user interaction:' {
            $c = $Matches[1]; if ($a.Action -eq 'Uninstall') { $p.UninstallCommandLine = $c } elseif ($a.Action -eq 'Repair') { $p.RepairCommandLine = $c } else { $p.InstallCommandLine = $c }
            return
        }
        'Executing Command line: .* with (user|system) context' { $a.RunAs = [int]($Matches[1] -eq 'system'); return }
        'Waiting for process (\d+) to finish\.\s+Timeout = (\d+) minutes' {
            # The client can write this line twice for the same process.
            if ($a.ProcessId -eq $Matches[1]) { return }; $a.ProcessId = $Matches[1]; $a.TimeoutMinutes = [int]$Matches[2]
            $p.InstallEx = "{`"RunAs`":$(if ($a.RunAs -eq 0) { 0 } else { 1 }),`"MaxRunTimeInMinutes`":$($a.TimeoutMinutes)}"; $State.Detection = $null
            $a.Runs.Add([pscustomobject]@{ Number = $a.Runs.Count; Start = $t; ExitCode = $null; ExitTime = $null; Mapping = $null }); Add-Story $State $t $a.Action 'Installer started'; return
        }
        'Process \d+ terminated with exitcode: (-?\d+)' {
            if (-not $run) { $run = [pscustomobject]@{ Number = 0; Start = $t; ExitCode = $null; ExitTime = $null; Mapping = $null }; $a.Runs.Add($run) }
            $run.ExitCode = [int64]$Matches[1]; $run.ExitTime = $t; return
        }
        '(Unm|M)atched exit code \(?(-?\d+)\)?(?: to an? (\w+) entry)?' {
            if (-not $run) { return }
            $code = $Matches[2]; $word = "$($Matches[3])"
            $run.Mapping = if ($Matches[1] -eq 'Unm') { 'NotMapped' } elseif ($word -match 'Hard') { 'HardReboot' } elseif ($word -match 'Soft|Reboot') { 'SoftReboot' } elseif ($word -match 'Retry') { 'Retry' } elseif ($word -match 'Success') { 'Success' } else { 'Failed' }
            if ($run.Mapping -in 'SoftReboot', 'HardReboot') { $a.RebootNeeded = $true }
            if ($run.Mapping -in 'Success', 'SoftReboot', 'HardReboot') { Add-Story $State $t 'Exit code' "Installer returned $code ($($run.Mapping))" 'Good' }
            else { Add-Story $State $t 'Exit code' "Installer returned ${code}: $((Get-ErrorInfo $code).Title)" $(if ($run.Mapping -eq 'Retry') { 'Warn' } else { 'Bad' }) }
            return
        }
        '\+\+\+ (.*not discovered|Discovered )' { $State.Detection = if ($Matches[1] -match 'not') { 'NotDetected' } else { 'Detected' }; $State.DetectionTime = $t; Set-DetectionStory $State $t; return }
        'App enforcement completed' {
            $a.End = $t; $want = if ($State.Intent -eq 4) { 'NotDetected' } else { 'Detected' }; $State.Open = $null
            if (-not $run -and $State.Detection -eq $want) { [void]$State.Attempts.Remove($a); Add-Story $State $t $a.Action 'Nothing to do, the installer was not started'; return }
            $good = $run -and $run.Mapping -in 'Success', 'SoftReboot', 'HardReboot'
            # After an exit code that is not a success there is no detection any more. The state from before must not look like a result.
            if (-not $good) { $a.Status = 'Failed'; $a.DetectionAfter = $null; $State.Detection = $null }
            elseif ($a.DetectionAfter -and $a.DetectionAfter -ne $want) { $a.Status = 'Failed'; $a.NotDetectedAfterSuccess = $true }
            else { $a.Status = 'Success' }
            return
        }
    }
    if ($Entry.Type -eq 3 -and $m -match '0x8[0-9a-fA-F]{7}') { $a.ErrorCode = $Matches[0]; Add-Story $State $t $a.Action "Problem: $((($m -split "`n")[0]).Trim())" 'Warn' }
}

function Get-CmApp {
    # All applications that the client knows. Asked once, because it takes a second or two.
    if ($null -eq $script:CmApps) { try { $script:CmApps = @(Get-CimInstance -Namespace 'root\ccm\ClientSDK' -ClassName CCM_Application -ErrorAction Stop) } catch { $script:CmApps = @() } }
    return $script:CmApps
}

function Set-CmName {
    # AppEnforce.log has the name of the deployment type. The Company Portal shows the name of the application, for example with the version.
    param($Session, $State)
    $p = $State.Policy; if (-not $Session.Live -or -not $p.Source -or $p.Named) { return }
    $p.Named = $true; $words = Get-NameToken $p.Name
    foreach ($app in @(Get-CmApp | Where-Object { $_.Name } | Sort-Object { - (Get-TokenScore $words $_.Name) } | Where-Object { (Get-TokenScore $words $_.Name) -ge 0.5 } | Select-Object -First 4)) {
        try { $full = $app | Get-CimInstance -ErrorAction Stop } catch { continue }
        if (@($full.AppDTs | Where-Object { "$($_.Id)" -like "*$($State.Id)" }).Count) { $p.Name = "$($app.Name)"; $State.Name = $p.Name; return }
    }
}

function Export-CmLog {
    # The lines of this app as logs for CMTrace. The full logs would contain the install commands of all other apps. Returns what could not be read.
    param($Session, $State, [string]$Folder, [int]$Days)
    [void](New-Item -ItemType Directory -Path $Folder -Force); $utf = New-Object Text.UTF8Encoding $true
    $line = { param($msg, $clock, $day, $name, $type) "<![LOG[$msg]LOG]!><time=`"$clock`" date=`"$day`" component=`"$name`" context=`"`" type=`"$type`" thread=`"0`" file=`"`">" }
    [IO.File]::WriteAllText((Join-Path $Folder 'AppEnforce.log'), ((@($State.Evidence | ForEach-Object { & $line $_.Message $_.Clock $_.Day 'AppEnforce' $_.Type }) -join "`r`n") + "`r`n"), $utf)
    $from = if ($Session.Live) { (Get-Date).Date.AddDays(-$Days) } else { [datetime]::MinValue }
    foreach ($n in 'AppDiscovery', 'AppIntentEval') {
        $file = Join-Path $Session.Cm.Folder "$n.log"; if (-not (Test-Path -LiteralPath $file)) { continue }
        $text = Read-SharedText $file; if (-not $text) { "$n.log"; continue }
        $out = @(foreach ($m in $script:EntryRx.Matches($text)) { if ($m.Groups['m'].Value.IndexOf($State.Id, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and (ConvertTo-LogTime $m.Groups['d'].Value '00:00:00') -ge $from) { & $line (Hide-Secret $m.Groups['m'].Value) $m.Groups['t'].Value $m.Groups['d'].Value $n $m.Groups['y'].Value } })
        if ($out.Count) { [IO.File]::WriteAllText((Join-Path $Folder "$n.log"), (($out -join "`r`n") + "`r`n"), $utf) }
    }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBvQws6p/9UjSIv
# bRK0YsmCxsRFBjG6Je2SUgkun9AQBKCCBBEwggQNMIICdaADAgECAgkA/cDR8bL0
# YiAwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMjA4Mjk1M1oXDTMxMTIxMzA4Mjk1M1owKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEA27CJxI4me+XvaIJqj5+aFGaUipNFzkS2
# cWe4TsjC8tCpDhZU49zFwjHspUSIJ3Qi78dhqzK45KLGCPh+5xOlVJbgBNFYIb6i
# TInpCAJeCQm69aTVJnR8wuU898xETfqGYJQfCOf85fqJaGFn2OQYYhrviVEHMgh7
# DcX+eKQDAsML7EfTAy/n3KdFWt6Tbes9n0UdWoahACpxjWuRi2voYbAx24MjBKV0
# iG3pejQuD5pKeFsVfQ8Bx81NjNqftXv92a9Ru4iIwPfZ7QvXp9TdNwQQZBCIyp+8
# Nvll47f9QcyNRWx18ixBEOVnnlM4P/cS+/BjhOKtNl/1NUC2M6jxCq7pLJRFpKRO
# 85gCi0+UsqoCO7cN1tWPS69wcBrI/cBqQxq6WM/Jo1WF8DzmNpQtuELhavLLParC
# bl2RFqFxbSY2D1ehieIdD02ak/t1uGsQz0yZigCM+uwHyM5TfLisVO4Z4BS4l+f2
# 9bI+8FiJ/5cqV/UMuhykYbL0wN22CXqRAgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQDBSkVyY4XMKfWQ5aLfJv7iVI00nYunayfPeQ3nK5Dvwiv2Mpaq
# XNAWNSZBLqknfl6hTs1FMu23XP6Nhi4QO2x0RchVNMlPIwyYYLDZGiikl5IPmBIo
# e4s9/pNLeLP0X/Id3R8CsPCG9/Md6Q9L8tvwWX5OHeLsLWOwviMmXdU6NyRENxQy
# pNrncBUeWaZxC+h2s7CGLUfl/otwx5ZpJv+0S96wDwDmIJ9Ck7CrfBvG/zw1Jjp/
# eiDa7fAZfgUywi6lyo/30ZSpp5jitbnx6Vkq+fKdmbHif1JVCv8TFd1nzF/5vTso
# Gtdd6N6GXzghAZFiUzM8Mqk4pQOQNQN1MEzSdAHOK/igNE411ILzyr1Bh4f51oNg
# KIjYtIm5fm6Q5gNPBQJzu0wjcF5qaw26iHk3RqT1wVowwxD6rSnGcgTQxotEUerF
# JQ5JQJIweHDjf0rfHJH87+09nLmGQFAnOnHAZJJ6XN8IwyheQiq8jGNFrc0SRm1T
# xkDVdY2JzIV8gUYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAP3A0fGy9GIgMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIE+62Q7J6NDpXzR59Oak9otuD6CwesZpk/QZTnVUx/y7MA0GCSqGSIb3DQEB
# AQUABIIBgFOPwjKjjkYfHB5YcSfAMQbc2HJulJlOHrZJ4vOi2kB562hsZoF31eJ3
# 6APfiqO2XTgtTchkW+2ktf7WJCKfHLDB5OZfIxVOIPiwlzP21uc84gG9YWyDd/wL
# d1GZ44gkDOmPfkJIpKBfO10OtmVQWF98FCwa057Ial0hDVUhyD8UYu/Zww5OB9J/
# zxS2/t88X0d3RpmGLdp7DC8HZNA6lU6IMfCRr9BRxX5EY9B4ehJkB0WEKo9hHG+/
# /irGYQXwcqeY1Kx//KHVTV1gas8FdnBJw5Iccb7kqgJIXOtt4tyWlW3tLBHRHZ6F
# 0xl6pufEX7dRm1XicVwufqNLDAl8niEk0mMQ9rnY9EPAd9U8ExaewBMAK5wrT+3P
# oH0y5vwaCX1e957eW1o2CYqGiPFVYsFyjANC1sBjbn5engn2K/G5NO0KCTvw+YqC
# 2BtsFShwbeFlfUqEpOsL5VSPH4P1w5wlUN/vRF8TBmbEFieV3OizvGSADJIGPRpy
# wB433jhZ9g==
# SIG # End signature block
