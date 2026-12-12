# Checked.ps1 - tells in plain words what was checked for an app: logs, Event Viewer, registry, files and DLLs. And why there are no changes when nothing was installed.

function Get-LogStart {
    # The time of the oldest line in the logs that contain the installations.
    param([string]$LogPath)
    foreach ($n in 'AppWorkload', 'IntuneManagementExtension') {
        $f = @(Get-ChildItem -LiteralPath $LogPath -Filter "$n*.log" -File -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -match "^$n(-\d{8}-\d{6})?$" }); $first = $null
        foreach ($x in $f) {
            try { $r = New-Object IO.StreamReader ([IO.File]::Open($x.FullName, 'Open', 'Read', 'ReadWrite, Delete')); $b = New-Object char[] 65536; $c = $r.Read($b, 0, $b.Length); $r.Dispose() } catch { continue }
            $m = $script:EntryRx.Match((New-Object string ($b, 0, $c))); if (-not $m.Success) { continue }
            $t = ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value; if ($t -and (-not $first -or $t -lt $first)) { $first = $t }
        }
        if ($first) { return $first }
    }
}

function Get-NoChangeText {
    # The logs contain no start of an installation. Why? Only what the logs really say.
    param($Session, $State, $Verdict)
    $who = Get-AppSource $State.Policy; $c = [Globalization.CultureInfo]::InvariantCulture; $gone = $State.Intent -eq 4; $setup = if ($gone) { 'uninstallation' } else { 'installer' }
    $first = if ($who -eq 'Intune') { Get-LogStart $Session.Path }; $since = if ($first) { " The installation logs go back to $($first.ToString('d MMM HH:mm', $c))." }
    if ($Verdict.Stage -eq 'Check') { return "Nothing was changed. $who could not check the app$(if ($Verdict.Code) { " ($($Verdict.Code.Hex): $($Verdict.Code.Title))" }), so it never started the $setup.$since" }
    if ($Verdict.Status -eq 'NOT APPLICABLE') { return "Nothing was changed. The device does not meet the requirements of the app, so $who never started the $setup.$since" }
    $old = if ($State.LastDownload) { $State.LastDownload } elseif ($State.GrsTime) { $State.GrsTime }
    if ($old) { return "$who worked on this app on $($old.ToString('d MMM yyyy', $c)), but the log lines of that $(if ($gone) { 'uninstallation' } else { 'installation' }) are already overwritten. So the tool cannot say what it changed.$since" }
    if ($Verdict.Status -eq 'SUCCESS') { return "Nothing was changed. The app $(if ($gone) { 'is not on the device' } else { 'was already installed' }), so $who did not start the $setup.$since" }
    if ($Verdict.Status -eq 'FAILED') { return "$who reported an error, but the logs do not contain the start of the $setup. So the tool cannot say if something was changed.$since" }
    return "Nothing was changed so far. $who has not started the $setup.$since"
}

function New-Check { param([string]$Area, [string]$Text, [string]$Detail = '', [string]$Tone = '') [pscustomobject]@{ Area = $Area; Text = $Text; Detail = $Detail; Tone = $Tone } }

function Get-CheckedList {
    # Everything that was looked at, with numbers. Analysis: logs, events, registry. Record: files, DLLs and registry changes of an installation. Row: the MSI app in the list.
    param($Analysis, $Record, $Row)
    $c = [Globalization.CultureInfo]::InvariantCulture; $an = $Analysis; $span = { param($a, $b) "$($a.ToString('d MMM HH:mm:ss', $c)) to $($b.ToString($(if ($a.Date -eq $b.Date) { 'HH:mm:ss' } else { 'd MMM HH:mm:ss' }), $c))" }
    if ($an) {
        $st = $an.State; $who = Get-AppSource $st.Policy; $p = $an.Period
        if ($p -and $p.From -and $p.To) { New-Check 'Time' (& $span $p.From $p.To) 'Log lines and events of this time were checked' }
        if ($who -ne 'Intune') { New-Check 'Logs' "AppEnforce.log, $(Format-Count $st.Evidence.Count 'line') about this app" "$(@($an.Places)[0]). The Intune logs contain nothing about apps of $who" }
        elseif (@($an.Coverage).Count) {
            $cov = @($an.Coverage); $sum = { param($n) [int]($cov | Measure-Object $n -Sum).Sum }
            New-Check 'Logs' "$(Format-Count $cov.Count 'Intune log'), $(Format-Count (& $sum 'Entries') 'line'), $(& $sum 'ForApp') of them with the ID of this app" (@($cov | Sort-Object ForApp -Descending | ForEach-Object { "$($_.File)$(if ($_.ForApp) { " ($($_.ForApp))" })" }) -join ', ')
        }
        $l = @($an.PackageLogs)
        if ($l.Count) { New-Check 'Installer logs' (Format-Count $l.Count 'log') (@($l | ForEach-Object { $_.File }) -join ', ') }
        else { New-Check 'Installer logs' 'None found for this app' $(if (@($an.Places).Count) { "Searched in $(@($an.Places) -join ', ')" }) }
        if ($an.Live) {
            $all = @($script:EventSources | ForEach-Object { $_.Label } | Select-Object -Unique); $bad = @($an.EventsNotReadable | Where-Object { $_ }); $ev = @($an.Events); $hit = @($ev | Group-Object Log | Sort-Object Count -Descending)
            $none = @($all | Where-Object { $_ -notin $bad -and $_ -notin @($hit | ForEach-Object { $_.Name }) })
            $d = @(if ($p -and $p.EventFrom -and $p.From -and $p.EventFrom -ne $p.From) { "Time: $(& $span $p.EventFrom $p.EventTo)" }; if ($hit.Count) { "Events in: $(@($hit | ForEach-Object { "$($_.Name) ($($_.Count))" }) -join ', ')" }; if ($none.Count) { "Nothing in: $($none -join ', ')" })
            New-Check 'Event Viewer' "$(Format-Count ($all.Count - $bad.Count) 'event log'), $(Format-Count $ev.Count 'event'), $(@($ev | Where-Object { $_.Related }).Count) of them about this app" ($d -join '. ')
            if ($bad.Count) { New-Check 'Event Viewer' "Not readable: $($bad -join ', ')" $(if (-not $an.IsAdmin) { 'Start the tool as administrator to read them' }) 'Warn' }
            if ($who -eq 'Intune') {
                $key = 'HKLM\SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps'; $n = @($an.Registry).Count
                if ($n -or $an.IsAdmin) { New-Check 'Registry' "Intune status of the app, $(if ($n -eq 1) { '1 entry' } elseif ($n) { "$n entries" } else { 'no entry' })" $key } else { New-Check 'Registry' 'Intune status of the app, not readable without administrator rights' $key 'Warn' }
            }
            $i = @($an.Installed); New-Check 'Registry' "Installed programs, $(if ($i.Count) { "$($i.Count) with a similar name" } else { 'none with a similar name' })" $(if ($i.Count) { @($i | ForEach-Object { "$($_.Name) $($_.Version)".Trim() }) -join ', ' } else { 'Uninstall keys of the computer and of the users, 64-bit and 32-bit' })
        }
        else { New-Check 'Event Viewer and registry' 'Not checked, because the logs were copied from another device' }
        $r = @($an.Rules); if ($r.Count) { New-Check 'Detection rules' "$(Format-Count $r.Count 'rule') compared with this device, $(@($r | Group-Object Result | ForEach-Object { "$($_.Count) $($_.Name.ToLowerInvariant())" }) -join ', ')" (@($r | ForEach-Object { $_.Rule }) -join '; ') }
    }
    elseif ($Row -and $Row.Kind -eq 'MSI') { New-Check 'Event Viewer' "Device Management (Admin), $(Format-Count @($Row.Events).Count 'event') about this app" }
    if ($Record) {
        $s = Get-ChangeSummary $Record; $files = $s.New.Count + $s.Changed.Count + $s.Removed.Count; $dll = @($s.Binaries | Where-Object { $_.Kind -eq 'DLL' }).Count
        New-Check 'Files and DLLs' "$(Format-Count $files 'file') changed, $(Format-Count $dll 'DLL') and $(Format-Count ($s.Binaries.Count - $dll) 'program or driver file') among them" "$(if ($Record.Live) { 'All local drives, noted live' } else { "Drive $env:SystemDrive, searched afterwards by the time a file was created" }), $(& $span $Record.From $(if ($Record.To) { $Record.To } else { $Record.End })). Not included: caches and logs of Windows, browser profiles, OneDrive, and the data folders of Office and Store apps$(if (-not $Record.Complete) { '. The search took too long and was stopped, so files can be missing' })"
        New-Check 'Registry changes' (Format-Count $s.Registry.Count 'key') "HKLM\SOFTWARE, Services, Control\Print, Control\Session Manager, the software keys of SYSTEM and of $(if ($Record.Admin) { 'all signed-in users' } else { 'your own user' }). $(if ($Record.Before) { 'Compared with a copy from before' } else { 'Keys written in that time. There is no copy from before' })"
        if ($Record.Live) { New-Check 'Windows settings' (Format-Count $s.System.Count 'change') 'Installed programs, Windows apps, services, drivers, scheduled tasks, autostart, PATH and variables, firewall rules, certificates, printers' }
        else { New-Check 'Windows settings' 'Not compared, because the tool was not running before the installation' 'Only new scheduled tasks are found by their files' 'Warn' }
        $x = @(if ($s.Hidden) { "$(Format-Count $s.Hidden 'change') of Windows or of other programs" }; if ($s.Logs) { Format-Count $s.Logs 'log file' }; if ($s.Temp) { Format-Count $s.Temp 'temporary file' })
        if ($x.Count) { New-Check 'Not counted' ($x -join ', ') (@($Record.Items | Where-Object { $_.Noise } | Select-Object -First 4 | ForEach-Object { $_.Path }) -join ', ') }
    }
    elseif ($an -and $an.Live) {
        if ($an.State.Attempts.Count) { New-Check 'Files, DLLs and registry changes' 'Not searched yet' 'The tool was not recording. Click Search now above' } else { New-Check 'Files, DLLs and registry changes' 'Not searched, because the logs contain no start of an installation' }
    }
}

function Add-CheckedSection {
    # The same list for the report.
    param($Html, [object[]]$List)
    $List = @($List | Where-Object { $_ }); if (-not $List.Count) { return }
    [void]$Html.AppendLine('<section><h2>What was checked</h2><div class="scroll"><table>')
    foreach ($x in $List) {
        $cls = if ($x.Tone) { ' class="t-' + $x.Tone + '"' }; $sub = if ($x.Detail) { '<br><span class="dim">' + (Protect-Html $x.Detail) + '</span>' }
        [void]$Html.AppendLine("<tr><th>$(Protect-Html $x.Area)</th><td$cls>$(Protect-Html $x.Text)$sub</td></tr>")
    }
    [void]$Html.AppendLine('</table></div></section>')
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAmICR0L4l1Xefe
# Lvk/+RdHmKPj6SxxWVzXoSZtLdAvT6CCBBEwggQNMIICdaADAgECAgkA86de/ZMB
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
# MSIEIAVTP38fRYw4c+AHBDGmDSj31LZkJTwd+O3VSyzTjdVCMA0GCSqGSIb3DQEB
# AQUABIIBgIniAtZWDDJUM11virjgL7f46lnT07jsFPYj4ykV4mD/zAbfuUh3mO3n
# sNn1T54JcJKgngn7O7UDMk0EB4HgciUEhNkyp+cl9soHYoJAjZVh8n4wHtdAtDla
# Yt8rPCoNKPFvIUiKi52J/+0ww3/mCQHn9Uf9pzVlZhxpW/XajWqamcdhmhINp3uo
# GqqH7djOeVbox04wXqPPmEzh8qYVmIDQwDNJpZOt9nFLKj1XUOnt4xW/bb8HXrv3
# X1ZDx5+LL5L+2zOwSeM8JEFqTXMMXNUWW+iKHfgfgCdE436YdUK5PkIMb5Il5Jlw
# BtiYAb1JmPUi8mSyVG52fMU//4/6XNZCy91SqL5/nn5Sj00fV+38LNc8ZkYViN3z
# bwusULxSSJzXwBI2ML6VaxcwYplasmtY0fpqAZWpbTVBV6SBuVzswJKetMsvmory
# hCW2LkFlpTvmgTEHf0xGeACmsg7x3trR4cAO8dSyh96etfpNh8CEiH1RP1qgae3X
# eB1q9qTP7A==
# SIG # End signature block
