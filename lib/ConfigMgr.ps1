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
# bRK0YsmCxsRFBjG6Je2SUgkun9AQBKCCBBEwggQNMIICdaADAgECAgkA86de/ZMB
# UgowDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMTE3MDcyMFoXDTMxMTIxMjE3MDcyMFowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAnfWsf8iN6F9J0zF5qq2vJHa5J8dAGG9A
# e9+0MkGDaB0RkI5AmHi/i7Dpto8DPMiRneZVGpL0roCejHfc7zzKgxO9dNiY/o2g
# I8NDlvP7UnacRgAHO1GwRKmCf3uRe+0k8m7Rkbzau8QxHPYMbiOuYmp0CqWAKGLO
# Mnxy/TGt1cLbVjA5Z+8iF7GsH8O7gtaXvfEuaOnacVfRvJyi0SWR2WZyf7sWlk+V
# Zop6rGEHhlllVS5aey/Q3muBUOvEy0l2lfBlS29EyMaQnONNaRuWtM5P10AewNud
# XU7UrUH+Vz5875RnHy44uGExZkjIpiCoyDfNTY797ORLm/Le7jsjRR7iSOBXsY9d
# xpgN3wc+ug71H+ckeeR49JKUuI7LXvmTFUrHpWJEkHwtSlIbN9jvgMjK6ekG2VIW
# /tjZ5l5DTSmxLgLJtlqnDUtUtq7pBZ3paQCADHqnslRq5K0mm4mQJs9cr0+D402C
# L3PiQ2yb8Jbh118loTpme1GHfeKljFF1AgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQCNxtmgOxzaxwNn94VYI65H4+F86Xvu/ql0qqzkx28dkRpAIhb/
# IepqJHVfUoXhBUOe2+0uLw6c85/rZPyqUMEZUNRyHoYKsBcAs85clu9+4RjW0awt
# g63rtJ4A/bsyA/xYgshHjGxFTaxBXGcDUCbVtcADCb8EpWq8IeXo1MHWu+deRjS6
# GoVdr54duNmZhaMXm6+U17n8522uJZRkmiwYomptDwhWM4H0jTzuoVAODjG3C4Z0
# 30yawIVmXz62LcGCiZgzNrWs20Jds80DstBz26MVKTXvvP0NTo88nVF9buI0gTQV
# J4BWKMJqBB1EJJCjAEE8E+kwBHGTpqOlZlG2b/1ctXM3GmMypSLIGeAK1s2o+Aps
# XF7k2sx93iVCf7CJB8+JsGsQlpahflalUhPGeSQjmpRP/Pq7izon/3qO02z81oLb
# 5JaEEvm4ySaOGgJ/YNKLGwIVVJbffUry/0fcJ80WOXM4bIeeu0+RuqJVCI3i13OJ
# 3l3RQ+SL32aLSsYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAPOnXv2TAVIKMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIE+62Q7J6NDpXzR59Oak9otuD6CwesZpk/QZTnVUx/y7MA0GCSqGSIb3DQEB
# AQUABIIBgGCmCOmZVgGfAJ1m3fwRcXk58bLr5tDBVTDso8hqm1vvSDuQOdPIW6Af
# 5tUXVuHoYO+44dnag+Lsp+/X60O3yTNI/PmH3E/AyAXahjknHBIe/PSstGZyTdmc
# XV9ET8hBneETn+Kx97KoycAuX0ycjnQIsb5ee26vIfxjH4cFaykAq9a1NrPf+k1m
# CDAxru/pLnOGqNpDu46kN+mnJgIMXWFsYSrL4y+8sCzwOlWsxvAERlwQQ06L74Aj
# gdCA+cynUrUMSeNi/n6pJGCYP+oYOYCiEdmJpEgPdQZRsWEzVh8RWPlS63nXDK3P
# llbk0SiB/4GoH/yXZeJjYnPcv2I7g2DEiuXON9RhETZLmANuCNrgWdEtAAB9zMr4
# cnmdEKc1NUsH7A4QI8jPkrUPH93IeWWdQjKUAu7RkpJu9WMwBDnN8617oFcGEODm
# XhEu/ZKB8VvHXOBYGUNgxGtCWqLg7Jvr0d4vXnxFtKFdOGlofajlcO0ewLssS2RP
# 9GWb/44nHw==
# SIG # End signature block
