# Report.ps1 - console output and the HTML report. Everything from logs, articles or AI is HTML-encoded.

function Protect-Html { param($Text) [Net.WebUtility]::HtmlEncode("$Text") }

$script:LevelColor = @{ Info = 'Gray'; Good = 'Green'; Warn = 'Yellow'; Bad = 'Red' }
$script:StatusColor = @{ 'SUCCESS' = 'Green'; 'FAILED' = 'Red'; 'IN PROGRESS' = 'Cyan'; 'WAITING' = 'Yellow'; 'NOT APPLICABLE' = 'Yellow'; 'NOT ASSIGNED' = 'Yellow'; 'REPLACED' = 'Yellow'; 'RESTART PENDING' = 'Yellow' }

function Write-Wrapped {
    param([string]$Text, [string]$Indent = '  ', [string]$Bullet = '', [string]$Color = 'Gray')
    $w = 100; try { if ([Console]::WindowWidth -gt 40) { $w = [math]::Min(120, [Console]::WindowWidth - 2) } } catch { $w = 100 }
    $line = $Indent + $Bullet; $pad = ' ' * $line.Length; $empty = $true
    foreach ($word in ($Text -split '\s+')) {
        if (-not $empty -and ($line.Length + 1 + $word.Length) -gt $w) { Write-Host $line -ForegroundColor $Color; $line = $pad; $empty = $true }
        if ($empty) { $line += $word; $empty = $false } else { $line += " $word" }
    }
    Write-Host $line -ForegroundColor $Color
}

function Write-Story {
    param($State, [int]$Last = 0)
    $new = @($State.Timeline | Where-Object { -not $_.Shown })
    if ($Last -and $new.Count -gt $Last) { $new | Select-Object -First ($new.Count - $Last) | ForEach-Object { $_.Shown = $true }; $new = @($new | Select-Object -Last $Last) }
    foreach ($e in $new) {
        $e.Shown = $true; $ts = if ($e.Time) { $e.Time.ToString('MM-dd HH:mm:ss') } else { '              ' }
        Write-Host "  $ts  " -NoNewline -ForegroundColor DarkGray
        Write-Host ("{0,-13}" -f $e.Stage) -NoNewline -ForegroundColor DarkCyan
        Write-Host $e.Text -ForegroundColor $script:LevelColor[$e.Level]
    }
}

function Get-KnownText {
    # What the own database says about this result, as plain sentences.
    param($Analysis)
    $k = $Analysis.Known; $out = New-Object System.Collections.Generic.List[string]
    if ($k -and $k.Issue) {
        $i = $k.Issue
        $out.Add("$(if (Test-KnownIssue $i) { 'Known error' } else { 'Seen before' }): this app failed the same way $($i.Seen) time$(if ($i.Seen -ne 1) { 's' }) before. First $($i.FirstSeen.Substring(0, 16)), last $($i.LastSeen.Substring(0, 16)).")
        if ($i.MyNote) { $out.Add("Your note: $($i.MyNote)") }
        if ($i.FixFound) { $out.Add("What changed before it worked last time: $($i.FixFound -replace "`n", '; ')") }
    }
    foreach ($o in $(if ($k) { $k.Others })) { $out.Add("Same cause in another app: $($o.Name) ($($o.Seen)x, last $($o.LastSeen.Substring(0, 10))).$(if ($o.MyNote) { " Note: $($o.MyNote)" } elseif ($o.FixFound) { " What changed before it worked: $($o.FixFound -replace "`n", '; ')" })") }
    if ($Analysis.Saved) { $out.Add($Analysis.Saved) }
    return , $out.ToArray()
}

function Write-Verdict {
    param($Analysis, [string]$ReportFile)
    $v = $Analysis.Verdict; $c = $script:StatusColor[$v.Status]; if (-not $c) { $c = 'White' }
    Write-Host ''; Write-ToolName; Write-Host ('=' * 78) -ForegroundColor $c
    Write-Host "  $($v.Status)  -  $($Analysis.State.Name)" -ForegroundColor $c
    Write-Host ('=' * 78) -ForegroundColor $c
    Write-Wrapped $v.Headline '  ' '' 'White'
    if ($v.Code) { Write-Host "  Code: $($v.Code.Display)" -ForegroundColor White }
    Write-Suspect $Analysis.Suspect
    if ($v.Why.Count) { Write-Host ''; Write-Host '  WHY' -ForegroundColor Cyan; foreach ($x in $v.Why) { Write-Wrapped $x '  ' '- ' } }
    $logLines = @($Analysis.PackageLogs | Where-Object { $_.Lines.Count } | Select-Object -First 2)
    if ($v.Status -eq 'FAILED' -and $logLines) { Write-Host ''; Write-Host '  FROM THE INSTALLER LOG' -ForegroundColor Cyan; foreach ($p in $logLines) { Write-Host "  $($p.Name)" -ForegroundColor DarkGray; foreach ($l in ($p.Lines | Select-Object -Last 5)) { Write-Wrapped $l.Substring(0, [math]::Min(260, $l.Length)) '    ' } } }
    if ($v.Fix.Count) { Write-Host ''; Write-Host '  WHAT TO DO' -ForegroundColor Cyan; $i = 1; foreach ($x in $v.Fix) { Write-Wrapped $x '  ' "$i. "; $i++ } }
    $kt = Get-KnownText $Analysis
    if ($kt.Count) { Write-Host ''; Write-Host '  FROM YOUR DATABASE' -ForegroundColor Cyan; foreach ($x in $kt) { Write-Wrapped $x '  ' '- ' } }
    # The solution with its sources, the articles that were reviewed, and the AI opinion.
    $sol = try { Get-Solution $Analysis } catch { Write-ToolError 'Console: solution' $_; $null }
    if ($sol -and $sol.Status -eq 'FAILED') { Write-Solution $sol }
    elseif ($Analysis.Web) {
        Write-Host ''; Write-Host '  ARTICLES FOR THIS ERROR' -ForegroundColor Cyan
        if ($Analysis.Web.Articles.Count) { foreach ($a in ($Analysis.Web.Articles | Select-Object -First 5)) { Write-Wrapped "$($a.Title)  [$($a.Tier): $($a.Source)]" '  ' '- ' 'White'; Write-Host "    $($a.Url)" -ForegroundColor DarkGray } }
        elseif (-not $Analysis.Web.Online) { Write-Host '  No internet access, so no articles were searched.' -ForegroundColor Yellow }
        else { Write-Host '  No article contains this error code.' -ForegroundColor Yellow }
    }
    if ($Analysis.Ai) { Write-AiText $Analysis.Ai $Analysis }
    if ($Analysis.PSObject.Properties['Check'] -and $Analysis.Check) { Write-Host ''; Write-Host "  PACKAGE CHECK: $($Analysis.Check.Answer)" -ForegroundColor $(switch ($Analysis.Check.Answer) { 'Not ready' { 'Red' } 'Ready with remarks' { 'Yellow' } default { 'Green' } }); Write-Wrapped $Analysis.Check.Why '  ' '' 'Gray'; foreach ($i in ($Analysis.Check.Items | Where-Object { $_.Status -eq 'Finding' } | Select-Object -First 5)) { Write-Wrapped "$($i.Area): $($i.Text)" '  ' "[$($i.Severity)] " $(if ($i.Severity -eq 'High') { 'Red' } else { 'Gray' }) } }
    if ($ReportFile) { Write-Host ''; Write-Host "  Report: $ReportFile" -ForegroundColor Green }
    Write-Host ''
}

function Get-AiSource {
    param($Ai)
    if ($Ai.Cloud) { return "$($Ai.Engine) with your account. The masked prompt was sent to it." }
    return "$($Ai.Engine), model $($Ai.Model). It runs on this device, no data was sent out."
}

function Write-AiText {
    # With the analysis the console shows the checked answer, the same as the tab: invented links, codes and files removed, certainty by the rules.
    param($Ai, $Analysis)
    Write-Host ''; Write-Host $(if ($Ai.Used) { '  AI SUGGESTION (not verified)' } else { '  ASK AN AI' }) -ForegroundColor Magenta
    if ($Ai.Used -and $Analysis) {
        Write-Host "  $(Get-AiSource $Ai)" -ForegroundColor DarkGray
        foreach ($x in @(Get-AiOpinionRow (Get-Solution $Analysis) | Select-Object -Skip 1)) {
            $col = switch ($x.Tone) { 'Warn' { 'Yellow' } 'Dim' { 'DarkGray' } 'Mono' { 'Gray' } default { 'White' } }
            Write-Wrapped $x.Text $(if ($x.Tone -eq 'Mono') { '       ' } else { '  ' }) $(if ($x.Mark -and $x.Mark.Trim()) { "$($x.Mark). " } else { '' }) $col
            if ($x.Sub) { Write-Wrapped $x.Sub '     ' '' 'DarkGray' }
        }
        return
    }
    if ($Ai.Used) { Write-Host "  $(Get-AiSource $Ai)" -ForegroundColor DarkGray; foreach ($l in ($Ai.Answer -split "`r?`n")) { if ($l.Trim()) { Write-Wrapped $l.Trim() '  ' } }; return }
    Write-Wrapped $Ai.Problem '  ' '' 'Yellow'
    Write-Wrapped 'The report contains a ready prompt for Copilot. Names and IDs are masked, but read it before you send it.' '  ' '' 'Gray'
}

function Get-ReportHead {
    # Start of every report page. The page loads nothing from the internet.
    param([string]$Title)
    return @'
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<style>
:root{--bg:#f5f6f8;--card:#fff;--ink:#1c2330;--dim:#5b6575;--line:#dfe3e9;--good:#157347;--bad:#b3261e;--warn:#8a5a00;--link:#0b5cad;--code:#f0f2f5}
@media(prefers-color-scheme:dark){:root{--bg:#14181f;--card:#1d232d;--ink:#e7ebf1;--dim:#a0aab9;--line:#323a47;--good:#5fcf95;--bad:#ff8d84;--warn:#f0c060;--link:#7db8f5;--code:#262d39}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 "Segoe UI",system-ui,sans-serif}
.by{position:sticky;top:0;z-index:5;background:var(--card);border-bottom:1px solid var(--line);padding:8px 16px;font-size:14px;text-align:center}.by b{font-weight:700}@media print{.by{position:static}}
main{max-width:1000px;margin:0 auto;padding:24px 16px 60px}h1{font-size:24px;margin:2px 0 4px}h2{font-size:17px;margin:0 0 10px}h3{font-size:15px;margin:14px 0 4px}
section,header{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:18px 20px;margin:0 0 14px}
header{border-top:6px solid var(--warn)}header.good{border-top-color:var(--good)}header.bad{border-top-color:var(--bad)}
.status{font-weight:700}.good .status,.t-Good{color:var(--good)}.bad .status,.t-Bad{color:var(--bad)}.warn .status,.t-Warn{color:var(--warn)}
.dim{color:var(--dim);font-size:13px}a{color:var(--link);overflow-wrap:anywhere}ul,ol{margin:6px 0;padding-left:22px}li{margin:4px 0}
.scroll{overflow-x:auto}table{border-collapse:collapse;width:100%;font-size:14px}th,td{text-align:left;vertical-align:top;padding:6px 10px 6px 0;border-bottom:1px solid var(--line)}th{color:var(--dim);font-weight:600}
td.n{white-space:nowrap;font-variant-numeric:tabular-nums}pre{background:var(--code);padding:10px 12px;border-radius:6px;overflow-x:auto;white-space:pre-wrap;overflow-wrap:anywhere;font:12.5px/1.45 Consolas,monospace;margin:8px 0}
summary{cursor:pointer;font-weight:600}button{font:inherit;padding:6px 12px;border:1px solid var(--line);border-radius:6px;background:var(--code);color:var(--ink);cursor:pointer}
.tall{max-height:70vh;overflow:auto}.tall thead th{position:sticky;top:0;background:var(--card)}.list td{overflow-wrap:anywhere;min-width:60px}input.find{font:inherit;width:min(420px,100%);padding:6px 10px;border:1px solid var(--line);border-radius:6px;background:var(--code);color:var(--ink)}
</style>
'@ + "`n<title>$(Protect-Html $Title)</title></head><body><div class=`"by`">Intune App Watch by <b>$(Protect-Html $script:Author)</b></div><main>"
}

function New-HtmlReport {
    param($Analysis, [string]$Path)
    $v = $Analysis.Verdict; $s = $Analysis.State; $h = New-Object System.Text.StringBuilder; $who = Get-AppSource $s.Policy
    $cls = switch ($v.Status) { 'SUCCESS' { 'good' } 'FAILED' { 'bad' } default { 'warn' } }
    $ap = { param($x) [void]$h.AppendLine($x) }
    $list = { param($items, $tag) if (@($items).Count) { & $ap "<$tag>"; foreach ($i in $items) { $t = Protect-Html $i; $t = [regex]::Replace($t, 'https://[^\s<]+', '<a href="$0" rel="noreferrer noopener" target="_blank">$0</a>'); & $ap "<li>$t</li>" }; & $ap "</$tag>" } }

    & $ap (Get-ReportHead "$($v.Status) - $($s.Name)")
    & $ap "<header class=`"$cls`"><div class=`"status`">$(Protect-Html $v.Status)</div><h1>$(Protect-Html $s.Name)</h1><p>$(Protect-Html $v.Headline)</p>"
    if ($v.Code) { & $ap "<p><b>Code:</b> $(Protect-Html $v.Code.Display) &nbsp; <a href=`"$(Protect-Html $v.Code.Url)`" rel=`"noreferrer noopener`" target=`"_blank`">Reference</a></p>" }
    & $ap "<p class=`"dim`">$(Protect-Html $env:COMPUTERNAME) &middot; report created $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))</p></header>"

    Add-SuspectSection $h $Analysis.Suspect
    if ($v.Why.Count) { & $ap '<section><h2>Why</h2>'; & $list $v.Why 'ul'; & $ap '</section>' }
    if ($v.Fix.Count) { & $ap '<section><h2>What to do</h2>'; & $list $v.Fix 'ol'; & $ap '</section>' }
    $kt = Get-KnownText $Analysis
    if ($kt.Count) { & $ap '<section><h2>From your database</h2>'; & $list $kt 'ul'; & $ap '</section>' }

    if ($Analysis.Changes) { Add-ChangeSection $h $Analysis.Changes $Analysis.ChangeLink }

    if ($Analysis.Rules.Count) {
        & $ap "<section><h2>Detection rules</h2><p class=`"dim`">$(if ($Analysis.Live) { 'Tested on this device when the report was created.' } else { 'Not tested, because the logs are from another device.' })</p>"
        & $ap '<div class="scroll"><table><tr><th>Type</th><th>Rule</th><th>On the device</th><th>Result</th></tr>'
        foreach ($r in $Analysis.Rules) { $rc = switch ($r.Result) { 'Match' { 't-Good' } 'No match' { 't-Bad' } default { 'dim' } }; & $ap "<tr><td>$(Protect-Html $r.Type)</td><td>$(Protect-Html $r.Rule)</td><td>$(Protect-Html $r.Actual)$(if ($r.Hint) { "<br><b>Hint:</b> $(Protect-Html $r.Hint)" })</td><td class=`"n $rc`">$(Protect-Html $r.Result)</td></tr>" }
        & $ap '</table></div>'
        foreach ($r in ($Analysis.Rules | Where-Object { $_.Script })) { & $ap "<details><summary>Detection script</summary><pre>$(Protect-Html $r.Script)</pre></details>" }
        if ($Analysis.ScriptRun) {
            & $ap "<h3>Last script run in AgentExecutor.log</h3><p>Exit code: $(Protect-Html $Analysis.ScriptRun.ExitCode)</p>"
            if ($Analysis.ScriptRun.Output) { & $ap "<pre>$(Protect-Html $Analysis.ScriptRun.Output)</pre>" }
            if ($Analysis.ScriptRun.Error) { & $ap "<p class=`"t-Bad`">Script error</p><pre>$(Protect-Html $Analysis.ScriptRun.Error)</pre>" }
        }
        if ($s.DetectionNotes.Count) { & $ap "<details><summary>Detection lines from the Intune log</summary><pre>$(Protect-Html (($s.DetectionNotes | Select-Object -Last 25) -join "`n"))</pre></details>" }
        & $ap '</section>'
    }

    if ($Analysis.PackageLogs.Count) {
        & $ap '<section><h2>Installer logs</h2>'
        foreach ($p in $Analysis.PackageLogs) {
            & $ap "<h3>$(Protect-Html $p.Name)</h3><p class=`"dim`">$(Protect-Html $p.Kind), last change $($p.Time.ToString('yyyy-MM-dd HH:mm:ss'))$(if ($null -ne $p.ExitCode) { ", exit code $(Protect-Html $p.ExitCode)" })$(if (-not $p.InWindow) { ', not from the last attempt (found by name)' })</p>"
            if ($p.Lines.Count) { & $ap "<pre>$(Protect-Html ($p.Lines -join "`n"))</pre>" } else { & $ap '<p>No error lines found.</p>' }
        }
        & $ap '</section>'
    }

    # Logs & solution: the same content as the tab in the window. It replaces the old lists of articles and the AI text.
    $sol = try { Get-Solution $Analysis } catch { Write-ToolError 'Report: solution' $_; $null }
    Add-SolutionSection $h $sol
    if ($Analysis.Web -and $Analysis.Web.Query) {
        $q = [uri]::EscapeDataString("$(if ($who -eq 'Intune') { 'Intune Win32 app' } else { "$who application" }) $($Analysis.Web.Query)")
        & $ap "<p class=`"dim`">Search yourself: <a href=`"https://www.bing.com/search?q=$q`" rel=`"noreferrer noopener`" target=`"_blank`">Bing</a> &middot; <a href=`"https://www.google.com/search?q=$q`" rel=`"noreferrer noopener`" target=`"_blank`">Google</a> &middot; <a href=`"https://www.reddit.com/r/Intune/search/?q=$q&amp;restrict_sr=1`" rel=`"noreferrer noopener`" target=`"_blank`">Reddit r/Intune</a></p>"
    }
    if ($Analysis.Ai -and -not $Analysis.Ai.Used -and $Analysis.Ai.Prompt) { & $ap "<p class=`"dim`">You can paste the prompt above into <a href=`"https://m365.cloud.microsoft/chat`" rel=`"noreferrer noopener`" target=`"_blank`">Microsoft Copilot Chat</a>. Names, IDs and addresses are masked, but read it before you send it.</p>" }
    $chk = if ($Analysis.PSObject.Properties['Check']) { $Analysis.Check } else { $null }
    if ($Analysis.PSObject.Properties['Requirements'] -and @($Analysis.Requirements).Count) {
        & $ap '<section><h2>Requirement rules</h2><div class="scroll"><table><tr><th>Rule</th><th>Result</th><th>This device</th></tr>'
        foreach ($x in $Analysis.Requirements) { & $ap "<tr><td>$(Protect-Html $x.Rule)</td><td class=`"n $(switch ($x.Result) { 'Met' { 't-Good' } 'Not met' { 't-Bad' } default { 'dim' } })`">$(Protect-Html $x.Result)</td><td>$(Protect-Html $x.Device)</td></tr>" }
        & $ap '</table></div></section>'
    }
    Add-CheckSection $h $chk

    & $ap '<section><h2>Timeline</h2><div class="scroll"><table>'
    foreach ($e in ($s.Timeline | Select-Object -Last 60)) { & $ap "<tr><td class=`"n dim`">$(if ($e.Time) { $e.Time.ToString('yyyy-MM-dd HH:mm:ss') })</td><td class=`"n`">$(Protect-Html $e.Stage)</td><td class=`"t-$($e.Level)`">$(Protect-Html $e.Text)</td></tr>" }
    & $ap '</table></div></section>'

    $rel = @($Analysis.Events | Where-Object { $_.Related }); $oth = @($Analysis.Events | Where-Object { -not $_.Related })
    if ($Analysis.Live) {
        & $ap '<section><h2>Event Viewer</h2>'
        $evt = { param($rows) & $ap '<div class="scroll"><table><tr><th>Time</th><th>Log</th><th>ID</th><th>Message</th></tr>'; foreach ($e in $rows) { $lc = if ($e.Block) { 't-Bad' } else { '' }; $msg = $e.Message.Substring(0, [math]::Min(600, $e.Message.Length)); & $ap "<tr><td class=`"n`">$($e.Time.ToString('MM-dd HH:mm:ss'))</td><td>$(Protect-Html $e.Log)</td><td class=`"n`">$($e.Id)</td><td class=`"$lc`">$(Protect-Html $msg)</td></tr>" }; & $ap '</table></div>' }
        if ($rel.Count) { & $ap '<h3>Events about this app</h3>'; & $evt ($rel | Select-Object -Last 40) } else { & $ap '<p>No event names this app in the checked period.</p>' }
        if ($oth.Count) { & $ap "<details><summary>Other events at the same time ($($oth.Count)), probably not related</summary>"; & $evt ($oth | Select-Object -Last 60); & $ap '</details>' }
        if ($Analysis.EventsNotReadable.Count) { & $ap "<p class=`"t-Warn`">Not readable (start the tool as administrator): $(Protect-Html ($Analysis.EventsNotReadable -join ', '))</p>" }
        & $ap '</section><section><h2>Registry</h2>'
        if ($Analysis.Registry.Count) { & $ap '<div class="scroll"><table><tr><th>Scope</th><th>State</th><th>Enforcement</th><th>Error</th><th>Last start</th></tr>'; foreach ($r in $Analysis.Registry) { & $ap "<tr><td>$(Protect-Html $r.Scope)</td><td>$(Protect-Html $r.Compliance)</td><td>$(Protect-Html $r.Enforcement)</td><td>$(if ($r.ErrorCode) { Protect-Html (Get-ErrorInfo $r.ErrorCode).Display })</td><td class=`"n`">$(if ($r.LastStart) { $r.LastStart.ToString('yyyy-MM-dd HH:mm') })</td></tr>" }; & $ap '</table></div>' }
        else { & $ap "<p>$(if ($who -ne 'Intune') { "$who installs this app, so Intune stores nothing about it in the registry." } elseif ($Analysis.IsAdmin) { 'No stored result for this app under HKLM\SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps.' } else { 'The Intune registry keys can only be read as administrator.' })</p>" }
        if ($Analysis.Installed.Count) { & $ap '<h3>Installed programs with a similar name</h3><div class="scroll"><table><tr><th>Name</th><th>Version</th><th>Scope</th><th>Uninstall key</th></tr>'; foreach ($r in $Analysis.Installed) { & $ap "<tr><td>$(Protect-Html $r.Name)</td><td>$(Protect-Html $r.Version)</td><td>$(Protect-Html $r.Scope)</td><td>$(Protect-Html $r.Key)</td></tr>" }; & $ap '</table></div>' }
        & $ap '</section>'
    }

    Add-CheckedSection $h (Get-CheckedList $Analysis $Analysis.Changes)
    if ($Analysis.Coverage.Count) {
        & $ap '<section><h2>Intune logs in detail</h2><div class="scroll"><table><tr><th>Log</th><th>Entries in period</th><th>About this app</th><th>Errors in period</th></tr>'
        foreach ($l in $Analysis.Coverage) { & $ap "<tr><td>$(Protect-Html $l.File)</td><td class=`"n`">$($l.Entries)</td><td class=`"n`">$($l.ForApp)</td><td>$(($l.Errors | ForEach-Object { Protect-Html $_ }) -join '<br>')</td></tr>" }
        & $ap '</table></div></section>'
    }

    $ex = ConvertFrom-JsonList "$($s.Policy.InstallEx)" | Select-Object -First 1
    & $ap "<section><h2>App details</h2><div class=`"scroll`"><table><tr><th>App ID</th><td>$(Protect-Html $s.Id)</td></tr><tr><th>Assignment</th><td>$(Protect-Html (Get-IntentText $s.Policy))</td></tr><tr><th>Install command</th><td>$(Protect-Html $s.Policy.InstallCommandLine)</td></tr><tr><th>Uninstall command</th><td>$(Protect-Html $s.Policy.UninstallCommandLine)</td></tr>$(if ($s.Policy.RepairCommandLine) { "<tr><th>Repair command</th><td>$(Protect-Html $s.Policy.RepairCommandLine)</td></tr>" })<tr><th>Runs as</th><td>$(if ($ex) { if ([int]$ex.RunAs -eq 0) { 'User' } else { 'System' } })</td></tr><tr><th>Max run time</th><td>$(if ($ex) { "$($ex.MaxRunTimeInMinutes) min" })</td></tr>"
    foreach ($d in $Analysis.Related) { & $ap "<tr><th>$(Protect-Html $d.Kind)</th><td>$(Protect-Html $d.Name)<br><span class=`"dim`">$(Protect-Html $d.Id)</span></td></tr>" }
    & $ap '</table></div></section>'
    $raw = @($s.Evidence | Select-Object -Last 250 | ForEach-Object { "$(if ($_.Time) { $_.Time.ToString('MM-dd HH:mm:ss.fff') })  $($_.Source)  $($_.Message.Substring(0, [math]::Min(1200, $_.Message.Length)))" })
    if ($raw.Count) { & $ap "<section><details><summary>Raw $who log lines of this app ($($raw.Count))</summary><pre>$(Protect-Html ($raw -join "`n"))</pre></details></section>" }
    & $ap '</main></body></html>'
    [IO.File]::WriteAllText($Path, $h.ToString(), (New-Object Text.UTF8Encoding $true))
    return $Path
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAav53A+4WP4lw/
# r3XhLyjyCrnzSnCfQif3Vnbk6QU8aqCCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
# FtEwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMjE1MTQxNFoXDTMxMTIxMzE1MTQxNFowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAugW5Y3s6W80hkG7Zwmcsmr2mhUzqP8b1
# 0u4M1kS6JMVj7Tc/8pz0ydU5T+v5dxBtMgNb9jNGyeV3Gcs1/mCz0rFV+h7KsWgS
# gUwRr9/NwdO4qdTn7RD5aRY4DilS57y3TzlErAyueGalSpnzATC/NcGbTcM7WYJB
# q/QjwxE6pxd1RqInnq1R0ArdxMkBQUXsl4Ljqn8fwZBSroDA1w5//47k9nEVvYor
# QVQUG0fOAHJURt8RGKIAOIIn+tAj5CUZ7OBb9ohV2mdjQEjnlSozLlVI8zdVJup7
# p5kDx9Mz641CmYCE4KaXYA7ISu1BElkp1i0Rk1FIzBB5OKQoqhlYL/lSxreIk849
# qIRvDg/vH3DftUNU3Owu62Nw2RnjV0BT9fFxnKJiPnke92qehox7O0uM6D6Auv6T
# qq1gc/IhfZGSxJ4K9c4ji8FP0O8toWTKnFMdH12d61k50TCzfZWwOIOcAqsgsNCU
# CQtpX5MDU/fq+OfDIblzG6Q/HEsNJZ0NAgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQAclGEJN3F7keLeT7USip7qMGXAby7ZqPqIRLyJHUYKdtqPMvIv
# ijfCO1sGQhKRLRuAm6Exs0z/ZXcvVG9YKlitj344lFsw1Rj8ShizpVlCvZqmJTyy
# 0nhr0WdugNSaabydWLMnXLdg6Bc43UYBq+JR+lIC1EZk1AG9lA4KHKrk38nu1kao
# SN+8pzC/yrGcCSGNb5zVuCSV5jb/epdD9A+8XKiKkAua+DHbT7hKW7JnRTyiK9Tg
# kZfx6KlWkzJI+9IRv0FAGbSax+y8Zsi3/Y20W4G5vlnCmtromsfdnYQAz3VkgrAq
# bFX8vJp44XcRMvMInwIFNgl0c/x6tPXoYC48l9KDPWbAixNhEHVjchpHvJViODeq
# y5du54JmHHoZN6r5sd2/n4tCO0TpKRgZ4p39ZwMHlSgfeNyCo+PCa1hLQApwg7jS
# YT3yqk8OcDaGJblcBEAYhyYw0Kma9shCV6fHt2miaZGMx8pEENXzsPO5Ztp5cPCY
# X0RSoH5+dde7LZcxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAJsyax3AmRbRMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIJlbDlE9/FjDNlyV9JAZkHQaf4db70dv3vIRGPKTN7zOMA0GCSqGSIb3DQEB
# AQUABIIBgJ+k5dRfTSdrn2Eg4XHL1qsUp3Nq4OPAuPbPZ511CGMWtRpcUl+j4Dek
# q/w65n2wtgMXKvz9cp6z0USC+Iwpu33EAMvncbGsoWM4S6pRyRHmh3wcK477huBd
# 28OUJFGdwhg35l7vTXpDeK6oORQX+N8KXuUp69enf1Vkj9Cqqol/N/ujZ73DC32x
# 6Moqh3CaiM+S2Yw9ocjVF4EBZ2zCu+EWCGoCckoEzMXi83Ga/EI/B3SQWFIJurLj
# xRGZgfI9qGGuiwhxMeYs0rnx+hfU37ICsDuA3lWz9v6bWepJMcdgjsaRHHTpbkoq
# yploEM0PshzoofC32dGqjtBG9U4qzihlCN/1iRKDGWW9hX13vs3GNiwDfqBSAfT4
# IxlTShAvr1reyhZJrSMlDBYLaZSkR0VBQfA08imHWH1hbyU/I9Hs4vCoanOhU/yJ
# kT1Lc3majuflH3nxkWyTqG4Pd2q0hGj273qC5TcdvY6f7hhIef1RN42tP1worTfk
# bg441o63yA==
# SIG # End signature block
