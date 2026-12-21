# Background.ps1 - the background recorder. The Intune package installs it as a scheduled task that runs as SYSTEM (app\Record-IntuneApp.ps1).
# It notes what installations change, keeps the package scripts and copies the Intune status from the registry. So nobody needs administrator rights.
# It only reads the device and writes into the tool folder: Changes\<computer> (readable only for the group of the package) and Recorder (its state).
# It never runs a detection script, a command of an app, the article search or the AI.
# An engineer of the pause group can pause it for a fixed time. The window only sets one of five signals, no text and no path ever reaches the recorder.

$script:Background = $null; $script:BackgroundCheck = [datetime]::MinValue; $script:BackgroundMiss = 0; $script:SharedChangePath = ''; $script:IntuneStatus = $null

function Get-BackgroundFile { Join-Path $script:ToolRoot 'Recorder\status.json' }
function Get-SharedChangeFolder { Join-Path $script:ToolRoot "Changes\$env:COMPUTERNAME" }

function Get-BackgroundStatus {
    # State of the recorder, or nothing when it is not installed. Active: it has reported in the last 5 minutes.
    param([string]$File = (Get-BackgroundFile))
    try {
        $j = ConvertFrom-Json ([IO.File]::ReadAllText($File)); $c = [Globalization.CultureInfo]::InvariantCulture
        $start = [datetime]::ParseExact("$($j.Started)", 'yyyy-MM-dd HH:mm:ss', $c); $beat = [datetime]::ParseExact("$($j.Beat)", 'yyyy-MM-dd HH:mm:ss', $c)
        # The beat in UTC counts when it is there: a change of the time zone or the clock of the window must not make the recorder look stopped.
        $age = ((Get-Date) - $beat).TotalMinutes
        if ($j.PSObject.Properties['BeatUtc'] -and $j.BeatUtc) { $u = if ($j.BeatUtc -is [datetime]) { $j.BeatUtc.ToUniversalTime() } else { [datetime]::Parse("$($j.BeatUtc)", $c, 'RoundtripKind').ToUniversalTime() }; $age = ([datetime]::UtcNow - $u).TotalMinutes }
        $o = [pscustomobject]@{ Started = $start; Beat = $beat; State = "$($j.State)"; Active = ("$($j.State)" -in 'Recording', 'Paused' -and [math]::Abs($age) -lt 5); Paused = $false; Until = $null; Kind = ''; CanPause = $false; PauseName = ''; PauseLeft = 0; Pauses = @() }
        # A recorder of version 2.1 has no pause. Then the window does not offer it.
        if ($j.PSObject.Properties['Pause']) {
            $utc = { param($x) if ($x -is [datetime]) { $x.ToUniversalTime() } elseif ("$x") { [datetime]::Parse("$x", $c, 'RoundtripKind').ToUniversalTime() } }
            $o.Pauses = @(foreach ($x in @($j.Pauses)) { if ($x -and $x.From -and $x.To) { [pscustomobject]@{ From = (& $utc $x.From).ToLocalTime(); To = (& $utc $x.To).ToLocalTime() } } })
            $o.PauseLeft = [int]$j.PauseLeft; $o.PauseName = "$($j.PauseName)"; $o.CanPause = $o.Active -and "$($j.Pause)" -eq 'On' -and $o.PauseName -match '^IntuneAppWatch-[0-9a-f]{16}$'
            if ($o.Active -and $o.State -eq 'Paused' -and $j.PausedUntilUtc) { $o.Paused = $true; $o.Until = (& $utc $j.PausedUntilUtc).ToLocalTime(); $o.Kind = "$($j.PauseKind)" }
        }
        return $o
    } catch { return $null }
}

function Write-TextSafe {
    # A window can read the file at the same moment: it sees the old or the new text, never half of it.
    param([string]$File, [string]$Text)
    $new = "$File.new"; [IO.File]::WriteAllText($new, $Text, (New-Object Text.UTF8Encoding $false))
    for ($i = 0; $i -lt 5; $i++) { try { if (Test-Path -LiteralPath $File) { [IO.File]::Replace($new, $File, [NullString]::Value) } else { [IO.File]::Move($new, $File) }; return } catch { if ($i -eq 4) { throw }; Start-Sleep -Milliseconds 100 } }
}

function Write-BackgroundStatus {
    param([string]$File, [datetime]$Started, [string]$State, $Pause)
    $o = [ordered]@{ Started = $Started.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture); Beat = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture); BeatUtc = [datetime]::UtcNow.ToString('o'); State = $State; Version = "$script:ToolVersion"; Pause = 'Off' }
    if ($Pause) {
        $s = $Pause.State; $now = [datetime]::UtcNow
        if ($Pause.Signal) { $o.Pause = 'On'; $o.PauseName = $Pause.Name }
        if ($s.Paused) { $o.PausedUntil = $s.UntilUtc.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture); $o.PausedUntilUtc = $s.UntilUtc.ToString('o'); $o.PauseKind = $s.Kind }
        $o.PauseLeft = [int][math]::Max(0, [math]::Floor($script:PauseBudget - (Get-PauseUsed $s $now)))
        $o.Pauses = @(@($s.History | Where-Object { $_.ToUtc -gt $now.AddHours(-24) }) + @(if ($s.Paused) { [pscustomobject]@{ FromUtc = $s.FromUtc; ToUtc = $s.UntilUtc } }) | ForEach-Object { [ordered]@{ From = $_.FromUtc.ToString('o'); To = $_.ToUtc.ToString('o') } })
    }
    Write-TextSafe $File (ConvertTo-Json -Compress -Depth 4 -InputObject $o)
}

# --- the side of the window

function Open-Background {
    # Connects the window with the recorder. Returns a text when the recorder works but this user may not read its results.
    $script:Background = $null; $script:SharedChangePath = ''
    $b = Get-BackgroundStatus; if (-not $b) { return }
    $shared = Get-SharedChangeFolder; $can = $false
    try { $can = (Test-Path -LiteralPath $shared) -and $null -ne @(Get-ChildItem -LiteralPath $shared -ErrorAction Stop) } catch { $can = $false }
    if (-not $can) { if ($b.Active) { return 'The background recorder works, but you may not read its results. Ask your IT to add you to the group of the tool.' }; return }
    if ($shared -ne $script:ChangePath) { $script:SharedChangePath = $shared }
    if ($b.Active) { $script:Background = $b; $script:BackgroundCheck = Get-Date; $script:BackgroundMiss = 0 }
}

function Test-Background {
    # Does the recorder still work? When it stops, the window records by itself again.
    if (-not $script:Background) { return $false }
    # A status file that cannot be read once (it is being written, the disk is busy) is no reason to record twice. Three failed reads in a row are.
    # While the recorder is paused it still reports, so the window does not record in its place.
    # A readable status with an old beat means the recorder stopped: the window takes over at once.
    if (((Get-Date) - $script:BackgroundCheck).TotalSeconds -ge 15) {
        $script:BackgroundCheck = Get-Date; $b = Get-BackgroundStatus
        if (-not $b) { $script:BackgroundMiss++; if ($script:BackgroundMiss -ge 3) { $script:Background = $null } }
        else { $script:BackgroundMiss = 0; $script:Background = if ($b.Active) { $b } else { $null } }
    }
    return [bool]$script:Background
}

function Start-Recording {
    # With the background recorder the window only counts the new files for the live list. Without it the window records by itself.
    param([string]$Folder)
    if (Test-Background) { [void](Start-FileTrace); return $true }
    return (Start-Recorder $Folder)
}

function Get-SavedIntuneStatus {
    # The Intune status of one app as the recorder has read it. Same form as Get-ImeRegistryState.
    param([string]$AppId, [string]$Folder = $script:SharedChangePath)
    if (-not $Folder) { return }
    $f = Join-Path $Folder 'intune-status.json'
    try {
        $t = [IO.File]::GetLastWriteTimeUtc($f)
        if (-not $script:IntuneStatus -or $script:IntuneStatus.File -ne $f -or $script:IntuneStatus.Time -ne $t) { $script:IntuneStatus = [pscustomobject]@{ File = $f; Time = $t; Data = (ConvertFrom-Json ([IO.File]::ReadAllText($f))) } }
        $p = $script:IntuneStatus.Data.PSObject.Properties[$AppId.ToLowerInvariant()]; if (-not $p) { return }
        foreach ($x in @($p.Value)) { $d = [datetime]::MinValue; $x.LastStart = if ($x.LastStart -is [datetime]) { $x.LastStart } elseif ([datetime]::TryParseExact("$($x.LastStart)", 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { $d } else { $null }; $x }
    } catch { Write-Verbose "No saved Intune status: $($_.Exception.Message)" }
}

function Test-IntuneStatus { (Test-Admin) -or ($script:SharedChangePath -and (Test-Path -LiteralPath (Join-Path $script:SharedChangePath 'intune-status.json'))) }

# --- the pause, side of the window

$script:PausePrefix = 'Global\'

function Open-PauseEvent {
    # Opens one signal only to set it. Throws when this user has no right, or when the signal is gone.
    param([string]$Name)
    if ($PSVersionTable.PSVersion.Major -ge 6) { return [Threading.EventWaitHandleAcl]::OpenExisting($Name, [Security.AccessControl.EventWaitHandleRights]::Modify) }
    return [Threading.EventWaitHandle]::OpenExisting($Name, [Security.AccessControl.EventWaitHandleRights]::Modify)
}

function Test-PauseRight {
    # Yes, No (not in the group) or Gone (the recorder was started again). Sets nothing.
    param([string]$Name)
    if ($Name -notmatch '^IntuneAppWatch-[0-9a-f]{16}$') { return 'Gone' }
    try { (Open-PauseEvent "$script:PausePrefix$Name.Resume").Dispose(); return 'Yes' }
    catch { if ($_.Exception.GetBaseException() -is [UnauthorizedAccessException]) { return 'No' }; return 'Gone' }
}

function Send-PauseRequest {
    # Asks the recorder to pause or to start again. Only these five requests exist.
    param([string]$Name, [ValidateSet('Pause1h', 'Pause2h', 'Pause8h', 'PauseBoot', 'Resume')][string]$What)
    if ($Name -notmatch '^IntuneAppWatch-[0-9a-f]{16}$') { throw 'The recorder cannot be paused.' }
    $h = Open-PauseEvent "$script:PausePrefix$Name.$What"; try { [void]$h.Set() } finally { $h.Dispose() }
}

function Get-PauseClock { param([datetime]$Time) $Time.ToString($(if ($Time.Date -eq (Get-Date).Date) { 'HH:mm' } else { 'd MMM HH:mm' }), [Globalization.CultureInfo]::InvariantCulture) }

function Get-PauseText {
    # One sentence about a pause that runs now.
    param($Status)
    if (-not $Status -or -not $Status.Paused) { return '' }
    $t = Get-PauseClock $Status.Until
    return "Recorder paused until $(if ($Status.Kind -eq 'PauseBoot') { "the next restart, at the latest $t" } else { $t }). Installations are not recorded now."
}

# --- the side of the recorder

function Save-IntuneStatus {
    param([string]$Folder, [string[]]$Ids, [string]$Hive = 'LocalMachine', [string]$Root = 'SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps')
    $all = [ordered]@{}
    foreach ($id in $Ids) {
        $r = @(Get-ImeRegistryState $id $Hive $Root | Where-Object { $_ }); if (-not $r.Count) { continue }
        $all[$id.ToLowerInvariant()] = @($r | ForEach-Object { $_.LastStart = if ($_.LastStart -is [datetime]) { $_.LastStart.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) } else { $null }; $_ })
    }
    Write-TextSafe (Join-Path $Folder 'intune-status.json') (ConvertTo-Json -InputObject $all -Depth 4 -Compress)
}

function Remove-OldRecord {
    # Records older than 90 days are deleted. Only files and folders that the recorder itself writes.
    param([string]$Folder, [int]$Days = 90)
    $limit = (Get-Date).AddDays(-$Days)
    Get-ChildItem -LiteralPath $Folder -Filter '*.changes' -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $limit } | Remove-Item -Force -ErrorAction SilentlyContinue
    $s = Join-Path $Folder 'Package scripts'; if (-not (Test-Path -LiteralPath $s)) { return }
    Get-ChildItem -LiteralPath $s -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^[0-9A-Fa-f-]{36}_\d+$' -and $_.LastWriteTime -lt $limit } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}

function Test-RecorderIdle {
    # Nothing is downloading, installing or being saved right now.
    param($Live)
    if ($script:Recorder -and $script:Recorder.Job) { return $false }
    if (@(Get-Installation $Live | Where-Object { $script:Recorder -and $_.Start -ge $script:Recorder.Started -and (-not $_.To -or $_.To -gt (Get-Date).AddSeconds(-30)) }).Count) { return $false }
    return -not @($Live.Rows.Values | Where-Object { $_.Status -eq 'IN PROGRESS' -and $_.Time -ge (Get-Date).AddHours(-2) }).Count
}

function Start-BackgroundRecorder {
    # Runs until Windows stops it. Once a day it starts fresh when nothing is installed, so it never needs more and more memory.
    param([string]$LogPath, [string]$Folder, [string]$StatusFile, [int]$PollSeconds = 5, [double]$MaxHours = 24, [int]$MaxRounds = 0, [string]$PauseSid, [switch]$NoPause)
    $script:ChangePath = $Folder; $n = 0
    foreach ($d in $Folder, (Split-Path $StatusFile)) { if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) } }
    $log = Join-Path (Split-Path $StatusFile) 'recorder.log'; $pause = New-RecorderPause $StatusFile $log $PauseSid -Off:$NoPause
    try { while ($true) {
        $start = Get-Date
        while (-not (Test-Path -LiteralPath $LogPath)) { [void](Read-PauseSignal $pause.Signal); Write-BackgroundStatus $StatusFile $start 'Waiting for Intune' $pause; $n++; if ($MaxRounds -and $n -ge $MaxRounds) { return }; Start-Sleep -Seconds ([math]::Min(60, 12 * $PollSeconds)) }
        Remove-OldRecord $Folder
        try {
            if (-not (Start-Recorder $Folder) -and -not $script:Recorder) { throw 'Windows does not allow to record changes on this device.' }
            $since = $script:Recorder.Started; $live = New-LiveList (New-Session $LogPath 7) 7; $beat = [datetime]::MinValue; $saved = [datetime]::MinValue; $dirty = $true; $bad = 0
            while ($true) {
                try {
                    if (@(Update-LiveList $live).Count) { $dirty = $true }
                    switch (Step-RecorderPause $pause.State (Read-PauseSignal $pause.Signal) (Get-PauseTick $pause) ([datetime]::UtcNow)) {
                        'Paused' {
                            # The status first, so the window shows the pause at once. Saving a running installation can take a minute.
                            Write-BackgroundStatus $StatusFile $since 'Paused' $pause; $cut = Save-PausedRecord $live $Folder; Stop-Recorder; $beat = [datetime]::MinValue
                            Write-RecorderLog $log "Paused for $($pause.State.Minutes) minutes, until $($pause.State.UntilUtc.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)).$(if ($cut) { " Running installations: $cut. Their lists are marked as not complete." })"
                        }
                        { $_ -in 'Resumed', 'Ended' } { Write-RecorderLog $log "Recording again ($(if ($_ -eq 'Ended') { 'the time was over' } else { 'on request' }))."; $beat = [datetime]::MinValue }
                        'Refused' { if (((Get-Date) - $pause.Refused).TotalSeconds -ge 60) { $pause.Refused = Get-Date; Write-RecorderLog $log 'A pause request was refused: already paused for 8 hours in the last 24 hours.' } }
                    }
                    if ($pause.State.Paused) { if ($script:Recorder) { Stop-Recorder } }
                    else {
                        if (-not $script:Recorder) { if (-not (Start-Recorder $Folder) -and -not $script:Recorder) { throw 'Windows does not allow to record changes on this device.' }; $since = $script:Recorder.Started }
                        Update-Recorder $live
                    }
                    $now = Get-Date
                    if (($now - $beat).TotalSeconds -ge 30) { Write-BackgroundStatus $StatusFile $since $(if ($pause.State.Paused) { 'Paused' } else { 'Recording' }) $pause; $beat = $now }
                    if (($dirty -and ($now - $saved).TotalSeconds -ge 60) -or ($now - $saved).TotalMinutes -ge 60) { Save-IntuneStatus $Folder @($live.Session.Policies.Keys); $saved = $now; $dirty = $false }
                    $bad = 0
                } catch { $bad++; Write-ToolError 'Background recorder' $_; if ($bad -ge 10) { throw } }
                $n++; if ($MaxRounds -and $n -ge $MaxRounds) { return }
                if (((Get-Date) - $start).TotalHours -ge $MaxHours -and -not $pause.State.Paused -and (Test-RecorderIdle $live)) { break }
                Start-Sleep -Seconds $PollSeconds
            }
        } finally { Stop-Recorder }
        $live = $null; [GC]::Collect()
    } } finally { Close-PauseSignal $pause.Signal }
}

# --- pause of the recorder. An engineer can only set one of five fixed signals; the recorder decides everything else.

$script:PauseMinutes = @{ Pause1h = 60; Pause2h = 120; Pause8h = 480; PauseBoot = 480 }
$script:PauseBudget = 480

function New-PauseState { [pscustomobject]@{ Paused = $false; Kind = ''; Minutes = 0; StartTick = [int64]0; FromUtc = [datetime]::MinValue; UntilUtc = [datetime]::MinValue; History = [System.Collections.Generic.List[object]]::new() } }

function Get-PauseUsed {
    # Minutes of pause in the last 24 hours, the running pause included.
    param($State, [datetime]$NowUtc)
    $from = $NowUtc.AddHours(-24); $used = 0.0
    foreach ($h in $State.History) { if ($h.ToUtc -gt $from) { $used += ($h.ToUtc - $(if ($h.FromUtc -gt $from) { $h.FromUtc } else { $from })).TotalMinutes } }
    if ($State.Paused) { $used += ($NowUtc - $State.FromUtc).TotalMinutes }
    return [math]::Max(0, $used)
}

function Step-RecorderPause {
    # One round: the signals that were set, and the time. Returns what happened: Paused, Resumed, Ended, Refused or an empty text.
    # The end is measured with the tick count of Windows and with UTC. Whichever ends first wins, so a change of the clock can never make a pause longer.
    param($State, [string[]]$Signals, [int64]$NowTick, [datetime]$NowUtc)
    $close = {
        # Pauses with less than a minute between them count as one, and only the last 24 hours are kept. So the list stays short.
        $last = if ($State.History.Count) { $State.History[$State.History.Count - 1] }
        if ($last -and $State.FromUtc -ge $last.ToUtc -and ($State.FromUtc - $last.ToUtc).TotalSeconds -lt 60) { $last.ToUtc = $NowUtc } else { $State.History.Add([pscustomobject]@{ FromUtc = $State.FromUtc; ToUtc = $NowUtc }) }
        while ($State.History.Count -and $State.History[0].ToUtc -lt $NowUtc.AddHours(-24)) { $State.History.RemoveAt(0) }
        $State.Paused = $false; $State.Kind = ''
    }
    if ($Signals -contains 'Resume') { if ($State.Paused) { & $close; return 'Resumed' }; return '' }
    $ask = @($Signals | Where-Object { $script:PauseMinutes.ContainsKey("$_") } | Sort-Object { $script:PauseMinutes["$_"] } | Select-Object -First 1)
    if ($ask.Count) {
        if ($State.Paused) { & $close }
        $left = [math]::Floor($script:PauseBudget - (Get-PauseUsed $State $NowUtc))
        if ($left -lt 1) { return 'Refused' }
        $m = [math]::Min($script:PauseMinutes[$ask[0]], $left)
        $State.Paused = $true; $State.Kind = $ask[0]; $State.Minutes = $m; $State.StartTick = $NowTick; $State.FromUtc = $NowUtc; $State.UntilUtc = $NowUtc.AddMinutes($m)
        return 'Paused'
    }
    if ($State.Paused -and (($NowTick - $State.StartTick) -ge $State.Minutes * 60000 -or $NowUtc -ge $State.UntilUtc -or $NowUtc -lt $State.FromUtc.AddMinutes(-5))) { & $close; return 'Ended' }
    return ''
}

function New-PauseName { 'IntuneAppWatch-' + -join (1..16 | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) }) }

function Open-PauseSignal {
    # Five events that only the recorder creates. The pause group and administrators may only set them (EVENT_MODIFY_STATE): they cannot read, wait, swallow or change them.
    # A name that is already there and not owned by SYSTEM, administrators or the recorder itself is refused: then there is no pause and the recorder records as usual.
    param([string]$Base, [string]$PauseSid, [string]$Prefix = 'Global\')
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $ok = @('S-1-5-18', 'S-1-5-32-544', $me.Value)
    $sec = New-Object Security.AccessControl.EventWaitHandleSecurity; $sec.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-18', $me.Value) | Select-Object -Unique) { $sec.AddAccessRule((New-Object Security.AccessControl.EventWaitHandleAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'FullControl', 'Allow')) }
    foreach ($sid in @('S-1-5-32-544', $PauseSid) | Where-Object { $_ -match '^S-1-[0-9-]+$' } | Select-Object -Unique) { $sec.AddAccessRule((New-Object Security.AccessControl.EventWaitHandleAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'Modify', 'Allow')) }
    $out = [ordered]@{}
    try {
        foreach ($k in 'Pause1h', 'Pause2h', 'Pause8h', 'PauseBoot', 'Resume') {
            $new = $false; $n = "$Prefix$Base.$k"
            $h = if ($PSVersionTable.PSVersion.Major -ge 6) { [Threading.EventWaitHandleAcl]::Create($false, 'AutoReset', $n, [ref]$new, $sec) } else { New-Object Threading.EventWaitHandle $false, 'AutoReset', $n, ([ref]$new), $sec }
            $out[$k] = $h
            $acl = if ($PSVersionTable.PSVersion.Major -ge 6) { [Threading.ThreadingAclExtensions]::GetAccessControl($h) } else { $h.GetAccessControl() }
            if (-not $new -and $ok -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) { throw "The name $n is used by another program." }
        }
        return $out
    } catch { foreach ($h in $out.Values) { $h.Dispose() }; Write-Verbose "No pause: $($_.Exception.Message)"; return $null }
}

function Read-PauseSignal {
    # The signals that were set since the last round. Each one is taken back at once (auto reset), so an old request cannot come back.
    param($Signal)
    if (-not $Signal) { return @() }
    return @(foreach ($k in $Signal.Keys) { if ($Signal[$k].WaitOne(0)) { $k } })
}

function Close-PauseSignal { param($Signal) if ($Signal) { foreach ($h in $Signal.Values) { $h.Dispose() } } }

function Write-RecorderLog {
    # What happened to the recorder: pauses and starts. No names of users or apps. At most 64 KB, then one older file is kept.
    param([string]$File, [string]$Text)
    try {
        if ((Test-Path -LiteralPath $File) -and (Get-Item -LiteralPath $File).Length -gt 64KB) { Move-Item -LiteralPath $File -Destination "$File.old" -Force }
        [IO.File]::AppendAllText($File, "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture))  $Text`r`n")
    } catch { Write-Verbose $_.Exception.Message }
}

function Get-PauseTick {
    # Milliseconds that no change of the clock can move. The counter of Windows starts again after 49 days, so the steps are added up.
    param($Pause)
    $t = [int64][Environment]::TickCount; $d = $t - $Pause.LastTick; if ($d -lt 0) { $d += 4294967296 }
    $Pause.LastTick = $t; $Pause.Ticks += $d; return $Pause.Ticks
}

function New-RecorderPause {
    # The pause of this run. Every start of the recorder records again, but the minutes of the last 24 hours still count.
    param([string]$StatusFile, [string]$Log, [string]$PauseSid, [switch]$Off)
    $p = [pscustomobject]@{ State = (New-PauseState); Name = (New-PauseName); Signal = $null; LastTick = [int64][Environment]::TickCount; Ticks = [int64]0; Refused = [datetime]::MinValue }
    $old = Get-BackgroundStatus $StatusFile; $now = [datetime]::UtcNow
    if ($old) { foreach ($x in $old.Pauses) { $to = $x.To.ToUniversalTime(); if ($to -gt $now) { $to = $now }; $from = $x.From.ToUniversalTime(); if ($to -gt $from -and $to -gt $now.AddHours(-24)) { $p.State.History.Add([pscustomobject]@{ FromUtc = $from; ToUtc = $to }) } } }
    if ($old -and $old.State -eq 'Paused') { Write-RecorderLog $Log 'The recorder was started again. The pause from before is over.' }
    if (-not $Off) { $p.Signal = Open-PauseSignal $p.Name $PauseSid $script:PausePrefix; if (-not $p.Signal) { Write-RecorderLog $Log 'Pause is off: the signals could not be made. The recorder records as usual.' } }
    return $p
}

function Save-PausedRecord {
    # A pause during an installation: what is known until now is saved and marked as not complete. Returns how many installations were running.
    param($Live, [string]$Folder)
    $r = $script:Recorder; if (-not $r) { return 0 }
    # The list of an installation that has just ended is finished first.
    if ($r.Job) { [void]$r.Job.Scan.Wait(90); Update-Recorder $Live }
    $now = Get-Date; $n = 0
    foreach ($x in @(Get-Installation $Live | Where-Object { $_.Start -ge $r.Started -and -not $r.Done["$($_.Id)|$($_.Start.Ticks)"] })) {
        $over = $x.To -and $x.To -le $now; $w = $x.PSObject.Copy(); if (-not $w.End) { $w.End = $now }; if (-not $over) { $w.To = $now }
        try {
            $state = [IntuneAppWatch.SystemState]::Read(); $files = Get-InstallFile $w; $scan = [IntuneAppWatch.RegScan]::Start((Get-RegistryPlace)); [void]$scan.Wait(90)
            $rec = New-ChangeRecord $w $files $scan $state
            if (-not $over) { $rec.Complete = $false; $rec | Add-Member -NotePropertyName Paused -NotePropertyValue $now.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); $n++ }
            [void](Save-ChangeRecord $rec $Folder); $r.Done["$($x.Id)|$($x.Start.Ticks)"] = $true
        } catch { Write-ToolError 'Background recorder' $_ }
    }
    return $n
}
