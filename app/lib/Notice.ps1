# Notice.ps1 - Windows notifications: an app was installed or removed, or it failed.
# Only for results that happen while the tool runs. Results from before the start and the regular checks of Intune are not reported.

$script:Notice = $null

function Get-SettingFile { Join-Path $env:LOCALAPPDATA 'IntuneAppWatch\window.json' }

function Test-NoticeOn {
    # On by default. Off with -NoNotice, or switched off in the menu of the window.
    if ($NoNotice) { return $false }
    $f = Get-SettingFile
    if (Test-Path -LiteralPath $f) { try { return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($f))).Notice -ne $false } catch { Write-Verbose 'The setting is not readable.' } }
    return $true
}

function Set-NoticeOn {
    param([bool]$On)
    $f = Get-SettingFile; $d = Split-Path $f; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
    [IO.File]::WriteAllText($f, (@{ Notice = $On } | ConvertTo-Json -Compress))
}

function Get-ResultTime {
    # When did this result happen? Nothing when it is not a result of an installation (for example a regular check).
    param($Live, $Row)
    if ($Row.Status -notin 'SUCCESS', 'FAILED') { return }
    if ($Row.Kind -eq 'MSI') { $e = $Row.Events | Sort-Object Time | Select-Object -Last 1; if ($e -and $e.Status -eq $Row.Status) { return $e.Time }; return }
    $st = $Live.Session.States[$Row.Key]; if (-not $st) { return }
    if ($Row.Status -eq 'FAILED' -and $st.Download -and $st.Download.Error) { return $st.Download.Time }
    if (-not $st.Attempts.Count) { if ($Row.Status -eq 'FAILED') { return $st.CheckFailed }; return }
    $a = $st.Attempts[$st.Attempts.Count - 1]
    if ($a.End) { return $a.End }
    if ($a.Runs.Count -and $a.Runs[$a.Runs.Count - 1].ExitTime) { return $a.Runs[$a.Runs.Count - 1].ExitTime }
    return $a.Start
}

function Get-Notice {
    # Called once per round. A result must be the same in two rounds, because the detection result can follow the exit code.
    param($Live, [datetime]$Since)
    if (-not $Live.PSObject.Properties['Told']) { $Live | Add-Member -NotePropertyName Told -NotePropertyValue @{} }
    foreach ($row in @($Live.Rows.Values)) {
        $t = Get-ResultTime $Live $row; if (-not $t -or $t -lt $Since) { continue }
        $st = $Live.Session.States[$row.Key]; $sig = "$($row.Status)|$(if ($st) { $st.Attempts.Count })|$(if ($row.Kind -eq 'MSI' -or -not $st.Attempts.Count) { $t.Ticks })"
        $old = $Live.Told[$row.Key]
        if (-not $old -or $old.Sig -ne $sig) { $Live.Told[$row.Key] = [pscustomobject]@{ Sig = $sig; Sent = $false }; continue }
        if ($old.Sent) { continue }
        $old.Sent = $true
        $word = if ($row.Status -eq 'FAILED') { 'Failed' } elseif ($row.Text -match 'removed|is gone') { 'Removed' } elseif ($row.Text -match 'was repaired') { 'Repaired' } else { 'Installed' }
        $title = "${word}: $($row.Name)"; if ($title.Length -gt 60) { $title = $title.Substring(0, 58) + '..' }
        $text = "$($row.Text)"; if ($text.Length -gt 200) { $text = $text.Substring(0, 198) + '..' }
        [pscustomobject]@{ Key = $row.Key; Status = $row.Status; Title = $title; Text = $text }
    }
}

function New-ToolIcon {
    # Draws the icon of the tool, so no picture file is needed.
    param([int]$Size = 64)
    Add-Type -AssemblyName System.Drawing
    $b = New-Object Drawing.Bitmap $Size, $Size; $g = [Drawing.Graphics]::FromImage($b); $g.SmoothingMode = 'AntiAlias'
    $r = [int]($Size * 0.28); $d = 2 * $r; $e = $Size - $d - 1
    $p = New-Object Drawing.Drawing2D.GraphicsPath; $p.AddArc(0, 0, $d, $d, 180, 90); $p.AddArc($e, 0, $d, $d, 270, 90); $p.AddArc($e, $e, $d, $d, 0, 90); $p.AddArc(0, $e, $d, $d, 90, 90); $p.CloseFigure()
    $fill = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(91, 91, 214)); $g.FillPath($fill, $p)
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([single]($Size * 0.085)); $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    # A pulse line: the tool watches.
    $pts = foreach ($q in @(0.2, 0.54), @(0.36, 0.54), @(0.46, 0.28), @(0.58, 0.74), @(0.67, 0.54), @(0.8, 0.54)) { New-Object Drawing.PointF ([single]($q[0] * $Size)), ([single]($q[1] * $Size)) }
    $g.DrawLines($pen, [Drawing.PointF[]]$pts); $g.Dispose()
    return [Drawing.Icon]::FromHandle($b.GetHicon())
}

function Show-Notice {
    # Shows a Windows notification. The small icon next to the clock disappears again after a while.
    param([string]$Title, [string]$Text, [scriptblock]$OnClick)
    try {
        if (-not $script:Notice) {
            Add-Type -AssemblyName System.Windows.Forms, System.Drawing
            $n = New-Object Windows.Forms.NotifyIcon; $n.Icon = New-ToolIcon 32; $n.Text = "$script:Author - Intune App Watch"
            if ($OnClick) { $n.add_BalloonTipClicked($OnClick) }
            $script:Notice = [pscustomobject]@{ Icon = $n; Until = [datetime]::MinValue }
        }
        $script:Notice.Icon.Visible = $true; $script:Notice.Until = (Get-Date).AddSeconds(30)
        $script:Notice.Icon.ShowBalloonTip(8000, $Title, $(if ($Text) { $Text } else { ' ' }), [Windows.Forms.ToolTipIcon]::None)
        return $true
    } catch { Write-Verbose $_.Exception.Message; return $false }
}

function Hide-Notice {
    # Takes the small icon away when its time is over, or now.
    param([switch]$Now)
    if (-not $script:Notice) { return }
    if ($Now) { $script:Notice.Icon.Visible = $false; $script:Notice.Icon.Dispose(); $script:Notice = $null }
    elseif ($script:Notice.Icon.Visible -and (Get-Date) -ge $script:Notice.Until) { $script:Notice.Icon.Visible = $false }
}

function Send-Notice {
    # One round for the console version.
    param($Live)
    Hide-Notice; if (-not $script:NoticeFrom) { return }
    $new = @(Get-Notice $Live $script:NoticeFrom); if (-not $new.Count -or -not (Test-NoticeOn)) { return }
    foreach ($x in $new) { [void](Show-Notice $x.Title $x.Text) }
}

