# Solution.ps1 - the tab "Logs & solution": which logs were analysed, which articles were reviewed, the solution from both, and the AI opinion.
# Order of trust: the logs win over Microsoft, Microsoft over blogs, blogs over AI. Nothing is invented: without evidence the tool says what is missing.

$script:StepKind = @{
    Database  = @{ Rank = 0; Text = 'Earlier fix from your database' }
    Log       = @{ Rank = 1; Text = 'Log line' }
    Device    = @{ Rank = 1; Text = 'Check on this device' }
    Reference = @{ Rank = 2; Text = 'Error code reference' }
    Microsoft = @{ Rank = 3; Text = 'Microsoft article' }
    Blog      = @{ Rank = 4; Text = 'MVP or community article' }
    AI        = @{ Rank = 5; Text = 'AI, not verified' }
}
# Lines of the Intune logs that decide a result.
$script:DecisiveRx = New-Object Text.RegularExpressions.Regex ('lpExitCode|resulted in action status|applicability state: (?!Applicable)|Execution completed with action status|Handler completed with action status|could not be installed after|defined as success but|No action required|blocked on app|is in GRS|Download failed|JobError|hash (mismatch|validation)|Completed execution|Operation result|Installer Error code|AppPackageNotFound|timed? ?out|exception|denied|Error code: (?!0\b)', 'IgnoreCase, Compiled')
# Lines that only report a result. The real error comes before them.
$script:ResultRx = New-Object Text.RegularExpressions.Regex ('Handler completed with action status|could not be installed after|lpExitCode|ReportingState|based on report|EnforcementState|Execution completed with action status|Exitcode is defined as|ended with exit code|MainEngineThread is returning|Execution (failed|completed) with exit code|Return value 3|Product: .* -- Installation (failed|operation failed)|Completed execution', 'IgnoreCase, Compiled')
$script:BadWordRx = New-Object Text.RegularExpressions.Regex ('\b(error|failed|failure|fail|exception|denied|fatal|cannot|could not|not found|timed? ?out|NotComputed|Return value 3|blocked)\b', 'IgnoreCase, Compiled')
$script:NoiseRx = New-Object Text.RegularExpressions.Regex ('process timeout milliseconds|GRS values|Reading GRS|error code: ,|error code: 0\b|without error|0 errors?\b|no errors?\b|errors?\s*[:=]\s*0\b|Failed to read the reporting cache', 'IgnoreCase, Compiled')
$script:AiToolFiles = '(?i)^(?:procmon(?:64a?)?|psexec(?:64)?|msiexec|regsvr32|sxstrace|dumpbin|depends|dependencies|dependenciesgui|cmd|powershell|pwsh|vc_?redist[\w.\-]*|eventvwr|taskmgr|sfc|dism|setup|install|intunewinapputil|winget|appenforce\.log|appworkload\.log|agentexecutor\.log|intunemanagementextension\.log)(\.exe)?$'

#region facts

# Passwords are masked before a text is cut: half of a password would not be found any more.
function Limit-Line { param([string]$Text, [int]$Max = 260) $t = ((Hide-Secret $Text) -replace '\s+', ' ').Trim(); if ($t.Length -gt $Max) { $t.Substring(0, $Max - 3) + '...' } else { $t } }

function Get-LineIndex {
    # Line starts of a file, read once. Large files are read only at the end, so their line numbers are not known.
    param([hashtable]$Cache, [string]$Path)
    if ($Cache.ContainsKey($Path)) { return $Cache[$Path] }
    $x = $null
    try {
        $len = (Get-Item -LiteralPath $Path -ErrorAction Stop).Length
        if ($len -le 8MB) {
            $text = Read-SharedText $Path
            $nl = [int[]]@([regex]::Matches($text, "`n") | ForEach-Object { $_.Index })
            $x = [pscustomobject]@{ Text = $text; Breaks = $nl }
        }
    } catch { $x = $null }
    $Cache[$Path] = $x; return $x
}

function Get-LineNumber {
    # Line number (from 1) of a position in the text.
    param($Index, [int]$At)
    if (-not $Index -or $At -lt 0) { return 0 }
    $i = [Array]::BinarySearch($Index.Breaks, $At); if ($i -lt 0) { $i = -$i - 1 }
    return $i + 1
}

function Get-TimeInLine {
    # The time of an installer log line: MSI [hh:mm:ss:fff], PSADT [MM-dd-yyyy hh:mm:ss] or the CMTrace attributes.
    param([string]$Raw, $Day)
    $inv = [Globalization.CultureInfo]::InvariantCulture; $d = [datetime]::MinValue
    if ($Raw -match 'time="(\d{1,2}:\d\d:\d\d)[^"]*" date="(\d{1,2}-\d{1,2}-\d{4})"') { return (ConvertTo-LogTime $Matches[2] $Matches[1]) }
    if ($Raw -match '\[(\d{1,2})-(\d{1,2})-(\d{4}) (\d{1,2}:\d\d:\d\d)') { if ([datetime]::TryParseExact("$($Matches[1])-$($Matches[2])-$($Matches[3]) $($Matches[4])", 'M-d-yyyy H:mm:ss', $inv, 'None', [ref]$d)) { return $d } }
    if ($Raw -match '(\d{4})-(\d\d)-(\d\d)[ T](\d\d:\d\d:\d\d)') { if ([datetime]::TryParseExact("$($Matches[1])-$($Matches[2])-$($Matches[3]) $($Matches[4])", 'yyyy-MM-dd HH:mm:ss', $inv, 'None', [ref]$d)) { return $d } }
    if ($Day -and $Raw -match '\[(\d\d):(\d\d):(\d\d):\d{3}\]') { return $Day.Date.AddHours([int]$Matches[1]).AddMinutes([int]$Matches[2]).AddSeconds([int]$Matches[3]) }
    return $null
}

function Test-ErrorEvent {
    # Error or critical. The number counts: the name of the level is in the language of Windows (Erreur, Error, Fout ...).
    param($Item)
    if ($Item.PSObject.Properties['LevelValue'] -and $Item.LevelValue) { return [int]$Item.LevelValue -in 1, 2 }
    return "$($Item.Level)" -match '^(Error|Critical|Fehler|Kritisch|Erreur|Critique|Cr.tico|Fout|Kritiek|Errore|Critico)$'
}

function Get-DecisiveLine {
    # The lines that decide the result, in the order they happened, with file name and line number. The first real error is marked.
    param($Analysis, [int]$Max = 14)
    $an = $Analysis
    # Reading the logs again for every part of the tab would be slow, so the result is kept until new evidence arrives.
    $stamp = "$Max|$(@($an.State.Evidence).Count)|$(@($an.PackageLogs).Count)|$(@($an.Events).Count)"
    if ($an.PSObject.Properties['DecisiveMemo'] -and $an.DecisiveMemo -and $an.DecisiveMemo.Stamp -eq $stamp) { return $an.DecisiveMemo.Lines }
    $all = [System.Collections.Generic.List[object]]::new(); $cache = @{}
    $p = $an.Period; $from = if ($p -and $p.From) { $p.From } else { $null }; $to = if ($p -and $p.To) { $p.To.AddMinutes(2) } else { $null }
    $folder = if ($an.PSObject.Properties['LogPath'] -and $an.LogPath) { $an.LogPath } else { @($an.Places | Where-Object { $_ })[0] }
    foreach ($e in @($an.State.Evidence)) {
        if (-not $e.Time -and $e.Day) { $e.Time = ConvertTo-LogTime $e.Day $e.Clock }
        if ($from -and $e.Time -and $e.Time -lt $from) { continue }; if ($to -and $e.Time -and $e.Time -gt $to) { continue }
        $m = (("$($e.Message)" -split "`n")[0]).Trim(); if (-not $m -or $script:NoiseRx.IsMatch($m)) { continue }
        $bad = [int]$e.Type -eq 3 -or $script:BadWordRx.IsMatch($m) -or $m -match 'lpExitCode (?!(0|3010|1641)\b)-?\d+'
        if ([int]$e.Type -ne 3 -and -not $script:DecisiveRx.IsMatch($m)) { continue }
        # Line number: the time and date attributes of the entry are unique in the file.
        $no = 0; $file = "$($e.Source)"
        if ($folder -and $file -and $e.Clock) {
            $base = [IO.Path]::GetFileNameWithoutExtension($file)
            foreach ($f in @((Join-Path $folder $file)) + @(Get-ChildItem -LiteralPath $folder -Filter "$base-*.log" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object { $_.FullName })) {
                if (-not (Test-Path -LiteralPath $f)) { continue }
                $ix = Get-LineIndex $cache $f; if (-not $ix) { continue }
                $at = $ix.Text.IndexOf("time=`"$($e.Clock)`" date=`"$($e.Day)`"", [StringComparison]::Ordinal)
                if ($at -ge 0) { $s = $ix.Text.LastIndexOf('<![LOG[', $at, [StringComparison]::Ordinal); $no = Get-LineNumber $ix $(if ($s -ge 0) { $s } else { $at }); $file = [IO.Path]::GetFileName($f); break }
            }
        }
        $all.Add([pscustomobject]@{ Time = $e.Time; File = $file; Line = $no; Text = (Limit-Line (Hide-Secret $m)); Error = $bad; Result = $script:ResultRx.IsMatch($m); First = $false; Seq = [int64]$e.Seq })
    }
    foreach ($pl in @($an.PackageLogs | Where-Object { $_ -and $_.Lines.Count })) {
        $ix = Get-LineIndex $cache $pl.File; $n = 0
        foreach ($l in $pl.Lines) {
            $raw = $l; $no = 0
            if ($ix) { $at = $ix.Text.IndexOf($l, [StringComparison]::Ordinal); if ($at -ge 0) { $no = Get-LineNumber $ix $at; $end = $ix.Text.IndexOf("`n", $at); if ($end -lt 0) { $end = $ix.Text.Length }; $raw = $ix.Text.Substring($at, [math]::Min(600, $end - $at)) } }
            $t = Get-TimeInLine $raw $pl.Time; if (-not $t) { $t = $pl.Time }
            $all.Add([pscustomobject]@{ Time = $t; File = $pl.Name; Line = $no; Text = (Limit-Line (Hide-Secret $l)); Error = $script:BadWordRx.IsMatch($l); Result = $script:ResultRx.IsMatch($l); First = $false; Seq = [int64](1000000000 + $n++) })
        }
    }
    foreach ($e in @($an.Events | Where-Object { $_.Related -and ($_.Block -or (Test-ErrorEvent $_)) } | Select-Object -Last 4)) {
        $all.Add([pscustomobject]@{ Time = $e.Time; File = "Event Viewer, $($e.Log)"; Line = 0; Event = $e.Id; Text = (Limit-Line $e.Message); Error = $true; Result = $false; First = $false; Seq = [int64]2000000000 })
    }
    $sorted = @($all | Sort-Object @{ e = { if ($_.Time) { $_.Time } else { [datetime]::MaxValue } } }, Seq)
    # The first real error: an error line that is not only the result of an earlier one.
    $first = $sorted | Where-Object { $_.Error -and -not $_.Result } | Select-Object -First 1
    if (-not $first) { $first = $sorted | Where-Object { $_.Error } | Select-Object -First 1 }
    if ($first) { $first.First = $true }
    $out = $sorted
    if ($sorted.Count -gt $Max) {
        # Too many: keep the lines around the first error, the other errors and the end.
        $at = if ($first) { [array]::IndexOf($sorted, $first) } else { 0 }
        $keep = @{}; for ($i = [math]::Max(0, $at - 3); $i -le [math]::Min($sorted.Count - 1, $at + 3); $i++) { $keep[$i] = $true }
        for ($i = [math]::Max(0, $sorted.Count - 3); $i -lt $sorted.Count; $i++) { $keep[$i] = $true }
        for ($i = 0; $i -lt $sorted.Count -and $keep.Count -lt $Max; $i++) { if ($sorted[$i].Error) { $keep[$i] = $true } }
        $out = @(for ($i = 0; $i -lt $sorted.Count; $i++) { if ($keep[$i]) { $sorted[$i] } })
    }
    $an | Add-Member -NotePropertyName DecisiveMemo -NotePropertyValue ([pscustomobject]@{ Stamp = $stamp; Lines = $out }) -Force
    return $out
}

function Get-LogRow {
    # One line per log: name, time range, lines read, lines about this app, errors.
    param($Analysis)
    $an = $Analysis; $c = [Globalization.CultureInfo]::InvariantCulture; $who = Get-AppSource $an.State.Policy
    $span = if ($an.Period -and $an.Period.From -and $an.Period.To) { "$($an.Period.From.ToString('d MMM HH:mm', $c)) to $($an.Period.To.ToString($(if ($an.Period.From.Date -eq $an.Period.To.Date) { 'HH:mm' } else { 'd MMM HH:mm' }), $c))" } else { 'all lines of the last days' }
    $row = { param($name, $kind, $when, $read, $app, $err, $note = '') [pscustomobject]@{ Name = $name; Kind = $kind; Span = $when; Read = $read; ForApp = $app; Errors = $err; Note = $note } }
    foreach ($l in @($an.Coverage)) { & $row $l.File 'Intune log' $span ([int]$l.Entries) ([int]$l.ForApp) $(if ($l.PSObject.Properties['ErrorCount']) { [int]$l.ErrorCount } else { @($l.Errors).Count }) }
    if ($who -ne 'Intune' -and $who -notlike 'MSI*') { & $row 'AppEnforce.log' "$who log" $span @($an.State.Evidence).Count @($an.State.Evidence).Count @($an.State.Evidence | Where-Object { [int]$_.Type -eq 3 }).Count }
    elseif (-not @($an.Coverage).Count -and @($an.State.Evidence).Count) { & $row 'Intune logs' 'Intune log' 'all lines of the last days' @($an.State.Evidence).Count @($an.State.Evidence).Count @($an.State.Evidence | Where-Object { [int]$_.Type -eq 3 }).Count 'The lines of the last attempt are not in the logs any more.' }
    if ($an.ScriptRun) { & $row 'AgentExecutor.log' 'Detection script run' $(if ($an.ScriptRun.Time) { $an.ScriptRun.Time.ToString('d MMM HH:mm', $c) } else { '' }) $null 1 $(if ($an.ScriptRun.Error) { 1 } else { 0 }) "Exit code $($an.ScriptRun.ExitCode)$(if ($an.ScriptRun.Output) { ", output '$(Limit-Line $an.ScriptRun.Output 60)'" } else { ', no output' })" }
    foreach ($p in @($an.PackageLogs)) {
        $read = if ($p.PSObject.Properties['LineCount']) { $p.LineCount } else { $null }; $err = if ($p.PSObject.Properties['ErrorCount']) { $p.ErrorCount } else { @($p.Lines).Count }
        $kind = if ($p.PSObject.Properties['Installer'] -and $p.Installer) { "$($p.Kind), $($p.Installer)" } else { $p.Kind }
        & $row $p.Name $kind "changed $($p.Time.ToString('d MMM HH:mm', $c))" $read $read $err $(if (-not $p.InWindow) { 'Found by its name, not from the time of the last attempt' })
    }
    foreach ($g in @($an.Events | Group-Object Log)) { & $row "Event Viewer: $($g.Name)" 'Event log' $(if ($an.Period.EventFrom) { "$($an.Period.EventFrom.ToString('d MMM HH:mm', $c)) to $($an.Period.EventTo.ToString('HH:mm', $c))" } else { $span }) $g.Count @($g.Group | Where-Object { $_.Related }).Count @($g.Group | Where-Object { (Test-ErrorEvent $_) -or $_.Block }).Count }
}

function Get-MissingLog {
    # Logs that were not there or not readable, with the reason. "Not checked" is never shown as "nothing found".
    param($Analysis)
    $an = $Analysis; $who = Get-AppSource $an.State.Policy; $folder = if ($an.PSObject.Properties['LogPath']) { $an.LogPath } else { '' }
    foreach ($x in @($an.NotChecked)) { if ($x) { "$($x.Area): not checked. $($x.Reason)" } }
    if ($who -eq 'Intune' -and $folder -and (Test-Path -LiteralPath $folder)) {
        foreach ($n in 'AppWorkload', 'IntuneManagementExtension', 'AgentExecutor') { if (-not (Test-Path -LiteralPath (Join-Path $folder "$n.log"))) { "$n.log: not in $folder." } }
    }
    if (-not @($an.PackageLogs).Count -and $an.State.Attempts.Count) {
        $t = if ($an.PSObject.Properties['Installer'] -and $an.Installer) { $an.Installer } else { Get-InstallerType $an.State.Policy @() }
        $ls = if ($an.PSObject.Properties['LogSearch']) { $an.LogSearch } else { $null }
        if ($ls) { "Installer log: none found in the time of the attempt. Searched: $((@($ls.Places) + @($ls.Named | Where-Object { -not (Test-Path -LiteralPath $_) } | ForEach-Object { "$_ (named in the install command, not there)" })) -join '; '). $(if (-not @($ls.Named).Count) { $t.NoLog })".TrimEnd() }
        else { "Installer log: none found. $($t.NoLog)" }
    }
    foreach ($x in @($an.EventsNotReadable)) { if ($x) { "Event Viewer, ${x}: not readable$(if (-not $an.IsAdmin) { '. Start the tool as administrator' })." } }
    if ($an.PSObject.Properties['EventsNotThere']) { foreach ($x in @($an.EventsNotThere)) { if ($x) { "Event Viewer, ${x}: this event log does not exist on this device." } } }
    if (-not $an.Live) { 'Event Viewer, registry and detection rules: not checked, because the logs come from another computer.' }
    elseif ($who -eq 'Intune' -and -not $an.IsAdmin -and -not (Test-IntuneStatus)) { 'Intune status in the registry: not readable without administrator rights.' }
}

function Get-ArticleReview {
    # Every article that was opened, if it fits this case and why, and what it recommends.
    param($Analysis)
    if (-not $Analysis.Web) { return @() }
    foreach ($a in @($Analysis.Web.Articles)) {
        if (-not $a) { continue }
        $fits = if ($a.PSObject.Properties['Fits']) { [bool]$a.Fits } else { [bool]$a.Excerpt }
        [pscustomobject]@{ Title = $a.Title; Url = $a.Url; Source = $a.Source; Tier = $a.Tier; Date = $a.Date; Excerpt = $a.Excerpt
            Advice = $(if ($a.PSObject.Properties['Advice']) { $a.Advice } else { '' }); Fits = $fits
            FitWhy = $(if ($a.PSObject.Properties['FitWhy'] -and $a.FitWhy) { $a.FitWhy } elseif ($fits) { 'It names this error.' } else { 'Only the title was read.' })
            Opened = $(if ($a.PSObject.Properties['Opened']) { [bool]$a.Opened } else { [bool]$a.Excerpt }) }
    }
}

#endregion
#region AI

function New-AiFacts {
    # Few but good facts for a small local model: the first error with the lines around it, the install command, the rule results and 2 to 3 article excerpts.
    # Every fact gets a number, so the answer can name its evidence.
    param($Analysis)
    $an = $Analysis; $v = $an.Verdict; $who = Get-AppSource $an.State.Policy; $e = New-Object System.Collections.Generic.List[string]; $a = New-Object System.Collections.Generic.List[string]
    # A big app has long commands, many rules and many log files. The question still must stay short: a model on a processor needs minutes for a long one.
    # Passwords are masked before a text is cut, because half of a password would not be found any more.
    $cut = { param([string]$t, [int]$max) $t = ((Hide-Secret $t) -replace '\s+', ' ').Trim(); if ($t.Length -le $max) { $t } else { $k = [int]($max * 0.7); $t.Substring(0, $k) + ' ... ' + $t.Substring($t.Length - ($max - $k - 5)) } }
    $more = { param([string]$t) $t = & $cut $t 500; if (($e -join '').Length + $t.Length -le 4500) { $e.Add($t) } }
    # The verdict of the tool gets no number, so the AI cannot use it as its proof.
    $own = New-Object System.Collections.Generic.List[string]
    $type = if ($an.PSObject.Properties['Installer'] -and $an.Installer) { $an.Installer.Name } else { '' }
    $own.Add("Deployed with $(if ($who -eq 'Intune') { 'Microsoft Intune' } else { "Microsoft $who" })$(if ($type) { ", installer type $type$(if (-not $an.Installer.Sure) { ' (a guess)' })" }). Result: $($v.Status) - $(& $cut $v.Headline 300). Stage: $($v.Stage).")
    if ($v.Code) { $e.Add("Error code: $($v.Code.Display). Known meaning: $($v.Code.Title).") }
    $chain = Get-ResultChain $an; if ($chain) { $e.Add($chain) }
    # Why the tool came to this result, when it saw something on the device. The general text about the error code is no fact, and the exit code is already in the chain.
    foreach ($x in @($v.Why | Where-Object { $_ -and $_ -ne "$(if ($v.Code) { $v.Code.Why })" -and $_ -notmatch '^(The installer returned|Exit code \S+ is not in the return code list|Copied logs of|MSI line-of-business)' } | Select-Object -First 2)) { & $more "Reason of the result: $x" }
    $att = if (@($an.State.Attempts).Count) { $an.State.Attempts[$an.State.Attempts.Count - 1] } else { $null }
    $un = $an.State.Intent -eq 4 -or ($att -and $att.Action -eq 'Uninstall'); $line = if ($un) { $an.State.Policy.UninstallCommandLine } else { $an.State.Policy.InstallCommandLine }
    if ($un) { $e.Add('This was an uninstallation, not an installation.') }
    if ($line) { $e.Add("$(if ($un) { 'Uninstall' } else { 'Install' }) command: $(& $cut $line 500)") }
    $ex = ConvertFrom-JsonList "$($an.State.Policy.InstallEx)" | Select-Object -First 1
    if ($ex) { $e.Add("Runs as: $(if ([int]$ex.RunAs -eq 0) { 'the signed-in user' } else { 'SYSTEM' }). Maximum run time: $($ex.MaxRunTimeInMinutes) minutes.") }
    $lines = @(Get-DecisiveLine $an 12); $first = $lines | Where-Object { $_.First } | Select-Object -First 1
    if ($first) {
        $i = [array]::IndexOf($lines, $first); $near = @($lines[[math]::Max(0, $i - 2)..[math]::Min($lines.Count - 1, $i + 2)])
        $e.Add("Lines around the first error ($($first.File)): $(($near | ForEach-Object { "$(if ($_.File -ne $first.File) { "($($_.File)) " })$(Limit-Line $_.Text 220)" }) -join ' | ')")
    }
    foreach ($l in @($lines | Where-Object { $_.Error -and -not $_.First } | Select-Object -Last 2)) { & $more "Later error line ($($l.File)): $(Limit-Line $l.Text 220)" }
    # The rules that do not match first. A suite can have dozens of them.
    $rules = @(@($an.Rules | Where-Object { $_ -and $_.Result -ne 'Match' }) + @($an.Rules | Where-Object { $_ -and $_.Result -eq 'Match' }))
    foreach ($r in @($rules | Select-Object -First 4)) { $e.Add("Detection rule: $(& $cut $r.Rule 260). On the device: $(& $cut $r.Actual 160). Result: $($r.Result).$(if ($r.Result -ne 'Match' -and $r.Hint) { " $(& $cut $r.Hint 300)" })") }
    if ($rules.Count -gt 4) { $e.Add("$($rules.Count - 4) more detection rules: $(@($rules | Select-Object -Skip 4 | Group-Object Result | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', ').") }
    if ($an.ScriptRun) { $e.Add("Detection script run logged by Intune: exit code $($an.ScriptRun.ExitCode), output '$(Limit-Line $an.ScriptRun.Output 120)'$(if ($an.ScriptRun.Error) { ", error '$(Limit-Line $an.ScriptRun.Error 160)'" }).") }
    foreach ($p in @($an.PackageLogs | Where-Object { $_.PSObject.Properties['Detail'] -and $_.Detail } | Select-Object -First 2)) { & $more "$($p.Kind) $($p.Name): $(Limit-Line $p.Detail 300)" }
    if ($an.Suspect) { foreach ($x in ((Get-SuspectPrompt $an.Suspect) -split "`n" | Where-Object { $_ -and $_ -notmatch '^(Say|Do not|Suspected file: none|- File tracking: (the list|there is no list))' } | Select-Object -First 5)) {
            # The message is often the log line that is already above.
            $q = ($x -replace '^Message: ', '' -replace '\s+', ' ').Trim(); if ($x -like 'Message: *' -and $q.Length -gt 30 -and ($e -join ' ').Contains($q.Substring(0, [math]::Min(80, $q.Length)))) { continue }
            & $more $x.TrimStart('-', ' ')
        } }
    foreach ($b in @($an.Events | Where-Object { $_.Block -and $_.Related } | Select-Object -Last 1)) { $e.Add("Event $($b.Log) $($b.Id): $(Limit-Line $b.Message 260)") }
    if ($v.Status -eq 'FAILED') {
        # What the tool already proved or ruled out, so the AI does not search there. Facts that are already above are skipped.
        $nt = Get-NextTest $an
        foreach ($x in @($nt.Proven | Where-Object { $_ -notmatch '^(The installer ran|Detection rule)' } | Select-Object -First 3)) { & $more "Proven by the tool: $x" }
        foreach ($x in @($nt.Excluded | Select-Object -First 3)) { & $more "Ruled out by the tool: $x" }
    }
    foreach ($r in @(Get-AiArticle $an)) { $a.Add("$($r.Tier) article '$(Limit-Line $r.Title 90)': $(Limit-Line $r.Excerpt 260)$(if ($r.Advice) { " Recommends: $(Limit-Line $r.Advice 200)" })") }
    [pscustomobject]@{ Evidence = $e.ToArray(); Articles = $a.ToArray(); Tool = $own.ToArray() }
}

function Get-ResultChain {
    # Three different things: the exit code of the installer, what the return codes of the app make of it, and the detection after it.
    param($Analysis)
    $st = $Analysis.State; $a = if ($st.Attempts.Count) { $st.Attempts[$st.Attempts.Count - 1] } else { $null }
    $run = if ($a -and $a.Runs.Count) { $a.Runs[$a.Runs.Count - 1] } else { $null }
    if (-not $run -or $null -eq $run.ExitCode) { return '' }
    $map = switch ("$($run.Mapping)") { 'Success' { 'success' } 'Failed' { 'failure' } 'SoftReboot' { 'success, a restart is needed' } 'HardReboot' { 'success, the device is restarted' } 'Retry' { 'try again later' } 'NotMapped' { 'not in the list, so failure' } default { 'not logged' } }
    $want = if ($st.Intent -eq 4) { 'NotDetected (app removed)' } else { 'Detected' }
    $det = if ($a.DetectionAfter) { $a.DetectionAfter } else { 'not logged' }
    return "Result chain of the last attempt: installer exit code $($run.ExitCode). The return codes of the app count it as: $map. Detection after the installation: $det, wanted: $want."
}

function Test-AiSymptom {
    # True when the cause of the AI only repeats the failure: nearly all of its words are already in the failure, the headline or the error code.
    param([string]$Cause, [string[]]$Failure)
    $stop = @('the', 'and', 'that', 'this', 'with', 'from', 'was', 'were', 'has', 'have', 'had', 'been', 'are', 'is', 'its', 'for', 'app', 'application', 'error', 'code', 'exit', 'because', 'due', 'which', 'when', 'then', 'there', 'not', 'did', 'does')
    $words = { param([string]$t) @([regex]::Matches(("$t".ToLowerInvariant() -replace '\[[^\]]*\]', ' '), '[a-z0-9]{3,}') | ForEach-Object { $_.Value } | Where-Object { $stop -notcontains $_ } | ForEach-Object { $_ -replace '(ed|ing|s)$', '' } | Select-Object -Unique) }
    $c = @(& $words $Cause); if (-not $c.Count) { return $false }
    $f = @(& $words ($Failure -join ' '))
    return (@($c | Where-Object { $f -contains $_ }).Count / $c.Count) -ge 0.75
}

function Get-AiFactText {
    # The text of the E facts and of the A facts of a prompt, each as one string.
    param([string]$Prompt)
    $e = @(); $a = @()
    foreach ($m in [regex]::Matches($Prompt, '(?m)^([EA])\d+:\s*(.*)$')) { if ($m.Groups[1].Value -eq 'E') { $e += $m.Groups[2].Value } else { $a += $m.Groups[2].Value } }
    return [pscustomobject]@{ E = ($e -join ' '); A = ($a -join ' ') }
}

function Get-AiWordSource {
    # Of the words in a sentence that are not already in the failure: how many are new, and how many of them are only in the article facts.
    param([string]$Text, [string]$Known, [string]$EText, [string]$AText)
    $words = { param([string]$t) @([regex]::Matches("$t".ToLowerInvariant(), '[a-z0-9]{4,}') | ForEach-Object { $_.Value -replace '(ed|ing|s)$', '' } | Select-Object -Unique) }
    $stop = @('that', 'this', 'with', 'from', 'because', 'could', 'would', 'which', 'there', 'their', 'have', 'been', 'being', 'when', 'then', 'than', 'into', 'also', 'only', 'more', 'most', 'some', 'very', 'will', 'about', 'error', 'code', 'install', 'installation', 'installer', 'fail', 'failure', 'fatal', 'during', 'indicate', 'cause', 'due')
    $k = @(& $words $Known); $e = @(& $words $EText); $a = @(& $words $AText)
    $new = @(& $words $Text | Where-Object { $stop -notcontains $_ -and $k -notcontains $_ })
    return [pscustomobject]@{ New = $new.Count; OnlyA = @($new | Where-Object { $a -contains $_ -and $e -notcontains $_ }).Count }
}

function ConvertFrom-AiAnswer {
    # Checks an AI answer against the facts it got: fixed structure, evidence numbers, and nothing that was not in the input.
    # A step without evidence is a guess. Links, error codes and file names that were not in the input are removed.
    # The tool, not the AI, decides the certainty: logs of this device win over articles, and an article alone is never proof.
    param([string]$Answer, [string]$Prompt, [string[]]$Urls = @(), $Verdict, [string]$EvidenceLevel = '')
    $r = [pscustomobject]@{ Structured = $false; Failure = ''; FailureRefs = @(); Cause = ''; CauseRefs = @(); CauseIsSymptom = $false; CauseOpen = $false; CauseFromArticle = $false; NotCause = ''; NotCauseRefs = @(); Risk = ''; RiskRefs = @()
        Test = ''; TestRefs = @(); TestCommand = ''; Articles = [System.Collections.Generic.List[object]]::new(); Steps = @(); Certainty = ''; CertaintyGiven = ''; CertaintyWhy = ''; LoweredWhy = ''; Missing = ''
        Removed = (New-Object System.Collections.Generic.List[string]); Warnings = (New-Object System.Collections.Generic.List[string]); Text = '' }
    if (-not "$Answer".Trim()) { $r.Warnings.Add('The AI gave an empty answer.'); $r.Certainty = 'low'; return $r }
    $failed = $Verdict -and $Verdict.Status -eq 'FAILED'
    $ids = @([regex]::Matches($Prompt, '(?m)^([EA]\d+):') | ForEach-Object { $_.Groups[1].Value })
    $clean = {
        param([string]$t)
        $t = [regex]::Replace($t, 'https?://[^\s\)\]>"''<]+', [Text.RegularExpressions.MatchEvaluator] { param($m) $u = $m.Value.TrimEnd('.', ',', ';'); if ($Urls -contains $u) { $m.Value } else { $r.Removed.Add("link $u"); '[link removed]' } })
        $t = [regex]::Replace($t, '(?i)\b0x[0-9a-f]{8}\b', [Text.RegularExpressions.MatchEvaluator] { param($m) if ($Prompt.IndexOf($m.Value, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $m.Value } else { $r.Removed.Add("code $($m.Value)"); '[code removed]' } })
        $t = [regex]::Replace($t, '(?i)\b((?:exit|error|return|result)\s*code[:\s]+|error\s+|MSI error\s+)(-?\d{3,10})\b', [Text.RegularExpressions.MatchEvaluator] { param($m) if ([regex]::IsMatch($Prompt, "(?<!\d)$([regex]::Escape($m.Groups[2].Value))(?!\d)")) { $m.Value } else { $r.Removed.Add("code $($m.Groups[2].Value)"); "$($m.Groups[1].Value)[code removed]" } })
        $paths = @([regex]::Matches($t, '(?i)\b[a-z]:\\(?:[^\\/:*?"<>|\r\n]+\\)*[^\\/:*?"<>|\r\n\s]+\.[a-z0-9]{2,5}\b') | ForEach-Object { $_.Value })
        $bare = @([regex]::Matches($t, '(?i)(?<![\\\w.\-])[\w\-]+\.(dll|exe|msi|msp|mst|sys|ps1|dat|ini|xml|json|cab|bat|cmd|vbs|reg|cfg|config|iss|lic)\b') | ForEach-Object { $_.Value })
        foreach ($fn in @(@(Get-NamedFile $t) + $paths + $bare | Where-Object { $_ } | Sort-Object Length -Descending -Unique)) {
            $leaf = ($fn -split '\\')[-1]; if ($leaf -match $script:AiToolFiles) { continue }
            if ($Prompt.IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -lt 0 -and $t.Contains($fn)) { $t = $t.Replace($fn, '[file name removed]'); if (-not $r.Removed.Contains("file $leaf")) { $r.Removed.Add("file $leaf") } }
        }
        return $t
    }
    # The fact numbers of one line, in [E2, A1] or (E2), and the line without them. "E2, 3" means E2 and E3.
    $refRx = '[\[\(]\s*([EA]\d+(?:\s*(?:[,;/]|\band\b|\s)\s*[EA]?\d+)*)\s*[\]\)]'
    $take = {
        param([string]$t)
        $refs = [System.Collections.Generic.List[string]]::new()
        foreach ($m in [regex]::Matches($t, $refRx)) { $pre = 'E'; foreach ($x in ($m.Groups[1].Value -split '\s*(?:[,;/]|\band\b|\s)\s*')) { if ($x -match '^([EA])\d+$') { $pre = $Matches[1] } elseif ($x -match '^\d+$') { $x = "$pre$x" } else { continue }; if ($ids -contains $x -and -not $refs.Contains($x)) { $refs.Add($x) } } }
        $rest = ([regex]::Replace($t, $refRx, '')) -replace '(?i)\[\s*(?:[EA]|fact)\s+numbers?\s*\]', ''
        $rest = $rest.Trim().TrimEnd(',', ';').Trim()
        # A copied placeholder of the form, such as <one sentence: why it failed>, is no answer. Brackets around an answer are removed.
        if ($rest -match '^<\s*(one sentence|an action|the next action|one check|one risk|fits or does not fit|what information|only if a fact|low, medium or high)\b') { $rest = '' }
        elseif ($rest -match '^<(.+)>$') { $rest = $Matches[1].Trim() }
        return [pscustomobject]@{ Refs = $refs.ToArray(); Text = $rest }
    }
    $unsafe = '(?i)\b(disable|turn off|switch off|stop|uninstall|remove|bypass)\b.{0,40}\b(antivirus|defender|firewall|uac|user account control|applocker|app control|wdac|smartscreen|tamper protection|security software)\b|set-executionpolicy\s+(unrestricted|bypass)|\b(delete|clear)\b.{0,20}\b(event )?logs?\b|-e(nc(odedcommand)?)?\s+[A-Za-z0-9+/=]{16,}|\binvoke-expression\b|\biex\b|downloadstring|\b(iwr|irm|invoke-webrequest|invoke-restmethod)\b.{0,80}\|\s*(iex|invoke-expression)|remove-item\b.{0,80}-recurse|\bstop-process\b|\bset-mppreference\b|add-mppreference\b.{0,40}exclusion|\breg(\.exe)?\s+delete\b|\bbcdedit\b|\bformat(\.com)?\s+[a-z]:|\bcipher\s+/w|\bvssadmin\b.{0,20}delete|\bwevtutil\s+cl\b'
    # Advice that fits every failure. It counts only when a fact of this device asks for it.
    $generic = '(?i)^(?:try to |please )?(?:(?:restart|reboot)(?: the)? (?:device|computer|pc|machine|system)|re-?install(?:ing)? the app|(?:re-?deploy|redeploy|deploy) (?:the app )?again|(?:install|run) (?:all )?windows updates?|update windows|check (?:the )?(?:logs?|event viewer|event logs?)|contact (?:the )?(?:vendor|software vendor|support|microsoft)|sync (?:the device )?again|clear (?:the )?(?:cache|temp(?:orary)? files)|run sfc|run dism|make sure (?:the )?(?:device|computer) (?:meets|is up to date))\b'
    $text = (Format-AiText $Answer) -replace '(?s)<think>.*?</think>', ''
    $steps = [System.Collections.Generic.List[object]]::new(); $inSteps = $false
    foreach ($raw in ($text -split "`r?`n")) {
        $l = $raw.Trim().TrimStart('*', '#', ' ').Replace('**', ''); if (-not $l) { continue }
        if ($l -match '^(?i)(failure|what failed|result|cause|ursache|not the cause|ruled out|risk|test|next test|certainty|confidence|missing|what is missing)\s*[:\-]\s*(.*)$') {
            $label = $Matches[1].ToLowerInvariant(); $val = $Matches[2].Trim(); $inSteps = $false
            if ($label -match '^(failure|what failed|result|cause|ursache|not the cause|ruled out|risk|test|next test)$' -and $val -and -not (& $take $val).Text -and @((& $take $val).Refs).Count) { $r.Warnings.Add("The AI wrote only fact numbers under $($label.ToUpperInvariant()), no sentence.") }
            switch -Regex ($label) {
                '^(failure|what failed|result)$' { $x = & $take $val; $r.Failure = & $clean $x.Text; $r.FailureRefs = $x.Refs }
                '^(cause|ursache)$' { $x = & $take $val; $r.Cause = & $clean $x.Text; $r.CauseRefs = $x.Refs }
                '^(not the cause|ruled out)$' { $x = & $take $val; if ($x.Text -notmatch '^(?i)(none|nothing|n/a|-)\.?$') { $r.NotCause = & $clean $x.Text; $r.NotCauseRefs = $x.Refs } }
                '^risk$' { $x = & $take $val; if ($x.Text -notmatch '^(?i)(none|nothing|no risk|n/a|-)\.?$') { $r.Risk = & $clean $x.Text; $r.RiskRefs = $x.Refs } }
                '^(test|next test)$' { $x = & $take $val; if ($x.Text -match $unsafe) { $r.Warnings.Add('The test of the AI was removed, because it would weaken a security setting or remove evidence.') } else { $r.Test = & $clean $x.Text; $r.TestRefs = $x.Refs; $r.TestCommand = Split-StepCommand $r.Test } }
                '^(certainty|confidence)$' {
                    if ($val -match '(?i)\b(low|medium|high)\b') { $r.CertaintyGiven = $Matches[1].ToLowerInvariant() }
                    $why = (& $clean ($val -replace '(?i)^\s*<?\s*(low|medium|high)\s*>?\s*[-:,.]?\s*', '' -replace '^(?i)because\s+', '')).Trim()
                    $r.CertaintyWhy = if ($why) { $why.Substring(0, 1).ToUpperInvariant() + $why.Substring(1) } else { '' }
                }
                default { $r.Missing = & $clean $val }
            }
            continue
        }
        if ($l -match '^\[?(A\d+)\]?\s*[:\-]\s*(.+)$' -and $ids -contains $Matches[1]) {
            # The opinion of the AI about one article.
            $id = $Matches[1]; $why = & $clean $Matches[2].Trim()
            $fits = if ($why -match "(?i)\b(does not|doesn't|do not|don't|not)\s+fit|\bunrelated\b|\banother (incident|case|product|problem|error)\b|\bnot relevant\b|\bno fit\b|\bdifferent (case|problem|product|error)\b") { $false } elseif ($why -match '(?i)\bfits?\b|\brelevant\b|\bmatches\b') { $true } else { $null }
            $r.Articles.Add([pscustomobject]@{ Id = $id; Fits = $fits; Why = $why; Title = ''; Url = '' }); continue
        }
        if ($l -match '^(?i)steps?\s*:?\s*$') { $inSteps = $true; continue }
        $body = $null
        if ($l -match '^(?i)step\s*\d*\s*[:\-.)]\s*(.+)$') { $body = $Matches[1] } elseif ($inSteps -and $l -match '^(\d+[.)]|-)\s*(.+)$') { $body = $Matches[2] }
        if ($null -eq $body) { continue }
        $x = & $take $body
        if ($x.Text -match $unsafe) { $r.Warnings.Add('A step of the AI was removed, because it would weaken a security setting or remove evidence.'); continue }
        $hasE = @($x.Refs | Where-Object { $_ -like 'E*' }).Count -gt 0
        $t = & $clean $x.Text
        $steps.Add([pscustomobject]@{ Text = $t; Refs = $x.Refs; Guess = -not $x.Refs.Count; ArticleOnly = ($x.Refs.Count -and -not $hasE); Generic = ($t -match $generic -and -not $hasE); Command = (Split-StepCommand $t) })
    }
    $r.Steps = @($steps | Select-Object -First 5); $r.Structured = [bool]($r.Cause -or $r.Failure -or $r.Steps.Count)
    if (-not $r.Structured) { $r.Text = & $clean $text; if ($r.Text -match $unsafe) { $r.Text = ''; $r.Warnings.Add('The answer was not shown, because it would weaken a security setting or remove evidence.') }; $r.Warnings.Add('The AI did not answer in the fixed structure, so the whole answer counts as a guess.') }

    # Root cause or only the symptom? A cause that repeats the failure explains nothing.
    if ($r.Cause) {
        if ($r.Cause -match '(?i)\bnot (proven|known|clear|shown|certain)\b|\bunknown\b|\bcannot be (determined|found|said)\b|\bnot enough (facts|information|evidence)\b|\bno fact (shows|names)\b') { $r.CauseOpen = $true }
        elseif ($failed -and (Test-AiSymptom $r.Cause @($r.Failure, $Verdict.Headline, $(if ($Verdict.Code) { "$($Verdict.Code.Title) $($Verdict.Code.Display)" })))) { $r.CauseIsSymptom = $true; $r.Warnings.Add('The cause of the AI only repeats the failure. The real cause is still open.') }
    }
    # What the tool proved or ruled out helps the AI to say what is not the cause. It is no proof for a cause.
    $toolIds = @([regex]::Matches($Prompt, '(?m)^(E\d+): (?:Proven|Ruled out) by the tool:') | ForEach-Object { $_.Groups[1].Value })
    $causeE = @($r.CauseRefs | Where-Object { $_ -like 'E*' -and $toolIds -notcontains $_ }).Count -gt 0; $causeTool = -not $causeE -and @($r.CauseRefs | Where-Object { $toolIds -contains $_ }).Count -gt 0
    $stepE = @($r.Steps | Where-Object { @($_.Refs | Where-Object { $_ -like 'E*' -and $toolIds -notcontains $_ }).Count }).Count -gt 0
    if ($failed -and $r.Cause -and -not $r.CauseOpen -and -not $causeE -and @($r.CauseRefs).Count) { $r.Warnings.Add($(if ($causeTool) { 'The AI takes its cause only from a conclusion of the tool. That is no proof.' } else { 'The AI takes its cause only from an article. An article is context, not proof for this device.' })) }
    if ($failed -and $r.Failure -and -not @($r.FailureRefs | Where-Object { $_ -like 'E*' }).Count) { $r.Warnings.Add('The AI names no log line of this device for the failure.') }
    # A cause can name E facts and still take its explanation from an article: then most of its new words are only in the A facts.
    if ($failed -and $r.Cause -and -not $r.CauseOpen -and -not $r.CauseIsSymptom -and $causeE -and @($r.CauseRefs | Where-Object { $_ -like 'A*' }).Count) {
        $src = Get-AiFactText $Prompt
        $known = "$($r.Failure) $($Verdict.Headline) $(if ($Verdict.Code) { "$($Verdict.Code.Title) $($Verdict.Code.Display)" })"
        $from = Get-AiWordSource $r.Cause $known $src.E $src.A
        if ($from.New -ge 3 -and $from.OnlyA -ge [math]::Ceiling($from.New * 0.6)) { $r.CauseFromArticle = $true; $r.Warnings.Add("The explanation in the cause comes from an article ($(@($r.CauseRefs | Where-Object { $_ -like 'A*' }) -join ', ')), not from a log of this device.") }
    }

    # Exit code 0 is not a successful installation: the detection rule decides.
    foreach ($sent in ("$($r.Failure). $($r.Cause). $($r.Text). $(@($r.Steps | ForEach-Object { $_.Text }) -join '. ')" -split '(?<=[.;!?])\s+')) {
        if ($failed -and $sent -match '(?i)\b(exit|return) ?code\b[^.;]{0,12}?\b0\b' -and $sent -match '(?i)\b(success|succeeded|successful(ly)?|installed|worked|was fine|without (an )?error)\b' -and $sent -notmatch "(?i)\b(not|no|never|but|however|although|only|wasn't|isn't|didn't)\b") { $r.Warnings.Add('The AI reads exit code 0 as a successful installation. Exit code 0 only means that the installer ended. The detection rule decides if the app is installed.'); break }
    }
    # Does the AI contradict the logs? The logs win.
    if ($failed -and "$($r.Failure) $($r.Cause) $($r.Text)" -match '(?i)\b(installed successfully|was successful|succeeded|no (problem|error) (was )?found)\b' -and "$($r.Failure) $($r.Cause) $($r.Text)" -notmatch "(?i)\b(not|but|although|however)\b[^.]{0,40}\b(installed successfully|was successful|succeeded)\b") { $r.Warnings.Add("The AI says it worked, but the logs show that it failed. The logs win.") }
    if ($failed -and $r.Cause -and -not $r.CauseOpen) {
        $words = @{ Download = '(?i)download|content|delivery optimi[sz]ation|hash|unzip|decrypt'; Detection = '(?i)detection'; Requirements = '(?i)requirement|applicab'; Installer = '(?i)installer|exit code|setup|msi|custom action|psadt|script' }
        $own = $words[$Verdict.Stage]
        if ($own -and $r.Cause -notmatch $own) {
            $other = @($words.Keys | Where-Object { $_ -ne $Verdict.Stage -and $r.Cause -match $words[$_] })
            if ($other.Count -eq 1) { $r.Warnings.Add("The AI blames the $($other[0].ToLowerInvariant()) step, but the logs show that the $($Verdict.Stage.ToLowerInvariant()) step failed. The logs win.") }
        }
    }

    # Certainty by fixed rules: what the AI says is only the upper limit.
    $max = 'high'; $why = ''
    if (-not $r.Structured) { $max = 'low'; $why = 'it did not use the fixed form' }
    elseif ($failed -and $r.CauseOpen) { $max = 'low'; $why = 'it says itself that the facts do not prove the cause' }
    elseif ($failed -and $r.CauseIsSymptom) { $max = 'low'; $why = 'its cause only repeats the failure' }
    elseif ($failed -and $r.Cause -and -not $causeE) {
        if (@($r.CauseRefs).Count) { $max = 'low'; $why = if ($causeTool) { 'its cause rests only on a conclusion of the tool' } else { 'its cause rests only on articles' } }
        elseif ($stepE) { $max = 'medium'; $why = 'its cause names no fact, only its steps do' }
        else { $max = 'low'; $why = 'it names no fact of this device' }
    }
    elseif ($r.Steps.Count -and -not @($r.Steps | Where-Object { -not $_.Guess }).Count) { $max = 'low'; $why = 'it named no evidence for its steps' }
    elseif ($failed -and $EvidenceLevel -and $EvidenceLevel -ne 'high') { $max = 'medium'; $why = 'no log of this attempt names the cause directly' }
    $rank = @{ low = 0; medium = 1; high = 2 }
    $given = if ($r.CertaintyGiven) { $r.CertaintyGiven } else { 'low' }
    if ($rank[$given] -gt $rank[$max]) { $r.Certainty = $max; $r.LoweredWhy = $why; $r.Warnings.Add("The AI said its certainty is $given. The tool set it to $max, because $why.") } else { $r.Certainty = $given }
    return $r
}

function Get-AiArticle {
    # The articles sent to the AI as A1, A2, A3, in the same order as New-AiFacts chose them.
    param($Analysis)
    return @(Get-ArticleReview $Analysis | Where-Object { $_.Fits -and ($_.Excerpt -or $_.Advice) } | Select-Object -First 3)
}

function Get-AiReview {
    # The AI opinion as shown in the tab: who answered, the checked answer, its certainty and what does not fit.
    # EvidenceLevel is the certainty that the logs and articles give. The AI can never be more certain than its own facts allow.
    param($Analysis, [string]$EvidenceLevel = '')
    $aiRev = $Analysis.Ai
    if (-not $aiRev) { return $null }
    $urls = @($Analysis.Web.Articles | Where-Object { $_ } | ForEach-Object { $_.Url })
    $check = if ($aiRev.Used) { ConvertFrom-AiAnswer $aiRev.Answer $aiRev.Prompt $urls $Analysis.Verdict $EvidenceLevel } else { $null }
    if ($check -and $check.Articles.Count) {
        $sent = @(Get-AiArticle $Analysis)
        foreach ($x in $check.Articles) { $i = [int]($x.Id.Substring(1)) - 1; if ($i -ge 0 -and $i -lt $sent.Count) { $x.Title = $sent[$i].Title; $x.Url = $sent[$i].Url } }
    }
    [pscustomobject]@{ Used = [bool]$aiRev.Used; Engine = $aiRev.Engine; Model = $aiRev.Model; Cloud = [bool]$aiRev.Cloud; Problem = $aiRev.Problem; Prompt = $aiRev.Prompt; Check = $check }
}

#endregion
#region solution

function Split-StepCommand {
    # A command in a step is shown on its own line, so it can be copied.
    param([string]$Text)
    $m = [regex]::Match($Text, '(?i)(?:^|[\s(:])((?:winget|msiexec(?:\.exe)?|psexec(?:64)?(?:\.exe)?|sc\.exe|reg(?:\.exe)? (?:query|export)|Get-[A-Z][A-Za-z]+|Start-Service|Restart-Service|Add-AppxPackage|Remove-AppxPackage|Test-NetConnection|Start-Process|Unblock-File)\b[^()]*?)(?=\)|\.\s|\.$|;|$)')
    if ($m.Success) { return $m.Groups[1].Value.Trim().TrimEnd(',') }
    return ''
}

function Get-SolutionStep {
    # The steps, the most likely fix first. Every step has its source.
    param($Analysis, [object[]]$Articles, $AiReview, $Votes)
    $an = $Analysis; $v = $an.Verdict; $list = [System.Collections.Generic.List[object]]::new(); $seen = @{}
    $add = {
        param([string]$Text, [string]$Kind, [string]$Ref = '', [string]$Url = '', [string]$Note = '')
        $t = "$Text".Trim(); if (-not $t) { return }
        $k = ($t.ToLowerInvariant() -replace '[^a-z0-9]', ''); $k = $k.Substring(0, [math]::Min(70, $k.Length)); if ($seen[$k]) { return }; $seen[$k] = $true
        # The origin stays with the step: the kind of source and the exact line, note or article it comes from.
        $list.Add([pscustomobject]@{ Text = $t; Kind = $Kind; Source = $script:StepKind[$Kind].Text; Origin = $(if ($Ref) { "$($script:StepKind[$Kind].Text): $Ref" } else { "$($script:StepKind[$Kind].Text)" }); Ref = $Ref; Url = $(if ($Url -match '^https://') { $Url } else { '' }); Command = (Split-StepCommand $t); Note = $Note; Order = $list.Count; Rank = $script:StepKind[$Kind].Rank })
    }
    $c = [Globalization.CultureInfo]::InvariantCulture
    foreach ($x in @($Votes | Where-Object { $_.Result -eq 'worked' })) { foreach ($s in @($x.Steps)) { & $add $s 'Database' "It worked on $($x.When)$(if ($x.App) { " for $($x.App)" })." } }
    $k = $an.Known
    if ($k -and $k.Issue) {
        if ($k.Issue.MyNote) { & $add "Your fix last time: $($k.Issue.MyNote)" 'Database' "Your note, saved $("$($k.Issue.LastSeen)".Substring(0, [math]::Min(10, "$($k.Issue.LastSeen)".Length)))" }
        if ($k.Issue.FixFound) { & $add "It worked last time after this change: $($k.Issue.FixFound -replace "`n", '; ')" 'Database' 'Found by comparing the app settings of the failed and the successful test' }
    }
    foreach ($o in @($(if ($k) { $k.Others }))) { if ($o.MyNote) { & $add "Fix of the same cause in $($o.Name): $($o.MyNote)" 'Database' "Your note for $($o.Name)" } }
    $ruleHint = @($an.Rules | Where-Object { $_.Hint } | ForEach-Object { $_.Hint }); $codeFix = @(if ($v.Code) { $v.Code.Fix }); $first = @(Get-DecisiveLine $an 14) | Where-Object { $_.First } | Select-Object -First 1
    $logRef = if ($first) { "$($first.File)$(if ($first.Line) { ", line $($first.Line)" }): $(Limit-Line $first.Text 120)" } else { 'From the Intune log' }
    foreach ($f in @($an.Suspect | Where-Object { $_ -and $_.Named } | ForEach-Object { $_.Fix })) { & $add $f 'Log' "Suspected file named by $($an.Suspect.Source)" }
    # A message of Windows Installer in the MSI log is the real cause. 1603 is only the result of it.
    foreach ($pl in @($an.PackageLogs | Where-Object { $_ -and $_.InWindow -and $_.Kind -eq 'MSI log' -and $_.Code })) {
        $mi = Get-MsiMessageInfo $pl.Code; $what = if ($pl.PSObject.Properties['CustomAction'] -and $pl.CustomAction) { " The custom action $($pl.CustomAction)." } else { '' }
        & $add "Fix the cause that Windows Installer names: message $($pl.Code), $($mi.Title).$what The exit code of the installer is only the result of it." 'Log' "$($pl.Name): $(Limit-Line "$(@($pl.Lines | Where-Object { $_ -match "\b$($pl.Code)\b" })[0])" 140)" $mi.Url
    }
    $hasMsi = @($an.PackageLogs | Where-Object { $_ -and $_.Kind -eq 'MSI log' -and $_.InWindow }).Count -gt 0
    foreach ($f in @($v.Fix)) {
        if (-not $f) { continue }
        # A step that points to a log this case does not have helps nobody.
        if (($f -like 'Read the MSI log findings*' -and -not $hasMsi) -or ($f -like 'No MSI log?*' -and $hasMsi)) { continue }
        if ($ruleHint -contains $f) { & $add $f 'Device' 'Detection rule compared with this device' }
        elseif ($codeFix -contains $f) { & $add $f 'Reference' "Error code $($v.Code.Display): $($v.Code.Title)" $v.Code.Url }
        else { & $add $f 'Log' $logRef }
    }
    foreach ($a in @($Articles | Where-Object { $_.Fits -and $_.Advice } | Select-Object -First 3)) { & $add $a.Advice $(if ($a.Tier -eq 'Microsoft') { 'Microsoft' } else { 'Blog' }) "$($a.Source): $(Limit-Line $a.Title 90)" $a.Url }
    # Only AI steps that a log line of this device supports. Guesses, general advice and steps from articles alone stay in the AI block.
    if ($AiReview -and $AiReview.Check) { foreach ($s in @($AiReview.Check.Steps | Where-Object { -not $_.Guess -and -not $_.Generic -and -not $_.ArticleOnly })) { & $add $s.Text 'AI' "Based on $($s.Refs -join ', ') of the facts sent to the AI" } }
    # What did not help last time comes last.
    $no = @($Votes | Where-Object { $_.Result -eq 'not helped' } | ForEach-Object { $_.Steps }); $nk = @($no | ForEach-Object { $x = ("$_".ToLowerInvariant() -replace '[^a-z0-9]', ''); $x.Substring(0, [math]::Min(70, $x.Length)) })
    foreach ($s in $list) { $x = ($s.Text.ToLowerInvariant() -replace '[^a-z0-9]', ''); if ($nk -contains $x.Substring(0, [math]::Min(70, $x.Length)) -and $s.Kind -ne 'Database') { $s.Rank = 9; $s.Note = 'You said this did not help last time.' } }
    return @($list | Sort-Object Rank, Order | Select-Object -First 8)
}

# The certainty table. The first rule that is met decides. Published in the README and in the window (menu: Certainty rules).
$script:CertaintyRules = @(
    @('Vote', 'high', 'You confirmed a fix with "It worked" for the same specific error, the same app and the same version.'),
    @('Block', 'high', 'AppLocker or App Control logged a block of a file of this app in the attempt time.'),
    @('MsiCustomAction', 'medium', 'The MSI log names error 1720 or 1722: a custom action of the vendor failed.'),
    @('MsiError', 'high', 'The MSI log of this attempt names a Windows Installer error.'),
    @('Rule', 'high', 'Detection stage: the detection rule was compared with this device and does not match.'),
    @('SuspectHigh', 'high', 'A log names the file that is missing, locked or blocked.'),
    @('StoreNotFound', 'high', 'The Store search found no package with this ID.'),
    @('VoteOther', 'medium', 'You confirmed a fix before, but for an error that is not specific or for another version.'),
    @('Timeout', 'medium', 'No exit code within the time limit.'),
    @('Psadt', 'medium', 'The PSAppDeployToolkit log shows the failed command, but not why.'),
    @('Suspect', 'medium', 'A log names a file, with lower certainty.'),
    @('Note', 'medium', 'Your note for the same error, not confirmed with "It worked".'),
    @('Code', 'medium', 'The meaning of the exit code is documented, but no installer log shows the reason.'),
    @('Article', 'medium', 'An article describes the same error, but no log of this attempt confirms it.'),
    @('None', 'low', 'No log names the reason.')
)

function Get-CertaintyRule { $i = 0; foreach ($r in $script:CertaintyRules) { $i++; [pscustomobject]@{ Order = $i; Name = $r[0]; Level = $r[1]; Rule = $r[2] } } }

function Get-CertaintyBlock { New-Block 'Certainty rules' @(foreach ($r in Get-CertaintyRule) { New-Line "$($r.Order). $($r.Rule)" -Mark $r.Level -Tone $(switch ($r.Level) { 'high' { 'Good' } 'medium' { 'Warn' } default { 'Dim' } }) }) }

function Get-SolutionCertainty {
    # High, medium or low, and why. Based on the kind of evidence, never on how sure an AI sounds.
    # Every rule of the certainty table is checked; the first one met decides, the others are named as "also met".
    param($Analysis, [object[]]$Steps, [object[]]$Articles, [object[]]$Votes)
    $an = $Analysis; $v = $an.Verdict
    if ($v.Status -ne 'FAILED') { return [pscustomobject]@{ Level = ''; Why = ''; Rule = ''; Met = @() } }
    $msi = $an.PackageLogs | Where-Object { $_.InWindow -and $_.Kind -eq 'MSI log' -and $_.Code } | Select-Object -First 1
    $block = if ($v.From) { $an.Events | Where-Object { $_.Block -and $_.Related } | Select-Object -First 1 } else { $null }
    # A rule that does not match after a failed installer is the expected result, not the cause. It counts only in the detection stage.
    $rule = if ($v.Stage -eq 'Detection') { $an.Rules | Where-Object { $_.Result -eq 'No match' -and $_.Hint } | Select-Object -First 1 } else { $null }
    $psadt = $an.PackageLogs | Where-Object { $_.InWindow -and $_.PSObject.Properties['Detail'] -and $_.Detail -and $_.Kind -like 'PSADT*' } | Select-Object -First 1
    # A vote raises the certainty only when the error is specific and the same app version was rated.
    $sig = Get-IssueSignature $an; $ver = Get-TestVersion $an; $worked = @($Votes | Where-Object { $_.Result -eq 'worked' })
    $fit = @($worked | Where-Object { $sig -and $sig.Specific -and -not $_.App -and $_.PSObject.Properties['Version'] -and $_.Version -and $_.Version -eq $ver })
    $met = [ordered]@{
        Vote = $fit.Count -gt 0; Block = [bool]$block; MsiCustomAction = [bool]($msi -and "$($msi.Code)" -in '1720', '1722'); MsiError = [bool]$msi; Rule = [bool]$rule
        SuspectHigh = [bool]($an.Suspect -and $an.Suspect.Named -and $an.Suspect.Certainty -eq 'high'); StoreNotFound = "$($v.Why)" -match 'found (0|no) packages'; VoteOther = $worked.Count -gt 0
        Timeout = $v.Headline -match 'did not finish'; Psadt = [bool]$psadt; Suspect = [bool]($an.Suspect -and $an.Suspect.Named); Note = [bool]($an.Known -and $an.Known.Issue -and $an.Known.Issue.MyNote)
        Code = [bool]($v.Code -and $v.Code.Known); Article = @($Articles | Where-Object { $_.Fits }).Count -gt 0; None = $true
    }
    $rules = @(Get-CertaintyRule); $hit = @($rules | Where-Object { $met[$_.Name] })[0]
    $why = switch ($hit.Name) {
        'Vote' { "You confirmed this fix with `"It worked`" for the same error and version $ver." }
        'Block' { "$($block.Log) wrote that it blocked a file of this app." }
        'MsiCustomAction' { "The MSI log names error $($msi.Code): a custom action of the vendor failed. Why it failed is inside the custom action, not in the log." }
        'MsiError' { "The MSI log of this attempt names error $($msi.Code)." }
        'Rule' { 'The detection rule was compared with this device and does not match.' }
        'SuspectHigh' { "A log names the file: $($an.Suspect.Source)." }
        'StoreNotFound' { 'The Store search in AgentExecutor.log found no package with this ID.' }
        'VoteOther' { 'You confirmed a fix before, but the error is not specific or it was another version, so it is not proof for this test.' }
        'Timeout' { 'No exit code was logged within the time limit. Why the installer waited is not in the logs.' }
        'Psadt' { 'The PSAppDeployToolkit log shows the command that failed, but not why.' }
        'Suspect' { "A log names a file, certainty $($an.Suspect.Certainty)." }
        'Note' { 'Your database has a note for the same error. It was not confirmed with "It worked".' }
        'Code' { "The meaning of $($v.Code.Display) is documented, but no installer log of this attempt shows the reason behind it." }
        'Article' { 'An article describes the same error, but no log of this attempt confirms the cause.' }
        default { 'No log names the reason. The steps below are the next tests, not a proven fix.' }
    }
    $also = @($rules | Where-Object { $_.Name -ne $hit.Name -and $_.Name -ne 'None' -and $_.Name -ne 'VoteOther' -and $met[$_.Name] } | ForEach-Object { "$($_.Order)" })
    $why = "$why (Rule $($hit.Order) of the certainty table$(if ($also.Count) { "; also met: rule $($also -join ', ')" }).)"
    return [pscustomobject]@{ Level = $hit.Level; Why = $why; Rule = "$($hit.Order). $($hit.Rule)"; Met = @($rules | Where-Object { $met[$_.Name] -and $_.Name -ne 'None' } | ForEach-Object { $_.Rule }) }
}

function Get-CauseText {
    param($Analysis)
    $v = $Analysis.Verdict; $s = $Analysis.Suspect
    if ($v.Status -ne 'FAILED') { return "$($v.Headline)." -replace '\.\.$', '.' }
    if ($s -and $s.Named -and $s.Certainty -eq 'high') { return $s.Line }
    $c = "$($v.Headline)".TrimEnd('.')
    if ($v.Code -and $c -notmatch [regex]::Escape("$($v.Code.Code)") -and $c -notmatch [regex]::Escape($v.Code.Hex)) { $c += " (code $($v.Code.Display))" }
    return "$c."
}

function Get-Solution {
    # Everything for the tab "Logs & solution". Works without internet and without AI.
    param($Analysis)
    $an = $Analysis; $v = $an.Verdict
    $articles = @(Get-ArticleReview $an); $votes = @(Get-SolutionVote $an)
    # The certainty comes from the logs and articles only, so it is known before the AI answer is checked against it.
    $cert = Get-SolutionCertainty $an @() $articles $votes
    $aiRev = Get-AiReview $an $cert.Level
    $steps = @(if ($v.Status -eq 'FAILED') { Get-SolutionStep $an $articles $aiRev $votes })
    $warn = @(if ($v.Status -ne 'FAILED') { @($v.Why | Where-Object { $_ -match '^(?i)warning' }) + @($v.Fix | Where-Object { $_ }) })
    [pscustomobject]@{
        Status = $v.Status; Final = $v.Final; Cause = (Get-CauseText $an); Steps = $steps; Certainty = $cert.Level; CertaintyWhy = $cert.Why; CertaintyRule = $cert.Rule; CertaintyMet = $cert.Met
        Logs = @(Get-LogRow $an); Lines = @(Get-DecisiveLine $an); Missing = @(Get-MissingLog $an); Articles = $articles; Web = $an.Web; Ai = $aiRev
        Next = $(if ($v.Status -eq 'FAILED') { Get-NextTest $an } else { $null }); Votes = $votes; CanVote = ($v.Status -eq 'FAILED' -and [bool]$script:DbPath -and [bool](Get-IssueSignature $an)); Warnings = $warn
    }
}

#endregion
#region votes

function Get-SolutionVote {
    # "It worked" and "Did not help" from earlier tests of the same error, this app first.
    param($Analysis)
    if (-not $script:DbPath) { return @() }
    $sig = Get-IssueSignature $Analysis; if (-not $sig) { return @() }
    $key = Get-AppKey $Analysis.State.Name
    try {
        $rows = @(Invoke-Db { param($sql) & $sql 'SELECT v.AppKey, v.Result, v.Steps, v.Voted, v.Version, a.Name FROM Vote v LEFT JOIN App a ON a.AppKey = v.AppKey WHERE v.Fingerprint = ? ORDER BY (v.AppKey = ?) DESC, v.Voted DESC LIMIT 6' $sig.Fingerprint $key })
        foreach ($r in $rows) {
            if ($r.AppKey -ne $key -and -not $sig.Specific) { continue }
            [pscustomobject]@{ Result = $r.Result; Steps = @(ConvertFrom-JsonList $r.Steps | ForEach-Object { "$_" }); When = "$($r.Voted)".Substring(0, [math]::Min(10, "$($r.Voted)".Length)); Version = "$($r.Version)"; App = $(if ($r.AppKey -ne $key) { $r.Name } else { '' }) }
        }
    } catch { Write-ToolError 'Votes' $_; return @() }
}

function Save-SolutionVote {
    # Saves if the shown solution worked. Returns a sentence for the window.
    param($Analysis, $Solution, [ValidateSet('worked', 'not helped')][string]$Result)
    if (-not $script:DbPath) { return 'Not saved: the database is not available.' }
    $sig = Get-IssueSignature $Analysis; if (-not $sig) { return 'Not saved: only a real failed attempt can be rated.' }
    $steps = @($Solution.Steps | Where-Object { $_.Kind -ne 'Database' -and $_.Rank -lt 9 } | Select-Object -First 3 | ForEach-Object { $_.Text })
    if (-not $steps.Count) { $steps = @($Solution.Steps | Select-Object -First 1 | ForEach-Object { $_.Text }) }
    if (-not $steps.Count) { return 'Not saved: there was no step to rate.' }
    $json = ConvertTo-Json -Compress -InputObject @($steps | ForEach-Object { Protect-Text $_ $script:DbWords })
    try {
        Invoke-Db { param($sql) & $sql 'INSERT INTO Vote (AppKey, Fingerprint, Result, Steps, Voted, Version) VALUES (?, ?, ?, ?, ?, ?)' (Get-AppKey $Analysis.State.Name) $sig.Fingerprint $Result $json (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) (Get-TestVersion $Analysis) } | Out-Null
        return $(if ($Result -eq 'worked') { 'Saved. Next time this fix comes first.' } else { 'Saved. Next time these steps come last.' })
    } catch { Write-ToolError 'Save vote' $_; return "Not saved: $($_.Exception.GetBaseException().Message)" }
}

#endregion
#region output

function Get-NoArticleText {
    # Why there is no article list, in one line.
    param($Solution)
    if ($NoWeb) { return 'Not searched, because the tool runs with -NoWeb.' }
    if ($Solution.Status -eq 'FAILED') { return 'Not searched yet.' }
    return 'Not searched, because nothing failed.'
}

function Get-NoAiText {
    # Why there is no AI answer, and how to get one. The tab is useful without it.
    param($Solution, [switch]$Window)
    if ($Ai -eq 'Off') { return 'The AI is switched off (-Ai Off). To use it, start the tool without -Ai Off and set it up once: Settings > AI settings (free local AI, or Copilot with your company account).' }
    if ($Solution.Status -ne 'FAILED') { return $(if ($Window) { 'Nothing failed, so no AI was asked. Click Ask AI if you want a second opinion.' } else { 'Nothing failed, so no AI was asked.' }) }
    return $(if ($Window) { 'No AI was asked. Click Ask AI, or set it up once: Settings > AI settings.' } else { 'No AI was asked. Set it up once: Settings > AI settings in the window, or C in the console version.' })
}

function Get-AiOpinionRow {
    # The AI opinion as rows: the same for the tab, the HTML report, the text file and the console.
    # Every row says what kind of support it has: a log line of this device, only an article, general advice or a guess.
    param($Solution, [switch]$Window)
    $s = $Solution; $aiRev = $s.Ai
    $row = { param([string]$Text, [string]$Sub = '', [string]$Tone = '', [string]$Mark = '') [pscustomobject]@{ Text = $Text; Sub = $Sub; Tone = $Tone; Mark = $Mark } }
    $ev = { param($refs) if (@($refs).Count) { "Evidence: $(@($refs) -join ', ')" } else { 'No fact named' } }
    if (-not $aiRev) { & $row (Get-NoAiText $s -Window:$Window) '' 'Dim'; return }
    if (-not $aiRev.Used) { & $row $aiRev.Problem '' 'Warn'; return }
    $k = $aiRev.Check; $failed = $s.Status -eq 'FAILED'
    $who = if ($aiRev.Cloud) { "$($aiRev.Engine), with your account" } else { "$($aiRev.Engine), model $($aiRev.Model), on this device" }
    & $row "$who. Not verified." "Certainty: $($k.Certainty)$(if ($k.LoweredWhy) { ", the AI said $($k.CertaintyGiven)" } elseif ($k.CertaintyWhy) { ". $($k.CertaintyWhy)" })" 'Warn'
    if ($k.Failure) { & $row $k.Failure "$(if ($failed) { 'What failed' } else { 'What the logs show' }), says the AI. $(& $ev $k.FailureRefs)" }
    if ($k.Cause) {
        $byLog = @($k.CauseRefs | Where-Object { $_ -like 'E*' }).Count -gt 0
        $sub = if ($k.CauseOpen) { 'Cause: the AI says the facts do not prove it.' } elseif ($k.CauseIsSymptom) { 'Cause, says the AI. It only repeats the failure, so the real cause is still open.' } elseif ($k.CauseFromArticle) { "Cause, says the AI. $(& $ev $k.CauseRefs). The explanation comes from an article, not from a log of this device." } elseif (-not $byLog) { "Cause, says the AI. $(if (@($k.CauseRefs).Count) { 'Only an article supports it, not a log of this device.' } else { 'No fact named.' })" } else { "Cause, says the AI. $(& $ev $k.CauseRefs)" }
        & $row $k.Cause $sub $(if ($k.CauseOpen -or $k.CauseIsSymptom -or -not $byLog) { 'Dim' } else { '' })
    }
    if ($k.Risk) { & $row $k.Risk "Risk for production, says the AI. $(& $ev $k.RiskRefs)" }
    if ($k.NotCause) { & $row $k.NotCause "Not the cause, says the AI. $(& $ev $k.NotCauseRefs)" 'Dim' }
    $n = 0
    foreach ($x in $k.Steps) {
        $n++
        $sub = if ($x.Guess) { 'Guess: the AI named no evidence for this step' } elseif ($x.Generic) { 'General advice, not tied to this failure' } elseif ($x.ArticleOnly) { "Only an article supports this ($($x.Refs -join ', ')), not a log of this device" } else { & $ev $x.Refs }
        & $row $x.Text $sub $(if ($x.Guess -or $x.Generic -or $x.ArticleOnly) { 'Dim' } else { '' }) "$n"
        if ($x.Command) { & $row $x.Command '' 'Mono' ' ' }
    }
    if ($k.Test) { & $row $k.Test "Test suggested by the AI. $(& $ev $k.TestRefs)"; if ($k.TestCommand) { & $row $k.TestCommand '' 'Mono' ' ' } }
    foreach ($x in $k.Articles) { & $row "$($x.Id)$(if ($x.Title) { ", $(Limit-Line $x.Title 80)" }): $($x.Why)" "The AI on this article: $(if ($x.Fits -eq $true) { 'fits' } elseif ($x.Fits -eq $false) { 'does not fit' } else { 'not clear' })" 'Dim' }
    if ($k.Text) { & $row $k.Text 'Free text of the AI, a guess' 'Dim' }
    if ($k.Missing) { & $row $k.Missing 'What is missing, says the AI' 'Dim' }
    foreach ($x in $k.Warnings) { & $row $x '' 'Warn' }
    # An invented link is named by its host only, so nobody copies it from here.
    if ($k.Removed.Count) { & $row "Removed, because it was not in the facts: $((@($k.Removed | Select-Object -Unique | ForEach-Object { if ($_ -match '^link (https?://([^/\s]+)\S*)') { "a link to $($Matches[2])" } else { $_ } }) | Select-Object -Unique) -join ', ')" '' 'Dim' }
}

function Get-AiArticleNote {
    # What the AI said about one article, for the list of articles.
    param($Solution, [string]$Url)
    if (-not $Url -or -not $Solution.Ai -or -not $Solution.Ai.Check) { return $null }
    return @($Solution.Ai.Check.Articles | Where-Object { $_.Url -eq $Url })[0]
}

function Get-SolutionBlock {
    # The tab as blocks: solution, logs analysed, articles reviewed, AI opinion.
    param($Solution, [switch]$NoWeb)
    $s = $Solution; $c = [Globalization.CultureInfo]::InvariantCulture
    if ($s.Status -eq 'FAILED') {
        New-Block 'Solution' @(
            New-Line $s.Cause -Tone 'Bad' -Sub "Certainty: $($s.Certainty). $($s.CertaintyWhy)"
            $n = 0
            foreach ($x in $s.Steps) {
                $n++; New-Line $x.Text -Mark "$n" -Sub "$($x.Source)$(if ($x.Ref) { ": $($x.Ref)" })$(if ($x.Note) { ". $($x.Note)" })" -Url $(if ($x.Url -and $x.Kind -in 'Microsoft', 'Blog') { $x.Url } else { '' })
                if ($x.Command) { New-Line $x.Command -Tone 'Mono' -Mark ' ' }
            }
            if (-not $s.Steps.Count) { New-Line 'No proven fix. The tests below find out more.' -Tone 'Warn' })
        if ($s.Next) {
            New-Block $(if ($s.Certainty -eq 'high') { 'If this does not help' } else { 'What is known, and the next test' }) @(
                foreach ($x in $s.Next.Proven) { New-Line $x -Tone 'Good' -Sub 'Proven' }
                foreach ($x in $s.Next.Excluded) { New-Line $x -Tone 'Dim' -Sub 'Not the cause' }
                $n = 0; foreach ($x in $s.Next.Tests) { $n++; New-Line $x.Text -Mark "$n" -Sub 'Next test'; if ($x.Command) { New-Line $x.Command -Tone 'Mono' -Mark ' ' } })
        }
    } else {
        New-Block 'Result' @(
            New-Line $s.Cause -Tone $(if ($s.Status -eq 'SUCCESS') { 'Good' } else { '' }) -Sub $(if ($s.Final) { 'Nothing failed, so there is nothing to solve. The analysis is below.' } else { 'The result is not final yet. This tab fills again when Intune has a result.' })
            foreach ($x in $s.Warnings) { New-Line $x -Tone 'Warn' -Sub 'Warning' })
    }
    New-Block 'Logs analysed' @(
        foreach ($l in $s.Logs) { New-Line $l.Name -Sub "$($l.Kind). $($l.Span)$(if ($null -ne $l.Read) { ". $(Format-Count $l.Read 'line') read" })$(if ($null -ne $l.ForApp -and $l.Kind -like '*Intune*') { ", $($l.ForApp) about this app" }), $(Format-Count ([int]$l.Errors) 'error')$(if ($l.Note) { ". $($l.Note)" })" -Tone $(if ([int]$l.Errors) { '' } else { 'Dim' }) }
        if (-not $s.Logs.Count) { New-Line 'No log contains lines about this app.' -Tone 'Warn' }) -Fold $(if ($s.Logs.Count) { "$(Format-Count $s.Logs.Count 'log'). Click to show." } else { '' })
    New-Block 'Decisive lines, in the order they happened' @(
        foreach ($l in $s.Lines) { New-Line $l.Text -Tone $(if ($l.First) { 'Bad' } else { 'Mono' }) -Mark $(if ($l.Time) { $l.Time.ToString('HH:mm:ss', $c) } else { '' }) -Sub "$(if ($l.First) { 'First error. Later errors are often only a result of it.  ' })$($l.File)$(if ($l.Line) { ", line $($l.Line)" } elseif ($l.PSObject.Properties['Event'] -and $l.Event) { ", event $($l.Event)" })" })
    New-Block 'Not analysed' @(foreach ($x in $s.Missing) { New-Line $x -Tone 'Warn' })
    $w = $s.Web
    New-Block 'Articles reviewed' @(
        if (-not $w) { New-Line (Get-NoArticleText $s) -Tone 'Dim' }
        elseif (-not $w.Online) { New-Line 'No internet access, so no articles were searched.' -Tone 'Warn' }
        else {
            foreach ($a in $s.Articles) {
                New-Line $a.Title -Url $a.Url -Sub "$($a.Tier): $($a.Source)$(if ($a.Date) { ", $($a.Date)" }). $(if ($a.Fits) { 'Fits' } else { 'Does not fit' }): $($a.FitWhy)"
                if ($a.Excerpt) { New-Line $a.Excerpt -Tone 'Dim' }
                if ($a.Advice -and $a.Fits) { New-Line "Recommends: $($a.Advice)" }
                $an2 = Get-AiArticleNote $s $a.Url; if ($an2) { New-Line "The AI on this article: $($an2.Why)" -Tone 'Dim' }
            }
            if (-not $s.Articles.Count) { New-Line "$($w.Asked) sources searched for '$($w.Query)'. No article names this error." -Tone 'Dim' }
            if (@($w.NoAnswer).Count) { New-Line "No answer from: $(@($w.NoAnswer) -join ', ')" -Tone 'Dim' }
        })
    New-Block 'AI opinion' @(foreach ($x in @(Get-AiOpinionRow $s -Window)) { New-Line $x.Text -Sub $x.Sub -Tone $x.Tone -Mark $x.Mark })
    if ($s.Status -eq 'FAILED') { New-Block 'Did it help?' @(New-Line $(if ($s.CanVote) { 'Tell the tool if the solution worked. Confirmed fixes come first the next time.' } else { 'Rating needs the database and a real failed attempt.' }) -Tone 'Dim') }
}

function Add-SolutionSection {
    # The same content for the HTML report.
    param($Html, $Solution)
    $s = $Solution; if (-not $s) { return }; $c = [Globalization.CultureInfo]::InvariantCulture
    $ap = { param($x) [void]$Html.AppendLine($x) }; $e = { param($x) Protect-Html "$x" }
    $link = { param($u, $t) if ("$u" -match '^https://') { "<a href=`"$(& $e $u)`" rel=`"noreferrer noopener`" target=`"_blank`">$(& $e $t)</a>" } else { & $e $t } }
    & $ap '<section><h2>Logs &amp; solution</h2>'
    if ($s.Status -eq 'FAILED') {
        & $ap "<p class=`"t-Bad`"><b>$(& $e $s.Cause)</b></p><p class=`"dim`">Certainty: $(& $e $s.Certainty). $(& $e $s.CertaintyWhy)</p>"
        if ($s.Steps.Count) { & $ap '<ol>'; foreach ($x in $s.Steps) { & $ap "<li>$(& $e $x.Text)$(if ($x.Command) { "<pre>$(& $e $x.Command)</pre>" })<br><span class=`"dim`">$(& $e $x.Source)$(if ($x.Ref) { ': ' + $(if ($x.Url) { & $link $x.Url $x.Ref } else { & $e $x.Ref }) })$(if ($x.Note) { '. ' + (& $e $x.Note) })</span></li>" }; & $ap '</ol>' }
        else { & $ap '<p class="t-Warn">No proven fix. The tests below find out more.</p>' }
        if ($s.Next) {
            & $ap '<h3>What is known, and the next test</h3><ul>'
            foreach ($x in $s.Next.Proven) { & $ap "<li class=`"t-Good`">Proven: $(& $e $x)</li>" }
            foreach ($x in $s.Next.Excluded) { & $ap "<li class=`"dim`">Not the cause: $(& $e $x)</li>" }
            foreach ($x in $s.Next.Tests) { & $ap "<li>Next test: $(& $e $x.Text)$(if ($x.Command) { "<pre>$(& $e $x.Command)</pre>" })</li>" }
            & $ap '</ul>'
        }
    } else { & $ap "<p>$(& $e $s.Cause)</p>"; if ($s.Warnings.Count) { & $ap '<ul>'; foreach ($x in $s.Warnings) { & $ap "<li class=`"t-Warn`">$(& $e $x)</li>" }; & $ap '</ul>' } }
    & $ap '<h3>Logs analysed</h3><div class="scroll"><table><tr><th>Log</th><th>Time</th><th>Lines read</th><th>About this app</th><th>Errors</th></tr>'
    foreach ($l in $s.Logs) { & $ap "<tr><td>$(& $e $l.Name)<br><span class=`"dim`">$(& $e $l.Kind)$(if ($l.Note) { '. ' + (& $e $l.Note) })</span></td><td class=`"n`">$(& $e $l.Span)</td><td class=`"n`">$(& $e $l.Read)</td><td class=`"n`">$(& $e $l.ForApp)</td><td class=`"n`">$(& $e $l.Errors)</td></tr>" }
    & $ap '</table></div>'
    if ($s.Lines.Count) {
        & $ap '<h3>Decisive lines, in the order they happened</h3><div class="scroll"><table>'
        foreach ($l in $s.Lines) { & $ap "<tr><td class=`"n dim`">$(if ($l.Time) { $l.Time.ToString('MM-dd HH:mm:ss', $c) })</td><td class=`"n`">$(& $e $l.File)$(if ($l.Line) { ":$($l.Line)" })</td><td$(if ($l.First) { ' class="t-Bad"' })>$(if ($l.First) { '<b>First error.</b> ' })$(& $e $l.Text)</td></tr>" }
        & $ap '</table></div>'
    }
    if ($s.Missing.Count) { & $ap '<h3>Not analysed</h3><ul>'; foreach ($x in $s.Missing) { & $ap "<li class=`"t-Warn`">$(& $e $x)</li>" }; & $ap '</ul>' }
    & $ap '<h3>Articles reviewed</h3>'
    if (-not $s.Web) { & $ap "<p class=`"dim`">$(& $e (Get-NoArticleText $s))</p>" }
    elseif (-not $s.Web.Online) { & $ap '<p class="t-Warn">No internet access, so no articles were searched.</p>' }
    else {
        foreach ($a in $s.Articles) { & $ap "<p>$(& $link $a.Url $a.Title)<br><span class=`"dim`">$(& $e $a.Tier): $(& $e $a.Source)$(if ($a.Date) { ', ' + (& $e $a.Date) }). $(if ($a.Fits) { 'Fits' } else { 'Does not fit' }): $(& $e $a.FitWhy)</span>$(if ($a.Excerpt) { '<br>' + (& $e $a.Excerpt) })$(if ($a.Advice -and $a.Fits) { '<br><b>Recommends:</b> ' + (& $e $a.Advice) })$(if ($n2 = Get-AiArticleNote $s $a.Url) { '<br><span class="dim">The AI on this article: ' + (& $e $n2.Why) + '</span>' })</p>" }
        if (-not $s.Articles.Count) { & $ap "<p class=`"dim`">$($s.Web.Asked) sources searched for '$(& $e $s.Web.Query)'. No article names this error.</p>" }
        if (@($s.Web.NoAnswer).Count) { & $ap "<p class=`"dim`">No answer from: $(& $e (@($s.Web.NoAnswer) -join ', '))</p>" }
    }
    & $ap '<h3>AI opinion (not verified)</h3>'
    $aiRev = $s.Ai
    if (-not $aiRev) { & $ap "<p class=`"dim`">$(& $e (Get-NoAiText $s))</p>" }
    elseif (-not $aiRev.Used) { & $ap "<p class=`"dim`">$(& $e $aiRev.Problem)</p>" }
    else {
        & $ap "<p class=`"dim`">$(& $e (Get-AiSource ([pscustomobject]@{ Cloud = $aiRev.Cloud; Engine = $aiRev.Engine; Model = $aiRev.Model })))</p>"
        foreach ($x in @(Get-AiOpinionRow $s)) {
            if ($x.Tone -eq 'Mono') { & $ap "<pre>$(& $e $x.Text)</pre>"; continue }
            $cls = switch ($x.Tone) { 'Warn' { ' class="t-Warn"' } 'Dim' { ' class="dim"' } default { '' } }
            $mk = if ($x.Mark -and $x.Mark.Trim()) { (& $e $x.Mark) + '. ' } else { '' }
            $sb = if ($x.Sub) { '<br><span class="dim">' + (& $e $x.Sub) + '</span>' } else { '' }
            & $ap ('<p' + $cls + '>' + $mk + (& $e $x.Text) + $sb + '</p>')
        }
    }
    if ($aiRev -and $aiRev.Prompt) { & $ap "<details><summary>What was sent to the AI</summary><pre id=`"prompt`">$(& $e $aiRev.Prompt)</pre><button type=`"button`" onclick=`"var b=this;navigator.clipboard.writeText(document.getElementById('prompt').innerText).then(function(){b.textContent='Copied'})`">Copy</button></details>" }
    & $ap '</section>'
}

function Get-SolutionText {
    # Plain text of the tab, for the folder of "Download logs".
    param($Solution)
    $s = $Solution; $c = [Globalization.CultureInfo]::InvariantCulture; $o = New-Object System.Collections.Generic.List[string]
    $o.Add('LOGS AND SOLUTION'); $o.Add(''); $o.Add($s.Cause)
    if ($s.Status -eq 'FAILED') {
        $o.Add("Certainty: $($s.Certainty). $($s.CertaintyWhy)"); $o.Add('')
        $n = 0; foreach ($x in $s.Steps) { $n++; $o.Add("$n. $($x.Text)"); if ($x.Command) { $o.Add("   $($x.Command)") }; $o.Add("   Source: $($x.Source)$(if ($x.Ref) { ": $($x.Ref)" })$(if ($x.Url) { " $($x.Url)" })") }
        if ($s.Next) { $o.Add(''); $o.Add('What is known, and the next test:'); foreach ($x in $s.Next.Proven) { $o.Add("- Proven: $x") }; foreach ($x in $s.Next.Excluded) { $o.Add("- Not the cause: $x") }; foreach ($x in $s.Next.Tests) { $o.Add("- Next test: $($x.Text)$(if ($x.Command) { "  ->  $($x.Command)" })") } }
    }
    $o.Add(''); $o.Add('Logs analysed:'); foreach ($l in $s.Logs) { $o.Add("- $($l.Name) ($($l.Kind)): $($l.Span), lines read $($l.Read), about this app $($l.ForApp), errors $($l.Errors)$(if ($l.Note) { ". $($l.Note)" })") }
    if ($s.Lines.Count) { $o.Add(''); $o.Add('Decisive lines:'); foreach ($l in $s.Lines) { $o.Add("$(if ($l.Time) { $l.Time.ToString('MM-dd HH:mm:ss', $c) } else { '              ' })  $($l.File)$(if ($l.Line) { ":$($l.Line)" })  $(if ($l.First) { '[FIRST ERROR] ' })$($l.Text)") } }
    if ($s.Missing.Count) { $o.Add(''); $o.Add('Not analysed:'); foreach ($x in $s.Missing) { $o.Add("- $x") } }
    $o.Add(''); $o.Add('Articles reviewed:')
    if (-not $s.Web) { $o.Add("- $(Get-NoArticleText $s)") } elseif (-not $s.Web.Online) { $o.Add('- No internet access.') }
    else { foreach ($a in $s.Articles) { $o.Add("- $($a.Title) [$($a.Tier): $($a.Source)] $($a.Url)"); $o.Add("  $(if ($a.Fits) { 'Fits' } else { 'Does not fit' }): $($a.FitWhy)$(if ($a.Advice -and $a.Fits) { " Recommends: $($a.Advice)" })") }; if (-not $s.Articles.Count) { $o.Add('- No article names this error.') } }
    $o.Add(''); $o.Add('AI opinion (not verified):')
    foreach ($x in @(Get-AiOpinionRow $s)) { $o.Add("$(if ($x.Tone -eq 'Mono') { '     ' } elseif ($x.Tone -eq 'Warn' -and -not $x.Mark) { '! ' } elseif ($x.Mark -and $x.Mark.Trim()) { "$($x.Mark). " } else { '- ' })$($x.Text)$(if ($x.Sub) { "  ($($x.Sub))" })") }
    return ($o -join "`r`n")
}

function Write-Solution {
    # The solution in the console, short.
    param($Solution)
    $s = $Solution; if (-not $s -or $s.Status -ne 'FAILED') { return }
    Write-Host ''; Write-Host '  SOLUTION' -ForegroundColor Cyan
    Write-Wrapped "$($s.Cause) Certainty: $($s.Certainty). $($s.CertaintyWhy)" '  ' '' 'White'
    $n = 0; foreach ($x in $s.Steps) { $n++; Write-Wrapped $x.Text '  ' "$n. "; if ($x.Command) { Write-Host "       $($x.Command)" -ForegroundColor Gray }; Write-Wrapped "Source: $($x.Source)$(if ($x.Ref) { ": $($x.Ref)" })" '     ' '' 'DarkGray'; if ($x.Url) { Write-Host "     $($x.Url)" -ForegroundColor DarkGray } }
    if ($s.Next -and $s.Certainty -ne 'high') { foreach ($x in $s.Next.Tests) { Write-Wrapped "Next test: $($x.Text)" '  ' '- ' 'Gray'; if ($x.Command) { Write-Host "       $($x.Command)" -ForegroundColor Gray } } }
    $first = $s.Lines | Where-Object { $_.First } | Select-Object -First 1
    if ($first) { Write-Wrapped "First error: $($first.File)$(if ($first.Line) { ", line $($first.Line)" }): $($first.Text)" '  ' '' 'DarkGray' }
    if ($s.Articles.Count) { Write-Host ''; Write-Host '  ARTICLES REVIEWED' -ForegroundColor Cyan; foreach ($a in ($s.Articles | Select-Object -First 5)) { Write-Wrapped "$($a.Title)  [$($a.Tier): $($a.Source)] $(if ($a.Fits) { 'fits' } else { 'does not fit' })" '  ' '- ' $(if ($a.Fits) { 'White' } else { 'DarkGray' }); Write-Host "    $($a.Url)" -ForegroundColor DarkGray } }
    elseif ($s.Web -and $s.Web.Online) { Write-Host '  No article names this error.' -ForegroundColor Yellow }
    elseif ($s.Web) { Write-Host '  No internet access, so no articles were searched.' -ForegroundColor Yellow }
}

#endregion

