# Window.ps1 - the graphical window. WPF is part of Windows, nothing is installed.
# Three parts run side by side, so the window never freezes: the window itself, the live list, and the in-depth analysis.
# The two workers have their own PowerShell runspace. They only talk through $Shared: Watch, Jobs (to them) and Out (to the window).

#region content: turns results into simple blocks (title and lines) that the window shows

function New-Line {
    # One line of a block. Mark = number or time in front, Sub = small text below, Tone = Good, Bad, Warn, Dim, Mono or empty.
    param([string]$Text, [string]$Sub = '', [string]$Url = '', [string]$Tone = '', [string]$Mark = '')
    if ($Url -and $Url -notmatch '^https://') { $Url = '' }
    [pscustomobject]@{ Text = $Text.Trim(); Sub = $Sub.Trim(); Url = $Url; HasUrl = [bool]$Url; Tone = $Tone; Mark = $Mark }
}

function New-Block {
    # -Fold 'text': the block starts closed. Its title shows the text, a click opens it.
    param([string]$Title, [object[]]$Lines, [string]$Fold)
    if (@($Lines).Count) { [pscustomobject]@{ Title = $Title; Lines = @($Lines); Fold = [bool]$Fold; FoldNote = $Fold; Open = $false } }
}

function Set-FoldState {
    # Blocks that the user opened stay open when the tab fills again.
    param([object[]]$Blocks)
    if (-not $script:OpenFold) { $script:OpenFold = @{} }
    foreach ($b in $Blocks) { if ($b -and $b.PSObject.Properties['Fold'] -and $b.Fold) { $b.Open = [bool]$script:OpenFold[[string]$b.Title] } }
    , @($Blocks | Where-Object { $_ })
}

function Get-StatusTone { param([string]$Status) switch ($Status) { 'SUCCESS' { 'Good' } 'FAILED' { 'Bad' } 'IN PROGRESS' { 'Run' } 'NEW' { 'Run' } default { 'Warn' } } }

function Get-StatusWord {
    # Short text for the list.
    param([string]$Status, [string]$Text)
    if ($Status -eq 'SUCCESS') { if ($Text -like '*did not need to run*') { return 'Already installed' }; if ($Text -match '^App (was|is) (\w+)(, .*)?$') { return (Get-Culture).TextInfo.ToTitleCase($Matches[2].Substring(0, 1)) + $Matches[2].Substring(1) + $Matches[3] } }
    if ($Status -eq 'FAILED') { return "Failed: $Text" }
    return $Text
}

function Get-WhenText {
    param($Time)
    if (-not $Time) { return '' }; $c = [Globalization.CultureInfo]::InvariantCulture
    if ($Time.Date -eq (Get-Date).Date) { return $Time.ToString('HH:mm', $c) }
    return $Time.ToString('d MMM', $c)
}

function Get-StepBlock {
    # Why and what to do, from the verdict alone.
    param($Verdict)
    New-Block $(if ($Verdict.Final) { 'Why' } else { 'Details' }) @(foreach ($x in $Verdict.Why) { if ($x) { New-Line $x } })
    $n = 0; New-Block 'What to do' @(foreach ($x in $Verdict.Fix) { if ($x) { $n++; New-Line $x -Mark "$n" } })
}

function Get-ResultBlock {
    # Everything the in-depth analysis found. The most useful part comes first.
    param($Analysis)
    # A named file is the best hint. Without a name the advice comes first.
    $s = $Analysis.Suspect; if (-not $s -or -not $s.Named) { Get-StepBlock $Analysis.Verdict }
    if ($s) {
        New-Block 'Suspected file' @(
            New-Line $s.Line -Tone $(if (-not $s.Named) { 'Warn' } elseif ($s.Certainty -eq 'high') { 'Bad' } else { '' }) -Sub $(if ($s.Named) { "Certainty: $(Get-CertaintyText $s.Certainty)  -  named by: $($s.Source)" })
            if ($s.Named -and $s.Quote) { New-Line $s.Quote -Tone 'Mono' }
            foreach ($x in @($s.Checks) + @($s.Hints)) { if ($x) { New-Line $x } }
            foreach ($x in $s.Others) { if ($x) { New-Line "Also named: $x" -Tone 'Dim' } }
            $n = 0; foreach ($x in $s.Fix) { if ($x) { $n++; New-Line $x -Mark "$n" } })
    }
    if ($s -and $s.Named) { Get-StepBlock $Analysis.Verdict }
    New-Block 'From your database' @(foreach ($x in (Get-KnownText $Analysis)) { New-Line $x })
    # Articles, the AI opinion and the steps with their sources are in the tab "Logs & solution".
    if ($Analysis.Verdict.Status -eq 'FAILED' -and ($Analysis.Web -or $Analysis.Ai)) {
        $n = if ($Analysis.Web) { @($Analysis.Web.Articles | Where-Object { -not $_.PSObject.Properties['Fits'] -or $_.Fits }).Count } else { 0 }
        New-Block 'Logs & solution' @(New-Line "$(if ($Analysis.Web) { "$(Format-Count $n 'article') fit$(if ($n -eq 1) { 's' })" } else { 'No article search' }), AI: $(if ($Analysis.Ai -and $Analysis.Ai.Used) { 'answered' } elseif ($Analysis.Ai) { 'not available' } else { 'not asked' }). Open the tab Logs & solution for the steps with their sources." -Tone 'Dim')
    }
    if ($Analysis.PSObject.Properties['Requirements'] -and @($Analysis.Requirements).Count) { New-Block 'Requirement rules' @(foreach ($x in $Analysis.Requirements) { New-Line $x.Rule -Mark $x.Result -Tone $(switch ($x.Result) { 'Met' { 'Good' } 'Not met' { 'Bad' } default { 'Dim' } }) -Sub $(if ($x.Device) { "This device: $($x.Device)" }) }) }
    if ($Analysis.PSObject.Properties['Check'] -and $Analysis.Check) { Get-CheckBlock $Analysis.Check }
    if ($Analysis.Verdict.Status -eq 'FAILED') {
        foreach ($p in ($Analysis.PackageLogs | Where-Object { $_.Lines.Count } | Select-Object -First 2)) { New-Block "Installer log: $($p.Name)" @(foreach ($l in ($p.Lines | Select-Object -Last 6)) { New-Line $l -Tone 'Mono' }) }
    }
}

function Get-StoryBlock {
    # The timeline, newest first, one block per day.
    param($Timeline)
    $all = @($Timeline | Where-Object { $_.Time } | Select-Object -Last 80); [array]::Reverse($all)
    foreach ($g in ($all | Group-Object { $_.Time.ToString('yyyy-MM-dd') })) {
        $day = if ($g.Name -eq (Get-Date).ToString('yyyy-MM-dd')) { 'Today' } else { $g.Group[0].Time.ToString('dddd, d MMMM', [Globalization.CultureInfo]::InvariantCulture) }
        New-Block $day @(foreach ($e in $g.Group) { New-Line $e.Text -Mark $e.Time.ToString('HH:mm:ss') -Tone $(if ($e.Level -eq 'Info') { '' } else { "$($e.Level)" }) })
    }
}

function Get-ChangeBlock {
    # What an installation changed, as blocks.
    param($Record)
    $a = Get-PackageAdvice $Record; $s = $a.Summary
    $c = [Globalization.CultureInfo]::InvariantCulture; $none = -not ($s.New.Count + $s.Changed.Count + $s.Removed.Count + $s.Registry.Count + $s.System.Count + $s.Left.Count)
    New-Block "This $(Get-ActionWord $Record)" @(
        New-Line "$($Record.Start.ToString('d MMM HH:mm:ss', $c)) to $($Record.End.ToString('HH:mm:ss', $c))" -Tone 'Dim'
        if ($none) { New-Line 'No file, registry key or Windows setting of the app was changed.' -Tone 'Warn' -Sub "Either the $(Get-ActionWord $Record) did nothing, or it changed something at a place that is not checked. See the list below." }
        else {
        New-Line "$(Format-Count $s.New.Count 'new file'), $($s.Changed.Count) changed, $($s.Removed.Count) removed$(if ($s.Size) { ", $(Format-Size $s.Size)" })" -Sub (($s.Kinds | Select-Object -First 5 | ForEach-Object { "$($_.Count) $($_.Kind)" }) -join ', ')
        if ($s.Registry.Count) { New-Line (Format-Count $s.Registry.Count 'registry key') -Sub (($s.Areas | Select-Object -First 5 | ForEach-Object { "$($_.New + $_.Changed + $_.Removed) $($_.Area)" }) -join ', ') }
        if ($s.System.Count) { New-Line (Format-Count $s.System.Count 'Windows setting') -Sub (($s.System | Group-Object Kind | Sort-Object Count -Descending | ForEach-Object { "$($_.Count) $($_.Name.ToLowerInvariant())" }) -join ', ') } })
    New-Block 'Check before production' @(foreach ($c in $a.Checks) { New-Line $c.Text -Tone $(if ($c.Level -eq 'Info') { '' } else { "$($c.Level)" }) })
    New-Block 'For your package' @(foreach ($f in $a.Facts) { New-Line $f.Value -Sub $f.Name })
    New-Block 'Folders' @(foreach ($f in ($s.Folders | Select-Object -First 8)) { New-Line $f.Folder -Sub "$(Format-Count $f.Files 'file'), $($f.Binaries) DLL or EXE, $(Format-Size $f.Size)" }; if ($s.Folders.Count -gt 8) { New-Line "$($s.Folders.Count - 8) more in the full list" -Tone 'Dim' })
    New-Block 'Windows settings' @(foreach ($x in ($s.System | Where-Object { $_.Kind -ne 'App path' } | Select-Object -First 12)) { New-Line "$($x.State) $($x.Kind.ToLowerInvariant()): $($x.Path)" -Sub "$($x.Detail)" })
    New-Block 'DLLs and programs' @(foreach ($f in ($s.Binaries | Select-Object -First 40)) { New-Line $f.Path -Tone 'Mono' }; if ($s.Binaries.Count -gt 40) { New-Line "$($s.Binaries.Count - 40) more in the full list" -Tone 'Dim' })
}

function Get-CheckedBlock {
    # Which logs, events, registry keys, files and DLLs were checked.
    param([object[]]$List)
    New-Block 'What was checked' @(foreach ($x in $List) { if ($x) { New-Line "$($x.Area): $($x.Text)" -Sub $x.Detail -Tone $x.Tone } })
}

function Get-KnownBlock {
    # All tested apps and their errors from the database.
    if (-not $script:DbPath) { return (New-Block 'Database' @(New-Line 'The database is not available.' -Tone 'Dim')) }
    $apps = @(Invoke-Db { param($sql) & $sql 'SELECT * FROM App ORDER BY LastTest DESC LIMIT 100' })
    if (-not $apps.Count) { return (New-Block 'Database' @(New-Line 'No test results yet. They appear here after the first installation.' -Tone 'Dim')) }
    foreach ($a in $apps) {
        New-Block $a.Name @(
            New-Line "Passed $($a.Passed), failed $($a.Failed)" -Sub "Last test $($a.LastTest.Substring(0, 16))"
            foreach ($i in @(Invoke-Db { param($sql) & $sql 'SELECT * FROM Issue WHERE AppKey = ? ORDER BY Seen DESC, LastSeen DESC LIMIT 10' $a.AppKey })) {
                New-Line "$($i.Code) $($i.Title)" -Tone $(if ($i.FixedOn) { 'Good' } elseif (Test-KnownIssue $i) { 'Bad' } else { '' }) -Sub "$(if ($i.FixedOn) { 'Solved' } elseif (Test-KnownIssue $i) { 'Known error' } else { 'Not confirmed' }), seen $($i.Seen)x$(if ($i.MyNote) { ". Your note: $($i.MyNote)" })"
            })
    }
}

function ConvertFrom-ConsoleText {
    # The result of MSI apps is written for the console. This makes blocks from it: capital headings become titles, wrapped lines one line.
    param([object[]]$Records)
    $rows = New-Object System.Collections.Generic.List[string]; $open = ''
    foreach ($r in $Records) { $m = $r.MessageData; if ($m -is [string]) { $rows.Add($m); continue }; if (-not $m) { continue }; $open += "$($m.Message)"; if (-not $m.NoNewLine) { $rows.Add($open); $open = '' } }
    $title = 'Result'; $lines = [System.Collections.Generic.List[object]]::new(); $skip = $true
    foreach ($t in $rows) {
        if ($t -match '^=+$') { $skip = -not $skip; $lines.Clear(); continue }
        if (-not $t.Trim() -or $t -match 'Intune App Watch') { continue }
        if ($t -cmatch '^  [A-Z][A-Z ()]{6,}$') { New-Block $title $lines.ToArray(); $lines.Clear(); $title = $t.Trim().Substring(0, 1) + $t.Trim().Substring(1).ToLowerInvariant(); continue }
        $x = $t.Trim()
        if ($x -match '^https://\S+$' -and $lines.Count) { $lines[$lines.Count - 1].Url = $x; $lines[$lines.Count - 1].HasUrl = $true }
        elseif ($t -match '^    \S' -and $lines.Count -and $title -notmatch 'log$') { $lines[$lines.Count - 1].Text += " $x" }
        else { $lines.Add((New-Line ($x -replace '^- ', '') -Tone $(if ($title -match 'log$') { 'Mono' }))) }
    }
    New-Block $title $lines.ToArray()
}

#endregion
#region workers

function Send-Window { param($Shared, [string]$Kind, $Data) $Shared.Out.Enqueue([pscustomobject]@{ Kind = $Kind; Data = $Data }) }

function Get-LiveDetail {
    # What is known about one app right now, without searching. Core changes when there is a new result.
    param($Live, [string]$Key)
    $row = $Live.Rows[$Key]
    if ($Key -match '^\{') {
        if (-not $row) { return }
        $line = @($row.Events | Sort-Object Time | ForEach-Object { [pscustomobject]@{ Time = $_.Time; Text = "$($_.Text)$(if ($_.Code) { " ($((Get-ErrorInfo $_.Code).Display))" })"; Level = $(switch ($_.Status) { 'SUCCESS' { 'Good' } 'FAILED' { 'Bad' } default { 'Info' } }) } })
        $core = "$($row.Status)|$($row.Events.Count)"
        return [pscustomobject]@{ Key = $Key; Msi = $true; Name = $row.Name; Status = $row.Status; Headline = $row.Text; Meta = 'MSI line-of-business app'; Percent = 0; Blocks = @(); Story = @(Get-StoryBlock $line); Final = $row.Status -in 'SUCCESS', 'FAILED'; Core = $core; Sig = $core; Ran = $row.Events.Count -gt 0; Last = $row.Time }
    }
    $s = $Live.Session; if (-not $s.Policies[$Key]) { return }
    $st = Get-AppState $s $Key; $now = if ($s.Live) { Get-Date } elseif ($st.LastEntry) { $st.LastEntry } else { Get-Date }
    $v = Get-Verdict $st $now; $a = if ($st.Attempts.Count) { $st.Attempts[$st.Attempts.Count - 1] } else { $null }
    $meta = @(Get-IntentText $st.Policy); $c = [Globalization.CultureInfo]::InvariantCulture
    if ($a -and $a.Start) { $meta += "started $($a.Start.ToString('d MMM HH:mm', $c))"; if ($v.To -and $v.Final) { $min = ($v.To - $a.Start).TotalMinutes; if ($min -ge 0 -and $min -lt 1440) { $meta += $(if ($min -lt 1) { 'took less than a minute' } else { "took $([int][math]::Round($min)) min" }) } } }
    if ($v.Code) { $meta += "code $($v.Code.Display)" }
    $head = $v.Headline; if ($row -and $row.Status -eq 'IN PROGRESS' -and $row.Text) { $head = $row.Text }
    $core = "$($v.Status)|$($v.Stage)|$(if ($v.Code) { $v.Code.Hex })|$($st.Attempts.Count)|$($st.Detection)"
    $pc = if ($v.Status -eq 'IN PROGRESS' -and $v.Stage -eq 'Download' -and $st.Download) { [int]$st.Download.Percent } else { 0 }
    return [pscustomobject]@{ Key = $Key; Msi = $false; Name = $st.Name; Status = $v.Status; Headline = $head; Meta = $meta -join '  -  '; Percent = $pc; Blocks = @(Get-StepBlock $v); Story = @(Get-StoryBlock $st.Timeline); Final = $v.Final; Core = $core; Sig = "$core|$head|$($st.Timeline.Count)"; Ran = $st.Attempts.Count -gt 0; Last = $st.LastEntry }
}

function Get-LiveRowData {
    param($Live)
    foreach ($r in $Live.Rows.Values) {
        $pc = 0; $st = $Live.Session.States[$r.Key]; if ($r.Status -eq 'IN PROGRESS' -and $r.Text -like 'Download*' -and $st -and $st.Download) { $pc = [int]$st.Download.Percent }
        [pscustomobject]@{ Key = $r.Key; Name = $r.Name; Sub = (Get-StatusWord $r.Status $r.Text); Tone = (Get-StatusTone $r.Status); Time = $r.Time; Percent = $pc }
    }
}

function Invoke-LiveWorker {
    # Runs in the background as long as the window is open.
    param($Shared)
    try {
        Send-Window $Shared 'Step' 'Getting ready'
        if ($LogPath.TrimEnd('\') -ne $script:DefaultLogPath) {
            # Logs of another machine: a ZIP is unpacked here, so the window shows each step.
            Send-Window $Shared 'Step' 'Opening the logs of the other machine'
            $script:LogPath = Resolve-LogPath $LogPath { param($t) Send-Window $Shared 'Step' $t }
            if (-not (Test-CopiedLogFolder $script:LogPath)) { throw "No Intune logs found in $LogPath. Choose a diagnostics ZIP of Intune, or AppWorkload.log of copied logs." }
        }
        $Shared.LogPath = $script:LogPath
        $note = Open-ChangeFolder; if ($note) { Send-Window $Shared 'Note' $note }
        $real = $LogPath.TrimEnd('\') -eq $script:DefaultLogPath
        if ($script:ChangePath -and $real -and -not (Start-Recorder $script:ChangePath)) { Send-Window $Shared 'Note' 'Windows does not allow to watch the drive. Changes are searched after the installation instead.' }
        # With copied logs the second worker starts after the list is shown, so the two do not read the same logs at the same time.
        $Shared.ChangePath = $script:ChangePath; $Shared.Recorder = $script:Recorder; $Shared.Ready = $real
        $mb = if ($real) { '' } else { ' ({0:n0} MB)' -f ((@(Get-ChildItem -LiteralPath $LogPath -File -ErrorAction SilentlyContinue) | Measure-Object Length -Sum).Sum / 1MB) }
        Send-Window $Shared 'Step' "Reading the Intune logs$mb"
        $since = Get-Date; $live = New-LiveList (New-Session $LogPath $LookbackDays) $LookbackDays; [GC]::Collect(); $Shared.Ready = $true
        $known = -1; $rowSig = ''; $sent = ''; $core = @{}; $first = $true
        while (-not $Shared.Stop) {
            try {
                if (-not $first) { [void](Update-LiveList $live); Update-Recorder $live }
                if ($live.Session.Policies.Count -ne $known) { $known = $live.Session.Policies.Count; Send-Window $Shared 'Names' @($live.Session.Policies.Values | ForEach-Object { [pscustomobject]@{ Id = "$($_.Id)".ToLowerInvariant(); Name = "$($_.Name)"; Intent = [int]$_.Intent; Source = "$($_.Source)" } }) }
                $rows = @(Get-LiveRowData $live); $sig = ($rows | Sort-Object Key | ForEach-Object { "$($_.Key)|$($_.Name)|$($_.Sub)|$($_.Time)|$($_.Percent)" }) -join "`n"
                if ($first -or $sig -ne $rowSig) { $rowSig = $sig; Send-Window $Shared 'Rows' $rows }
                if ($real) { foreach ($n in @(Get-Notice $live $since)) { Send-Window $Shared 'Notice' $n } }
                Send-Window $Shared 'Beat' (Get-Date)
            } catch { Send-Window $Shared 'Note' "A round of the live list failed: $($_.Exception.GetBaseException().Message)" }
            $first = $false; $end = (Get-Date).AddSeconds([math]::Min($PollSeconds, 5)); $turn = $true
            # Between two rounds: show the app that the user picked, at once.
            while (-not $Shared.Stop -and (Get-Date) -lt $end) {
                $key = "$($Shared.Watch)"
                if ($key -and ($turn -or $key -ne $sent)) {
                    $d = Get-LiveDetail $live $key
                    if ($d) {
                        # A fresh result waits for one more round, so the installer log and the report line are complete.
                        $old = $core[$key]; $quiet = -not $real -or -not $d.Last -or $d.Last -lt (Get-Date).AddSeconds(-15)
                        $d | Add-Member -NotePropertyName Settled -NotePropertyValue ($d.Final -and ($quiet -or ($turn -and $old -eq $d.Core)))
                        if ($turn -or -not $old) { $core[$key] = $d.Core }
                        Send-Window $Shared 'Detail' $d
                    }
                    $sent = $key
                }
                $turn = $false; Start-Sleep -Milliseconds 120
            }
        }
    } catch { Send-Window $Shared 'Broken' $_.Exception.GetBaseException().Message }
    finally { if ($script:Recorder) { Stop-Recorder } }
}

function New-SolutionMessage {
    # The tab "Logs & solution" for the window. Step: Logs, Articles or Done.
    param([string]$Key, [string]$Core, $Analysis, [string]$Step = 'Done')
    $an = $Analysis; $sol = Get-Solution $an; $an.Solution = $sol
    $busy = switch ($Step) { 'Logs' { 'Searching articles...' } 'Articles' { $(if ($Ai -ne 'Off' -and $an.Verdict.Status -eq 'FAILED') { 'Waiting for the AI. A local AI can take a few minutes.' }) } 'Ask' { 'Asking the AI. A local AI can take a few minutes. You can look at other apps in the meantime.' } default { '' } }
    $blocks = @(Get-SolutionBlock $sol -NoWeb:$NoWeb)
    if ($busy) { $blocks = @(New-Block 'Working' @(New-Line $busy -Tone 'Dim')) + $blocks }
    [pscustomobject]@{ Key = $Key; Core = $Core; Step = $Step; Blocks = $blocks; CanVote = [bool]$sol.CanVote -and $Step -eq 'Done'; CanAsk = $Step -eq 'Done' -and -not ($an.Ai -and $an.Ai.Used) -and $Ai -ne 'Off'; HasPrompt = $Step -eq 'Done' }
}

function Get-SelfCheckBlock {
    param([object[]]$List)
    New-Block 'Self-check' @(foreach ($x in $List) { New-Line "$($x.Part): $($x.Text)" -Tone $(switch ($x.State) { 'Ok' { 'Good' } 'Warn' { 'Warn' } default { 'Bad' } }) -Mark $x.State -Sub $x.Todo })
}

function Invoke-DeepJob {
    # One request of the window: Analyse, Changes, Search, Logs, List, Compare, Ask, Note, TestNote, CmdAi, CmdPrompt, Known, Vote, Prompt, SelfCheck, Certainty, Overview or TestRecord.
    param($Shared, $Live, [hashtable]$Cache, $Job)
    $key = $Job.Key; $s = $Live.Session; $have = $Cache[$key]
    if ($Job.Kind -eq 'Known') { Send-Window $Shared 'Page' ([pscustomobject]@{ Title = 'Known errors on this machine'; Sub = 'Results of the apps tested on this computer'; Blocks = @(Get-KnownBlock) }); return }
    if ($Job.Kind -eq 'Certainty') { Send-Window $Shared 'Page' ([pscustomobject]@{ Title = 'Certainty rules'; Sub = 'How the tool rates a cause. The first rule that is met decides.'; Blocks = @(Get-CertaintyBlock) }); return }
    if ($Job.Kind -eq 'SelfCheck') { Send-Window $Shared 'Page' ([pscustomobject]@{ Title = 'Self-check'; Sub = 'What the tool can read and use on this device'; Blocks = @(Get-SelfCheckBlock (Get-SelfCheck $LogPath (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -NoInternet:$NoWeb)) }); return }
    # Test record of one app when the job names one, else of all apps. Runs of other test devices come from the evidence files.
    $app = if (-not $key) { '' } elseif ($have) { $have.An.State.Name } elseif ($Live.Rows[$key]) { $Live.Rows[$key].Name } else { '' }
    if ($Job.Kind -eq 'TestRecord') { Send-Window $Shared 'Page' ([pscustomobject]@{ Title = $(if ($app) { "Test record: $app" } else { 'Test record' }); Sub = 'Every tested result saved on this computer and in the evidence files, newest first'; Blocks = @(Get-TestRecordBlock (Get-TestRecord -App $app)); Action = 'Save for approval (HTML, CSV, JSON)'; ActionJob = 'TestRecordExport'; ActionKey = $key }); return }
    if ($Job.Kind -eq 'Compare') {
        $p = if ($script:ChangePath -and $app) { Find-ChangePair $script:ChangePath $app } else { $null }
        $b = if ($p) { $d = @(Compare-ChangeRecord $p.Old $p.New); New-Block "$($p.Old.Name), $($p.Old.Start.ToString('yyyy-MM-dd HH:mm')) -> $($p.New.Name), $($p.New.Start.ToString('yyyy-MM-dd HH:mm'))" @(if ($d.Count) { foreach ($x in $d) { New-Line "$($x.Area): $($x.Text)" } } else { New-Line 'No difference in files, DLL versions, services, tasks, uninstall entries or firewall rules.' -Tone 'Good' }) }
             else { New-Block 'Compare' @(New-Line 'Two recorded installations of this app are needed. Install the old and the new version while the tool runs.' -Tone 'Dim') }
        Send-Window $Shared 'Page' ([pscustomobject]@{ Title = "Compare: $app"; Sub = 'The two newest recorded installations, matched by name'; Blocks = @($b) }); return
    }
    if ($Job.Kind -eq 'TestRecordExport') { $f = Export-TestRecord @(Get-TestRecord -App $app) $ReportPath $app; Send-Window $Shared 'Open' $f; Send-Window $Shared 'Note' "Saved: $(Split-Path $f -Leaf), with the CSV and JSON file next to it."; return }
    [void](Update-LiveList $Live)
    if ($Job.Kind -in 'Overview', 'OverviewExport') {
        $o = Get-DeviceOverview @($Live.Rows.Values)
        if ($Job.Kind -eq 'Overview') { Send-Window $Shared 'Page' ([pscustomobject]@{ Title = 'Device overview'; Sub = 'All apps of the live list on this device'; Blocks = @(Get-OverviewBlock $o); Action = 'Save as HTML and CSV'; ActionJob = 'OverviewExport' }) }
        else { $f = Export-DeviceOverview $o $ReportPath; Send-Window $Shared 'Open' $f; Send-Window $Shared 'Note' "Saved: $(Split-Path $f -Leaf) and the CSV file next to it." }
        return
    }
    if ($Job.Kind -eq 'Logs') {
        if ($key -match '^\{') {
            $row = $Live.Rows[$key]; $n = if ($row) { $row.Name } else { $key }
            $out = @(Write-LobResult $n $key 6>&1 | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$($_.MessageData)" })
            $r = Save-LogFolder $s $n $null ($out -join "`r`n") @(Get-LobEvent (Get-Date).AddDays(-$LookbackDays) | Where-Object { $_.ProductCode -eq $key -and $_.LogFile } | ForEach-Object { $_.LogFile }) $LogFolder
        } else {
            # The analysis on the screen. While the app is still running there is none, so it is made now.
            $st = Get-AppState $s $key
            $an = if ($have -and $have.Core -eq $Job.Text) { $have.An } else { Invoke-Analysis $s $st (Get-Verdict $st $(if ($s.Live) { Get-Date } elseif ($st.LastEntry) { $st.LastEntry } else { Get-Date })) }
            if ($an.Verdict.Final -and -not $an.Changes -and $script:ChangePath -and $s.Live -and $an.State.Attempts.Count) { $an.Changes = Find-ChangeRecord $script:ChangePath $key $an.State.Attempts[$an.State.Attempts.Count - 1].Start }
            $r = Save-LogFolder $s $st.Name $an '' @() $LogFolder
        }
        Send-Window $Shared 'Open' $r.Path
        Send-Window $Shared 'Note' "Saved: $(Split-Path $r.Path -Leaf)$(if ($r.Missing.Count) { '. Some parts could not be read, see Information.txt.' })"; return
    }
    if ($Job.Kind -eq 'Analyse') {
        if ($key -match '^\{') {
            $row = $Live.Rows[$key]; $out = @(Write-LobResult $(if ($row) { $row.Name }) $key 6>&1)
            Send-Window $Shared 'Result' ([pscustomobject]@{ Key = $key; Core = $Job.Text; Blocks = @(ConvertFrom-ConsoleText ($out | Where-Object { $_ -is [Management.Automation.InformationRecord] })); CanAsk = $false; CanNote = $false })
            # The tab "Logs & solution" for MSI line-of-business apps.
            $deepShared = $Shared; $deepKey = $key; $deepCore = $Job.Text
            $an = Invoke-LobAnalysis $(if ($row) { $row.Name }) $key -OnStep { param($name, $x) Send-Window $deepShared 'Solution' (New-SolutionMessage $deepKey $deepCore $x $name) }
            $Cache[$key] = [pscustomobject]@{ An = $an; Core = $Job.Text }
            Send-Window $Shared 'Solution' (New-SolutionMessage $key $Job.Text $an 'Done'); return
        }
        $st = Get-AppState $s $key; $now = if ($s.Live) { Get-Date } elseif ($st.LastEntry) { $st.LastEntry } else { Get-Date }
        # The logs are shown at once, then the articles, then the AI answer.
        $deepShared = $Shared; $deepKey = $key; $deepCore = $Job.Text
        $an = Invoke-Analysis $s $st (Get-Verdict $st $now) -OnStep { param($name, $x) Send-Window $deepShared 'Solution' (New-SolutionMessage $deepKey $deepCore $x $name) }
        $have = [pscustomobject]@{ An = $an; Core = $Job.Text }; $Cache[$key] = $have
    }
    elseif ($Job.Kind -eq 'Ask' -and $have) {
        Send-Window $Shared 'Solution' (New-SolutionMessage $key $have.Core $have.An 'Ask')
        $have.An.Ai = Get-AiAnswer $have.An
        Send-Window $Shared 'Note' $(if ($have.An.Ai.Used) { 'The AI answered. See the tab Logs & solution.' } else { "The AI gave no answer. $($have.An.Ai.Problem)" })
    }
    elseif ($Job.Kind -eq 'Vote' -and $have) { Send-Window $Shared 'Note' (Save-SolutionVote $have.An (Get-Solution $have.An) $Job.Text) }
    elseif ($Job.Kind -eq 'Prompt' -and $have) {
        # Exactly what was sent to the AI, or what would be sent. Names and addresses are masked.
        $p = if ($have.An.Ai -and $have.An.Ai.Prompt) { $have.An.Ai.Prompt } else { New-AiPrompt $have.An (Get-RedactionList $RedactWord $have.An.State.Name) }
        $f = Join-Path $ReportPath "What was sent to the AI - $(Get-SafeName $have.An.State.Name) $((Get-Date).ToString('yyyyMMdd-HHmmss')).txt"
        $head = if ($have.An.Ai -and $have.An.Ai.Prompt) { "Sent to $($have.An.Ai.Engine) $($have.An.Ai.Model)".Trim() } else { 'Not sent yet. This is what Ask AI would send' }
        [IO.File]::WriteAllText($f, "$head. Intune App Watch by $script:Author.`r`n`r`n$p", (New-Object Text.UTF8Encoding $true)); Send-Window $Shared 'Open' $f; return
    }
    elseif ($Job.Kind -eq 'CmdAi' -and $have) {
        # Button "AI suggestion" in the tab Commands. The answer is shown in the tab, marked as not verified.
        $have | Add-Member -NotePropertyName CmdAi -NotePropertyValue (Invoke-CommandAi $have.An) -Force
        Send-Window $Shared 'Note' $(if ($have.CmdAi.Used) { 'The AI answered. See the tab Commands.' } else { "The AI gave no answer. $($have.CmdAi.Problem)" })
    }
    elseif ($Job.Kind -eq 'CmdSave') {
        if ($key -match '^\{') { Send-Window $Shared 'Note' 'MSI line-of-business apps have no commands in Intune. Use Download logs.'; return }
        # Normally the analysis on the screen. Without one it is made now.
        $an = if ($have) { $have.An } else { $st = Get-AppState $s $key; Invoke-Analysis $s $st (Get-Verdict $st $(if ($s.Live) { Get-Date } elseif ($st.LastEntry) { $st.LastEntry } else { Get-Date })) }
        $r = Save-CommandFolder $an $LogFolder $(if ($have -and $have.PSObject.Properties['CmdAi']) { $have.CmdAi }) ([bool]$s.Live)
        Send-Window $Shared 'Open' $r.Path
        Send-Window $Shared 'Note' "Saved: $(Split-Path $r.Path -Leaf)$(if ($r.Missing.Count) { '. Read me.txt says what could not be saved.' })"; return
    }
    elseif ($Job.Kind -eq 'CmdPrompt' -and $have) {
        $p = if ($have.PSObject.Properties['CmdAi'] -and $have.CmdAi) { $have.CmdAi.Prompt } else { New-CommandAiPrompt $have.An (Get-RedactionList $RedactWord $have.An.State.Name) }
        $f = Join-Path $ReportPath "Commands sent to the AI - $(Get-SafeName $have.An.State.Name) $((Get-Date).ToString('yyyyMMdd-HHmmss')).txt"
        [IO.File]::WriteAllText($f, "Intune App Watch by $script:Author. Names, addresses and keys are masked.`r`n`r`n$p", (New-Object Text.UTF8Encoding $true)); Send-Window $Shared 'Open' $f; return
    }
    elseif ($Job.Kind -eq 'TestNote' -and $have) {
        $x = try { $Job.Text | ConvertFrom-Json } catch { $null }; $ok = $false
        if ($x -and $have.An.Verdict.From) { $ok = Set-TestNote "$($have.An.State.Id)|$($have.An.Verdict.From.ToString('yyyy-MM-dd HH:mm:ss'))" "$($x.Note)" -Checks @($x.Checks) }
        Send-Window $Shared 'Note' $(if ($ok) { 'Saved with the test run.' } else { 'Not saved. This test run is not in the database.' })
    }
    elseif ($Job.Kind -eq 'Note' -and $have) {
        $ok = Set-IssueNote $have.An $Job.Text; if ($ok) { $have.An.Known = Get-KnownIssue $have.An }
        Send-Window $Shared 'Note' $(if ($ok) { 'Note saved.' } else { 'Not saved. There is no saved error for this app.' })
    }
    elseif ($Job.Kind -in 'Changes', 'Search', 'List') {
        $r = if ($script:ChangePath) { Find-AppChange $Live $key $script:ChangePath -NoSearch:($Job.Kind -ne 'Search') } else { [pscustomobject]@{ Record = $null; Note = 'The changes of installations are not noted on this device.'; CanSearch = $false } }
        if ($Job.Kind -eq 'List') { if ($r.Record) { Send-Window $Shared 'Open' (Save-ChangeReport $r.Record $ReportPath) }; return }
        Send-Window $Shared 'Changes' ([pscustomobject]@{ Key = $key; Found = [bool]$r.Record; Blocks = @(if ($r.Record) { Get-ChangeBlock $r.Record } else { New-Block 'Changes' @(New-Line $r.Note) }; Get-CheckedBlock (Get-CheckedList $(if ($have) { $have.An }) $r.Record $Live.Rows[$key])); CanSearch = $r.CanSearch })
        # Now it is known if the suspected file was installed, is missing or was removed again.
        if (-not $r.Record -or -not $have -or $have.An.Verdict.Status -ne 'FAILED') { return }
        $have.An.Changes = $r.Record; $have.An.Suspect = Get-Suspect $have.An
    }
    if ($have) {
        Send-Window $Shared 'Result' ([pscustomobject]@{ Key = $key; Core = $have.Core; Blocks = @(Get-ResultBlock $have.An); CanAsk = $have.An.Verdict.Status -eq 'FAILED' -and -not ($have.An.Ai -and $have.An.Ai.Used) -and $Ai -ne 'Off'; CanNote = $have.An.Verdict.Status -eq 'FAILED' -and [bool]$script:DbPath; CanTestNote = [bool]($have.An.Verdict.Tested -and $have.An.Live -and $script:DbPath)
                CmdBlocks = @(try { Get-CommandBlock $have.An $(if ($have.PSObject.Properties['CmdAi']) { $have.CmdAi }) } catch { Write-ToolError 'Commands tab' $_; New-Block 'Commands' @(New-Line "Not shown: $($_.Exception.GetBaseException().Message)" -Tone 'Warn') }); CanCmdAi = ($Ai -ne 'Off') })
        Send-Window $Shared 'Solution' (New-SolutionMessage $key $have.Core $have.An 'Done')
    }
}

function Invoke-DeepWorker {
    # The second background worker: everything that takes longer than a moment.
    param($Shared, [bool]$FixedDatabase)
    try {
        while (-not $Shared.Ready -and -not $Shared.Stop) { Start-Sleep -Milliseconds 100 }
        if ($Shared.LogPath) { $script:LogPath = $Shared.LogPath }
        $script:ChangePath = $Shared.ChangePath; $script:Recorder = $Shared.Recorder
        if (-not $NoDatabase) { $db = Open-ToolDatabase $FixedDatabase; if (-not $db.Ok) { Send-Window $Shared 'Note' "The database cannot be used, results are not saved: $($db.Problem)" } }
        if (-not $ReportPath) { $script:ReportPath = Get-WritableFolder 'Reports' }; $Shared.ReportPath = $ReportPath
        $live = New-LiveList (New-Session $LogPath $LookbackDays) $LookbackDays; $cache = @{}; $job = $null; [GC]::Collect()
        while (-not $Shared.Stop) {
            if (-not $Shared.Jobs.TryDequeue([ref]$job)) { Start-Sleep -Milliseconds 200; continue }
            # When the user clicked on several apps in the meantime, only the last one counts.
            $next = $null; if ($job.Kind -eq 'Analyse' -and $Shared.Jobs.TryPeek([ref]$next) -and $next.Kind -eq 'Analyse') { continue }
            Send-Window $Shared 'Busy' $job
            try { Invoke-DeepJob $Shared $live $cache $job } catch { Send-Window $Shared 'Note' "This did not work: $($_.Exception.GetBaseException().Message)" }
            Send-Window $Shared 'Done' $job
        }
    } catch { Send-Window $Shared 'Note' "The in-depth analysis cannot start: $($_.Exception.GetBaseException().Message)" }
}

function Start-Worker {
    # Loads the tool into a new runspace and starts one of the two functions above.
    param($Shared, [string]$Function, [string]$Script, [hashtable]$Options, [hashtable]$More = @{})
    $rs = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace(); $rs.ApartmentState = 'MTA'; $rs.ThreadOptions = 'ReuseThread'; $rs.Open()
    $ps = [Management.Automation.PowerShell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript('param($Shared, $Function, $Script, $Options, $More) try { . $Script @Options; & $Function $Shared @More } catch { $Shared.Out.Enqueue([pscustomobject]@{ Kind = "Broken"; Data = $_.Exception.GetBaseException().Message }) }')
    [void]$ps.AddParameters(@{ Shared = $Shared; Function = $Function; Script = $Script; Options = $Options; More = $More })
    return [pscustomobject]@{ Shell = $ps; Space = $rs; Handle = $ps.BeginInvoke() }
}

#endregion

#region look

$script:Palettes = @{
    Light = @{ Bg = '#FFFFFF'; Side = '#F6F6F8'; Hover = '#ECECF1'; Pick = '#E4E4F7'; Field = '#FFFFFF'; Line = '#E3E3E9'; Ink = '#1A1A1F'; Dim = '#62626E'; Accent = '#5151CD'; OnAccent = '#FFFFFF'; Good = '#177245'; Bad = '#BF2A45'; Warn = '#8A5800'; Run = '#5151CD'; Thumb = '#C9C9D3' }
    Dark = @{ Bg = '#18181B'; Side = '#1F1F23'; Hover = '#2A2A30'; Pick = '#33334D'; Field = '#27272C'; Line = '#33333A'; Ink = '#F3F3F6'; Dim = '#A3A3AF'; Accent = '#A5A5FF'; OnAccent = '#18181B'; Good = '#52C98F'; Bad = '#FF8090'; Warn = '#EDB458'; Run = '#A5A5FF'; Thumb = '#4A4A54' }
}

$script:WindowXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="Intune App Watch" Width="1120" Height="740" MinWidth="780" MinHeight="480" WindowStartupLocation="CenterScreen" UseLayoutRounding="True" SnapsToDevicePixels="True"
    Background="{DynamicResource Bg}" Foreground="{DynamicResource Ink}" FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="14" TextOptions.TextFormattingMode="Ideal">
  <Window.Resources>
    <FontFamily x:Key="Icons">Segoe Fluent Icons, Segoe MDL2 Assets</FontFamily>
    <FontFamily x:Key="Big">Segoe UI Variable Display, Segoe UI</FontFamily>
    <Style x:Key="Focus"><Setter Property="Control.Template"><Setter.Value><ControlTemplate><Rectangle Margin="-2" RadiusX="8" RadiusY="8" StrokeThickness="2" Stroke="{DynamicResource Accent}"/></ControlTemplate></Setter.Value></Setter></Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="10"/><Setter Property="MinWidth" Value="10"/><Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
        <Track x:Name="PART_Track" IsDirectionReversed="True">
          <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False"/></Track.DecreaseRepeatButton>
          <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False"/></Track.IncreaseRepeatButton>
          <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType="Thumb"><Border CornerRadius="3" Margin="2,2,2,2" Background="{DynamicResource Thumb}"/></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
        </Track></ControlTemplate></Setter.Value></Setter>
    </Style>

    <Style x:Key="Plain" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="FocusVisualStyle" Value="{StaticResource Focus}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Padding" Value="14,0"/><Setter Property="Height" Value="34"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" CornerRadius="8" Background="Transparent" BorderBrush="{DynamicResource Line}" BorderThickness="1"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/></Border>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/></Trigger><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Icon" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Dim}"/><Setter Property="FontFamily" Value="{StaticResource Icons}"/><Setter Property="FontSize" Value="15"/><Setter Property="FocusVisualStyle" Value="{StaticResource Focus}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Width" Value="34"/><Setter Property="Height" Value="34"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" CornerRadius="8" Background="Transparent"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="TabFocus"><Setter Property="Control.Template"><Setter.Value><ControlTemplate><Rectangle Margin="-9,2,-9,6" RadiusX="7" RadiusY="7" StrokeThickness="1.5" Stroke="{DynamicResource Accent}"/></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="Tab" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource Dim}"/><Setter Property="FocusVisualStyle" Value="{StaticResource TabFocus}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,0,26,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <Grid Background="Transparent"><ContentPresenter Margin="0,8,0,12"/><Border x:Name="L" Height="2" CornerRadius="1" VerticalAlignment="Bottom" Background="Transparent"/></Grid>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter Property="Foreground" Value="{DynamicResource Ink}"/></Trigger><Trigger Property="IsChecked" Value="True"><Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="L" Property="Background" Value="{DynamicResource Accent}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>

    <Style x:Key="Input" TargetType="TextBox">
      <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="CaretBrush" Value="{DynamicResource Ink}"/><Setter Property="SelectionBrush" Value="{DynamicResource Accent}"/><Setter Property="Height" Value="38"/><Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" CornerRadius="9" Background="{DynamicResource Field}" BorderBrush="{DynamicResource Line}" BorderThickness="1">
          <Grid><TextBlock x:Name="H" Text="{TemplateBinding Tag}" Foreground="{DynamicResource Dim}" Margin="{TemplateBinding Padding}" Padding="2,0" VerticalAlignment="{TemplateBinding VerticalContentAlignment}" Visibility="Collapsed" IsHitTestVisible="False" TextTrimming="CharacterEllipsis"/><ScrollViewer x:Name="PART_ContentHost" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Grid></Border>
        <ControlTemplate.Triggers><Trigger Property="Text" Value=""><Setter TargetName="H" Property="Visibility" Value="Visible"/></Trigger><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <!-- Text that can be selected and copied. -->
    <Style x:Key="Copy" TargetType="TextBox">
      <Setter Property="IsReadOnly" Value="True"/><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="Background" Value="Transparent"/><Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="SelectionBrush" Value="{DynamicResource Accent}"/><Setter Property="IsTabStop" Value="False"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox"><Decorator x:Name="PART_ContentHost" Margin="-2,0"/></ControlTemplate></Setter.Value></Setter>
    </Style>

    <Style TargetType="ContextMenu"><Setter Property="FontSize" Value="13.5"/><Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="HasDropShadow" Value="True"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu"><Border Margin="8" Padding="5" CornerRadius="10" Background="{DynamicResource Field}" BorderBrush="{DynamicResource Line}" BorderThickness="1"><ItemsPresenter/></Border></ControlTemplate></Setter.Value></Setter></Style>
    <Style TargetType="MenuItem"><Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" CornerRadius="6" Background="Transparent" Padding="10,7"><Grid MinWidth="190"><ContentPresenter ContentSource="Header" Margin="0,0,28,0"/><TextBlock x:Name="C" Text="&#xE73E;" FontFamily="{StaticResource Icons}" Foreground="{DynamicResource Accent}" HorizontalAlignment="Right" VerticalAlignment="Center" Visibility="Collapsed"/></Grid></Border>
        <ControlTemplate.Triggers><Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/></Trigger><Trigger Property="IsChecked" Value="True"><Setter TargetName="C" Property="Visibility" Value="Visible"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter></Style>
    <Style TargetType="ToolTip"><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToolTip"><Border CornerRadius="6" Padding="9,6" Background="{DynamicResource Field}" BorderBrush="{DynamicResource Line}" BorderThickness="1"><TextBlock Text="{TemplateBinding Content}" Foreground="{DynamicResource Ink}" FontSize="12.5" TextWrapping="Wrap" MaxWidth="360"/></Border></ControlTemplate></Setter.Value></Setter></Style>

    <Style x:Key="Row" TargetType="ListBoxItem">
      <Setter Property="FocusVisualStyle" Value="{StaticResource Focus}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Margin" Value="0,0,0,2"/><Setter Property="AutomationProperties.Name" Value="{Binding Name}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem"><Border x:Name="B" CornerRadius="9" Background="Transparent" Padding="12,9"><ContentPresenter/></Border>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/></Trigger><Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Pick}"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <DataTemplate x:Key="App">
      <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="18"/><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Ellipse x:Name="Dot" Width="8" Height="8" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="0,1,0,0" Fill="{DynamicResource Line}"/>
        <TextBlock Grid.Column="1" Text="{Binding Name}" TextTrimming="CharacterEllipsis" ToolTip="{Binding Name}"/>
        <TextBlock Grid.Column="2" Text="{Binding When}" FontSize="12" Foreground="{DynamicResource Dim}" VerticalAlignment="Center" Margin="10,0,0,0"/>
        <TextBlock Grid.Row="1" Grid.Column="1" Grid.ColumnSpan="2" Text="{Binding Sub}" FontSize="12.5" Foreground="{DynamicResource Dim}" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
        <ProgressBar x:Name="P" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Height="3" Margin="0,7,0,2" Maximum="100" Value="{Binding Percent, Mode=OneWay}" Visibility="Collapsed"/></Grid>
      <DataTemplate.Triggers>
        <DataTrigger Binding="{Binding Tone}" Value="Good"><Setter TargetName="Dot" Property="Fill" Value="{DynamicResource Good}"/></DataTrigger><DataTrigger Binding="{Binding Tone}" Value="Bad"><Setter TargetName="Dot" Property="Fill" Value="{DynamicResource Bad}"/></DataTrigger>
        <DataTrigger Binding="{Binding Tone}" Value="Warn"><Setter TargetName="Dot" Property="Fill" Value="{DynamicResource Warn}"/></DataTrigger>
        <DataTrigger Binding="{Binding Tone}" Value="Run"><Setter TargetName="Dot" Property="Fill" Value="{DynamicResource Run}"/><DataTrigger.EnterActions><BeginStoryboard x:Name="Pulse"><Storyboard><DoubleAnimation Storyboard.TargetName="Dot" Storyboard.TargetProperty="Opacity" From="1" To="0.25" Duration="0:0:0.9" AutoReverse="True" RepeatBehavior="Forever"/></Storyboard></BeginStoryboard></DataTrigger.EnterActions><DataTrigger.ExitActions><RemoveStoryboard BeginStoryboardName="Pulse"/></DataTrigger.ExitActions></DataTrigger>
        <DataTrigger Binding="{Binding Loading}" Value="True"><Setter TargetName="P" Property="Visibility" Value="Visible"/></DataTrigger>
      </DataTemplate.Triggers>
    </DataTemplate>

    <Style TargetType="ProgressBar"><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar"><Grid ClipToBounds="True"><Border x:Name="PART_Track" CornerRadius="1.5" Background="{DynamicResource Line}"/><Border x:Name="PART_Indicator" CornerRadius="1.5" HorizontalAlignment="Left" Background="{DynamicResource Accent}"/></Grid></ControlTemplate></Setter.Value></Setter></Style>

    <DataTemplate x:Key="LineView">
      <Grid Margin="0,0,0,9"><Grid.ColumnDefinitions><ColumnDefinition Width="Auto" SharedSizeGroup="M"/><ColumnDefinition/></Grid.ColumnDefinitions><Grid.RowDefinitions><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
        <TextBlock x:Name="M" Text="{Binding Mark}" Foreground="{DynamicResource Dim}" Margin="0,0,14,0" Typography.NumeralAlignment="Tabular"/>
        <TextBox x:Name="T" Grid.Column="1" Style="{StaticResource Copy}" Text="{Binding Text, Mode=OneWay}"/>
        <TextBlock x:Name="U" Grid.Column="1" TextWrapping="Wrap" Visibility="Collapsed"><Hyperlink Tag="{Binding Url}" Foreground="{DynamicResource Accent}" TextDecorations="None"><Run Text="{Binding Text, Mode=OneWay}"/></Hyperlink></TextBlock>
        <TextBox x:Name="S" Grid.Row="1" Grid.Column="1" Style="{StaticResource Copy}" Text="{Binding Sub, Mode=OneWay}" Foreground="{DynamicResource Dim}" FontSize="12.5" Margin="0,1,0,0"/></Grid>
      <DataTemplate.Triggers>
        <DataTrigger Binding="{Binding Mark}" Value=""><Setter TargetName="M" Property="Visibility" Value="Collapsed"/></DataTrigger><DataTrigger Binding="{Binding Sub}" Value=""><Setter TargetName="S" Property="Visibility" Value="Collapsed"/></DataTrigger>
        <DataTrigger Binding="{Binding Tone}" Value="Good"><Setter TargetName="T" Property="Foreground" Value="{DynamicResource Good}"/></DataTrigger><DataTrigger Binding="{Binding Tone}" Value="Bad"><Setter TargetName="T" Property="Foreground" Value="{DynamicResource Bad}"/></DataTrigger>
        <DataTrigger Binding="{Binding Tone}" Value="Warn"><Setter TargetName="T" Property="Foreground" Value="{DynamicResource Warn}"/></DataTrigger><DataTrigger Binding="{Binding Tone}" Value="Dim"><Setter TargetName="T" Property="Foreground" Value="{DynamicResource Dim}"/></DataTrigger>
        <DataTrigger Binding="{Binding Tone}" Value="Mono"><Setter TargetName="T" Property="FontFamily" Value="Cascadia Mono, Consolas"/><Setter TargetName="T" Property="FontSize" Value="12.5"/><Setter TargetName="T" Property="Foreground" Value="{DynamicResource Dim}"/></DataTrigger>
        <MultiDataTrigger><MultiDataTrigger.Conditions><Condition Binding="{Binding HasUrl}" Value="True"/></MultiDataTrigger.Conditions><Setter TargetName="T" Property="Visibility" Value="Collapsed"/><Setter TargetName="U" Property="Visibility" Value="Visible"/></MultiDataTrigger>
      </DataTemplate.Triggers>
    </DataTemplate>
    <DataTemplate x:Key="BlockView">
      <StackPanel Margin="0,0,0,22"><TextBlock x:Name="Ti" Text="{Binding Title}" FontSize="15.5" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,9"/>
        <ToggleButton x:Name="Fo" Visibility="Collapsed" IsChecked="{Binding Open, Mode=OneTime}" Cursor="Hand" Margin="0,0,0,9" HorizontalAlignment="Left" AutomationProperties.Name="{Binding Title}" ToolTip="Show or hide">
          <ToggleButton.Template><ControlTemplate TargetType="ToggleButton"><StackPanel Orientation="Horizontal" Background="Transparent"><TextBlock x:Name="A" Text="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{DynamicResource Dim}" VerticalAlignment="Center" Margin="0,2,9,0"/><TextBlock Text="{Binding Title}" FontSize="15.5" FontWeight="SemiBold" Foreground="{DynamicResource Ink}"/><TextBlock x:Name="N" Text="{Binding FoldNote}" FontSize="12.5" Foreground="{DynamicResource Dim}" VerticalAlignment="Center" Margin="10,2,0,0"/></StackPanel>
            <ControlTemplate.Triggers><Trigger Property="IsChecked" Value="True"><Setter TargetName="A" Property="Text" Value="&#xE70D;"/><Setter TargetName="N" Property="Visibility" Value="Collapsed"/></Trigger><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="A" Property="Foreground" Value="{DynamicResource Accent}"/></Trigger></ControlTemplate.Triggers></ControlTemplate></ToggleButton.Template></ToggleButton>
        <ItemsControl x:Name="Li" ItemsSource="{Binding Lines}" ItemTemplate="{StaticResource LineView}" Grid.IsSharedSizeScope="True" Focusable="False"/></StackPanel>
      <DataTemplate.Triggers>
        <DataTrigger Binding="{Binding Fold}" Value="True"><Setter TargetName="Ti" Property="Visibility" Value="Collapsed"/><Setter TargetName="Fo" Property="Visibility" Value="Visible"/></DataTrigger>
        <MultiDataTrigger><MultiDataTrigger.Conditions><Condition Binding="{Binding Fold}" Value="True"/><Condition Binding="{Binding IsChecked, ElementName=Fo}" Value="False"/></MultiDataTrigger.Conditions><Setter TargetName="Li" Property="Visibility" Value="Collapsed"/></MultiDataTrigger>
      </DataTemplate.Triggers>
    </DataTemplate>
  </Window.Resources>

  <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="340"/><ColumnDefinition/></Grid.ColumnDefinitions>
    <Border Background="{DynamicResource Side}">
      <Grid Margin="14,18,10,10"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid Margin="12,0,0,18"><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><StackPanel><TextBlock Text="Intune App Watch" FontFamily="{StaticResource Big}" FontSize="20" FontWeight="SemiBold"/><TextBlock Foreground="{DynamicResource Dim}" Margin="0,1,0,0"><Run Text="by "/><Run x:Name="Author" Foreground="{DynamicResource Accent}" FontWeight="SemiBold"/></TextBlock></StackPanel>
          <Button x:Name="More" Grid.Column="1" Style="{StaticResource Plain}" VerticalAlignment="Top" Margin="8,2,0,0" AutomationProperties.Name="Settings" ToolTip="Settings and tools"><StackPanel Orientation="Horizontal"><TextBlock Text="&#xE713;" FontFamily="{StaticResource Icons}" VerticalAlignment="Center" Margin="0,1,7,0"/><TextBlock Text="Settings"/></StackPanel></Button></Grid>
        <Grid Grid.Row="1" Margin="0,0,4,12"><TextBox x:Name="Find" Style="{StaticResource Input}" Tag="Find an app" Padding="36,0,34,0" AutomationProperties.Name="Find an app"/><TextBlock Text="&#xE721;" FontFamily="{StaticResource Icons}" Foreground="{DynamicResource Dim}" Margin="13,1,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Button x:Name="Clear" Style="{StaticResource Icon}" Content="&#xE711;" FontSize="11" Width="30" Height="30" Margin="0,0,4,0" HorizontalAlignment="Right" Visibility="Collapsed" AutomationProperties.Name="Clear the search"/></Grid>
        <ListBox x:Name="Apps" Grid.Row="2" Background="Transparent" BorderThickness="0" Padding="0" Foreground="{DynamicResource Ink}" ItemContainerStyle="{StaticResource Row}" ItemTemplate="{StaticResource App}" SelectedValuePath="Key" ScrollViewer.HorizontalScrollBarVisibility="Disabled" AutomationProperties.Name="Apps"/>
        <TextBlock x:Name="None" Grid.Row="2" Margin="12,8,16,0" TextWrapping="Wrap" Foreground="{DynamicResource Dim}" FontSize="13" LineHeight="20" VerticalAlignment="Top"/>
        <Grid Grid.Row="3" Margin="12,8,0,0"><Grid.ColumnDefinitions><ColumnDefinition Width="18"/><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Ellipse x:Name="Beat" Width="8" Height="8" HorizontalAlignment="Left" Fill="{DynamicResource Warn}"/><TextBlock x:Name="State" Grid.Column="1" FontSize="12.5" Foreground="{DynamicResource Dim}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/></Grid>
      </Grid>
    </Border>

    <Grid Grid.Column="1">
      <StackPanel x:Name="Empty" VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="380" Margin="30,0,30,40"><Image x:Name="Logo" Width="56" Height="56" Margin="0,0,0,20"/><TextBlock x:Name="EmptyTitle" FontFamily="{StaticResource Big}" FontSize="22" FontWeight="SemiBold" TextAlignment="Center" TextWrapping="Wrap"/><TextBlock x:Name="EmptyText" Foreground="{DynamicResource Dim}" TextAlignment="Center" TextWrapping="Wrap" Margin="0,8,0,0" LineHeight="21"/></StackPanel>
      <Grid x:Name="Page" Visibility="Collapsed"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid Margin="36,26,28,0"><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <StackPanel Margin="0,0,20,0"><TextBlock x:Name="Status" FontWeight="SemiBold" FontSize="13.5"/><TextBlock x:Name="AppName" FontFamily="{StaticResource Big}" FontSize="27" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,3,0,5"/><TextBox x:Name="Headline" Style="{StaticResource Copy}" FontSize="15"/><TextBox x:Name="Meta" Style="{StaticResource Copy}" Foreground="{DynamicResource Dim}" FontSize="12.5" Margin="0,5,0,0"/></StackPanel>
          <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Top"><Button x:Name="Ask" Style="{StaticResource Plain}" Content="Ask AI" Margin="0,0,8,0" Visibility="Collapsed"/><Button x:Name="Logs" Style="{StaticResource Plain}" Content="Download logs" ToolTip="Saves all logs and the report in a folder on the desktop" Visibility="Collapsed"/></StackPanel></Grid>
        <Grid Grid.Row="1" Margin="36,16,28,0"><StackPanel x:Name="Tabs" Orientation="Horizontal"><RadioButton x:Name="TabResult" Style="{StaticResource Tab}" Content="Result" IsChecked="True"/><RadioButton x:Name="TabStory" Style="{StaticResource Tab}" Content="Timeline"/><RadioButton x:Name="TabChanges" Style="{StaticResource Tab}" Content="Changes"/><RadioButton x:Name="TabCommands" Style="{StaticResource Tab}" Content="Commands"/><RadioButton x:Name="TabSolution" Style="{StaticResource Tab}" Content="Logs &amp; solution"/></StackPanel>
          <TextBlock x:Name="Working" HorizontalAlignment="Right" VerticalAlignment="Center" FontSize="12.5" Foreground="{DynamicResource Dim}" Margin="0,0,0,4"/>
          <Border Height="1" VerticalAlignment="Bottom" Background="{DynamicResource Line}" Margin="0,0,0,0" Panel.ZIndex="-1"/><Canvas x:Name="Slide" Height="2" VerticalAlignment="Bottom" ClipToBounds="True" Visibility="Collapsed"><Border x:Name="Slider" Width="140" Height="2" CornerRadius="1" Background="{DynamicResource Accent}"/></Canvas></Grid>
        <ScrollViewer x:Name="Scroll" Grid.Row="2" VerticalScrollBarVisibility="Auto" Focusable="False"><StackPanel MaxWidth="780" HorizontalAlignment="Left" Margin="36,22,28,10"><ItemsControl x:Name="Body" ItemTemplate="{StaticResource BlockView}" Focusable="False"/>
            <StackPanel x:Name="ChangeBar" Orientation="Horizontal" Visibility="Collapsed" Margin="0,0,0,24"><Button x:Name="Search" Style="{StaticResource Plain}" Content="Search now, 1 to 2 minutes" Margin="0,0,8,0"/><Button x:Name="List" Style="{StaticResource Plain}" Content="Open the full list" Margin="0,0,8,0"/><Button x:Name="CompareRec" Style="{StaticResource Plain}" Content="Compare with the last version"/></StackPanel>
            <StackPanel x:Name="CommandBar" Orientation="Horizontal" Visibility="Collapsed" Margin="0,0,0,24"><Button x:Name="CmdSave" Style="{StaticResource Plain}" Content="Download" Margin="0,0,8,0" ToolTip="Saves commands, rules, detection and requirement scripts, the package scripts and the PSADT log in a folder on the desktop. Passwords and keys are masked."/><Button x:Name="CmdAi" Style="{StaticResource Plain}" Content="AI suggestion" Margin="0,0,8,0" ToolTip="Asks the AI to score the commands and suggest improvements. Names and keys are masked."/><Button x:Name="CmdSent" Style="{StaticResource Plain}" Content="What is sent to the AI"/></StackPanel>
            <StackPanel x:Name="FeedbackBar" Visibility="Collapsed" Margin="0,0,0,24"><StackPanel Orientation="Horizontal" Margin="0,0,0,12"><RadioButton x:Name="KindProblem" Style="{StaticResource Tab}" GroupName="Kind" Content="Problem" IsChecked="True"/><RadioButton x:Name="KindIdea" Style="{StaticResource Tab}" GroupName="Kind" Content="Idea"/><RadioButton x:Name="KindPraise" Style="{StaticResource Tab}" GroupName="Kind" Content="Praise"/></StackPanel>
              <TextBox x:Name="FeedbackText" Style="{StaticResource Input}" Tag="What happened, or what would help you?" Height="170" MinWidth="520" MaxLength="1200" Padding="12,10" VerticalContentAlignment="Top" AcceptsReturn="True" TextWrapping="Wrap" AutomationProperties.Name="Your feedback"/>
              <TextBlock Foreground="{DynamicResource Dim}" FontSize="12.5" TextWrapping="Wrap" Margin="0,8,0,14" Text="Your mail app opens with this text. Nothing is sent before you click Send there. Please do not write passwords or internal names."/>
              <Button x:Name="FeedbackSend" Style="{StaticResource Plain}" Content="Open the mail" HorizontalAlignment="Left"/></StackPanel>
            <StackPanel x:Name="SolutionBar" Visibility="Collapsed" Margin="0,0,0,24"><StackPanel Orientation="Horizontal"><Button x:Name="Worked" Style="{StaticResource Plain}" Content="It worked" Margin="0,0,8,0"/><Button x:Name="NotHelped" Style="{StaticResource Plain}" Content="Did not help" Margin="0,0,8,0"/><Button x:Name="AskAi" Style="{StaticResource Plain}" Content="Ask AI" Margin="0,0,8,0"/><Button x:Name="Sent" Style="{StaticResource Plain}" Content="What is sent to the AI"/></StackPanel>
              <TextBlock Foreground="{DynamicResource Dim}" FontSize="12.5" TextWrapping="Wrap" Margin="0,8,0,0" Text="An AI answer is a suggestion. The tool never runs a command of the AI."/></StackPanel>
            <StackPanel x:Name="PageBar" Orientation="Horizontal" Visibility="Collapsed" Margin="0,0,0,24"><Button x:Name="PageAction" Style="{StaticResource Plain}" Content="Save"/></StackPanel>
            <StackPanel x:Name="NoteBar" Visibility="Collapsed" Margin="0,0,0,24"><TextBlock Text="How did you fix it?" FontSize="15.5" FontWeight="SemiBold" Margin="0,0,0,9"/><Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBox x:Name="NoteText" Style="{StaticResource Input}" Tag="The tool shows your note when this error comes back" Padding="12,0" MinWidth="380" AutomationProperties.Name="How did you fix it?"/><Button x:Name="NoteSave" Grid.Column="1" Style="{StaticResource Plain}" Height="38" Content="Save" Margin="8,0,0,0"/></Grid></StackPanel>
            <StackPanel x:Name="TestNoteBar" Visibility="Collapsed" Margin="0,0,0,24"><TextBlock Text="Note on this test run" FontSize="15.5" FontWeight="SemiBold" Margin="0,0,0,9"/><WrapPanel Margin="0,0,0,8"><CheckBox x:Name="TnUser" Content="Standard user" Foreground="{DynamicResource Ink}" Margin="0,0,16,4"/><CheckBox x:Name="TnRestart" Content="Restart checked" Foreground="{DynamicResource Ink}" Margin="0,0,16,4"/><CheckBox x:Name="TnStarts" Content="App starts" Foreground="{DynamicResource Ink}" Margin="0,0,16,4"/><CheckBox x:Name="TnClean" Content="Uninstall clean" Foreground="{DynamicResource Ink}" Margin="0,0,16,4"/></WrapPanel><Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBox x:Name="TestNoteText" Style="{StaticResource Input}" Tag="Goes into the test record for the approval" Padding="12,0" MinWidth="380" AutomationProperties.Name="Note on this test run"/><Button x:Name="TestNoteSave" Grid.Column="1" Style="{StaticResource Plain}" Height="38" Content="Save" Margin="8,0,0,0"/></Grid></StackPanel></StackPanel></ScrollViewer>
      </Grid>
      <Border x:Name="Toast" VerticalAlignment="Bottom" HorizontalAlignment="Center" Margin="30,0,30,22" Padding="16,10" CornerRadius="10" Background="{DynamicResource Ink}" Visibility="Collapsed" MaxWidth="560"><TextBlock x:Name="ToastText" Foreground="{DynamicResource Bg}" FontSize="13" TextWrapping="Wrap"/></Border>
    </Grid>
  </Grid>
</Window>
'@

function Test-DarkMode { try { return (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme -eq 0 } catch { return $false } }

function ConvertTo-TitleColour { param($Colour) [int]$Colour.R + 256 * [int]$Colour.G + 65536 * [int]$Colour.B }

function Set-WindowLook {
    # Colours like Windows: light, dark or high contrast. Does nothing when they are already right.
    param([string]$Look)
    $w = $script:Ui; if (-not $Look) { $Look = if ([Windows.SystemParameters]::HighContrast) { 'Contrast' } elseif (Test-DarkMode) { 'Dark' } else { 'Light' } }
    if ($w.Look -eq $Look) { return }; $w.Look = $Look
    if ($Look -eq 'Contrast') {
        $c = [Windows.SystemColors]; $p = @{ Bg = $c::WindowColor; Side = $c::WindowColor; Hover = $c::WindowColor; Pick = $c::WindowColor; Field = $c::WindowColor; Line = $c::WindowTextColor; Thumb = $c::WindowTextColor; OnAccent = $c::HighlightTextColor; Accent = $c::HotTrackColor }
        foreach ($k in 'Ink', 'Dim', 'Good', 'Bad', 'Warn', 'Run') { $p[$k] = $c::WindowTextColor }
    } else { $p = $script:Palettes[$Look] }
    foreach ($k in $p.Keys) { $b = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]$(if ($p[$k] -is [string]) { [Windows.Media.ColorConverter]::ConvertFromString($p[$k]) } else { $p[$k] })); $b.Freeze(); $w.Window.Resources[$k] = $b.PSObject.BaseObject }
    # The title bar gets the colour of the left side. Windows 10 ignores what it does not know.
    if ($w.Handle -and ('IntuneAppWatch.Shell' -as [type])) {
        $bar = $w.Window.Resources['Bg'].Color; $ink = $w.Window.Resources['Ink'].Color
        [IntuneAppWatch.Shell]::Colour($w.Handle, ($bar.R * 0.299 + $bar.G * 0.587 + $bar.B * 0.114) -lt 128, (ConvertTo-TitleColour $bar), (ConvertTo-TitleColour $ink))
    }
}

function Import-ShellSource {
    if ('IntuneAppWatch.Shell' -as [type]) { return }
    try {
        Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
namespace IntuneAppWatch { public static class Shell {
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SetCurrentProcessExplicitAppUserModelID(string id);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
  public static void Colour(IntPtr h, bool dark, int bar, int text) { int d = dark ? 1 : 0; DwmSetWindowAttribute(h, 20, ref d, 4); DwmSetWindowAttribute(h, 35, ref bar, 4); DwmSetWindowAttribute(h, 36, ref text, 4); }
  public static void Name(string id) { SetCurrentProcessExplicitAppUserModelID(id); }
  public static void Show(IntPtr h) { ShowWindow(h, 5); }
} }
'@
    } catch { Write-Verbose 'The title bar keeps the colour of Windows.' }
}
#endregion

#region window

$script:Ui = $null
$script:JobText = @{ Analyse = 'Checking logs, events and articles'; Changes = 'Looking for the list of changes'; Search = 'Searching the drive and the registry'; List = 'Writing the list'; Logs = 'Collecting the logs'; Ask = 'Asking the AI'; Note = 'Saving'; Known = 'Reading the database'; Vote = 'Saving'; Prompt = 'Writing the prompt'; SelfCheck = 'Checking the tool'; Overview = 'Counting the apps'; OverviewExport = 'Writing the files'; TestRecord = 'Reading the database'; TestRecordExport = 'Writing the page' }

function Set-Visible { param($Control, [bool]$On) $Control.Visibility = if ($On) { 'Visible' } else { 'Collapsed' } }

function Show-Hint {
    # A short message at the bottom that goes away by itself.
    param([string]$Text)
    $w = $script:Ui; $w.ToastText.Text = $Text; Set-Visible $w.Toast $true; $w.HintEnd = (Get-Date).AddSeconds([math]::Max(5, $Text.Length / 14))
}

function Send-Job { param([string]$Kind, [string]$Key, [string]$Text) $script:Ui.Shared.Jobs.Enqueue([pscustomobject]@{ Kind = $Kind; Key = $Key; Text = $Text }) }

function Set-Cell { param($Row, [string]$Column, $Value) if ($Row[$Column] -ne $Value) { $Row[$Column] = $Value } }

function Update-AppTable {
    # Takes over the rows of the live list. Only what changed is written, so the list does not flicker.
    param($Rows)
    $w = $script:Ui; $t = $w.Table
    foreach ($r in $Rows) {
        $x = $t.Rows.Find($r.Key); $new = $null -eq $x; $old = if ($new) { '' } else { $x['Tone'] }
        if ($new) { $x = $t.NewRow(); $x['Key'] = $r.Key; $x['Rank'] = 0; $x['Show'] = $true }
        Set-Cell $x 'Extra' $false; Set-Cell $x 'Name' "$($r.Name)"; Set-Cell $x 'Sub' "$($r.Sub)"; Set-Cell $x 'Tone' "$($r.Tone)"; Set-Cell $x 'When' (Get-WhenText $r.Time); Set-Cell $x 'Percent' ([int]$r.Percent); Set-Cell $x 'Loading' ($r.Percent -gt 0)
        Set-Cell $x 'Order' ([long]$(if ($r.Time) { $r.Time.Ticks } else { 0 }) + [long]$(if ($r.Tone -eq 'Run') { 1000000000000000000 } else { 0 }))
        if ($new) { $t.Rows.Add($x) }
        # Nothing is open and an app starts: show it.
        if ($w.Loaded -and $r.Tone -eq 'Run' -and $old -ne 'Run' -and -not $w.Key -and -not $w.Page.IsVisible) { $w.Follow = $r.Key }
    }
}

function Update-Search {
    # One word is enough. Apps that Intune knows but has not started yet are shown too.
    $w = $script:Ui; $t = $w.Table; $text = $w.Find.Text.Trim(); Set-Visible $w.Clear ($text -ne '')
    $w.Quiet = $true
    try {
        $rank = @{}
        if ($text) {
            $hit = @(Find-App $text $w.Names); $n = 1; $words = @($text.ToLowerInvariant() -split '\s+')
            foreach ($p in $hit) { $rank[$p.Id] = $n++ }
            foreach ($x in $t.Rows) { $name = $x['Name'].ToLowerInvariant(); if (-not $rank.ContainsKey($x['Key']) -and -not @($words | Where-Object { -not $name.Contains($_) }).Count) { $rank[$x['Key']] = $n++ } }
            if (-not $rank.Count) { $hit = @(Find-SimilarApp $text $w.Names); foreach ($p in $hit) { $rank[$p.Id] = $n++ } }
            foreach ($p in ($hit | Select-Object -First 40)) {
                if ($t.Rows.Find($p.Id)) { continue }
                $x = $t.NewRow(); $x['Key'] = $p.Id; $x['Name'] = $p.Name; $x['Sub'] = "$(if ($p.Intent -eq 0) { 'Not assigned directly' } else { Get-IntentText $p }), no activity in the last $LookbackDays days"; $x['Tone'] = ''; $x['When'] = ''; $x['Percent'] = 0; $x['Loading'] = $false; $x['Order'] = 0; $x['Rank'] = $rank[$p.Id]; $x['Show'] = $true; $x['Extra'] = $true; $t.Rows.Add($x)
            }
        }
        foreach ($x in @($t.Rows)) {
            if ($text) { Set-Cell $x 'Rank' ([int]$rank[$x['Key']]); Set-Cell $x 'Show' $rank.ContainsKey($x['Key']) }
            elseif ($x['Extra'] -and $x['Key'] -ne $w.Key) { $t.Rows.Remove($x) }
            else { Set-Cell $x 'Rank' 0; Set-Cell $x 'Show' $true }
        }
        $w.Apps.SelectedValue = $w.Key
    } finally { $w.Quiet = $false }
    $w.None.Text = if ($t.DefaultView.Count -or -not $w.Loaded) { '' }
    elseif ($text) { "No app like '$text' yet.`n`nIntune writes the name of an optional app to its logs after you click Install in the Company Portal. This can take some minutes. It appears here by itself." }
    else { "No installations in the last $LookbackDays days." }
}

function Set-Body {
    # Fills the page for the open tab. Does nothing when it already shows this, so the place and a selection stay.
    $w = $script:Ui; $d = $w.Detail; if (-not $d) { return }
    $tab = if ($w.TabStory.IsChecked) { 'Story' } elseif ($w.TabChanges.IsChecked) { 'Changes' } elseif ($w.TabCommands.IsChecked) { 'Commands' } elseif ($w.TabSolution.IsChecked) { 'Solution' } else { 'Result' }
    $r = $w.Results[$d.Key]; if ($r -and $r.Core -ne $d.Core) { $r = $null }; $c = $w.Changes[$d.Key]
    $o = $w.Solutions[$d.Key]; if ($o -and $o.Core -ne $d.Core) { $o = $null }
    Set-Visible $w.Logs $true; Set-Visible $w.Ask ($r -and $r.CanAsk); Set-Visible $w.PageBar $false
    Set-Visible $w.NoteBar ($tab -eq 'Result' -and $r -and $r.CanNote); Set-Visible $w.TestNoteBar ($tab -eq 'Result' -and $r -and $r.PSObject.Properties['CanTestNote'] -and $r.CanTestNote); Set-Visible $w.ChangeBar ($tab -eq 'Changes' -and $c -and ($c.Found -or $c.CanSearch)); if ($c) { Set-Visible $w.Search $c.CanSearch; Set-Visible $w.List $c.Found; Set-Visible $w.CompareRec $c.Found }
    Set-Visible $w.CommandBar ($tab -eq 'Commands' -and $r -and $r.PSObject.Properties['CmdBlocks']); Set-Visible $w.CmdSent ($r -and $r.PSObject.Properties['CanCmdAi'] -and $r.CanCmdAi)
    if (-not ($r -and $r.PSObject.Properties['CanCmdAi'] -and $r.CanCmdAi)) { Set-Visible $w.CmdAi $false }
    Set-Visible $w.SolutionBar ($tab -eq 'Solution' -and $o -and ($o.CanVote -or $o.CanAsk -or $o.HasPrompt)); if ($o) { Set-Visible $w.Worked $o.CanVote; Set-Visible $w.NotHelped $o.CanVote; Set-Visible $w.AskAi $o.CanAsk; Set-Visible $w.Sent $o.HasPrompt }
    $wait = New-Block 'Logs & solution' @(New-Line $(if (-not $d.Ran) { 'Intune has not started this app yet, so there is nothing to analyse.' } else { 'Reading the logs...' }) -Tone 'Dim')
    $blocks, $sig = switch ($tab) { 'Story' { $d.Story, $d.Sig } 'Changes' { $(if ($c) { , $c.Blocks } else { , @() }), $(if ($c) { $c.Stamp }) } 'Commands' { if ($r -and $r.PSObject.Properties['CmdBlocks']) { $r.CmdBlocks, "$($r.Stamp)" } else { @((New-Block 'Commands' @(New-Line $(if (-not $d.Ran) { 'Intune has not started this app yet.' } elseif ($d.Key -match '^\{') { 'MSI line-of-business apps have no install command in Intune.' } else { 'Reading the logs...' }) -Tone 'Dim'))), 'wait' } } 'Solution' { if ($o) { $o.Blocks, $o.Stamp } else { , @($wait), 'wait' } } default { if ($r) { $r.Blocks, $r.Stamp } else { $d.Blocks, $d.Sig } } }
    $sig = "$($d.Key)|$tab|$sig"; if ($sig -eq $w.Shown) { return }
    $same = $w.Shown -like "$($d.Key)|$tab|*"; $w.Shown = $sig; $w.Body.ItemsSource = [object[]](Set-FoldState @($blocks)); if (-not $same) { $w.Scroll.ScrollToTop() }
}

function Show-Head {
    param([string]$Status, [string]$Tone, [string]$Name, [string]$Headline, [string]$Meta)
    $w = $script:Ui; $w.Status.Text = $Status; $w.Status.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(if ($Tone) { $Tone } else { 'Dim' }))
    $w.AppName.Text = $Name; $w.Headline.Text = $Headline; $w.Meta.Text = $Meta
    Set-Visible $w.Status ($Status -ne ''); Set-Visible $w.Headline ($Headline -ne ''); Set-Visible $w.Meta ($Meta -ne ''); Set-Visible $w.Empty $false; Set-Visible $w.Page $true
}

function Show-Detail {
    # New facts about the open app. Asks for the in-depth analysis when there is a final result.
    param($Detail)
    $w = $script:Ui; if ($Detail.Key -ne $w.Key) { return }
    $w.Detail = $Detail; $text = (Get-Culture).TextInfo.ToLower($Detail.Status)
    Show-Head ($text.Substring(0, 1).ToUpperInvariant() + $text.Substring(1)) (Get-StatusTone $Detail.Status) $Detail.Name $Detail.Headline $Detail.Meta
    $r = $w.Results[$Detail.Key]
    if ($Detail.Settled -and (-not $r -or $r.Core -ne $Detail.Core) -and $w.Asked[$Detail.Key] -ne $Detail.Core) { $w.Asked[$Detail.Key] = $Detail.Core; Send-Job 'Analyse' $Detail.Key $Detail.Core }
    Set-Body; Request-Change; Request-Solution; Update-Working
}

function Request-Change {
    # The Changes tab is open: is there a saved list of changes? Asks again after a while, because the list is ready about a minute after the installation.
    $w = $script:Ui; if (-not $w.TabChanges.IsChecked -or -not $w.Detail -or $w.Detail.Key -ne $w.Key) { return }
    $c = $w.Changes[$w.Key]; if ($c -and ($c.Found -or $c.CanSearch)) { if ($c.Core -eq $w.Detail.Core) { return } }
    $at = $w.ChangeAsked[$w.Key]; if ($at -and $at -gt (Get-Date).AddSeconds(-15)) { return }
    $w.ChangeAsked[$w.Key] = Get-Date; Send-Job 'Changes' $w.Key
}

function Request-Solution {
    # The tab "Logs & solution" is open but there is no analysis for this state yet (the app is still running or waiting): make one.
    $w = $script:Ui; if (-not $w.TabSolution.IsChecked -or -not $w.Detail -or $w.Detail.Key -ne $w.Key -or -not $w.Detail.Ran) { return }
    $o = $w.Solutions[$w.Key]; if ($o -and $o.Core -eq $w.Detail.Core) { return }
    if ($w.Asked[$w.Key] -eq $w.Detail.Core) { return }
    $w.Asked[$w.Key] = $w.Detail.Core; Send-Job 'Analyse' $w.Key $w.Detail.Core
}

function Show-App {
    param([string]$Key)
    $w = $script:Ui; if (-not $Key -or $Key -eq $w.Key) { return }
    $w.Key = $Key; $w.Detail = $null; $w.Shown = ''; $w.Shared.Watch = $Key; $w.Body.ItemsSource = $null; $w.NoteText.Text = ''
    Set-Visible $w.Tabs $true; foreach ($c in $w.Logs, $w.Ask, $w.NoteBar, $w.TestNoteBar, $w.ChangeBar, $w.FeedbackBar, $w.SolutionBar, $w.PageBar) { Set-Visible $c $false }; $w.TabResult.IsChecked = $true
    $x = $w.Table.Rows.Find($Key); Show-Head '' '' $(if ($x) { $x['Name'] } else { '' }) '' ''
    $w.Quiet = $true; try { $w.Apps.SelectedValue = $Key; if ($w.Apps.SelectedItem) { $w.Apps.ScrollIntoView($w.Apps.SelectedItem) } } finally { $w.Quiet = $false }
    Update-Working
}

function Show-Page {
    # A page that does not belong to an app.
    param([string]$Title, [string]$Sub)
    $w = $script:Ui; $w.Key = ''; $w.Detail = $null; $w.Shared.Watch = ''; $w.Shown = ''; $w.Body.ItemsSource = $null
    $w.Quiet = $true; try { $w.Apps.SelectedItem = $null } finally { $w.Quiet = $false }
    Show-Head '' '' $Title $Sub ''; foreach ($c in $w.Tabs, $w.Logs, $w.Ask, $w.NoteBar, $w.ChangeBar, $w.FeedbackBar, $w.SolutionBar, $w.PageBar) { Set-Visible $c $false }; Update-Working
}

function Show-FeedbackPage { $w = $script:Ui; Show-Page 'Feedback' "Goes to $script:Author by e-mail, $script:FeedbackTo"; Set-Visible $w.FeedbackBar $true; $w.Scroll.ScrollToTop(); [void]$w.FeedbackText.Focus() }

function Submit-Feedback {
    $w = $script:Ui; $text = $w.FeedbackText.Text.Trim(); if (-not $text) { Show-Hint 'Please write something first.'; return }
    $kind = if ($w.KindIdea.IsChecked) { 'Idea' } elseif ($w.KindPraise.IsChecked) { 'Praise' } else { 'Problem' }
    # The text stays in the window, because nobody can tell from here if the mail was really sent.
    if (Send-Feedback $kind $text) { Show-Hint 'Your mail app opens. Click Send there.' }
    else { try { [Windows.Clipboard]::SetText((Get-FeedbackMail $kind $text).Body) } catch { Write-Verbose 'The clipboard is in use.' }; Show-Hint "No mail app found. The text is copied, please send it to $script:FeedbackTo." }
}

function Update-Working {
    # The thin moving line: something is running.
    $w = $script:Ui; $job = $w.Job; $mine = $job -and ($job.Key -eq $w.Key -or $job.Kind -in 'Known', 'SelfCheck', 'Certainty', 'Overview', 'OverviewExport', 'TestRecord', 'TestRecordExport'); $run = $w.Detail -and $w.Detail.Status -eq 'IN PROGRESS'
    $w.Working.Text = if ($mine) { $script:JobText[$job.Kind] } else { '' }
    $on = [bool]($mine -or $run); if ($on -eq $w.Sliding) { return }; $w.Sliding = $on; Set-Visible $w.Slide $on
    if (-not $on) { $w.Slider.BeginAnimation([Windows.Controls.Canvas]::LeftProperty, $null); return }
    $a = New-Object Windows.Media.Animation.DoubleAnimation -140, ([math]::Max(400, $w.Slide.ActualWidth + $w.Window.ActualWidth * 0.1)), (New-Object Windows.Duration ([timespan]::FromSeconds(1.7)))
    $a.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever; $a.EasingFunction = New-Object Windows.Media.Animation.SineEase -Property @{ EasingMode = 'EaseInOut' }
    if ([Windows.SystemParameters]::ClientAreaAnimation) { $w.Slider.BeginAnimation([Windows.Controls.Canvas]::LeftProperty, $a) }
}

function Open-Outside {
    # Opens a file or a web page with Windows Explorer, so it does not run with the administrator rights of the tool.
    param([string]$Target)
    if ($Target -match '^https://') { $Target = ([uri]$Target).AbsoluteUri } elseif (-not (Test-Path -LiteralPath $Target)) { return }
    Start-Process explorer.exe "`"$Target`""
}

function Receive-Message {
    # One message of the workers.
    param($Message)
    $w = $script:Ui; $d = $Message.Data
    switch ($Message.Kind) {
        'Step' { $w.State.Text = $d; $w.EmptyTitle.Text = 'One moment'; $w.EmptyText.Text = "$d..." }
        'Names' { $h = @{}; foreach ($p in $d) { $h[$p.Id] = $p }; $w.Names = $h; if ($w.Find.Text.Trim()) { $w.FindAt = Get-Date } }
        'Rows' {
            Update-AppTable $d; $start = -not $w.Loaded; $w.Loaded = $true; Update-Search
            if ($start) {
                $w.EmptyTitle.Text = 'Watching for installations'; $w.EmptyText.Text = 'Start an app in the Company Portal, or pick one on the left.'
                # Started with an app name: open it. Otherwise open the app that is being installed right now.
                if ($w.Find.Text.Trim()) { if ($w.Table.DefaultView.Count -eq 1) { $w.Follow = $w.Table.DefaultView[0]['Key'] } }
                else { $x = $d | Where-Object { $_.Tone -eq 'Run' } | Sort-Object Time | Select-Object -Last 1; if ($x) { $w.Follow = $x.Key } }
            }
            if ($w.Follow) { $k = $w.Follow; $w.Follow = ''; Show-App $k }
        }
        'Detail' { Show-Detail $d }
        'Result' { $d | Add-Member -NotePropertyName Stamp -NotePropertyValue ([guid]::NewGuid().ToString()); $w.Results[$d.Key] = $d; if ($d.Key -eq $w.Key) { Set-Visible $w.CmdAi $true; Set-Body } }
        'Changes' { $d | Add-Member -NotePropertyName Stamp -NotePropertyValue ([guid]::NewGuid().ToString()); $d | Add-Member -NotePropertyName Core -NotePropertyValue $(if ($w.Detail) { $w.Detail.Core }); $w.Changes[$d.Key] = $d; if ($d.Key -eq $w.Key) { Set-Body } }
        'Solution' { $d | Add-Member -NotePropertyName Stamp -NotePropertyValue ([guid]::NewGuid().ToString()); $w.Solutions[$d.Key] = $d; if ($d.Key -eq $w.Key) { Set-Body } }
        'Page' {
            Show-Page $d.Title $d.Sub; $w.Body.ItemsSource = [object[]](Set-FoldState @($d.Blocks)); $w.Scroll.ScrollToTop()
            if ($d.PSObject.Properties['Action'] -and $d.Action) { $w.PageAction.Content = $d.Action; $w.PageJob = $d.ActionJob; $w.PageKey = $(if ($d.PSObject.Properties['ActionKey']) { "$($d.ActionKey)" } else { '' }); Set-Visible $w.PageBar $true }
        }
        'Busy' { $w.Job = $d; Update-Working }
        'Done' { $w.Job = $null; if ($d.Kind -eq 'Logs') { $w.Logs.IsEnabled = $true }; Update-Working }
        'Open' { Open-Outside $d }
        'Note' { Show-Hint $d }
        'Notice' { $w.NoticeKey = $d.Key; if (Test-NoticeOn) { [void](Show-Notice $d.Title $d.Text { Show-Front; Show-App $script:Ui.NoticeKey }) } }
        'Beat' { $w.State.Text = "Watching, last check $($d.ToString('HH:mm:ss'))"; $w.Beat.SetResourceReference([Windows.Shapes.Shape]::FillProperty, 'Good'); $w.LastBeat = $d }
        'Broken' { $w.State.Text = 'Stopped'; $w.Beat.SetResourceReference([Windows.Shapes.Shape]::FillProperty, 'Bad'); $w.EmptyTitle.Text = 'The tool cannot watch'; $w.EmptyText.Text = $d; Show-Hint $d }
    }
}

function Show-Front { $w = $script:Ui.Window; if ($w.WindowState -eq 'Minimized') { $w.WindowState = 'Normal' }; [void]$w.Activate() }

function Update-Window {
    # Ten times per second: messages of the workers, search while typing, hints.
    $w = $script:Ui; $m = $null; $n = 0; $now = Get-Date
    while ($n -lt 40 -and $w.Shared.Out.TryDequeue([ref]$m)) { $n++; Receive-Message $m }
    if ($w.FindAt -and $now -ge $w.FindAt) { $w.FindAt = $null; Update-Search }
    if ($w.HintEnd -and $now -ge $w.HintEnd) { $w.HintEnd = $null; Set-Visible $w.Toast $false }
    if ($now -lt $w.Slow) { return }; $w.Slow = $now.AddSeconds(3)
    if ($w.CopyRun) { $p = $w.CopyRun.Process; if ($p.HasExited) { if ($p.ExitCode -ne 0) { Show-Hint "The window for the other machine closed at once (code $($p.ExitCode)). Start-IntuneAppWatch-Console.cmd -LogPath <file> shows why." }; $w.CopyRun = $null } elseif ($now -gt $w.CopyRun.Until) { $w.CopyRun = $null } }
    Hide-Notice; Set-WindowLook
    if ($w.LastBeat -and ($now - $w.LastBeat).TotalSeconds -gt 60) { $w.Beat.SetResourceReference([Windows.Shapes.Shape]::FillProperty, 'Warn') }
    foreach ($x in $w.Workers) { $x.Shell.Streams.Information.Clear(); $x.Shell.Streams.Verbose.Clear(); $x.Shell.Streams.Error.Clear() }
}

function Open-ToolMenu {
    $w = $script:Ui; $menu = New-Object Windows.Controls.ContextMenu; $menu.Resources = $w.Window.Resources
    $add = { param($text, $action, $checked) $i = New-Object Windows.Controls.MenuItem; $i.Header = $text; $i.IsChecked = [bool]$checked; $i.add_Click($action); [void]$menu.Items.Add($i) }
    & $add 'Known errors on this machine' { Send-Job 'Known' '' }
    & $add 'Device overview' { Send-Job 'Overview' '' }
    & $add 'Analyze logs of another machine' { Open-CopiedLog }
    & $add 'Self-check' { Send-Job 'SelfCheck' '' }
    & $add 'Certainty rules' { Send-Job 'Certainty' '' }
    & $add 'Analyze app before packaging' { Open-ConsolePart 't' }
    & $add 'AI settings' { Open-ConsolePart 'c' }
    & $add 'Reports folder' { if ($script:Ui.Shared.ReportPath) { Open-Outside $script:Ui.Shared.ReportPath } }
    & $add 'Feedback' { Show-FeedbackPage }
    if (-not $NoNotice) { & $add 'Notifications' { Set-NoticeOn (-not (Test-NoticeOn)); Show-Hint $(if (Test-NoticeOn) { 'Windows notifications are on.' } else { 'Windows notifications are off.' }) } (Test-NoticeOn) }
    $menu.PlacementTarget = $w.More; $menu.Placement = 'Bottom'; $w.Menu = $menu; $menu.IsOpen = $true
}

function Open-CopiedLog {
    # Logs of another machine open at once in a second window. It unpacks and reads them and shows each step. Nothing is changed in them.
    $w = $script:Ui; $dlg = New-Object Windows.Forms.OpenFileDialog; $dlg.Title = 'Choose a diagnostics ZIP, or AppWorkload.log or Information.txt of copied logs'
    $dlg.Filter = 'Diagnostics ZIP or Intune logs|*.zip;AppWorkload*.log;IntuneManagementExtension*.log;Information.txt|All files|*.*'
    if ($dlg.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return }
    $o = @{}; foreach ($k in $w.Bound.Keys) { if ($k -notin 'AppName', 'View', 'PickFile', 'Once', 'ShowDatabase', 'OpenReport', 'LogPath') { $o[$k] = $w.Bound[$k] } }
    # 90 days is the most that -LookbackDays allows. Copied logs show all their apps anyway.
    $o.View = 'Window'; $o.LogPath = $dlg.FileName; $o.LookbackDays = 90
    $exe = (Get-Process -Id $PID).Path
    $p = Start-Process -FilePath $exe -ArgumentList ('-NoProfile -WindowStyle Hidden -Command ' + (ConvertTo-NativeArgument (ConvertTo-ScriptCall $w.Script $o))) -PassThru
    $w.CopyRun = [pscustomobject]@{ Process = $p; Until = (Get-Date).AddSeconds(60) }
    Show-Hint 'A second window opens in a few seconds. It shows each step while it reads the logs.'
}

function Open-ConsolePart {
    # These two need questions and answers, so they open in their own console window.
    param([string]$Letter)
    $w = $script:Ui; [void](New-AnalysisWindow $w.Script $w.Bound (Join-Path $env:LOCALAPPDATA "IntuneAppWatch\pick-$PID.txt") $Letter)
    Show-Hint $(if ($Letter -eq 't') { 'A second window opens and guides you through tracking your setup.' } else { 'A second window opens. Choose the local AI or Copilot there.' })
}

function New-ToolWindow {
    # Builds the window and connects the controls.
    param([string]$Script, [Collections.IDictionary]$Bound, [string]$Name)
    $win = [Windows.Markup.XamlReader]::Parse($script:WindowXaml)
    $shared = [hashtable]::Synchronized(@{ Stop = $false; Ready = $false; Watch = ''; ChangePath = ''; Recorder = $null; ReportPath = ''; Out = (New-Object 'Collections.Concurrent.ConcurrentQueue[object]'); Jobs = (New-Object 'Collections.Concurrent.ConcurrentQueue[object]') })
    $w = @{ Window = $win; Handle = [IntPtr]::Zero; Shared = $shared; Workers = @(); Script = $Script; Bound = $Bound; Names = @{}; Results = @{}; Changes = @{}; Solutions = @{}; PageJob = ''; Asked = @{}; ChangeAsked = @{}; Key = ''; Detail = $null; Shown = ''; Follow = ''; Quiet = $false; Loaded = $false; Job = $null; Sliding = $false; Look = ''; Slow = [datetime]::MinValue; FindAt = $null; HintEnd = $null; LastBeat = $null; NoticeKey = ''; Problems = (New-Object Collections.Generic.List[string]) }
    foreach ($n in [regex]::Matches($script:WindowXaml, '<(\w+) x:Name="(\w+)"')) { $c = $win.FindName($n.Groups[2].Value); if ($c) { $w[$n.Groups[2].Value] = $c } }
    $script:Ui = $w; $win.Title = "$script:Author - Intune App Watch"; $w.Author.Text = $script:Author; Set-WindowLook

    $t = New-Object Data.DataTable
    foreach ($c in @('Key', [string]), @('Name', [string]), @('Sub', [string]), @('Tone', [string]), @('When', [string]), @('Percent', [int]), @('Loading', [bool]), @('Order', [long]), @('Rank', [int]), @('Show', [bool]), @('Extra', [bool])) { [void]$t.Columns.Add($c[0], $c[1]) }
    $t.PrimaryKey = [Data.DataColumn[]]@($t.Columns['Key']); $t.DefaultView.Sort = 'Rank, Order DESC, Name'; $t.DefaultView.RowFilter = 'Show = true'
    $w.Table = $t; $w.Apps.ItemsSource = $t.DefaultView
    $icon = New-ToolIcon 128; $pic = [Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($icon.Handle, [Windows.Int32Rect]::Empty, [Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions()); $pic.Freeze(); $win.Icon = $pic; $w.Logo.Source = $pic

    # One broken click must never close the window.
    $win.Dispatcher.add_UnhandledException({ param($s, $e) $e.Handled = $true; $script:Ui.Problems.Add($e.Exception.GetBaseException().Message); Write-ToolError 'Window' $e.Exception; Show-Hint "This did not work: $($e.Exception.GetBaseException().Message)" })
    $w.Find.add_TextChanged({ $script:Ui.FindAt = (Get-Date).AddMilliseconds(150) })
    $w.Find.add_PreviewKeyDown({ param($s, $e)
            $v = $script:Ui.Table.DefaultView
            if ($e.Key -eq 'Escape') { $s.Text = ''; $e.Handled = $true }
            elseif ($e.Key -eq 'Return') { $script:Ui.FindAt = $null; Update-Search; if ($s.Text.Trim() -and $v.Count) { Show-App $v[0]['Key'] }; $e.Handled = $true }
            elseif ($e.Key -eq 'Down' -and $v.Count) { $script:Ui.Apps.SelectedIndex = 0; $i = $script:Ui.Apps.ItemContainerGenerator.ContainerFromIndex(0); if ($i) { [void]$i.Focus() }; $e.Handled = $true } })
    $w.Clear.add_Click({ $script:Ui.Find.Text = ''; [void]$script:Ui.Find.Focus() })
    $w.Apps.add_SelectionChanged({ $u = $script:Ui; if (-not $u.Quiet -and $u.Apps.SelectedValue) { Show-App $u.Apps.SelectedValue } })
    foreach ($c in $w.TabResult, $w.TabStory, $w.TabChanges, $w.TabCommands, $w.TabSolution) { $c.add_Checked({ Set-Body; Request-Change; Request-Solution }) }
    $w.Worked.add_Click({ Set-Visible $script:Ui.Worked $false; Set-Visible $script:Ui.NotHelped $false; Send-Job 'Vote' $script:Ui.Key 'worked' })
    $w.NotHelped.add_Click({ Set-Visible $script:Ui.Worked $false; Set-Visible $script:Ui.NotHelped $false; Send-Job 'Vote' $script:Ui.Key 'not helped' })
    $w.AskAi.add_Click({ Set-Visible $script:Ui.AskAi $false; Send-Job 'Ask' $script:Ui.Key }); $w.Sent.add_Click({ Send-Job 'Prompt' $script:Ui.Key })
    $w.PageAction.add_Click({ if ($script:Ui.PageJob) { Send-Job $script:Ui.PageJob "$($script:Ui.PageKey)" } })
    $w.TestNoteSave.add_Click({
            $u = $script:Ui; $ticks = @(@(@($u.TnUser, 'Standard user'), @($u.TnRestart, 'Restart checked'), @($u.TnStarts, 'App starts'), @($u.TnClean, 'Uninstall clean')) | Where-Object { $_[0].IsChecked } | ForEach-Object { $_[1] })
            Send-Job 'TestNote' $u.Key (ConvertTo-Json -Compress -InputObject ([ordered]@{ Note = $u.TestNoteText.Text.Trim(); Checks = $ticks })); $u.TestNoteText.Text = ''
        })
    $w.Logs.add_Click({ $u = $script:Ui; if ($u.Detail) { $u.Logs.IsEnabled = $false; Send-Job 'Logs' $u.Key $u.Detail.Core } }); $w.Ask.add_Click({ Send-Job 'Ask' $script:Ui.Key }); $w.List.add_Click({ Send-Job 'List' $script:Ui.Key })
    $w.CmdAi.add_Click({ Set-Visible $script:Ui.CmdAi $false; Send-Job 'CmdAi' $script:Ui.Key }); $w.CmdSent.add_Click({ Send-Job 'CmdPrompt' $script:Ui.Key }); $w.CmdSave.add_Click({ Send-Job 'CmdSave' $script:Ui.Key; Show-Hint 'Saving the commands and scripts...' })
    $w.Search.add_Click({ Set-Visible $script:Ui.Search $false; Send-Job 'Search' $script:Ui.Key }); $w.CompareRec.add_Click({ Send-Job 'Compare' $script:Ui.Key })
    $w.NoteSave.add_Click({ $x = $script:Ui.NoteText.Text.Trim(); if ($x) { Send-Job 'Note' $script:Ui.Key $x; $script:Ui.NoteText.Text = '' } })
    $w.NoteText.add_KeyDown({ param($s, $e) $x = $s.Text.Trim(); if ($e.Key -eq 'Return' -and $x) { Send-Job 'Note' $script:Ui.Key $x; $s.Text = '' } })
    $w.FeedbackSend.add_Click({ Submit-Feedback }); $w.More.add_Click({ Open-ToolMenu })
    foreach ($ev in [Windows.Controls.Primitives.ToggleButton]::CheckedEvent, [Windows.Controls.Primitives.ToggleButton]::UncheckedEvent) {
        $win.AddHandler($ev, [Windows.RoutedEventHandler] { param($s, $e) $b = $e.OriginalSource.DataContext; if ($e.OriginalSource -is [Windows.Controls.Primitives.ToggleButton] -and $b -and $b.PSObject.Properties['Fold'] -and $b.Fold) { if (-not $script:OpenFold) { $script:OpenFold = @{} }; $script:OpenFold[[string]$b.Title] = [bool]$e.OriginalSource.IsChecked; $b.Open = [bool]$e.OriginalSource.IsChecked } })
    }
    $win.AddHandler([Windows.Documents.Hyperlink]::ClickEvent, [Windows.RoutedEventHandler] { param($s, $e) $u = "$($e.OriginalSource.Tag)"; if ($e.OriginalSource -is [Windows.Documents.Hyperlink] -and $u -match '^https://') { Open-Outside $u } })
    $win.add_PreviewKeyDown({ param($s, $e)
            if ($e.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control') { [void]$script:Ui.Find.Focus(); $script:Ui.Find.SelectAll(); $e.Handled = $true }
            elseif ($e.Key -eq 'F5' -and $script:Ui.Detail) { $d = $script:Ui.Detail; Send-Job 'Analyse' $d.Key $d.Core; $e.Handled = $true } })
    $win.add_SourceInitialized({ $u = $script:Ui; $u.Handle = (New-Object Windows.Interop.WindowInteropHelper $u.Window).Handle; $u.Look = ''; Set-WindowLook })
    $win.add_ContentRendered({ if ('IntuneAppWatch.Shell' -as [type]) { [IntuneAppWatch.Shell]::Show($script:Ui.Handle) }; if ($script:Ui.Window.ShowActivated) { Show-Front; [void]$script:Ui.Find.Focus() } })
    if ($Name) { $w.Find.Text = $Name }
    $timer = New-Object Windows.Threading.DispatcherTimer; $timer.Interval = [timespan]::FromMilliseconds(100); $timer.add_Tick({ Update-Window }); $w.Timer = $timer
    $w.EmptyTitle.Text = 'One moment'; $w.EmptyText.Text = 'Getting ready...'; $w.State.Text = 'Getting ready'
}

function Start-ToolWindow {
    # Starts the two workers.
    $w = $script:Ui; $o = @{}; foreach ($k in $w.Bound.Keys) { if ($k -notin 'AppName', 'View', 'PickFile', 'Once', 'ShowDatabase', 'OpenReport') { $o[$k] = $w.Bound[$k] } }
    $w.Workers = @((Start-Worker $w.Shared 'Invoke-LiveWorker' $w.Script $o), (Start-Worker $w.Shared 'Invoke-DeepWorker' $w.Script $o @{ FixedDatabase = (@($w.Bound.Keys) -contains 'DatabasePath') }))
    $w.Timer.Start()
}

function Stop-ToolWindow {
    $w = $script:Ui; $w.Timer.Stop(); $w.Shared.Stop = $true; $end = (Get-Date).AddSeconds(4)
    foreach ($x in $w.Workers) { while (-not $x.Handle.IsCompleted -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 50 }; if ($x.Handle.IsCompleted) { $x.Shell.Dispose(); $x.Space.Dispose() } else { [void]$x.Shell.BeginStop($null, $null) } }
    Hide-Notice -Now
}

function Show-ToolWindow {
    param([string]$Script, [Collections.IDictionary]$Bound, [string]$Name)
    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing
        Import-ShellSource; if ('IntuneAppWatch.Shell' -as [type]) { [IntuneAppWatch.Shell]::Name("$script:Author.IntuneAppWatch") }
        New-ToolWindow $Script $Bound $Name
        if (Test-Path -LiteralPath $LogPath) { Start-ToolWindow } else { Receive-Message ([pscustomobject]@{ Kind = 'Broken'; Data = "Log folder not found: $LogPath. Is the Intune Management Extension installed on this device?" }) }
        try { [void]$script:Ui.Window.ShowDialog() } finally { Stop-ToolWindow }
    } catch {
        # The console is hidden, so the reason must be visible.
        $t = "The window cannot be opened: $($_.Exception.GetBaseException().Message)`n`nStart-IntuneAppWatch-Console.cmd opens the version without a window."
        try { Add-Type -AssemblyName System.Windows.Forms; [void][Windows.Forms.MessageBox]::Show($t, 'Intune App Watch') } catch { Write-Host "  $t" -ForegroundColor Red }
        exit 3
    }
}
#endregion

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCARBYXJtED5n9wJ
# zosyJQANH8J0pOLQkuMypUcWiCy7P6CCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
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
# MSIEINkFNJlwl+sGDSL7YHvkeapRIMcBZ/Im+xP3B18UwyraMA0GCSqGSIb3DQEB
# AQUABIIBgCsg8u4FE1UuKiU6T+M7FTnHymSBSwMLQEBfJiadAFQOeBZTYu5Wa8vY
# +g4RaW5RWG4EE0Z3EVJrLDnWNF25yb0XRdNB7e5rjUmOfJR1KMLZq9DN0OlpBsFL
# bG76vSz4Fhy7xSotPqg+3QhqbdDsEHBBcZ/PcmOwZvozhLthA7hgsJYaZ0G56bJJ
# C0n/Eqz2m5YB90iAHiUFiwF5hIEIRpOrHhyNvR6If0RlkgtN2maQQUBCCvcM9dkZ
# CPm8CMfLV1UZ3DldWEqbPk2xzDVqgaqo1XZUf0rSo9w17H9uSgewlgNdzbZNx3hr
# bjRed15WkvvLbq4Sj3fnNEvYYQZoeuQ7t26/DhcDMNNPNZ1+6LGH95l/1yERMtdJ
# eJNPlJAw5jECnmbhCkkEP5dVA0lqqsIv2jsaZLPxUaxOn6swEUqF02So87wTxMzS
# zDp+17ahxpPiTpSltxxBhcGDOydOhYB52r9uv9urmEnyrLexJYq/anra1ps9UYVK
# z9iZlGpcmg==
# SIG # End signature block
