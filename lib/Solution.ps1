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
$script:NoiseRx = New-Object Text.RegularExpressions.Regex ('process timeout milliseconds|GRS values|Reading GRS|error code: ,|error code: 0\b|without error|0 errors?\b|no errors?\b|errors?\s*[:=]\s*0\b', 'IgnoreCase, Compiled')
$script:AiToolFiles = '(?i)^(?:procmon(?:64a?)?|psexec(?:64)?|msiexec|regsvr32|sxstrace|dumpbin|depends|dependencies|dependenciesgui|cmd|powershell|pwsh|vc_?redist[\w.\-]*|eventvwr|taskmgr|sfc|dism|setup|install|intunewinapputil|winget|appenforce\.log|appworkload\.log|agentexecutor\.log|intunemanagementextension\.log)(\.exe)?$'

#region facts

function Limit-Line { param([string]$Text, [int]$Max = 260) $t = ($Text -replace '\s+', ' ').Trim(); if ($t.Length -gt $Max) { $t.Substring(0, $Max - 3) + '...' } else { $t } }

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
    foreach ($e in @($an.Events | Where-Object { $_.Related -and ($_.Block -or $_.Level -match '^(Error|Critical|Fehler|Kritisch)$') } | Select-Object -Last 4)) {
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
    foreach ($g in @($an.Events | Group-Object Log)) { & $row "Event Viewer: $($g.Name)" 'Event log' $(if ($an.Period.EventFrom) { "$($an.Period.EventFrom.ToString('d MMM HH:mm', $c)) to $($an.Period.EventTo.ToString('HH:mm', $c))" } else { $span }) $g.Count @($g.Group | Where-Object { $_.Related }).Count @($g.Group | Where-Object { $_.Level -match '^(Error|Critical|Fehler|Kritisch)$' -or $_.Block }).Count }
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
        "Installer log: none found. $($t.NoLog)"
    }
    foreach ($x in @($an.EventsNotReadable)) { if ($x) { "Event Viewer, ${x}: not readable$(if (-not $an.IsAdmin) { '. Start the tool as administrator' })." } }
    if ($an.PSObject.Properties['EventsNotThere']) { foreach ($x in @($an.EventsNotThere)) { if ($x) { "Event Viewer, ${x}: this event log does not exist on this device." } } }
    if (-not $an.Live) { 'Event Viewer, registry and detection rules: not checked, because the logs come from another computer.' }
    elseif ($who -eq 'Intune' -and -not $an.IsAdmin) { 'Intune status in the registry: not readable without administrator rights.' }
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
    $type = if ($an.PSObject.Properties['Installer'] -and $an.Installer) { $an.Installer.Name } else { '' }
    $e.Add("Deployed with $(if ($who -eq 'Intune') { 'Microsoft Intune' } else { "Microsoft $who" })$(if ($type) { ", installer type $type" }). Result: $($v.Status) - $($v.Headline). Stage: $($v.Stage).")
    if ($v.Code) { $e.Add("Error code: $($v.Code.Display). Known meaning: $($v.Code.Title).") }
    if ($an.State.Policy.InstallCommandLine) { $e.Add("Install command: $($an.State.Policy.InstallCommandLine)") }
    $ex = ConvertFrom-JsonList "$($an.State.Policy.InstallEx)" | Select-Object -First 1
    if ($ex) { $e.Add("Runs as: $(if ([int]$ex.RunAs -eq 0) { 'the signed-in user' } else { 'SYSTEM' }). Maximum run time: $($ex.MaxRunTimeInMinutes) minutes.") }
    $lines = @(Get-DecisiveLine $an 12); $first = $lines | Where-Object { $_.First } | Select-Object -First 1
    if ($first) {
        $i = [array]::IndexOf($lines, $first); $near = @($lines[[math]::Max(0, $i - 2)..[math]::Min($lines.Count - 1, $i + 2)])
        $e.Add("Lines around the first error ($($first.File)): $(($near | ForEach-Object { Limit-Line $_.Text 220 }) -join ' | ')")
    }
    foreach ($l in @($lines | Where-Object { $_.Error -and -not $_.First } | Select-Object -Last 2)) { $e.Add("Later error line ($($l.File)): $(Limit-Line $l.Text 220)") }
    foreach ($r in @($an.Rules)) { $e.Add("Detection rule: $($r.Rule). On the device: $($r.Actual). Result: $($r.Result).") }
    if ($an.ScriptRun) { $e.Add("Detection script run logged by Intune: exit code $($an.ScriptRun.ExitCode), output '$(Limit-Line $an.ScriptRun.Output 120)'$(if ($an.ScriptRun.Error) { ", error '$(Limit-Line $an.ScriptRun.Error 160)'" }).") }
    foreach ($p in @($an.PackageLogs | Where-Object { $_.PSObject.Properties['Detail'] -and $_.Detail } | Select-Object -First 2)) { $e.Add("$($p.Kind) $($p.Name): $(Limit-Line $p.Detail 300)") }
    if ($an.Suspect) { foreach ($x in ((Get-SuspectPrompt $an.Suspect) -split "`n" | Where-Object { $_ -and $_ -notmatch '^(Say|Do not)' } | Select-Object -First 3)) { $e.Add($x.TrimStart('-', ' ')) } }
    foreach ($b in @($an.Events | Where-Object { $_.Block -and $_.Related } | Select-Object -Last 1)) { $e.Add("Event $($b.Log) $($b.Id): $(Limit-Line $b.Message 260)") }
    foreach ($r in @(Get-ArticleReview $an | Where-Object { $_.Fits -and ($_.Excerpt -or $_.Advice) } | Select-Object -First 3)) { $a.Add("$($r.Tier) article '$(Limit-Line $r.Title 90)': $(Limit-Line $r.Excerpt 260)$(if ($r.Advice) { " Recommends: $(Limit-Line $r.Advice 200)" })") }
    [pscustomobject]@{ Evidence = $e.ToArray(); Articles = $a.ToArray() }
}

function ConvertFrom-AiAnswer {
    # Checks an AI answer against the facts it got: fixed structure, evidence numbers, and nothing that was not in the input.
    # A step without evidence is a guess. Links, error codes and file names that were not in the input are removed.
    param([string]$Answer, [string]$Prompt, [string[]]$Urls = @(), $Verdict)
    $r = [pscustomobject]@{ Structured = $false; Cause = ''; Steps = @(); Certainty = ''; CertaintyWhy = ''; Missing = ''; Removed = (New-Object System.Collections.Generic.List[string]); Warnings = (New-Object System.Collections.Generic.List[string]); Text = '' }
    if (-not "$Answer".Trim()) { $r.Warnings.Add('The AI gave an empty answer.'); $r.Certainty = 'low'; return $r }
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
    $unsafe = '(?i)\b(disable|turn off|switch off|stop|uninstall|remove|bypass)\b.{0,40}\b(antivirus|defender|firewall|uac|user account control|applocker|app control|wdac|smartscreen|tamper protection|security software)\b|set-executionpolicy\s+(unrestricted|bypass)|\b(delete|clear)\b.{0,20}\b(event )?logs?\b'
    $text = (Format-AiText $Answer) -replace '(?s)<think>.*?</think>', ''
    $steps = [System.Collections.Generic.List[object]]::new(); $inSteps = $false
    foreach ($raw in ($text -split "`r?`n")) {
        $l = $raw.Trim().TrimStart('*', '#', ' ').Replace('**', ''); if (-not $l) { continue }
        if ($l -match '^(?i)(cause|ursache)\s*[:\-]\s*(.+)$') { $r.Cause = & $clean $Matches[2].Trim(); $inSteps = $false; continue }
        if ($l -match '^(?i)(certainty|confidence)\s*[:\-]\s*(.+)$') { $c = $Matches[2]; if ($c -match '(?i)\b(low|medium|high)\b') { $r.Certainty = $Matches[1].ToLowerInvariant() }; $r.CertaintyWhy = (& $clean ($c -replace '(?i)^\s*(low|medium|high)\s*[-:,.]?\s*', '')).Trim(); $inSteps = $false; continue }
        if ($l -match '^(?i)(missing|what is missing)\s*[:\-]\s*(.+)$') { $r.Missing = & $clean $Matches[2].Trim(); $inSteps = $false; continue }
        if ($l -match '^(?i)steps?\s*:?\s*$') { $inSteps = $true; continue }
        $body = $null
        if ($l -match '^(?i)step\s*\d*\s*[:\-.)]\s*(.+)$') { $body = $Matches[1] } elseif ($inSteps -and $l -match '^(\d+[.)]|-)\s*(.+)$') { $body = $Matches[2] }
        if ($null -eq $body) { continue }
        $refs = @(); foreach ($m in [regex]::Matches($body, '\[\s*([EA]\d+(?:\s*[,;/ ]+\s*[EA]?\d+)*)\s*\]')) { foreach ($x in ($m.Groups[1].Value -split '[,;/ ]+')) { if ($x) { $refs += $x.Trim() } } }
        $valid = @($refs | Where-Object { $ids -contains $_ } | Select-Object -Unique)
        $body = ($body -replace '\[\s*[EA]\d+(?:\s*[,;/ ]+\s*[EA]?\d+)*\s*\]', '').Trim().TrimEnd(',', ';')
        if ($body -match $unsafe) { $r.Warnings.Add('A step of the AI was removed, because it would weaken a security setting or remove evidence.'); continue }
        $steps.Add([pscustomobject]@{ Text = (& $clean $body); Refs = $valid; Guess = -not $valid.Count })
    }
    $r.Steps = @($steps | Select-Object -First 5); $r.Structured = [bool]($r.Cause -or $r.Steps.Count)
    if (-not $r.Structured) { $r.Text = & $clean $text; if ($r.Text -match $unsafe) { $r.Text = ''; $r.Warnings.Add('The answer was not shown, because it would weaken a security setting or remove evidence.') }; $r.Warnings.Add('The AI did not answer in the fixed structure, so the whole answer counts as a guess.'); $r.Certainty = 'low' }
    elseif ($r.Steps.Count -and -not @($r.Steps | Where-Object { -not $_.Guess }).Count) { if ($r.Certainty -ne 'low') { $r.Warnings.Add('The AI named no evidence for its steps, so its certainty is set to low.') }; $r.Certainty = 'low' }
    if (-not $r.Certainty) { $r.Certainty = 'low' }
    # Does the AI contradict the logs? The logs win.
    if ($Verdict -and $Verdict.Status -eq 'FAILED' -and "$($r.Cause) $($r.Text)" -match '(?i)\b(installed successfully|was successful|succeeded|no (problem|error) (was )?found)\b') { $r.Warnings.Add("The AI says it worked, but the logs show that it failed. The logs win.") }
    if ($Verdict -and $Verdict.Status -eq 'FAILED' -and $r.Cause) {
        $words = @{ Download = '(?i)download|content|delivery optimi[sz]ation|hash|unzip|decrypt'; Detection = '(?i)detection'; Requirements = '(?i)requirement|applicab'; Installer = '(?i)installer|exit code|setup|msi|custom action|psadt|script' }
        $own = $words[$Verdict.Stage]
        if ($own -and $r.Cause -notmatch $own) {
            $other = @($words.Keys | Where-Object { $_ -ne $Verdict.Stage -and $r.Cause -match $words[$_] })
            if ($other.Count -eq 1) { $r.Warnings.Add("The AI blames the $($other[0].ToLowerInvariant()) step, but the logs show that the $($Verdict.Stage.ToLowerInvariant()) step failed. The logs win.") }
        }
    }
    return $r
}

function Get-AiReview {
    # The AI opinion as shown in the tab: who answered, the checked answer, its certainty and what does not fit.
    param($Analysis)
    $aiRev = $Analysis.Ai
    if (-not $aiRev) { return $null }
    $urls = @($Analysis.Web.Articles | Where-Object { $_ } | ForEach-Object { $_.Url })
    $check = if ($aiRev.Used) { ConvertFrom-AiAnswer $aiRev.Answer $aiRev.Prompt $urls $Analysis.Verdict } else { $null }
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
        $list.Add([pscustomobject]@{ Text = $t; Kind = $Kind; Source = $script:StepKind[$Kind].Text; Ref = $Ref; Url = $(if ($Url -match '^https://') { $Url } else { '' }); Command = (Split-StepCommand $t); Note = $Note; Order = $list.Count; Rank = $script:StepKind[$Kind].Rank })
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
    if ($AiReview -and $AiReview.Check) { foreach ($s in @($AiReview.Check.Steps | Where-Object { -not $_.Guess })) { & $add $s.Text 'AI' "Based on $($s.Refs -join ', ') of the facts sent to the AI" } }
    # What did not help last time comes last.
    $no = @($Votes | Where-Object { $_.Result -eq 'not helped' } | ForEach-Object { $_.Steps }); $nk = @($no | ForEach-Object { $x = ("$_".ToLowerInvariant() -replace '[^a-z0-9]', ''); $x.Substring(0, [math]::Min(70, $x.Length)) })
    foreach ($s in $list) { $x = ($s.Text.ToLowerInvariant() -replace '[^a-z0-9]', ''); if ($nk -contains $x.Substring(0, [math]::Min(70, $x.Length)) -and $s.Kind -ne 'Database') { $s.Rank = 9; $s.Note = 'You said this did not help last time.' } }
    return @($list | Sort-Object Rank, Order | Select-Object -First 8)
}

function Get-SolutionCertainty {
    # High, medium or low, and why. Based on the kind of evidence, never on how sure an AI sounds.
    param($Analysis, [object[]]$Steps, [object[]]$Articles, [object[]]$Votes)
    $an = $Analysis; $v = $an.Verdict
    if ($v.Status -ne 'FAILED') { return [pscustomobject]@{ Level = ''; Why = '' } }
    $msi = $an.PackageLogs | Where-Object { $_.InWindow -and $_.Kind -eq 'MSI log' -and $_.Code } | Select-Object -First 1
    $block = $an.Events | Where-Object { $_.Block -and $_.Related } | Select-Object -First 1
    $rule = $an.Rules | Where-Object { $_.Result -eq 'No match' -and $_.Hint } | Select-Object -First 1
    $psadt = $an.PackageLogs | Where-Object { $_.InWindow -and $_.PSObject.Properties['Detail'] -and $_.Detail -and $_.Kind -like 'PSADT*' } | Select-Object -First 1
    if (@($Votes | Where-Object { $_.Result -eq 'worked' }).Count) { return [pscustomobject]@{ Level = 'high'; Why = 'You confirmed this fix for the same error before.' } }
    if ($block) { return [pscustomobject]@{ Level = 'high'; Why = "$($block.Log) wrote that it blocked a file of this app." } }
    if ($msi) { return [pscustomobject]@{ Level = 'high'; Why = "The MSI log of this attempt names error $($msi.Code)." } }
    if ($rule) { return [pscustomobject]@{ Level = 'high'; Why = 'The detection rule was compared with this device and does not match.' } }
    if ($an.Suspect -and $an.Suspect.Named -and $an.Suspect.Certainty -eq 'high') { return [pscustomobject]@{ Level = 'high'; Why = "A log names the file: $($an.Suspect.Source)." } }
    if ("$($v.Why)" -match 'found (0|no) packages') { return [pscustomobject]@{ Level = 'high'; Why = 'The Store search in AgentExecutor.log found no package with this ID.' } }
    if ($v.Headline -match 'did not finish') { return [pscustomobject]@{ Level = 'medium'; Why = 'No exit code was logged within the time limit. Why the installer waited is not in the logs.' } }
    if ($psadt) { return [pscustomobject]@{ Level = 'medium'; Why = 'The PSAppDeployToolkit log shows the command that failed, but not why.' } }
    if ($an.Suspect -and $an.Suspect.Named) { return [pscustomobject]@{ Level = 'medium'; Why = "A log names a file, certainty $($an.Suspect.Certainty)." } }
    if ($an.Known -and $an.Known.Issue -and $an.Known.Issue.MyNote) { return [pscustomobject]@{ Level = 'medium'; Why = 'Your database has a note for the same error. It was not confirmed with "It worked".' } }
    if ($v.Code -and $v.Code.Known) { return [pscustomobject]@{ Level = 'medium'; Why = "The meaning of $($v.Code.Display) is documented, but no installer log of this attempt shows the reason behind it." } }
    if (@($Articles | Where-Object { $_.Fits }).Count) { return [pscustomobject]@{ Level = 'medium'; Why = 'An article describes the same error, but no log of this attempt confirms the cause.' } }
    return [pscustomobject]@{ Level = 'low'; Why = 'No log names the reason. The steps below are the next tests, not a proven fix.' }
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
    $articles = @(Get-ArticleReview $an); $aiRev = Get-AiReview $an; $votes = @(Get-SolutionVote $an)
    $steps = @(if ($v.Status -eq 'FAILED') { Get-SolutionStep $an $articles $aiRev $votes })
    $cert = Get-SolutionCertainty $an $steps $articles $votes
    $warn = @(if ($v.Status -ne 'FAILED') { @($v.Why | Where-Object { $_ -match '^(?i)warning' }) + @($v.Fix | Where-Object { $_ }) })
    [pscustomobject]@{
        Status = $v.Status; Final = $v.Final; Cause = (Get-CauseText $an); Steps = $steps; Certainty = $cert.Level; CertaintyWhy = $cert.Why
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
        $rows = @(Invoke-Db { param($sql) & $sql 'SELECT v.AppKey, v.Result, v.Steps, v.Voted, a.Name FROM Vote v LEFT JOIN App a ON a.AppKey = v.AppKey WHERE v.Fingerprint = ? ORDER BY (v.AppKey = ?) DESC, v.Voted DESC LIMIT 6' $sig.Fingerprint $key })
        foreach ($r in $rows) {
            if ($r.AppKey -ne $key -and -not $sig.Specific) { continue }
            [pscustomobject]@{ Result = $r.Result; Steps = @(ConvertFrom-JsonList $r.Steps | ForEach-Object { "$_" }); When = "$($r.Voted)".Substring(0, [math]::Min(10, "$($r.Voted)".Length)); App = $(if ($r.AppKey -ne $key) { $r.Name } else { '' }) }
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
        Invoke-Db { param($sql) & $sql 'INSERT INTO Vote (AppKey, Fingerprint, Result, Steps, Voted) VALUES (?, ?, ?, ?, ?)' (Get-AppKey $Analysis.State.Name) $sig.Fingerprint $Result $json (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') } | Out-Null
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
    if ($Ai -eq 'Off') { return 'The AI is switched off (-Ai Off). To use it, start the tool without -Ai Off and set it up once: menu ... > AI help (free local AI, or Copilot with your company account).' }
    if ($Solution.Status -ne 'FAILED') { return $(if ($Window) { 'Nothing failed, so no AI was asked. Click Ask AI if you want a second opinion.' } else { 'Nothing failed, so no AI was asked.' }) }
    return $(if ($Window) { 'No AI was asked. Click Ask AI, or set it up once: menu ... > AI help.' } else { 'No AI was asked. Set it up once: menu ... > AI help in the window, or C in the console version.' })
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
        if (-not $s.Logs.Count) { New-Line 'No log contains lines about this app.' -Tone 'Warn' })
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
            }
            if (-not $s.Articles.Count) { New-Line "$($w.Asked) sources searched for '$($w.Query)'. No article names this error." -Tone 'Dim' }
            if (@($w.NoAnswer).Count) { New-Line "No answer from: $(@($w.NoAnswer) -join ', ')" -Tone 'Dim' }
        })
    $aiRev = $s.Ai
    New-Block 'AI opinion' @(
        if (-not $aiRev) { New-Line (Get-NoAiText $s -Window) -Tone 'Dim' }
        elseif (-not $aiRev.Used) { New-Line $aiRev.Problem -Tone 'Dim' -Sub 'Set up the free local AI once: menu ... > AI help.' }
        else {
            $k = $aiRev.Check
            New-Line "$(if ($aiRev.Cloud) { "$($aiRev.Engine), with your account" } else { "$($aiRev.Engine), model $($aiRev.Model), on this device" }). Not verified." -Tone 'Warn' -Sub "Certainty given by the AI: $($k.Certainty)$(if ($k.CertaintyWhy) { ". $($k.CertaintyWhy)" })"
            if ($k.Cause) { New-Line $k.Cause -Sub 'Cause, in the words of the AI' }
            $n = 0; foreach ($x in $k.Steps) { $n++; New-Line $x.Text -Mark "$n" -Tone $(if ($x.Guess) { 'Dim' } else { '' }) -Sub $(if ($x.Guess) { 'Guess: the AI named no evidence for this step' } else { "Evidence: $($x.Refs -join ', ')" }) }
            if ($k.Text) { New-Line $k.Text -Tone 'Dim' -Sub 'Free text of the AI, a guess' }
            if ($k.Missing) { New-Line $k.Missing -Tone 'Dim' -Sub 'What is missing, says the AI' }
            foreach ($x in $k.Warnings) { New-Line $x -Tone 'Warn' }
            if ($k.Removed.Count) { New-Line "Removed, because it was not in the facts: $(($k.Removed | Select-Object -Unique) -join ', ')" -Tone 'Dim' }
        })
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
        foreach ($a in $s.Articles) { & $ap "<p>$(& $link $a.Url $a.Title)<br><span class=`"dim`">$(& $e $a.Tier): $(& $e $a.Source)$(if ($a.Date) { ', ' + (& $e $a.Date) }). $(if ($a.Fits) { 'Fits' } else { 'Does not fit' }): $(& $e $a.FitWhy)</span>$(if ($a.Excerpt) { '<br>' + (& $e $a.Excerpt) })$(if ($a.Advice -and $a.Fits) { '<br><b>Recommends:</b> ' + (& $e $a.Advice) })</p>" }
        if (-not $s.Articles.Count) { & $ap "<p class=`"dim`">$($s.Web.Asked) sources searched for '$(& $e $s.Web.Query)'. No article names this error.</p>" }
        if (@($s.Web.NoAnswer).Count) { & $ap "<p class=`"dim`">No answer from: $(& $e (@($s.Web.NoAnswer) -join ', '))</p>" }
    }
    & $ap '<h3>AI opinion (not verified)</h3>'
    $aiRev = $s.Ai
    if (-not $aiRev) { & $ap "<p class=`"dim`">$(& $e (Get-NoAiText $s))</p>" }
    elseif (-not $aiRev.Used) { & $ap "<p class=`"dim`">$(& $e $aiRev.Problem)</p>" }
    else {
        $k = $aiRev.Check
        & $ap "<p class=`"dim`">$(& $e (Get-AiSource ([pscustomobject]@{ Cloud = $aiRev.Cloud; Engine = $aiRev.Engine; Model = $aiRev.Model }))) Certainty given by the AI: $(& $e $k.Certainty).</p>"
        if ($k.Cause) { & $ap "<p><b>Cause:</b> $(& $e $k.Cause)</p>" }
        if ($k.Steps.Count) { & $ap '<ol>'; foreach ($x in $k.Steps) { & $ap "<li$(if ($x.Guess) { ' class="dim"' })>$(& $e $x.Text) <span class=`"dim`">($(if ($x.Guess) { 'guess, no evidence named' } else { 'evidence ' + ($x.Refs -join ', ') }))</span></li>" }; & $ap '</ol>' }
        if ($k.Text) { & $ap "<pre>$(& $e $k.Text)</pre>" }
        foreach ($x in $k.Warnings) { & $ap "<p class=`"t-Warn`">$(& $e $x)</p>" }
        if ($k.Removed.Count) { & $ap "<p class=`"dim`">Removed, because it was not in the facts: $(& $e (($k.Removed | Select-Object -Unique) -join ', '))</p>" }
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
    if (-not $s.Ai) { $o.Add("- $(Get-NoAiText $s)") } elseif (-not $s.Ai.Used) { $o.Add("- $($s.Ai.Problem)") }
    else { $k = $s.Ai.Check; $o.Add("- $($s.Ai.Engine) $($s.Ai.Model), certainty $($k.Certainty)"); if ($k.Cause) { $o.Add("  Cause: $($k.Cause)") }; foreach ($x in $k.Steps) { $o.Add("  - $($x.Text) $(if ($x.Guess) { '(guess)' } else { "(evidence $($x.Refs -join ', '))" })") }; if ($k.Text) { $o.Add("  $($k.Text)") }; foreach ($x in $k.Warnings) { $o.Add("  ! $x") } }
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

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBQaWdvbzXwsIYr
# ABg5INFT05Fmr8VN8BkRZ6ENUpqrVKCCBBEwggQNMIICdaADAgECAgkA86de/ZMB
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
# MSIEIIbLeCRcNqgoEvIugYmgp3A9caj3WKpkyhi6bkK936lmMA0GCSqGSIb3DQEB
# AQUABIIBgDGAboos2xoIot0OJGBQRmMTT9bFBn5yaooTeIv3Zgm6EiKKRODUl7N9
# OnWN9oOS2SMVzO25MQ7Of8vkv5a8+lERp6r1adqhnz3COg80KFRcYcRqOVqwUhyr
# EZ5Tims3olx6Wd21p5eaZyabigtv5O2RLy4EjdKr6r8KqZkoXl3CeXr5wYnk4fX0
# wq3+hMk0lRHieruPobLyNlNa5vzzEMThob4/kG9UqM3RoXTJkd6vqcBPCv2ioyyi
# l0Wvr9ibPzi1WYBPgRMTuLsAuOoRdQnWkq2xo9ODemYYhCM90cPz6oyJAJNn3dL1
# awSK67jUGOmmSaVRR8h9EE4g7qK3GACleIyMyhrUYDAAfP7ckcW4rNKKp+Erhz5e
# DxrC4cD1TgbT/F+2ycHiIdfsdrxWIoClIBTbrYC9auMAScLmvNOzgC/JCTKb0NRK
# bwfE36MS5+Z7wOb4Zc7z5bvHZ3NGGdbwcaG4HMmPd69v1w6pir0zA0qtWE89wRWb
# D7pFNfB/TA==
# SIG # End signature block
