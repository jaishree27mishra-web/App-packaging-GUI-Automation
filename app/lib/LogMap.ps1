# LogMap.ps1 - the tab "Log map": a picture of every log that was read, linked to the app. A click on a log shows its lines.
# The log that holds the first real error is marked. The same map is in the report, so another packager can click through it without the tool.

$script:MapWidth = 720; $script:MapNodeWidth = 232; $script:MapNodeHeight = 50; $script:MapMidWidth = 176; $script:MapRow = 62

#region the logs and their lines

function New-MapLine { param($Time, [int]$Line, [string]$Text, [string]$Tone = '') [pscustomobject]@{ Time = $Time; Line = $Line; Text = (Limit-Line $Text 1200); Tone = $Tone; First = $false } }

function Select-MapLine {
    # At most $Max lines: the ones around the first error, then the errors, then the newest. The number that was left out is returned too.
    param([object[]]$Lines, [int]$Max = 300)
    $all = @($Lines | Where-Object { $_ }); if ($all.Count -le $Max) { return [pscustomobject]@{ Lines = $all; Left = 0 } }
    $keep = @{}; $at = -1; for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i].First) { $at = $i; break } }
    if ($at -ge 0) { for ($i = [math]::Max(0, $at - 40); $i -le [math]::Min($all.Count - 1, $at + 40) -and $keep.Count -lt $Max; $i++) { $keep[$i] = $true } }
    for ($i = $all.Count - 1; $i -ge 0 -and $keep.Count -lt $Max; $i--) { if ($all[$i].Tone -eq 'Bad') { $keep[$i] = $true } }
    for ($i = $all.Count - 1; $i -ge 0 -and $keep.Count -lt $Max; $i--) { $keep[$i] = $true }
    [pscustomobject]@{ Lines = @(for ($i = 0; $i -lt $all.Count; $i++) { if ($keep[$i]) { $all[$i] } }); Left = $all.Count - $keep.Count }
}

function Get-IntuneLogLine {
    # The lines of one Intune log in the time of the attempt: lines with the ID of the app, lines the tool used, and errors.
    param([string]$Path, $Analysis, [hashtable]$Cache)
    $ix = Get-LineIndex $Cache $Path; $text = if ($ix) { $ix.Text } else { try { Read-SharedText $Path 4MB } catch { '' } }
    if (-not $text) { return }
    $p = $Analysis.Period; $from = if ($p) { $p.From }; $to = if ($p) { $p.To }; $ord = [StringComparison]::Ordinal; $any = [StringComparison]::OrdinalIgnoreCase; $start = @{}
    foreach ($find in "$($Analysis.State.Id)", 'type="3"') {
        if (-not $find) { continue }
        for ($i = $text.IndexOf($find, $any); $i -ge 0; $i = $text.IndexOf($find, $i + $find.Length, $any)) { $s = $text.LastIndexOf('<![LOG[', $i, $ord); if ($s -ge 0) { $start[$s] = $true } }
    }
    # Many lines of an installation do not name the app. The tool knows from their place in the log that they belong to it.
    $base = [IO.Path]::GetFileNameWithoutExtension($Path) -replace '-\d{8}-\d{6}$', ''; $at = 0
    $one = $script:EntryRx.Match($text); $end = $text.LastIndexOf('<![LOG[', $ord); $last = if ($end -ge 0) { $script:EntryRx.Match($text, $end) }
    $a = if ($one.Success) { ConvertTo-LogTime $one.Groups['d'].Value $one.Groups['t'].Value }; $b = if ($last -and $last.Success) { ConvertTo-LogTime $last.Groups['d'].Value $last.Groups['t'].Value }
    foreach ($e in @($Analysis.State.Evidence)) {
        if (-not $e.Clock -or ([IO.Path]::GetFileNameWithoutExtension("$($e.Source)") -replace '-\d{8}-\d{6}$', '') -ne $base) { continue }
        if (-not $e.Time -and $e.Day) { $e.Time = ConvertTo-LogTime $e.Day $e.Clock }
        if (-not $e.Time -or ($from -and $e.Time -lt $from) -or ($to -and $e.Time -gt $to) -or ($a -and $e.Time -lt $a) -or ($b -and $e.Time -gt $b)) { continue }
        $find = "time=`"$($e.Clock)`" date=`"$($e.Day)`""; $i = $text.IndexOf($find, $at, $ord); if ($i -lt 0) { $i = $text.IndexOf($find, $ord) }; if ($i -lt 0) { continue }
        $at = $i; $s = $text.LastIndexOf('<![LOG[', $i, $ord); if ($s -ge 0) { $start[$s] = $true }
    }
    foreach ($s in @($start.Keys | Sort-Object)) {
        $m = $script:EntryRx.Match($text, $s); if (-not $m.Success -or $m.Index -ne $s) { continue }
        $t = ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value; if (-not $t -or ($from -and $t -lt $from) -or ($to -and $t -gt $to)) { continue }
        New-MapLine $t (Get-LineNumber $ix $s) $m.Groups['m'].Value $(if ($m.Groups['y'].Value -eq '3') { 'Bad' } elseif ($m.Groups['y'].Value -eq '2') { 'Warn' })
    }
}

function Get-InstallerLogLine {
    # The error lines of an installer log with the lines around them, and the end of the log.
    param($Log, [hashtable]$Cache)
    $ix = Get-LineIndex $Cache $Log.File; $bad = @($Log.Lines)
    if (-not $ix) { foreach ($l in $bad) { New-MapLine (Get-TimeInLine $l $Log.Time) 0 $l $(if ($script:BadWordRx.IsMatch($l)) { 'Bad' } else { 'Warn' }) }; return }
    $rows = $ix.Text -split "`r?`n"; $keep = @{}
    foreach ($l in $bad) {
        $i = $ix.Text.IndexOf($l, [StringComparison]::Ordinal); if ($i -lt 0) { continue }; $n = (Get-LineNumber $ix $i) - 1
        for ($k = [math]::Max(0, $n - 4); $k -le [math]::Min($rows.Count - 1, $n + 3); $k++) { if (-not $keep[$k]) { $keep[$k] = 'near' } }; $keep[$n] = 'bad'
    }
    for ($k = [math]::Max(0, $rows.Count - 25); $k -lt $rows.Count; $k++) { if (-not $keep[$k]) { $keep[$k] = 'near' } }
    foreach ($k in @($keep.Keys | Sort-Object)) {
        $r = $rows[$k]; if (-not $r.Trim()) { continue }
        # CMTrace format: only the message, the time has its own column.
        $m = if ($r -match '^<!\[LOG\[(.*?)\]LOG\]!>') { $Matches[1] } else { $r }
        New-MapLine (Get-TimeInLine $r $Log.Time) ($k + 1) $m $(if ($keep[$k] -eq 'bad') { if ($script:BadWordRx.IsMatch($r)) { 'Bad' } else { 'Warn' } })
    }
}

function Find-MapLine {
    # The line of a log that is the first real error. Lines can be shortened, so the start of the text counts too.
    param($Node, $First)
    $start = "$($First.Text)".TrimEnd('.')
    foreach ($l in @($Node.Lines)) {
        if ($First.Line -and $l.Line -eq $First.Line) { return $l }
        if ($l.Text -eq $First.Text) { return $l }
        if ($l.Time -eq $First.Time -and $start -and ($l.Text.StartsWith($start, [StringComparison]::Ordinal) -or $l.Text -match "^Event \d+(, about this app)?: $([regex]::Escape($start))")) { return $l }
    }
}

function Get-LogMap {
    # Every log of the analysis as a node: what it is, how much was read, its lines, and if the first real error is in it.
    param($Analysis, [int]$MaxNodes = 14)
    $an = $Analysis
    $stamp = "$(@($an.State.Evidence).Count)|$(@($an.Coverage).Count)|$(@($an.PackageLogs).Count)|$(@($an.Events).Count)|$($an.Verdict.Status)"
    if ($an.PSObject.Properties['MapMemo'] -and $an.MapMemo -and $an.MapMemo.Stamp -eq $stamp) { return $an.MapMemo.Map }
    $cache = @{}; $nodes = [System.Collections.Generic.List[object]]::new(); $who = Get-AppSource $an.State.Policy
    $folder = if ($an.PSObject.Properties['LogPath'] -and $an.LogPath) { $an.LogPath } elseif ($an.PSObject.Properties['Places']) { @($an.Places | Where-Object { $_ })[0] }
    $add = { param($name, $kind, $path, $read, $app, $err, $lines, $note)
        $nodes.Add([pscustomobject]@{ Id = ''; Name = "$name"; Kind = $kind; Path = "$path"; Read = $read; ForApp = [int]$app; Errors = [int]$err; Lines = @($lines | Where-Object { $_ }); Left = 0; Note = $note; Cause = $false; Tone = ''; Text = '' }) }
    foreach ($l in @($an.Coverage | Where-Object { $_ })) {
        $f = if ($folder) { Join-Path $folder $l.File } else { '' }
        & $add $l.File 'Intune log' $f ([int]$l.Entries) $l.ForApp $l.ErrorCount @(if ($f -and [int]$l.Entries) { Get-IntuneLogLine $f $an $cache }) ''
    }
    if (-not @($an.Coverage | Where-Object { $_ }).Count) {
        foreach ($g in @($an.State.Evidence | Where-Object { $_ } | Group-Object Source)) {
            $rows = @($g.Group); foreach ($e in $rows) { if (-not $e.Time -and $e.Day) { $e.Time = ConvertTo-LogTime $e.Day $e.Clock } }
            & $add $(if ($g.Name) { $g.Name } else { 'AppEnforce.log' }) "$who log" $(if ($folder -and $g.Name) { Join-Path $folder $g.Name }) $rows.Count $rows.Count @($rows | Where-Object { [int]$_.Type -eq 3 }).Count @($rows | ForEach-Object { New-MapLine $_.Time 0 "$($_.Message)" $(if ([int]$_.Type -eq 3) { 'Bad' } elseif ([int]$_.Type -eq 2) { 'Warn' }) }) ''
        }
    }
    foreach ($p in @($an.PackageLogs | Where-Object { $_ })) {
        $kind = if ($p.PSObject.Properties['Installer'] -and $p.Installer) { "Installer log, $($p.Installer)" } else { 'Installer log' }
        $n = if ($p.PSObject.Properties['LineCount']) { $p.LineCount }; $bad = if ($p.PSObject.Properties['ErrorCount']) { $p.ErrorCount } else { @($p.Lines).Count }
        & $add $p.Name $kind $p.File $n $(if ($n) { $n } else { 1 }) $bad @(Get-InstallerLogLine $p $cache) $(if (-not $p.InWindow) { 'Found by its name, not from the time of the last attempt' })
    }
    foreach ($g in @($an.Events | Where-Object { $_ } | Group-Object Log)) {
        $rows = @($g.Group | Sort-Object Time); $lines = @($rows | ForEach-Object { New-MapLine $_.Time 0 "Event $($_.Id)$(if ($_.Related) { ', about this app' }): $($_.Message)" $(if ((Test-ErrorEvent $_) -or $_.Block) { if ($_.Related) { 'Bad' } else { 'Warn' } }) })
        & $add $g.Name 'Event Viewer' '' $rows.Count @($rows | Where-Object { $_.Related }).Count @($rows | Where-Object { (Test-ErrorEvent $_) -or $_.Block }).Count $lines ''
    }
    # Where is the first real error? Only for a failed app: an installation that worked has no cause to show.
    $first = if ($an.Verdict.Status -eq 'FAILED') { @(Get-DecisiveLine $an | Where-Object { $_.First })[0] }
    if ($first) {
        $file = "$($first.File)" -replace '^Event Viewer, ', ''; $same = @($nodes | Where-Object { $_.Name -eq $file })
        if (-not $same.Count) { $b = [IO.Path]::GetFileNameWithoutExtension($file); $same = @($nodes | Where-Object { $_.Name.StartsWith($b, [StringComparison]::OrdinalIgnoreCase) }) }
        $node = $null; $hit = $null; foreach ($n in $same) { $x = Find-MapLine $n $first; if ($x) { $node = $n; $hit = $x; break } }
        if (-not $node -and $same.Count) { $node = $same[0]; $hit = New-MapLine $first.Time $first.Line $first.Text; $node.Lines = @(@($node.Lines) + $hit | Sort-Object @{ e = { if ($_.Time) { $_.Time } else { [datetime]::MaxValue } } }) }
        if ($node) { $node.Cause = $true; $hit.First = $true; $hit.Tone = 'Bad' }
    }
    $c = [Globalization.CultureInfo]::InvariantCulture
    foreach ($n in $nodes) {
        $cut = Select-MapLine $n.Lines; $n.Lines = $cut.Lines; $n.Left = $cut.Left
        $n.Tone = if ($n.Cause) { 'Bad' } elseif ($n.Errors) { 'Warn' } elseif ($n.ForApp) { 'Good' } else { 'Dim' }
        $unit = if ($n.Kind -eq 'Event Viewer') { 'event' } else { 'line' }; $size = if ($null -ne $n.Read) { "$(([int]$n.Read).ToString('N0', $c)) $unit$(if ([int]$n.Read -ne 1) { 's' })" } else { 'read' }
        $n.Text = if ($n.Cause) { 'The error is here' } else { "$size$(if ($n.Errors) { ", $($n.Errors) error$(if ($n.Errors -ne 1) { 's' })" } elseif (-not $n.ForApp) { ', not about this app' })" }
    }
    # The most useful logs get a place in the picture. The others are listed by name, so nothing is left out without a word.
    $rank = { if ($_.Cause) { 0 } elseif ($_.ForApp -and $_.Errors) { 1 } elseif ($_.ForApp) { 2 } elseif ($_.Errors) { 3 } else { 4 } }
    $order = @($nodes | Sort-Object @{ e = $rank }, @{ e = 'ForApp'; Descending = $true }, Name)
    $show = @($order | Select-Object -First $MaxNodes); $i = 0; foreach ($n in $show) { $i++; $n.Id = "log$i" }
    $map = [pscustomobject]@{ App = $an.State.Name; Status = $an.Verdict.Status; Nodes = $show; More = @($order | Select-Object -Skip $MaxNodes | ForEach-Object { "$($_.Name): $($_.Text)" }); Missing = @(Get-MissingLog $an) }
    $an | Add-Member -NotePropertyName MapMemo -NotePropertyValue ([pscustomobject]@{ Stamp = $stamp; Map = $map }) -Force
    return $map
}

function Get-MapPlace {
    # Where every log stands: Intune logs left of the app, installer logs and events right. The window and the report use the same places.
    # -Narrow: the app on top and all logs in one column below it.
    param($Map, [switch]$Narrow)
    $all = @($Map.Nodes); $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($Narrow) {
        $top = 72 + 20; $x1 = 24; $x2 = 48
        $spots = for ($i = 0; $i -lt $all.Count; $i++) { $y = $top + $i * $script:MapRow; [pscustomobject]@{ Node = $all[$i]; X = $x2; Y = $y; Path = [string]::Format($inv, 'M {0},72 L {0},{1:0.#} Q {0},{2:0.#} {3},{2:0.#} L {4},{2:0.#}', $x1, ($y + 15), ($y + 25), ($x1 + 10), $x2) } }
        return [pscustomobject]@{ Width = $x2 + $script:MapNodeWidth; Height = $top + $all.Count * $script:MapRow - ($script:MapRow - $script:MapNodeHeight); AppX = 0; AppY = 0; Spots = @($spots) }
    }
    $left = @($all | Where-Object { $_.Kind -notmatch '^(Installer|Event)' }); $right = @($all | Where-Object { $_.Kind -match '^(Installer|Event)' })
    while ($left.Count -gt $right.Count + 1) { $right += $left[-1]; $left = @($left | Select-Object -First ($left.Count - 1)) }
    while ($right.Count -gt $left.Count + 1) { $left += $right[-1]; $right = @($right | Select-Object -First ($right.Count - 1)) }
    $gap = $script:MapRow - $script:MapNodeHeight; $rows = [math]::Max(1, [math]::Max($left.Count, $right.Count)); $h = [math]::Max(110, $rows * $script:MapRow - $gap); $mid = $h / 2
    $spots = foreach ($side in @{ L = $left; X = 0 }, @{ L = $right; X = $script:MapWidth - $script:MapNodeWidth }) {
        $n = @($side.L).Count; $top = ($h - ($n * $script:MapRow - $gap)) / 2; $isLeft = $side.X -eq 0
        $x1 = if ($isLeft) { ($script:MapWidth - $script:MapMidWidth) / 2 } else { ($script:MapWidth + $script:MapMidWidth) / 2 }; $x2 = if ($isLeft) { $script:MapNodeWidth } else { $side.X }
        for ($i = 0; $i -lt $n; $i++) {
            $y = $top + $i * $script:MapRow
            [pscustomobject]@{ Node = $side.L[$i]; X = $side.X; Y = $y; Path = [string]::Format($inv, 'M {0:0.#},{1:0.#} C {2:0.#},{1:0.#} {2:0.#},{3:0.#} {4:0.#},{3:0.#}', $x1, $mid, (($x1 + $x2) / 2), ($y + $script:MapNodeHeight / 2), $x2) }
        }
    }
    [pscustomobject]@{ Width = $script:MapWidth; Height = $h; AppX = ($script:MapWidth - $script:MapMidWidth) / 2; AppY = $mid - 36; Spots = @($spots) }
}

function Get-MapLineText {
    param($Line)
    "$(if ($Line.Time) { $Line.Time.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) + '  ' })$(if ($Line.Line) { "[line $($Line.Line)]  " })$(if ($Line.First) { '>>> ' })$($Line.Text)"
}

function Get-MapNote {
    # The small text above the lines of a log.
    param($Node)
    $n = @($Node.Lines).Count
    @(@($Node.Kind; $(if ($Node.Path) { Limit-Line $Node.Path 200 }); $(if ($n) { "$n line$(if ($n -ne 1) { 's' }) shown$(if ($Node.Left) { ", $($Node.Left) more in the log" })" }); $Node.Note) | Where-Object { $_ }) -join '. '
}

function Get-MapText {
    # The lines of one log as text for the clipboard.
    param($Map, $Node)
    (@("$($Map.App) - $($Map.Status)", "$($Node.Name) ($(Get-MapNote $Node))", '') + @($Node.Lines | ForEach-Object { Get-MapLineText $_ })) -join "`r`n"
}

#endregion

#region report

function Get-MapHtml {
    # The map as a picture with links, and the lines of every log below it. Works without internet.
    param($Map)
    $m = $Map; $e = { param($x) Protect-Html "$x" }; $cut = { param([string]$t, [int]$n) if ($t.Length -gt $n) { $t.Substring(0, $n - 2) + '..' } else { $t } }
    if (-not $m -or -not @($m.Nodes).Count) { return '<section id="logmap"><h2>Log map</h2><p>No log was read for this app.</p></section>' }
    $pl = Get-MapPlace $m; $h = New-Object Text.StringBuilder; $ap = { param($x) [void]$h.AppendLine($x) }; $c = [Globalization.CultureInfo]::InvariantCulture; $num = { param($v) ([double]$v).ToString('0.#', $c) }
    $col = @{ Bad = 'var(--bad)'; Warn = 'var(--warn)'; Good = 'var(--good)'; Dim = 'var(--dim)' }; $tone = switch ($m.Status) { 'SUCCESS' { 'Good' } 'FAILED' { 'Bad' } default { 'Warn' } }
    & $ap '<section id="logmap"><h2>Log map</h2><p class="dim">Every log that was read. Click a log to see its lines. Red: the error was found here. Yellow: has errors. Green: about this app, no errors. Grey: nothing about this app.</p>'
    & $ap '<style>.map a{cursor:pointer;text-decoration:none}.map a:hover rect,.map a:focus rect{stroke-width:3}.map text{font:600 13px "Segoe UI",system-ui,sans-serif;fill:var(--ink)}.map .s{font-weight:400;font-size:11.5px;fill:var(--dim)}.map .s.hit{fill:var(--bad);font-weight:700}.maplog{border-top:1px solid var(--line);padding:9px 0;scroll-margin-top:44px}.maplog pre{max-height:60vh;overflow:auto}.maplog .hit{display:block;background:var(--bad);color:var(--card);font-weight:700;padding:3px 6px;border-radius:4px}</style>'
    & $ap "<div class=`"scroll`"><svg class=`"map`" viewBox=`"-3 -3 $($script:MapWidth + 6) $(& $num ($pl.Height + 6))`" style=`"display:block;width:100%;min-width:560px;margin-bottom:16px`" role=`"group`" aria-label=`"Log map`">"
    foreach ($s in $pl.Spots) { & $ap "<path d=`"$($s.Path)`" fill=`"none`" stroke=`"$($col[$s.Node.Tone])`" stroke-width=`"$(if ($s.Node.Cause) { 3 } else { 1.5 })`" opacity=`"$(if ($s.Node.Tone -eq 'Dim') { '.4' } else { '.8' })`"/>" }
    $x = ($script:MapWidth - $script:MapMidWidth) / 2; $y = $pl.Height / 2 - 36; $xm = $script:MapWidth / 2
    & $ap "<rect x=`"$x`" y=`"$(& $num $y)`" width=`"$script:MapMidWidth`" height=`"72`" rx=`"12`" fill=`"var(--code)`" stroke=`"$($col[$tone])`" stroke-width=`"2`"/><text x=`"$xm`" y=`"$(& $num ($y + 32))`" text-anchor=`"middle`">$(& $e (& $cut $m.App 22))<title>$(& $e $m.App)</title></text><text class=`"s`" x=`"$xm`" y=`"$(& $num ($y + 52))`" text-anchor=`"middle`">$(& $e $m.Status)</text>"
    foreach ($s in $pl.Spots) {
        $n = $s.Node; $k = $col[$n.Tone]
        & $ap "<a href=`"#$($n.Id)`" data-log=`"$($n.Id)`"><title>$(& $e $n.Name)</title><rect x=`"$($s.X)`" y=`"$(& $num $s.Y)`" width=`"$script:MapNodeWidth`" height=`"$script:MapNodeHeight`" rx=`"10`" fill=`"var(--card)`" stroke=`"$k`" stroke-width=`"$(if ($n.Cause) { 2.5 } else { 1.2 })`"/><circle cx=`"$($s.X + 17)`" cy=`"$(& $num ($s.Y + 20))`" r=`"4.5`" fill=`"$k`"/><text x=`"$($s.X + 30)`" y=`"$(& $num ($s.Y + 24))`">$(& $e (& $cut $n.Name 26))</text><text class=`"s$(if ($n.Cause) { ' hit' })`" x=`"$($s.X + 30)`" y=`"$(& $num ($s.Y + 40))`">$(& $e $n.Text)</text></a>"
    }
    & $ap '</svg></div>'
    foreach ($n in $m.Nodes) {
        & $ap "<details class=`"maplog`" id=`"$($n.Id)`"$(if ($n.Cause) { ' open' })><summary>$(& $e $n.Name) <span class=`"$(if ($n.Cause) { 't-Bad' } else { 'dim' })`">$(& $e $n.Text)</span></summary><p class=`"dim`">$(& $e (Get-MapNote $n))</p>"
        if (@($n.Lines).Count) {
            $rows = @(foreach ($l in $n.Lines) { $t = & $e (Get-MapLineText $l); if ($l.First) { "<span class=`"hit`">$t</span>" } elseif ($l.Tone -in 'Bad', 'Warn') { "<span class=`"t-$($l.Tone)`">$t</span>`n" } else { "$t`n" } })
            & $ap "<button type=`"button`" data-copy=`"$($n.Id)`">Copy lines</button><pre>$($rows -join '')</pre>"
        }
        else { & $ap '<p>No line of this log is about this app, and it has no errors in this time.</p>' }
        & $ap '</details>'
    }
    if (@($m.More).Count) { & $ap "<p class=`"dim`">Also read: $(& $e ($m.More -join '; '))</p>" }
    if (@($m.Missing).Count) { & $ap '<h3>Not read</h3><ul>'; foreach ($q in $m.Missing) { & $ap "<li class=`"dim`">$(& $e $q)</li>" }; & $ap '</ul>' }
    & $ap @'
<script>(function(){function show(id){var d=document.getElementById(id);if(d&&d.className==='maplog'){d.open=true;d.scrollIntoView({block:'start'})}}
document.querySelectorAll('[data-log]').forEach(function(a){a.addEventListener('click',function(){show(a.getAttribute('data-log'))})});
document.querySelectorAll('[data-copy]').forEach(function(b){b.addEventListener('click',function(){var p=document.getElementById(b.getAttribute('data-copy')).querySelector('pre');
function done(){b.textContent='Copied';setTimeout(function(){b.textContent='Copy lines'},1500)}
function old(){var r=document.createRange();r.selectNodeContents(p);var s=getSelection();s.removeAllRanges();s.addRange(r);if(document.execCommand('copy'))done()}
if(navigator.clipboard)navigator.clipboard.writeText(p.innerText).then(done,old);else old()})});
if(location.hash.length>1)show(location.hash.slice(1))})()</script></section>
'@
    return $h.ToString()
}

function Save-LogMap {
    # One HTML file with the result and the map, to send to another packager. #log1 behind its address opens that log.
    param($Analysis, [string]$Folder)
    $m = Get-LogMap $Analysis; $v = $Analysis.Verdict; $inv = [Globalization.CultureInfo]::InvariantCulture
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder -Force) }
    $f = Join-Path $Folder "Log map - $(Get-SafeName $m.App) $((Get-Date).ToString('yyyyMMdd-HHmmss', $inv)).html"
    $cls = switch ($v.Status) { 'SUCCESS' { 'good' } 'FAILED' { 'bad' } default { 'warn' } }
    $head = "<header class=`"$cls`"><div class=`"status`">$(Protect-Html $v.Status)</div><h1>$(Protect-Html $m.App)</h1><p>$(Protect-Html $v.Headline)</p>$(if ($v.Code) { "<p><b>Code:</b> $(Protect-Html $v.Code.Display)</p>" })<p class=`"dim`">$(if (-not $Analysis.Live) { 'Copied logs of ' })$(Protect-Html (Get-DeviceLabel $Analysis.Live)) &middot; created $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss', $inv))</p></header>"
    [IO.File]::WriteAllText($f, ((Get-ReportHead "Log map - $($m.App)") + $head + (Get-MapHtml $m) + '</main></body></html>'), (New-Object Text.UTF8Encoding $true)); return $f
}

#endregion

#region window

function Get-MapBlock {
    # Below the map: logs without a place in the picture, and logs that could not be read.
    param($Map)
    if (-not @($Map.Nodes).Count) { New-Block 'Log map' @(New-Line 'No log was read for this app.' -Tone 'Dim') }
    New-Block 'Also read' @($Map.More | Where-Object { $_ } | ForEach-Object { New-Line $_ -Tone 'Dim' })
    New-Block 'Not read' @($Map.Missing | Where-Object { $_ } | ForEach-Object { New-Line $_ -Tone 'Dim' })
}

function New-MapLabel {
    param([string]$Text, [string]$Colour, [double]$Size, [string]$Weight = 'Normal')
    $x = New-Object Windows.Controls.TextBlock; $x.Text = $Text; $x.FontSize = $Size; $x.FontWeight = $Weight; $x.TextTrimming = 'CharacterEllipsis'
    $x.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $Colour); $x
}

function Test-MapNarrow { $x = $script:Ui.MapHost.ActualWidth; return ($x -gt 0 -and $x -lt 560) }

function Show-LogMap {
    # Draws the map in the window. The colours follow the light and dark mode of Windows.
    param($Map)
    $w = $script:Ui; $w.Map = $Map; $w.MapNode = $null; $w.MapButtons = @{}; $cv = $w.MapCanvas; $cv.Children.Clear()
    if (-not $Map -or -not @($Map.Nodes).Count) { return }
    $w.MapNarrow = Test-MapNarrow; $pl = Get-MapPlace $Map -Narrow:$w.MapNarrow; $cv.Width = $pl.Width; $cv.Height = $pl.Height
    foreach ($s in $pl.Spots) {
        $p = New-Object Windows.Shapes.Path; $p.Data = [Windows.Media.Geometry]::Parse($s.Path); $p.StrokeThickness = if ($s.Node.Cause) { 3 } else { 1.5 }; $p.Opacity = if ($s.Node.Tone -eq 'Dim') { 0.4 } else { 0.8 }; $p.IsHitTestVisible = $false
        $p.SetResourceReference([Windows.Shapes.Shape]::StrokeProperty, $s.Node.Tone); [void]$cv.Children.Add($p)
    }
    $tone = Get-StatusTone $Map.Status; $word = "$($Map.Status)"; if ($word.Length -gt 1) { $word = $word.Substring(0, 1) + $word.Substring(1).ToLowerInvariant() }
    $box = New-Object Windows.Controls.Border; $box.Width = $script:MapMidWidth; $box.Height = 72; $box.CornerRadius = 12; $box.BorderThickness = 2; $box.Padding = '12,0'; $box.ToolTip = $Map.App
    $box.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'Bg'); $box.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, $tone)
    $sp = New-Object Windows.Controls.StackPanel; $sp.VerticalAlignment = 'Center'; $a = New-MapLabel $Map.App 'Ink' 14 'SemiBold'; $a.TextAlignment = 'Center'; $b = New-MapLabel $word $tone 12.5; $b.TextAlignment = 'Center'
    [void]$sp.Children.Add($a); [void]$sp.Children.Add($b); $box.Child = $sp; [Windows.Controls.Canvas]::SetLeft($box, $pl.AppX); [Windows.Controls.Canvas]::SetTop($box, $pl.AppY); [void]$cv.Children.Add($box)
    foreach ($s in $pl.Spots) {
        $n = $s.Node; $k = New-Object Windows.Controls.Button; $k.Style = $w.Window.FindResource('Plain'); $k.Width = $script:MapNodeWidth; $k.Height = $script:MapNodeHeight; $k.Padding = '0'; $k.Tag = $n.Id; $k.ToolTip = "$($n.Name). Click to see its lines."
        [Windows.Automation.AutomationProperties]::SetName($k, "$($n.Name), $($n.Text)")
        $g = New-Object Windows.Controls.DockPanel; $g.Width = $script:MapNodeWidth - 26; $d = New-Object Windows.Shapes.Ellipse; $d.Width = 9; $d.Height = 9; $d.Margin = '0,0,11,0'; $d.SetResourceReference([Windows.Shapes.Shape]::FillProperty, $n.Tone); [void]$g.Children.Add($d)
        $sp = New-Object Windows.Controls.StackPanel; [void]$sp.Children.Add((New-MapLabel $n.Name 'Ink' 13 'SemiBold')); [void]$sp.Children.Add($(if ($n.Cause) { New-MapLabel $n.Text 'Bad' 12 'SemiBold' } else { New-MapLabel $n.Text 'Dim' 12 })); [void]$g.Children.Add($sp); $k.Content = $g
        $k.add_Click({ param($s, $e) Show-MapLog $s.Tag -Pick }); [Windows.Controls.Canvas]::SetLeft($k, $s.X); [Windows.Controls.Canvas]::SetTop($k, $s.Y); [void]$cv.Children.Add($k); $w.MapButtons[$n.Id] = $k
    }
    # The log that was open stays open when new facts arrive. At first it is the one with the error.
    $was = $w.MapPick[$w.Key]; $open = @($Map.Nodes | Where-Object { $_.Name -eq $was })[0]; if (-not $open) { $open = @($Map.Nodes)[0] }
    Show-MapLog $open.Id
}

function Show-MapLog {
    # The lines of one log below the map. -Pick: the user clicked it.
    param([string]$Id, [switch]$Pick)
    $w = $script:Ui; if (-not $w.Map) { return }; $n = @($w.Map.Nodes | Where-Object { $_.Id -eq $Id })[0]; if (-not $n) { return }
    $w.MapNode = $n; if ($Pick) { $w.MapPick[$w.Key] = $n.Name }
    foreach ($x in $w.Map.Nodes) {
        $k = $w.MapButtons[$x.Id]; if (-not $k) { continue }
        $k.SetResourceReference([Windows.Controls.Control]::BackgroundProperty, $(if ($x.Id -eq $Id) { 'Pick' } else { 'Bg' })); $k.SetResourceReference([Windows.Controls.Control]::BorderBrushProperty, $(if ($x.Cause) { 'Bad' } elseif ($x.Id -eq $Id) { 'Accent' } else { 'Line' }))
    }
    $has = [bool]@($n.Lines).Count; $w.MapTitle.Text = $n.Name; $w.MapNote.Text = Get-MapNote $n; Set-Visible $w.MapCopy $has; Set-Visible $w.MapFile ([bool]$n.Path -and (Test-Path -LiteralPath $n.Path))
    $doc = New-Object Windows.Documents.FlowDocument; $doc.PagePadding = '0'; $doc.FontFamily = New-Object Windows.Media.FontFamily 'Cascadia Mono, Consolas'; $doc.FontSize = 12; $target = $null
    if (-not $has) { $doc.Blocks.Add((New-Object Windows.Documents.Paragraph (New-Object Windows.Documents.Run 'No line of this log is about this app, and it has no errors in this time.'))) }
    foreach ($l in @($n.Lines)) {
        $p = New-Object Windows.Documents.Paragraph (New-Object Windows.Documents.Run (Get-MapLineText $l)); $p.Margin = '0,0,0,5'
        if ($l.First) { $p.FontWeight = 'Bold'; $p.Padding = '8,5'; $p.SetResourceReference([Windows.Documents.TextElement]::BackgroundProperty, 'Bad'); $p.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, 'Bg'); $target = $p }
        elseif ($l.Tone) { $p.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, $l.Tone) }
        $doc.Blocks.Add($p)
    }
    $w.MapText.Document = $doc; $w.MapText.ScrollToHome(); $w.MapTarget = $target
    # The place of the error line is known only after the text has been laid out.
    if ($target) {
        [void]$w.Window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Background, [Action] {
                $u = $script:Ui; if (-not $u -or -not $u.MapTarget) { return }; $r = $u.MapTarget.ContentStart.GetCharacterRect('Forward'); $u.MapTarget = $null
                if (-not $r.IsEmpty) { $u.MapText.ScrollToVerticalOffset([math]::Max(0, $u.MapText.VerticalOffset + $r.Top - 70)) }
            })
    }
}

function Set-MapClipboard { param([string]$Text) [Windows.Clipboard]::SetText($Text) }

function Copy-MapLog {
    # Button "Copy lines": all lines of the open log. A part can be selected and copied with Ctrl+C.
    $w = $script:Ui; if (-not $w.MapNode) { return }
    try { Set-MapClipboard (Get-MapText $w.Map $w.MapNode); Show-Hint "Copied: $(@($w.MapNode.Lines).Count) lines of $($w.MapNode.Name). Passwords are masked." } catch { Show-Hint 'The clipboard is in use by another program. Try again.' }
}

function Open-LogFile {
    # Always Notepad: the name of a log must never decide which program starts.
    param([string]$Path)
    if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf)) { Start-Process -FilePath (Join-Path $env:windir 'System32\notepad.exe') -ArgumentList "`"$Path`"" }
}

#endregion
