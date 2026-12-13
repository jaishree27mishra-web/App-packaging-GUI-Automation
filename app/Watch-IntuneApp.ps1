#Requires -Version 5.1
<#
.SYNOPSIS
    Shows live which apps Intune downloads and installs on this device. Pick one to see why it failed or succeeded.
.DESCRIPTION
    Reads (never changes) the Intune Management Extension logs, installer logs, Device Management and other event logs
    and the Intune registry keys. Notes which files, registry keys, services, tasks and other settings an installation changes. Searches Microsoft Learn, Microsoft Q&A, MVP and community blogs for the error code.
    When no article matches, it asks Copilot (if you signed in) or an AI model that runs on this device (if one is installed).
.EXAMPLE
    .\Watch-IntuneApp.ps1
    Asks if you want the live list of all apps, one app by name, or both in two windows.
.EXAMPLE
    .\Watch-IntuneApp.ps1 "7-Zip"
    Goes straight to the in-depth analysis of one app and watches it.
.EXAMPLE
    .\Watch-IntuneApp.ps1 "7-Zip" -Once
    Analyses what is in the logs now and stops.
.EXAMPLE
    .\Watch-IntuneApp.ps1 -ShowDatabase
    Shows the known errors of all apps tested on this computer.
.EXAMPLE
    .\Watch-IntuneApp.ps1 "7-Zip" -LogPath D:\CollectedLogs -Once
    Analyses logs copied from another device.
.EXAMPLE
    .\Watch-IntuneApp.ps1 -SelfCheck
    Checks what the tool can read and use on this device: logs, rights, event logs, internet, AI, database and signature.
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive console tool.')]
param(
    # App name, part of the name, or app ID. Without a name the live list of all apps starts.
    [Parameter(Position = 0)][string]$AppName,
    # Analyse once and stop instead of watching.
    [switch]$Once,
    # Folder with the Intune Management Extension logs.
    [string]$LogPath = (Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'),
    # More folders with installer logs.
    [string[]]$PackageLogPath = @((Join-Path $env:windir 'Logs\Software')),
    # Folder for the HTML reports.
    [string]$ReportPath,
    # Folder for "Download logs" in the window. Default: the desktop.
    [string]$LogFolder,
    [ValidateRange(2, 300)][int]$PollSeconds = 5,
    [ValidateRange(1, 90)][int]$LookbackDays = 7,
    # Do not search for articles.
    [switch]$NoWeb,
    # Also send the app name to the article search. Off by default because names can contain the company name.
    [switch]$IncludeAppName,
    # Auto: only when no article matches. Asks Copilot if you signed in, otherwise the local AI. Key C in the list sets up both.
    # Always: for every failure. Local: only a model on this device, never Copilot. Off: never.
    # Copilot: without a sign-in in the tool it opens Microsoft Copilot Chat in the browser.
    [ValidateSet('Auto', 'Always', 'Copilot', 'Local', 'Off')][string]$Ai = 'Auto',
    # Own path of the GitHub Copilot CLI. Normally not needed.
    [string]$CopilotPath,
    [string]$AiModel,
    # Own OpenAI-compatible server on this device, for example http://localhost:1234
    [string]$AiEndpoint,
    # More words to mask in the AI prompt, for example your company name.
    [string[]]$RedactWord,
    # Do not note files, registry keys and other changes of the installations.
    [switch]$NoChanges,
    # Database with known errors. Default: Database\<computer name>.db in the tool folder, so every computer has its own.
    [string]$DatabasePath,
    [switch]$NoDatabase,
    # Show the known errors (of one app or of all apps) and stop.
    [switch]$ShowDatabase,
    # Folder for one evidence file (JSON) per test run. Several test devices can write into the same folder; Test record merges them.
    [string]$EvidencePath,
    # Check logs, rights, event logs, internet, AI, database and signature, then stop.
    [switch]$SelfCheck,
    # Open the report in the browser when a final result is found.
    [switch]$OpenReport,
    # Ask: question at the start. Live: list of all apps. App: one app by name. Both: two windows.
    # Window: the graphical window.
    [ValidateSet('Ask', 'Live', 'App', 'Both', 'Window')][string]$View = 'Ask',
    # No Windows notification when an app was installed or failed.
    [switch]$NoNotice,
    # Used by the tool itself for the second window.
    [Parameter(DontShow)][string]$PickFile
)

# The scripts are in the folder app. Database, Reports, Changes and Logs stay in the tool folder above it.
$script:ToolRoot = Split-Path $PSScriptRoot -Parent
foreach ($part in 'Knowledge', 'LogEngine', 'ConfigMgr', 'Device', 'ToolLog', 'Installer', 'Web', 'Ai', 'LocalAi', 'Copilot', 'Database', 'Report', 'Files', 'Changes', 'Package', 'Checked', 'Suspect', 'Live', 'Windows', 'Notice', 'Feedback', 'Bundle', 'Solution', 'Audit', 'Window') { . (Join-Path $PSScriptRoot "lib\$part.ps1") }

$script:DefaultLogPath = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'
if ($EvidencePath) { $script:EvidencePath = $EvidencePath }
$script:WatchedLogs = 'AppWorkload', 'AppActionProcessor', 'IntuneManagementExtension'

function New-Session {
    # Loads the logs of the last days and prepares one reader per log for live watching.
    param([string]$Path, [int]$Days)
    $s = [pscustomobject]@{ Path = $Path; Live = ($Path.TrimEnd('\') -eq $script:DefaultLogPath); Policies = @{}; PolicyHistory = @{}; Readers = @(); Entries = @{}; States = @{}; Active = @{}; NewApps = New-Object System.Collections.Generic.List[string]; Seq = 0; LastCheckin = $null; LastTime = $null; Cm = $null }
    $history = foreach ($n in $script:WatchedLogs) {
        $r = New-LogReader (Join-Path $Path "$n.log"); $s.Readers += $r
        $files = @(Get-ChildItem -LiteralPath $Path -Filter "$n-*.log" -File -ErrorAction SilentlyContinue | Where-Object { -not $s.Live -or $_.LastWriteTime -ge (Get-Date).AddDays(-$Days) } | Sort-Object LastWriteTime)
        foreach ($f in $files) { [pscustomobject]@{ Reader = $r; Text = (Read-SharedText $f.FullName) } }
        [pscustomobject]@{ Reader = $r; Text = (Read-NewText $r) }
    }
    foreach ($h in $history) { [void](Import-PolicyText $h.Text $s.Policies $s.PolicyHistory) }
    foreach ($h in $history) { Split-LogEntry $h.Text $h.Reader $s $s.Entries }
    Open-CmLog $s $Days
    if ($s.Live) { $script:BootTime = Get-BootTime } else { $s | Add-Member -NotePropertyName Source -NotePropertyValue (Get-SourceInfo $Path) }
    return $s
}

function Update-Session {
    # Reads new log text and updates the apps it belongs to. Returns the IDs of these apps.
    param($Session)
    $fresh = @{}; $before = @{}; foreach ($k in $Session.Policies.Keys) { $before[$k] = $true }
    foreach ($r in $Session.Readers) {
        $text = Read-NewText $r; if (-not $text) { continue }
        if (Import-PolicyText ($r.Carry + $text) $Session.Policies $(if ($Session.PSObject.Properties['PolicyHistory']) { $Session.PolicyHistory })) {
            foreach ($k in $Session.Policies.Keys) { if (-not $before[$k]) { $before[$k] = $true; $Session.NewApps.Add($k) } }
            foreach ($st in $Session.States.Values) { $p = $Session.Policies[$st.Id.ToLowerInvariant()]; if ($p) { $st.Policy = $p; $st.Intent = [int]$p.Intent } }
        }
        Split-LogEntry $text $r $Session $fresh
    }
    foreach ($k in $fresh.Keys) {
        $state = $Session.States[$k]
        if ($state) { foreach ($e in (Select-InOrder $fresh[$k].ToArray())) { Update-AppState $state $e } }
        else { if (-not $Session.Entries.ContainsKey($k)) { $Session.Entries[$k] = [System.Collections.Generic.List[object]]::new() }; $Session.Entries[$k].AddRange($fresh[$k]) }
    }
    foreach ($st in $Session.States.Values) { $st.LastCheckin = $Session.LastCheckin }
    return @($fresh.Keys) + @(Update-CmSession $Session)
}
function Select-Policy {
    # One word of the name is enough: shows what was found and lets the user confirm. Returns nothing when it is none of them.
    param([object[]]$Found, [bool]$Ask, [string]$Typed, [switch]$Similar)
    if (-not $Ask) { return $Found[0] }
    # A full name or an app ID needs no question.
    $t = $Typed.Trim().Trim('{', '}'); $same = @($Found | Where-Object { $_.Name -eq $t -or "$($_.Id)" -eq $t }); if ($same.Count -eq 1) { return $same[0] }
    while ($true) {
        if ($Found.Count -eq 1) {
            Write-Host ''; Write-Host "  $(if ($Similar) { 'Not found like this. Do you mean:' } else { 'Found:' }) " -ForegroundColor Cyan -NoNewline; Write-Host "$($Found[0].Name)  [$(Get-IntentText $Found[0])]" -ForegroundColor White
            if ("$(Read-Host '  Is this the app? (Enter = yes, N = no)')".Trim() -in 'n', 'no') { return }
            return $Found[0]
        }
        Write-Host ''; Write-Host "  $(if ($Similar) { "Not found like this. $($Found.Count) similar apps:" } else { "$($Found.Count) apps match:" })" -ForegroundColor Cyan
        $show = [math]::Min(20, $Found.Count)
        for ($i = 0; $i -lt $show; $i++) { Write-Host ("  {0,2}. {1}  [{2}]" -f ($i + 1), $Found[$i].Name, (Get-IntentText $Found[$i])) }
        if ($Found.Count -gt $show) { Write-Host "      ... and $($Found.Count - $show) more" -ForegroundColor DarkGray }
        $a = "$(Read-Host '  Number, or one more word of the name (Enter = 1, 0 = none of them)')".Trim(); $n = 0
        if (-not $a) { return $Found[0] }
        if ([int]::TryParse($a, [ref]$n)) { if ($n -eq 0) { return }; if ($n -ge 1 -and $n -le $show) { return $Found[$n - 1] }; Write-Host "  There is no number $n." -ForegroundColor Yellow; continue }
        $map = @{}; foreach ($f in $Found) { $map["$($f.Id)"] = $f }; $less = @(Find-App $a $map); if (-not $less.Count) { $less = @(Find-SimilarApp $a $map) }
        if ($less.Count) { $Found = $less } else { Write-Host "  None of them contains '$a'." -ForegroundColor Yellow }
    }
}

function Wait-App {
    # The app is not in the logs yet. Looks again and again, and shows every app that Intune starts to work on, because its name can be different.
    # Returns B or Q, or the key of the app.
    param($Live, [string]$Name, [string]$Back)
    $s = $Live.Session; $offer = ''
    Write-Host ''; Write-Host "  '$Name' is not in the Intune logs yet ($($s.Policies.Count) apps known)." -ForegroundColor Yellow
    Write-Wrapped 'Intune writes the name of an optional app only after you click Install in the Company Portal. This can take some minutes. The tool keeps looking and starts by itself.' '  ' '' 'Gray'
    Write-Host "  $Back  [Q] quit" -ForegroundColor DarkGray
    while ($true) {
        if ($s.Live) { Write-Host "`r  Looking... $((Get-Date).ToString('HH:mm:ss')) " -ForegroundColor Green -NoNewline }
        $k = Wait-Key $PollSeconds
        if ($k -eq 'Q') { Write-Host ''; return 'Q' }; if ($k -in 'B', 'N') { Write-Host ''; return 'B' }
        if ($k -eq 'Y' -and $offer) { Write-Host ''; return $offer }
        $keys = @(Update-LiveList $Live); $f = @(Find-App $Name $s.Policies)
        if ($f.Count) { Write-Host ''; Write-Host "  Now in the logs: $($f[0].Name)" -ForegroundColor Green; return "$($f[0].Id)" }
        foreach ($x in $keys) { $r = $Live.Rows[$x]; if ($r) { $offer = $x; Write-Host "`r  Intune works on: $($r.Name) - $($r.Status).  [Y] = this is my app" -ForegroundColor Cyan } }
    }
}

function Get-AiAnswer {
    # Copilot first if the user signed in, then a model on this device.
    param($Analysis, [switch]$NoBrowser)
    $words = Get-RedactionList $RedactWord $Analysis.State.Name; $before = ''
    if ($Ai -ne 'Local' -and (Get-CopilotSetting).On) {
        Write-Host '  Asking Copilot...' -ForegroundColor DarkGray
        $r = Invoke-CopilotAnswer $Analysis $words $CopilotPath
        if ($r.Used -or $Ai -eq 'Copilot') { return (Add-AiFileNote $r) }
        $before = "$($r.Problem) "
    }
    elseif ($Ai -eq 'Copilot') {
        if (-not $NoBrowser) { return Invoke-CopilotFallback $Analysis $words }
        return [pscustomobject]@{ Used = $false; Cloud = $true; Engine = 'Microsoft Copilot Chat'; Model = ''; Answer = ''; Problem = 'Copilot is not signed in. Click Ask AI to open Copilot Chat in the browser with the masked facts.'; Prompt = (New-AiPrompt $Analysis $words) }
    }
    Write-Host '  Looking for a local AI model (an answer can take a few minutes)...' -ForegroundColor DarkGray
    $r = Invoke-AiFallback $Analysis $AiEndpoint $AiModel $words
    if ($r.Problem) { $r.Problem = $before + $r.Problem }
    return (Add-AiFileNote $r)
}

function Invoke-AiKey {
    # Key C in the in-depth analysis: asks an AI about this error and adds the answer to the report.
    param($Analysis, [string]$ReportFile)
    $words = Get-RedactionList $RedactWord $Analysis.State.Name; $local = $false
    if ($Ai -eq 'Local' -or -not (Get-CopilotSetting).On) {
        $s = if ($AiEndpoint) { [pscustomobject]@{ Ready = $true; Text = 'set up' } } else { Get-LocalAiState }
        Write-Host ''; Write-Host '  Which AI should explain this error?' -ForegroundColor Cyan
        Write-Host "  1 = Local AI: $($s.Text). $(if ($s.Ready) { 'Your logs stay on this computer.' } else { 'The tool sets it up now, free and without sign-in.' })"
        if ($Ai -ne 'Local') { Write-Host '  2 = Copilot: sign in with a GitHub Copilot license'; Write-Host '  3 = Copilot Chat in the browser' }
        $a = "$(Read-Host '  Number (Enter = cancel)')".Trim()
        if ($a -eq '1') { if (-not $s.Ready -and -not (Connect-LocalAi)) { return }; $local = $true }
        elseif ($Ai -eq 'Local') { return }
        elseif ($a -eq '3') { Write-Wrapped (Invoke-CopilotFallback $Analysis $words).Problem '  ' '' 'Cyan'; return }
        elseif ($a -ne '2' -or -not (Connect-Copilot $CopilotPath)) { return }
    }
    Write-Host $(if ($local) { '  Asking the local AI. An answer can take a few minutes...' } else { '  Asking Copilot...' }) -ForegroundColor DarkGray
    $Analysis.Ai = Add-AiFileNote $(if ($local) { Invoke-AiFallback $Analysis $AiEndpoint $AiModel $words } else { Invoke-CopilotAnswer $Analysis $words $CopilotPath })
    Write-AiText $Analysis.Ai $Analysis
    if ($ReportFile -and $Analysis.Ai.Used) { try { [void](New-HtmlReport $Analysis $ReportFile); Write-Host "  Added to the report: $ReportFile" -ForegroundColor Green } catch { Write-Host '  The report could not be updated.' -ForegroundColor Yellow } }
}

function Invoke-Analysis {
    # Collects all evidence around the last attempt and improves the verdict with it.
    # A source that fails does not stop the rest: it is shown as "not checked" with the reason.
    # OnStep is called when the logs are read and when the articles are found, so the window can show them before the AI answers.
    param($Session, $State, $Verdict, [scriptblock]$OnStep)
    $own = Get-AppSource $State.Policy; if ($own -ne 'Intune') { Set-CmName $Session $State }
    $an = [pscustomobject]@{ State = $State; Verdict = $Verdict; Live = $Session.Live; IsAdmin = (Test-Admin); Rules = @(); ScriptRun = $null; PackageLogs = @(); Events = @(); EventsNotReadable = @(); EventsNotThere = @(); Registry = @(); Installed = @(); Coverage = @(); Related = @(); Web = $null; Ai = $null; Known = $null; Saved = ''; Changes = $null; ChangeLink = ''; Suspect = $null; Period = $null; Places = @()
        NotChecked = @(); LogPath = $Session.Path; Installer = $null; Solution = $null; Check = $null }
    $step = { param($name) if ($OnStep) { try { $an.Solution = Get-Solution $an; & $OnStep $name $an } catch { Write-ToolError "Step $name" $_ } } }
    $v = $Verdict
    $from = $v.From; if (-not $from) { $from = $State.CycleStart }
    $to = if ($v.To) { $v.To.AddMinutes(5) } elseif ($Session.Live) { Get-Date } else { $State.LastEntry }
    $attempt = if ($State.Attempts.Count) { $State.Attempts[$State.Attempts.Count - 1] } else { $null }

    $an.Period = [pscustomobject]@{ From = $(if ($from) { $from.AddMinutes(-2) } else { $null }); To = $to; EventFrom = $null; EventTo = $null }
    # Copied logs from "Download logs": the installer logs are in the folder next to the Intune logs.
    $copied = if (-not $Session.Live) { Join-Path (Split-Path $Session.Path -Parent) 'Installer logs' } else { '' }
    $more = @(if ($Session.Live) { $PackageLogPath } elseif ($copied -and (Test-Path -LiteralPath $copied)) { $copied })
    $an.Places = @(if ($own -ne 'Intune') { $Session.Cm.Folder }; $Session.Path; $more)
    $an.Rules = @(Invoke-Source $an 'Detection rules' { Test-DetectionRule $State.Policy $Session.Live } @())
    if ($an.Rules | Where-Object { $_.Type -eq 'Script' }) { $an.ScriptRun = Invoke-Source $an 'Detection script result' { Get-ScriptRun $Session.Path $State.Id $null } }
    $an.Installer = Get-InstallerType $State.Policy @() $attempt
    $an | Add-Member -NotePropertyName Requirements -NotePropertyValue @(Invoke-Source $an 'Requirement rules' { Get-RequirementCheck $State.Policy $(if ($Session.Live) { Get-DeviceFacts }) } @())
    $bad = @($an.Requirements | Where-Object { $_.Result -eq 'Not met' })
    if ($v.Status -eq 'NOT APPLICABLE' -and $bad.Count) { foreach ($x in $bad) { $v.Why.Add("Not met: $($x.Rule). This device: $($x.Device).") } }
    $temp = @(if ($Session.Live) { Get-InstallerLogPlace $an.Installer | Where-Object { $more -notcontains $_ } })
    # The install command names its own log, Windows 11 uses SystemTemp for SYSTEM, and a User install writes to the TEMP of the user.
    $named = @(Get-CommandLogPath "$($State.Policy.InstallCommandLine)")
    if ($Session.Live) {
        $exL = ConvertFrom-JsonList "$($State.Policy.InstallEx)" | Select-Object -First 1
        $temp += @(@($named | ForEach-Object { Split-Path $_ -Parent }) + @("$env:windir\SystemTemp") + @(if ($exL -and [int]$exL.RunAs -eq 0) { Get-UserTempPath }) | Where-Object { $_ -and $more -notcontains $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique)
    }
    $an | Add-Member -NotePropertyName LogSearch -NotePropertyValue ([pscustomobject]@{ Named = $named; Places = @(@($more) + @($temp) | Where-Object { $_ } | Select-Object -Unique) })
    $an.PackageLogs = @(Invoke-Source $an 'Installer logs' { Get-PackageLog $State $Session.Path $more $(if ($attempt) { $attempt.Start } elseif ($v.Status -eq 'FAILED') { $from } else { $null }) $(if ($attempt) { $to } else { $null }) -TempPath $temp } @() | Select-Object -First 6)
    $an.Installer = Get-InstallerType $State.Policy $an.PackageLogs $attempt
    Set-ScriptRuleResult $an
    if ($own -eq 'Intune') { $an.Coverage = @(Invoke-Source $an 'Overview of the Intune logs' { Get-LogCoverage $State $Session.Path $(if ($from) { $from.AddMinutes(-2) } else { $null }) $to } @()) }
    foreach ($d in (@($State.Policy.FlatDependencies) | Where-Object { $_ -and $_.ChildId -and $_.AppId -eq $State.Id })) {
        $p = $Session.Policies["$($d.ChildId)".ToLowerInvariant()]
        $an.Related += [pscustomobject]@{ Kind = $(if ([int]$d.Type -eq 0) { 'Depends on' } else { 'Replaces' }); Id = $d.ChildId; Name = $(if ($p) { $p.Name } else { 'Unknown app' }) }
        # Upgrade: the detection rule of the replaced app, tested on this device. The Action field of the relation is not decoded.
        if ([int]$d.Type -ne 0 -and $p -and $Session.Live) {
            $old = @(Invoke-Source $an "Detection rule of $($p.Name)" { Test-DetectionRule $p $true } @() | Where-Object { -not $_.Script })
            $an.Related[$an.Related.Count - 1] | Add-Member -NotePropertyName StillDetected -NotePropertyValue $(if ($old.Count) { [bool]($old | Where-Object { $_.Result -eq 'Match' }) } else { $null })
        }
    }
    # A failing dependency: show the child with its own code and time, not an old attempt or a general text of the parent.
    foreach ($r in @($an.Related | Where-Object { $_.Kind -eq 'Depends on' -and $_.Name -ne 'Unknown app' })) {
        $cs = Get-AppState $Session $r.Id; $cv = Get-Verdict $cs $(if ($Session.Live) { Get-Date } elseif ($cs.LastEntry) { $cs.LastEntry } else { Get-Date })
        $r | Add-Member -NotePropertyName Status -NotePropertyValue $cv.Status -Force; $r | Add-Member -NotePropertyName Headline -NotePropertyValue $cv.Headline -Force
        if ($cv.Status -ne 'FAILED') { continue }
        $newer = -not $v.From -or ($cv.From -and $cv.From -gt $v.From); $blocked = $State.BlockedBy -and "$($State.BlockedBy)" -ieq "$($r.Id)"
        if ($v.Stage -eq 'Dependency' -or $blocked -or ($newer -and $v.Status -ne 'SUCCESS')) {
            $v.Status = 'FAILED'; $v.Final = $true; $v.Stage = 'Dependency'; $v.Code = $cv.Code
            $v.Headline = "The dependency $($r.Name) failed: $($cv.Headline)"
            $v.Why.Insert(0, "Dependency $($r.Name) failed$(if ($cv.From) { " at $($cv.From.ToString('yyyy-MM-dd HH:mm'))" })$(if ($cv.Code) { " with $($cv.Code.Display)" }). Intune does not install this app before its dependency works.")
            $v.Fix.Insert(0, "Fix $($r.Name) first. Open it in this tool to see its own logs and steps.")
            break
        }
    }
    $by = @($State.Report.ReportingImpact.ImpactingApps | Where-Object { $_.AppId -and [int]$_.RelationshipType -eq 1 } | Select-Object -First 1)
    if ($v.Status -eq 'REPLACED' -and $by.Count) { $p = $Session.Policies["$($by[0].AppId)".ToLowerInvariant()]; $n = if ($p) { $p.Name } else { 'Unknown app' }; $v.Why.Add("The newer app: $n"); $an.Related += [pscustomobject]@{ Kind = 'Replaced by'; Id = $by[0].AppId; Name = $n } }
    if ($Session.Live) {
        $an.Registry = @(Invoke-Source $an 'Intune status in the registry' { Get-ImeRegistryState $State.Id } @())
        $tokens = Get-NameToken $State.Name; $word = $tokens | Where-Object { $_ -match '\p{L}{3,}' } | Select-Object -First 1
        $an.Installed = @(Invoke-Source $an 'Installed programs' { Get-UninstallEntry | Where-Object { $_.Name -and ((Get-TokenScore $tokens $_.Name) -ge 0.5 -or ($word -and $_.Name -match "(?i)\b$([regex]::Escape($word))\b")) } | Select-Object -First 8 } @())
        $ef = if ($from) { $from.AddMinutes(-2) } else { (Get-Date).AddHours(-24) }; if (-not $attempt -and $ef -lt (Get-Date).AddHours(-24)) { $ef = (Get-Date).AddHours(-24) }
        $et = if ($attempt -and $to) { $to } else { Get-Date }
        $r = Invoke-Source $an 'Event Viewer' { Get-RelatedEvent $State $ef $et }
        if ($r) { $an.Events = $r.Events; $an.EventsNotReadable = $r.NotReadable; if ($r.PSObject.Properties['NotThere']) { $an.EventsNotThere = $r.NotThere } }
        $an.Period.EventFrom = $ef; $an.Period.EventTo = $et
    }
    if (-not $Session.Live) {
        # A collected package (diagnostics ZIP or Download logs): events, registry and programs from its files, labelled as such.
        $root = Get-CollectedRoot $Session.Path; $ef = if ($from) { $from.AddMinutes(-2) } else { [datetime]::MinValue }; $et = if ($to) { $to } else { [datetime]::MaxValue }
        $an.Events = @(Invoke-Source $an 'Event logs of the collected package' { Get-PackageEvent $State $root $ef $et } @())
        $an.Registry = @(Invoke-Source $an 'Registry of the collected package' { Get-PackageRegistry $State.Id $root } @())
        $an.Installed = @(Invoke-Source $an 'Installed programs of the collected package' { Get-PackageProgram $State.Name $root } @())
    }
    if ($Session.Live -and $attempt -and $script:ChangePath) { $an.Changes = Invoke-Source $an 'List of changes' { Find-ChangeRecord $script:ChangePath $State.Id $attempt.Start } }
    if ($Session.Live -and $v.Status -eq 'RESTART PENDING') { $p = @(Get-PendingRestart); $v.Why.Add($(if ($p.Count) { "Windows says a restart is pending: $($p -join ', ')." } else { 'Windows shows no pending restart marker. If the device was restarted already, sync and analyse again.' })) }
    if (-not $Session.Live -and $Session.PSObject.Properties['Source']) { $v.Why.Add($(if ($Session.Source.TimeZone) { "Copied logs: all times are in the time zone of the source device ($($Session.Source.TimeZone)$(if ($Session.Source.Computer) { ", $($Session.Source.Computer)" }))." } else { 'Copied logs: the time zone of the source device is not known. Times are shown as written in the logs, and "now" is the last line of the logs.' })) }
    $an.Check = Invoke-Source $an 'Package check' { Get-PackageCheck $an }
    if ($v.Status -ne 'FAILED') { $an.Saved = Save-TestResult $an; $an.Solution = Get-Solution $an; return $an }

    foreach ($au in @($an.Events | Where-Object { $_.PSObject.Properties['Audit'] -and $_.Audit -and $_.Related } | Select-Object -First 2)) { $v.Why.Add("$($au.Log) event $($au.Id) is in audit mode: this file would be blocked when the policy is enforced. $($au.Message.Substring(0, [math]::Min(200, $au.Message.Length)))") }
    # --- better reasons than the plain exit code
    $codes = [System.Collections.Generic.List[object]]::new(); $topic = ''
    # Only blocks inside the time of an attempt count, never the 24-hour window used without an attempt.
    $blocks = if ($attempt) { @($an.Events | Where-Object { $_.Block -and $_.Related }) } else { @() }
    if ($blocks.Count) {
        $b = $blocks[$blocks.Count - 1]; $v.Headline = "$($b.Log) blocked a file of this app"; $topic = "$($b.Log) blocked"
        $v.Why.Insert(0, "$($b.Log) event $($b.Id): $($b.Message.Substring(0, [math]::Min(300, $b.Message.Length)))")
        $v.Fix.Insert(0, 'Ask the security team for an allow rule for this file (publisher rule if the file is signed), or test on a device without this policy.')
    }
    if ($v.Code -and $v.Code.Hex -in '0x87D1041C', '0x87D00324') {
        $topic = 'detection rule'
        foreach ($r in ($an.Rules | Where-Object { $_.Result -eq 'No match' })) { $v.Why.Add("Rule: $($r.Rule). On the device: $($r.Actual)."); if ($r.Hint) { $v.Fix.Insert(0, $r.Hint) } }
        if (@($an.Rules | Where-Object { $_.Type -ne 'Script' }).Count -and -not ($an.Rules | Where-Object { $_.Result -ne 'Match' })) { $v.Why.Add('The detection rule matches NOW. The installer probably finished in the background after Intune had already checked.'); $v.Fix.Insert(0, 'Let the install command wait until the real setup process has ended (for example Start-Process -Wait, or wait for the child process).') }
        foreach ($r in ($an.Rules | Where-Object { $_.Result -eq 'Not tested' -and $_.Hint })) { $v.Fix.Insert(0, $r.Hint) }
        $bit = Get-BitnessCause $State.Policy $an.Rules; if ($bit) { $v.Headline = $bit.Headline; $v.Why.Insert(0, $bit.Why); $v.Fix.Insert(0, $bit.Fix) }
        if ($an.ScriptRun) { if ($an.ScriptRun.Error) { $v.Why.Add("The detection script reported an error: $($an.ScriptRun.Error)") } elseif ($an.ScriptRun.ExitCode -eq 0 -and -not $an.ScriptRun.Output) { $v.Why.Add('The detection script ended with 0 but wrote no text. Intune needs both.'); $v.Fix.Insert(0, 'Add Write-Output "Detected" before exit 0 in the detection script.') } elseif ($an.ScriptRun.ExitCode) { $v.Why.Add("The detection script ended with exit code $($an.ScriptRun.ExitCode). Intune needs 0 and output text.") } }
        if ($an.Installed.Count) { $i = $an.Installed[0]; $v.Why.Add("Windows lists this as installed: $($i.Name) $($i.Version) ($($i.Scope), key $($i.Key)).") }
    }
    foreach ($p in ($an.PackageLogs | Where-Object { $_.InWindow })) {
        if ($p.Kind -eq 'MSI log' -and $p.Code) { $mi = Get-MsiMessageInfo $p.Code; $v.Why.Add("The MSI log $($p.Name) shows error $($p.Code)$(if ($mi.Known) { ": $($mi.Title)" })."); $codes.Add($mi)
            # The cause is better than "fatal error", and the hint to create a log is not needed any more.
            if ($mi.Known -and -not $blocks.Count) { $v.Headline = "$($mi.Title) (MSI error $($p.Code))" }
            # The same MSI message means something else with the settings of this app.
            $exA = ConvertFrom-JsonList "$($State.Policy.InstallEx)" | Select-Object -First 1
            if ("$($p.Code)" -in '1925', '1730', '1303' -and $exA -and [int]$exA.RunAs -eq 0) { $v.Why.Insert(0, "MSI error $($p.Code) with install behavior User: the user has no admin rights for a per-machine installation."); $v.Fix.Insert(0, 'Set the install behavior to System, or use a per-user MSI (ALLUSERS="" MSIINSTALLPERUSER=1) if the vendor supports it.') }
            if ("$($p.Code)" -eq '1903') { $v.Why.Insert(0, 'MSI message 1903: files are replaced at the next restart. A restart is pending, the installation is not finished.'); $v.Fix.Insert(0, 'Restart the device and analyse again.') }
            foreach ($x in @($v.Fix | Where-Object { $_ -like 'No MSI log*' })) { [void]$v.Fix.Remove($x) } }
        elseif ($p.Kind -eq 'Deployment log' -and $p.Code -and (-not $v.Code -or $p.Code -ne $v.Code.Code)) { $x = Get-ErrorInfo $p.Code; $v.Why.Add("The deployment log $($p.Name) shows exit code $($p.Code): $($x.Title)."); $codes.Add($x) }
        elseif ($p.Kind -eq 'PSADT log' -and $p.Detail) {
            $v.Why.Add("The PSAppDeployToolkit log $($p.Name): $($p.Detail)")
            $pc = if ($v.Code) { "$($v.Code.Win32)" } else { '' }
            if ($p.PSObject.Properties['Prompt'] -and $p.Prompt -and $pc -in '1618', '1602', '60012') {
                # The toolkit log tells what really happened. 1618 is then not "another installation is running".
                $v.Headline = "PSAppDeployToolkit: $(if ($p.Prompt -match 'deferred') { 'the user deferred the installation' } elseif ($p.Prompt -match 'timed out') { 'the prompt timed out' } else { 'a prompt stopped the installation' }) (exit code $pc)"
                $v.Why.Insert(0, "The toolkit log of this run: $($p.Prompt)$(if ($pc -eq '1618') { ' PSAppDeployToolkit 4 returns 1618 when a prompt times out (UI DefaultExitCode in config.psd1). Here it does not mean that another MSI was running.' })")
                $v.Fix.Insert(0, $(if ($p.Prompt -match 'Apps that had to be closed') { 'For a test, close the named apps first. For production, keep 1618 or 60012 as Retry, or use -DeployMode Silent with -CloseProcesses if the app may be closed without asking.' } else { 'Keep 1618, 1602 or 60012 as Retry in the return codes, so Intune tries again later. For a test, answer the prompt or run the toolkit silent.' }))
            }
            if ($null -ne $p.Code -and (-not $v.Code -or "$($p.Code)" -ne "$($v.Code.Code)")) { $codes.Add((Get-ErrorInfo $p.Code)) }
        }
        elseif ($p.Kind -in 'Inno Setup log', 'WiX Burn log', 'InstallShield log' -and $p.Detail) { $v.Why.Add("The $($p.Kind) $($p.Name): $($p.Detail)") }
        if ($p.Kind -eq 'MSI log' -and $p.PSObject.Properties['Detail'] -and $p.Detail) { $v.Why.Add("MSI log $($p.Name): $($p.Detail)") }
    }
    # Exit codes of Inno Setup, NSIS and InstallShield mean something else than the same numbers in Windows.
    if ($v.Code -and $an.Installer -and $an.Installer.Key -in 'Inno', 'NSIS', 'InstallShield') {
        $ic = Get-InstallerCodeInfo $an.Installer.Key $v.Code.Code
        if ($ic -and $an.Installer.Sure) {
            # The type is proven: the table of the installer is the meaning, Windows only an alternative.
            $v.Headline = "$($an.Installer.Name) exit code $($v.Code.Code): $($ic.Text.TrimEnd('.'))"
            $v.Why.Insert(0, "$($an.Installer.Name) exit code $($v.Code.Code): $($ic.Text) (type proven by a log, source: $($ic.Url))")
            $v.Why.Add("Alternative, only if the setup passed on a Windows code: $($v.Code.Title).")
            $v.Fix.Insert(0, "Look up exit code $($v.Code.Code) in the table of $($an.Installer.Name): $($ic.Url)")
        }
        elseif ($ic) { $v.Why.Insert(0, "$($an.Installer.Name) exit code $($v.Code.Code): $($ic.Text) (type guessed from the install command: $($an.Installer.Evidence). Windows reads it as: $($v.Code.Title).)") }
    }
    if ($v.Code) { $codes.Insert(0, $v.Code) }
    # Exit codes like 1 or 1603 are only the result. A code from the installer log gives better articles.
    if ($codes.Count -gt 1 -and $codes[0].Win32 -in 1, 1603, 60001) { $first = $codes[0]; $codes.RemoveAt(0); $codes.Add($first) }
    if ($v.Stage -eq 'Check' -and ($store = Get-StoreId $State.Policy)) {
        for ($i = 0; $i -lt $v.Fix.Count; $i++) { $v.Fix[$i] = $v.Fix[$i].Replace('<package id>', $store) }
        $x = Get-StoreSearch $Session.Path $store
        if ($x -and $x.Result -eq 'AppPackageNotFound') { $v.Why.Insert(0, "AgentExecutor.log: $(if ($x.Search -eq 'Ok') { 'the search in the Microsoft Store worked, but it found' } else { 'the search in the Microsoft Store found' }) $(if ($null -ne $x.Found) { $x.Found } else { 'no' }) packages with the ID $store.") }
    }
    $svc = if ($Session.Live -and $own -eq 'Intune') { Get-Service IntuneManagementExtension -ErrorAction SilentlyContinue } else { $null }
    if ($svc -and $svc.Status -ne 'Running') { $v.Why.Add('The Intune Management Extension service is not running.'); $v.Fix.Insert(0, 'Start the service IntuneManagementExtension.') }

    # Which file is it? Only names from events and logs, compared with the list of changes.
    $an.Suspect = Invoke-Source $an 'Suspected file' { Get-Suspect $an }
    $an.Known = Invoke-Source $an 'Your database' { Get-KnownIssue $an }
    & $step 'Logs'
    if (-not $NoWeb) {
        Write-Host '  Searching Microsoft, MVP and community articles...' -ForegroundColor DarkGray
        if (-not $topic -and -not $codes.Count) { $topic = "$($v.Stage) failed" }
        # Without an error code the search uses the words of the first error line, the installer type and the product. No device, user or company names.
        $text = if (-not $codes.Count) { Get-ErrorQuery $an } else { '' }
        $an.Web = Invoke-Source $an 'Article search' { Find-Article $codes.ToArray() $topic $(if ($IncludeAppName) { $State.Name } else { '' }) -Product $(if ($own -eq 'Intune') { 'Intune Win32 app' } else { 'Configuration Manager application' }) -Text $text -Installer $(if ($an.Installer.Sure) { $an.Installer.Name } else { '' }) }
    }
    if ($an.Known -and $an.Known.Issue -and $an.Known.Issue.Articles -and (-not $an.Web -or -not $an.Web.Online)) {
        # No internet: show the articles found last time.
        $old = @(ConvertFrom-JsonList $an.Known.Issue.Articles | ForEach-Object { [pscustomobject]@{ Title = $_.Title; Url = $_.Url; Source = $_.Source; Tier = $_.Tier; Excerpt = 'Saved from an earlier search.'; Date = ''; Score = 0 } })
        $an.Web = [pscustomobject]@{ Articles = $old; Online = $false; Asked = 0; NoAnswer = @(); Query = $(if ($v.Code) { $v.Code.Phrase } else { $topic }) }
    }
    & $step 'Articles'
    # A failed app always gets an AI opinion when an AI answers directly (Copilot with a sign-in, or the local AI), also when articles were found.
    # The AI gets the evidence and short article excerpts. -Ai Off asks no AI, -Ai Local only the local one.
    # Copilot Chat in the browser needs your hands, so it only opens by itself when nothing else helped.
    $noArticle = -not $an.Web -or -not $an.Web.Articles.Count
    if ($Ai -ne 'Off') { $an.Ai = Get-AiAnswer $an -NoBrowser:(-not $noArticle) }
    $an.Saved = Save-TestResult $an
    $an.Solution = Get-Solution $an
    return $an
}

function Invoke-LobAnalysis {
    # MSI line-of-business apps for the tab "Logs & solution": the evidence of Write-LobResult (registry, events, MSI log) as an analysis.
    # The tool only reads. OnStep gets Logs and Articles, like Invoke-Analysis.
    param([string]$Name, [string]$ProductCode, [scriptblock]$OnStep)
    $m = @(Invoke-Source $null 'MSI products in the registry' { @(Get-LobMsi | Where-Object { $_.ProductCode -eq $ProductCode }) } @())[0]
    $u = @(Invoke-Source $null 'Installed programs' { @(Get-UninstallEntry | Where-Object { $_.Key -eq $ProductCode }) } @())[0]
    $shown = if ($u) { $u.Name } elseif ($Name) { $Name } else { $ProductCode }
    $notChecked = @()
    $events = @(try { Get-LobEvent (Get-Date).AddDays(-$LookbackDays) | Where-Object { $_.ProductCode -eq $ProductCode } } catch { $notChecked += New-NotChecked 'Event Viewer, Device Management (Admin)' $_.Exception.GetBaseException().Message; Write-ToolError 'LOB events' $_ })
    $fail = $events | Where-Object { $_.Status -eq 'FAILED' } | Select-Object -Last 1
    $status = if ($m) { [int]$m.Status } else { 0 }; $lastErr = if ($m) { $m.LastError } else { 0 }
    $bad = $status -in 30, 60 -or $lastErr -or ($fail -and $status -ne 70)
    $word = if ($bad) { 'FAILED' } elseif ($status -eq 70) { 'SUCCESS' } elseif (-not $status -and $events.Count) { $events[$events.Count - 1].Status } else { 'IN PROGRESS' }
    $v = [pscustomobject]@{ Status = $word; Headline = ''; Why = (New-Object System.Collections.Generic.List[string]); Fix = (New-Object System.Collections.Generic.List[string]); Code = $null; Stage = 'Installer'; Final = $word -in 'SUCCESS', 'FAILED'; Tested = $word -in 'SUCCESS', 'FAILED' -and $events.Count -gt 0
        From = $(if ($events.Count) { $events[0].Time } else { $null }); To = $(if ($events.Count) { $events[$events.Count - 1].Time } else { $null }) }
    $v.Why.Add("MSI line-of-business app. Windows installs it, not the Intune Management Extension. State in the registry: $(if ($m) { $m.StatusText } else { 'not in the registry any more' }).")
    $policy = [pscustomobject]@{ Id = $ProductCode; Name = $shown; Source = 'MSI line-of-business'; InstallCommandLine = ''; SetUpFilePath = '' }
    $state = [pscustomobject]@{ Id = $ProductCode; Name = $shown; Policy = $policy; Evidence = @(); Attempts = @(); Timeline = @(); Detection = $null }
    $ev = @(foreach ($e in $events) { [pscustomobject]@{ Time = $e.Time; Log = 'Device Management (Admin)'; Id = $e.Id; Level = $(if ($e.Status -eq 'FAILED') { 'Error' } else { 'Information' }); Provider = 'DeviceManagement-Enterprise-Diagnostics-Provider'; Data = @(); Message = "$($e.Text)$(if ($e.Code) { " ($((Get-ErrorInfo $e.Code).Display))" })"; Related = $true; Block = $false } })
    $an = [pscustomobject]@{ State = $state; Verdict = $v; Live = $true; IsAdmin = (Test-Admin); Rules = @(); ScriptRun = $null; PackageLogs = @(); Events = $ev; EventsNotReadable = @(); EventsNotThere = @(); Registry = @(); Installed = @(); Coverage = @(); Related = @(); Web = $null; Ai = $null; Known = $null; Saved = ''; Changes = $null; ChangeLink = ''; Suspect = $null
        Period = [pscustomobject]@{ From = $v.From; To = $v.To; EventFrom = $v.From; EventTo = $v.To }; Places = @(); NotChecked = $notChecked; LogPath = ''; Installer = $script:InstallerInfo['MSI']; Solution = $null; Check = $null }
    $codes = [System.Collections.Generic.List[object]]::new()
    $log = if ($fail) { "$($fail.LogFile)" } else { '' }
    if ($log -and (Test-Path -LiteralPath $log)) {
        $find = Invoke-Source $an 'MSI log' { $text = Read-SharedText $log 8MB; [pscustomobject]@{ F = (Get-MsiFinding $text); Text = $text } }
        if ($find) {
            $f = $find.F; $fi = Get-Item -LiteralPath $log
            $errs = @($find.Text -split "`r?`n" | Where-Object { $_ -match '(?i)\b(error|failed|failure|exception|denied|fatal)\b|return value 3' -and $_ -notmatch '(?i)\b(0 errors?|no errors?)\b' }).Count
            $an.PackageLogs = @([pscustomobject]@{ File = $fi.FullName; Name = $fi.Name; Time = $fi.LastWriteTime; InWindow = $true; Kind = $f.Kind; Code = $f.Code; ExitCode = $f.ExitCode; Lines = $f.Lines.ToArray(); Files = @(); LineCount = ([regex]::Matches($find.Text, "`n").Count + 1); ErrorCount = $errs; Installer = $f.Installer; Detail = $f.Detail; Phase = $f.Phase; Command = ''; Action = $f.Action; CustomAction = $f.CustomAction })
            if ($f.Detail) { $v.Why.Add("MSI log: $($f.Detail)") }
            if ($f.Code) { $codes.Add((Get-MsiMessageInfo $f.Code)) }
        }
    }
    elseif ($log) { $an.NotChecked += New-NotChecked 'MSI log' "The event names $log, but the file is not there any more or not readable." }
    elseif ($bad) { $an.NotChecked += New-NotChecked 'MSI log' 'No event names an MSI log. Windows writes one for line-of-business apps only when logging is switched on.' }
    $code = if ($fail -and $fail.Code) { $fail.Code } elseif ($lastErr) { $lastErr }
    if ($code) { $codes.Add((Get-ErrorInfo $code)) }
    if ($codes.Count) { $v.Code = $codes[0]; foreach ($c in $codes) { foreach ($x in @($c.Fix)) { if ($x -and -not $v.Fix.Contains($x)) { $v.Fix.Add($x) } } } }
    $v.Headline = if ($word -eq 'FAILED') { $(if ($v.Code) { "$($v.Code.Display): $($v.Code.Title)" } else { 'The MSI installation failed' }) } elseif ($word -eq 'SUCCESS') { 'App was installed' } else { 'Windows is still working on the MSI' }
    if ($OnStep) { $an.Solution = Get-Solution $an; & $OnStep 'Logs' $an }
    if ($word -eq 'FAILED' -and -not $NoWeb -and $codes.Count) { $an.Web = Invoke-Source $an 'Article search' { Find-Article $codes.ToArray() -Installer 'Windows Installer (MSI)' } }
    if ($OnStep) { $an.Solution = Get-Solution $an; & $OnStep 'Articles' $an }
    if ($word -eq 'FAILED' -and $Ai -ne 'Off') { $an.Ai = Invoke-Source $an 'AI' { Get-AiAnswer $an -NoBrowser } }
    $an.Solution = Get-Solution $an
    return $an
}

function Write-LobResult {
    # MSI line-of-business apps: answer from registry, events and the MSI log. By product code (live list) or by name.
    param([string]$Name, [string]$ProductCode)
    $inst = @(Get-UninstallEntry); $hit = @(); $all = @(Get-LobMsi)
    $tokens = Get-NameToken $Name; if (-not $ProductCode -and -not $tokens.Count) { return $false }
    foreach ($m in $all) {
        $u = $inst | Where-Object { $_.Key -eq $m.ProductCode } | Select-Object -First 1
        if ($ProductCode) { if ($m.ProductCode -ne $ProductCode) { continue } } elseif ((Get-TokenScore $tokens "$($u.Name) $($m.File)") -lt 0.6) { continue }
        $hit += $m | Add-Member -NotePropertyName Name -NotePropertyValue $(if ($u) { $u.Name } elseif ($m.File) { $m.File } else { $m.ProductCode }) -PassThru
    }
    if ($ProductCode -and -not $hit.Count) { $hit = @([pscustomobject]@{ ProductCode = $ProductCode; Name = $(if ($Name) { $Name } else { $ProductCode }); Version = ''; Status = 0; StatusText = 'Not in the registry any more, see the events'; LastError = 0 }) }
    foreach ($m in $hit) {
        $events = @(Get-LobEvent (Get-Date).AddDays(-$LookbackDays) | Where-Object { $_.ProductCode -eq $m.ProductCode })
        $fail = $events | Where-Object { $_.Status -eq 'FAILED' } | Select-Object -Last 1
        $bad = $m.Status -in 30, 60 -or $m.LastError -or ($fail -and $m.Status -ne 70);
        # Without a registry entry (app was removed) the last event decides.
        $word = if ($bad) { 'FAILED' } elseif ($m.Status -eq 70) { 'SUCCESS' } elseif (-not $m.Status -and $events.Count) { $events[$events.Count - 1].Status } else { 'IN PROGRESS' }
        $c = $script:StatusColor[$word]; if (-not $c) { $c = 'Yellow' }
        Write-Host ''; Write-ToolName; Write-Host ('=' * 78) -ForegroundColor $c; Write-Host "  $word  -  $($m.Name) $($m.Version)" -ForegroundColor $c; Write-Host ('=' * 78) -ForegroundColor $c
        Write-Host '  MSI line-of-business app. Windows installs it, not the Intune Management Extension.'; Write-Host "  State in the registry: $($m.StatusText)"; Write-Host "  Product code: $($m.ProductCode)" -ForegroundColor DarkGray
        if ($events.Count) { Write-Host ''; Write-Host '  FROM THE EVENT VIEWER (DEVICE MANAGEMENT)' -ForegroundColor Cyan; foreach ($e in ($events | Select-Object -Last 12)) { Write-Host "  $($e.Time.ToString('MM-dd HH:mm:ss'))  event $($e.Id)  $($e.Text)$(if ($e.Code) { " ($((Get-ErrorInfo $e.Code).Display))" })" -ForegroundColor $script:StatusColor[$e.Status] } }
        if (-not $bad) { continue }
        $codes = [System.Collections.Generic.List[object]]::new()
        $log = if ($fail) { $fail.LogFile } else { '' }
        if ($log -and (Test-Path -LiteralPath $log)) {
            $f = Get-MsiFinding (Read-SharedText $log 8MB)
            if ($f.Lines.Count) { Write-Host ''; Write-Host '  FROM THE INSTALLER LOG' -ForegroundColor Cyan; Write-Host "  $log" -ForegroundColor DarkGray; foreach ($l in $f.Lines) { Write-Wrapped $l '    ' } }
            if ($f.Code) { $codes.Add((Get-MsiMessageInfo $f.Code)) }
        }
        elseif ($log) { Write-Host "  Installer log (not readable or deleted): $log" -ForegroundColor DarkGray }
        $code = if ($fail -and $fail.Code) { $fail.Code } elseif ($m.LastError) { $m.LastError }
        if ($code) { $codes.Add((Get-ErrorInfo $code)) }
        foreach ($i in $codes) { Write-Host ''; Write-Wrapped "$($i.Display): $($i.Title)" '  ' '' 'White'; if ($i.Why) { Write-Wrapped $i.Why '  ' '- ' }; foreach ($x in $i.Fix) { Write-Wrapped $x '  ' '- ' } }
        if (-not $NoWeb -and $codes.Count) { Write-Host ''; Write-Host '  ARTICLES FOR THIS ERROR' -ForegroundColor Cyan; foreach ($a in ((Find-Article $codes.ToArray()).Articles | Select-Object -First 5)) { Write-Wrapped "$($a.Title)  [$($a.Tier)]" '  ' '- ' 'White'; Write-Host "    $($a.Url)" -ForegroundColor DarkGray } }
    }
    return [bool]$hit.Count
}
function Get-WritableFolder {
    # The tool folder, or the profile of the user when the tool folder is write-protected (no admin rights).
    param([string]$Name)
    foreach ($base in $script:ToolRoot, (Join-Path $env:LOCALAPPDATA 'IntuneAppWatch')) {
        $dir = Join-Path $base $Name
        try {
            if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop) }
            $f = Join-Path $dir ".write-$PID.tmp"; [IO.File]::WriteAllText($f, ''); [IO.File]::Delete($f)
            return $dir
        } catch { Write-Verbose "No write access: $dir" }
    }
    return $env:TEMP
}

function Open-ToolDatabase {
    # Database of this computer in the tool folder. Write-protected or owned by an administrator: an own one in the profile.
    param([bool]$Fixed)
    if (-not $DatabasePath) { $script:DatabasePath = Join-Path $script:ToolRoot "Database\$env:COMPUTERNAME.db" }
    $db = Initialize-Database $script:DatabasePath $RedactWord
    if (-not $db.Ok -and -not $Fixed) { $script:DatabasePath = Join-Path $env:LOCALAPPDATA "IntuneAppWatch\Database\$env:COMPUTERNAME.db"; $db = Initialize-Database $script:DatabasePath $RedactWord }
    return $db
}

function Open-ChangeFolder {
    # Folder for the lists of changes. Returns a text when the changes cannot be noted on this device.
    $script:ChangePath = if ($NoChanges) { '' } else { Join-Path (Get-WritableFolder 'Changes') $env:COMPUTERNAME }
    if ($script:ChangePath -and -not (Test-Path -LiteralPath $script:ChangePath)) { [void](New-Item -ItemType Directory -Path $script:ChangePath -Force) }
    if ($script:ChangePath -and -not $Once) {
        # A strict App Control policy can block this part. Everything else works without it.
        try { Import-ChangeSource } catch { $script:ChangePath = ''; return "The changes of installations cannot be noted on this device: $($_.Exception.GetBaseException().Message)" }
    }
}

function Save-AppReport {
    # Writes the report of one analysis, and the list of changes next to it. Returns the path.
    param($Analysis, [string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder -Force) }
    $safe = ($Analysis.State.Name -replace '[^\w\.\-]+', '_').Trim('_'); $safe = $safe.Substring(0, [math]::Min(60, $safe.Length))
    if ($Analysis.Changes) { try { $Analysis.ChangeLink = Split-Path (Save-ChangeReport $Analysis.Changes $Folder) -Leaf } catch { Write-Verbose $_.Exception.Message } }
    $file = New-HtmlReport $Analysis (Join-Path $Folder "$safe`_$((Get-Date).ToString('yyyyMMdd-HHmmss')).html")
    [void](Set-TestReportHash $Analysis $file)
    return $file
}

function Wait-Key {
    # Waits for the next poll. Returns B, Q, N, R, F, L, C or Y when pressed.
    param([int]$Seconds)
    Set-WindowTitle; $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) {
        if ($PickFile -and (Test-Path -LiteralPath $PickFile)) { return 'B' }
        try { if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true).Key.ToString(); if ($k -eq 'Escape') { $k = 'B' }; if ($k -in 'B', 'Q', 'N', 'R', 'F', 'L', 'C', 'Y', 'T') { return $k } } } catch { Write-Verbose 'No keyboard available.' }
        Start-Sleep -Milliseconds 200
    }
    return ''
}

function Start-Watch {
    # In-depth analysis of one app. Returns B for the live list or Q to quit.
    param($Live, [string]$Name, [bool]$Ask)
    $session = $Live.Session; $back = if ($View -eq 'App') { '[B] another app' } else { '[B] back to the list' }
    $found = @(Find-App $Name $session.Policies)
    $code = if ($Name -match '^\{[0-9a-fA-F-]{36}\}$') { $Name } else { '' }
    if (-not $found.Count -and $session.Live -and (Write-LobResult $(if (-not $code) { $Name }) $code)) { if ($Once) { return 'Q' }; if ($View -ne 'App') { [void](Read-Host "`n  Enter = back to the list") }; return 'B' }
    $near = if (-not $found.Count) { @(Find-SimilarApp $Name $session.Policies) } else { @() }; $policy = $null
    if ($found.Count) { $policy = Select-Policy $found $Ask $Name; if (-not $policy) { return 'B' } }
    elseif ($Once) {
        Write-Host ''; Write-Host "  No app like '$Name' in the Intune logs of this device ($($session.Policies.Count) apps known)." -ForegroundColor Yellow
        if ($near.Count) { Write-Host '  Similar apps:'; foreach ($x in ($near | Select-Object -First 10)) { Write-Host "    $($x.Name)" } } else { Write-Wrapped 'Check the assignment, sync the device, or use a longer -LookbackDays.' }
        return 'Q'
    }
    elseif ($near.Count -and $Ask) { $policy = Select-Policy $near $true $Name -Similar }
    if (-not $policy) {
        $key = Wait-App $Live $Name $back; if ($key -in 'B', 'Q') { return $key }
        $policy = @(Find-App $key $session.Policies)[0]; if (-not $policy) { return (Start-Watch $Live $key $false) }
    }
    $state = Get-AppState $session "$($policy.Id)"; $myKey = $state.Id.ToLowerInvariant()
    foreach ($x in $state.Timeline) { $x.Shown = $false }
    Write-Host ''; Write-Host "  App:        $($state.Name)" -ForegroundColor White
    Write-Host "  App ID:     $($state.Id)" -ForegroundColor DarkGray
    Write-Host "  Assignment: $(Get-IntentText $state.Policy)" -ForegroundColor DarkGray
    if ($session.LastCheckin) { Write-Host "  Last app check-in of Intune: $($session.LastCheckin.ToString('yyyy-MM-dd HH:mm:ss'))" -ForegroundColor DarkGray }
    Write-Host ''; Write-Story $state 15
    $done = ''; $pending = ''; $first = $true; $lastResult = $null; $lastFile = ''; $noted = $false
    while ($true) {
        # Copied logs: "now" is the last line of all logs, not the last line of this app.
        $now = if ($session.Live) { Get-Date } elseif ($session.LastTime) { $session.LastTime } elseif ($state.LastEntry) { $state.LastEntry } else { Get-Date }
        $verdict = Get-Verdict $state $now
        $sig = "$($verdict.Status)|$($verdict.Stage)|$(if ($verdict.Code) { $verdict.Code.Hex })|$($state.Attempts.Count)|$($state.Detection)"
        # A fresh result waits one more round, so the installer log and the report line are complete.
        if ($sig -ne $done -and ($Once -or $first -or ($verdict.Final -and $sig -eq $pending))) {
            $an = Invoke-Analysis $session $state $verdict
            $file = $null
            if ($verdict.Final -or $Once) {
                try { $file = Save-AppReport $an $ReportPath }
                catch { $file = $null; Write-Wrapped "The report could not be saved: $($_.Exception.GetBaseException().Message)" '  ' '' 'Yellow' }
            }
            Write-Verdict $an $file; $done = $sig; $noted = [bool]$an.Changes
            if ($an.Changes) { Write-ChangeSummary $an.Changes }
            if ($verdict.Final) { $lastResult = $an; $lastFile = $file }
            if ($file -and $OpenReport) { Start-Process explorer.exe "`"$file`"" }
            if ($Once) { return 'Q' }
            Write-Host "  Watching for changes. $back  [R] analyse again  $(if ($state.Attempts.Count -and $session.Live -and -not $NoChanges) { '[L] everything the app changed  ' })$(if ($script:DbPath) { '[F] note how you fixed it  ' })$(if ($script:DbPath -and $verdict.Tested) { '[T] note on this test run  ' })$(if ($verdict.Status -eq 'FAILED') { '[C] ask AI  ' })[Q] quit" -ForegroundColor DarkGray
        }
        elseif (-not $verdict.Final -and $sig -ne $pending) { Write-Host "  -> $($verdict.Status): $($verdict.Headline)" -ForegroundColor Cyan }
        $first = $false; $pending = $sig
        $k = Wait-Key $PollSeconds
        if ($k -eq 'Q') { return 'Q' }; if ($k -in 'B', 'N') { return 'B' }; if ($k -eq 'R') { $done = ''; $first = $true }
        if ($k -eq 'L') { [void](Show-ChangeReport $Live $myKey $script:ChangePath $ReportPath) }
        if ($k -eq 'C') {
            if (-not $lastResult -or $lastResult.Verdict.Status -ne 'FAILED') { Write-Host '  There is no error to ask about.' -ForegroundColor Yellow }
            else { Invoke-AiKey $lastResult $lastFile }
        }
        if ($k -eq 'F') {
            if (-not $lastResult) { Write-Host '  There is no result yet.' -ForegroundColor Yellow }
            elseif (Set-IssueNote $lastResult (Read-Host '  How did you fix it? (one line, Enter = cancel)')) { Write-Host '  Note saved.' -ForegroundColor Green }
            else { Write-Host '  Nothing saved. There is no saved error for this app, or the note was empty.' -ForegroundColor Yellow }
        }
        if ($k -eq 'T') {
            if (-not $lastResult -or -not $lastResult.Verdict.Tested -or -not $lastResult.Verdict.From) { Write-Host '  There is no saved test run yet.' -ForegroundColor Yellow }
            else {
                $n = Read-Host '  Note on this test run (one line, Enter = none)'; $all = @(Get-TestNoteCheck)
                $pick = Read-Host "  Tick: $((0..($all.Count - 1) | ForEach-Object { "$($_ + 1) $($all[$_])" }) -join ', ') (for example 1,3)"
                $ticks = @($pick -split '[,\s]+' | Where-Object { $_ -match '^\d+$' -and [int]$_ -ge 1 -and [int]$_ -le $all.Count } | ForEach-Object { $all[[int]$_ - 1] })
                $key = "$($lastResult.State.Id)|$($lastResult.Verdict.From.ToString('yyyy-MM-dd HH:mm:ss'))"
                if (Set-TestNote $key $n -Checks $ticks) { Write-Host '  Saved with the test run.' -ForegroundColor Green } else { Write-Host '  Not saved.' -ForegroundColor Yellow }
            }
        }
        $news = @(Update-LiveList $Live); Update-Recorder $Live; Send-Notice $Live
        # The list of changes is ready about a minute after the installation. Shown as soon as it is there.
        if (-not $noted -and $lastResult -and $state.Attempts.Count -and $script:ChangePath -and $session.Live) {
            $rec = Find-ChangeRecord $script:ChangePath $myKey $state.Attempts[$state.Attempts.Count - 1].Start
            if ($rec) {
                $noted = $true; Write-ChangeSummary $rec; $lastResult.Changes = $rec
                # Now it is known if the suspected file was installed, is missing or was removed again.
                if ($lastResult.Verdict.Status -eq 'FAILED') { $lastResult.Suspect = Get-Suspect $lastResult; if ($lastResult.Suspect -and $lastResult.Suspect.Named) { Write-Suspect $lastResult.Suspect } }
                try { $lastResult.ChangeLink = Split-Path (Save-ChangeReport $rec $ReportPath) -Leaf; if ($lastFile) { [void](New-HtmlReport $lastResult $lastFile); Write-Host "  Added to the report: $lastFile" -ForegroundColor Green } } catch { Write-Verbose $_.Exception.Message }
                Write-Host "  $back  [L] report with all changes  [Q] quit" -ForegroundColor DarkGray
            }
        }
        foreach ($key in $news) { if ($key -ne $myKey -and $View -ne 'App') { $o = $Live.Rows[$key]; Write-Host "  Other app: $($o.Name) - $($o.Status): $($o.Text)" -ForegroundColor DarkYellow } }
        Write-Story $state
    }
}

function Invoke-ChangeKey {
    # L in the list: everything one app changed. By key of the list or by name.
    param($Live, [string]$Text)
    if (-not $script:ChangePath) { Write-Host '  Switched off with -NoChanges.' -ForegroundColor Yellow; return }
    $id = if ($Live.Rows[$Text]) { $Text } else { '' }; $rec = $null
    if (-not $id) { $f = @(Find-App $Text $Live.Session.Policies); if ($f.Count) { $one = Select-Policy $f $true $Text; if (-not $one) { return }; $id = "$($one.Id)".ToLowerInvariant() } }
    if (-not $id) {
        # MSI apps and setups that were started by hand are found by the name in the saved lists.
        $t = Get-NameToken $Text; $h = Get-ChangeHead $script:ChangePath | Where-Object { (Get-TokenScore $t $_.Name) -ge 0.6 } | Sort-Object Start -Descending | Select-Object -First 1
        $near = if (-not $h) { @(Find-SimilarApp $Text $Live.Session.Policies) }
        if ($h) { $rec = Read-ChangeRecord $h.File }
        elseif ($near) { $one = Select-Policy $near $true $Text -Similar; if (-not $one) { return }; $id = "$($one.Id)".ToLowerInvariant() }
        else { Write-Host "  No app like '$Text' found." -ForegroundColor Yellow; return }
    }
    [void](Show-ChangeReport $Live $id $script:ChangePath $ReportPath $rec)
}

function Invoke-OwnKey {
    # T in the list: track a setup that the user starts by hand.
    if (-not $script:ChangePath) { Write-Host '  Switched off with -NoChanges.' -ForegroundColor Yellow; return }
    $rec = Invoke-OwnSetup $script:ChangePath
    if ($rec) { [void](Show-ChangeReport $null $rec.Id $script:ChangePath $ReportPath $rec) }
}

# Dot-sourcing loads the functions only (used by the tests).
if ($MyInvocation.InvocationName -eq '.') { return }

if (-not $ReportPath) { $ReportPath = Get-WritableFolder 'Reports' }
Write-Host ''; Write-ToolName
if (-not $NoDatabase -and $View -ne 'Window') {
    $db = Open-ToolDatabase $PSBoundParameters.ContainsKey('DatabasePath')
    if (-not $db.Ok) { Write-Wrapped "The database cannot be used, results are not saved: $($db.Problem)" '  ' '' 'Yellow' }
    elseif ($db.Created) { Write-Wrapped "New database for this computer: $script:DatabasePath" '  ' '' 'Green' }
}
if ($ShowDatabase) { Write-DatabaseList $AppName; Write-Host ''; return }
if ($SelfCheck) { Write-SelfCheck (Get-SelfCheck $LogPath $script:ToolRoot -NoInternet:$NoWeb); Write-Host ''; return }
if ($View -eq 'Window') { Show-ToolWindow $PSCommandPath $PSBoundParameters $AppName; return }
if ($LogPath.TrimEnd('\') -ne $script:DefaultLogPath) { $LogPath = Resolve-LogPath $LogPath { param($t) Write-Host "  $t" -ForegroundColor DarkGray } }
if (-not (Test-Path -LiteralPath $LogPath)) { Write-Host "  Log folder not found: $LogPath" -ForegroundColor Red; Write-Host '  Is the Intune Management Extension installed on this device?'; exit 2 }
if ($LogPath.TrimEnd('\') -eq $script:DefaultLogPath -and -not (Test-Admin)) { Write-Wrapped 'Running without administrator rights. The log analysis works as usual. Only the Intune status in the registry is missing. The report names every event log that could not be read.' '  ' '' 'Yellow' }

if ($View -eq 'Ask') {
    if ($AppName -or $Once -or -not (Test-Keyboard)) { $View = 'Live' }
    else { $s = Select-View; if ($s.View -eq 'Quit') { return }; $View = $s.View; $AppName = $s.Name }
}
$second = $null; $ownPick = ''
if ($View -eq 'Both') {
    $ownPick = Join-Path $env:LOCALAPPDATA "IntuneAppWatch\pick-$PID.txt"
    $second = New-AnalysisWindow $PSCommandPath $PSBoundParameters $ownPick $AppName; $AppName = ''
}
Set-WindowTitle $(if ($View -eq 'App') { 'Intune App Watch - one app' } else { 'Intune App Watch - live list' })

$problem = Open-ChangeFolder
if ($problem) { Write-Wrapped $problem '  ' '' 'Yellow' }
# Only one window records: the live list, or the analysis window when it is alone.
if ($script:ChangePath -and -not $Once -and -not $PickFile -and $LogPath.TrimEnd('\') -eq $script:DefaultLogPath) {
    Write-Host ''; Write-Host '  Getting ready to note all changes of the next installations...' -ForegroundColor DarkGray
    if (-not (Start-Recorder $script:ChangePath)) { Write-Wrapped 'Windows does not allow to watch the drive. Changes are searched after the installation instead.' '  ' '' 'Yellow' }
}

Write-Host ''; Write-Host '  Reading logs...' -ForegroundColor DarkGray
$live = New-LiveList (New-Session $LogPath $LookbackDays) $LookbackDays
# The second window does not report the same result again.
if ($live.Session.Live -and -not $Once -and -not $PickFile) { $script:NoticeFrom = Get-Date }

if ($View -eq 'App') {
    $next = 'B'
    while ($next -ne 'Q') {
        if (-not $AppName) { $AppName = Read-AppName $live $PickFile }
        $name = $AppName.Trim(); $AppName = ''
        if ($name -in 'q', 'quit', 'exit') { break }
        elseif ($name -eq '?') { Write-DatabaseList '' }
        elseif ($name -in 'c', 'ai', 'copilot') { Show-AiMenu $CopilotPath }
        elseif ($name -in 't', 'track') { Invoke-OwnKey }
        elseif ($name -match '^l\s+(\S.*)$') { [void](Update-LiveList $live); Invoke-ChangeKey $live $Matches[1] }
        elseif ($name) { [void](Update-LiveList $live); $next = Start-Watch $live $name (-not $Once); if ($Once) { break } }
        $AppName = Receive-Pick $PickFile
    }
    Hide-Notice -Now
    return
}

$next = 'B'
if ($AppName) { $next = Start-Watch $live $AppName (-not $Once); if ($Once) { return } }
while ($next -ne 'Q') {
    $pick = Start-LiveList $live $PollSeconds -Once:$Once
    if ($second -and $pick.Kind -in 'Changes', 'Own') { $pick.Value = if ($pick.Kind -eq 'Own') { 't' } else { "l $($pick.Value)" } }
    if ($second -and $pick.Kind -in 'Win32', 'MSI', 'Name', 'Changes', 'Own') {
        # Two windows: the other window analyses the app, this list keeps running. A closed window is opened again.
        if ($second.HasExited) { $second = New-AnalysisWindow $PSCommandPath $PSBoundParameters $ownPick $pick.Value } else { Send-Pick $ownPick $pick.Value }
        $row = $live.Rows["$($pick.Value)" -replace '^l ', '']; $live.Note = "Shown in the other window: $(if ($pick.Kind -eq 'Own') { 'analyze app before packaging' } elseif ($row) { $row.Name } else { $pick.Value })"
        continue
    }
    switch ($pick.Kind) {
        'Quit' { $next = 'Q' }
        'Copilot' { Show-AiMenu $CopilotPath; [void](Read-Host "`n  Enter = back to the list") }
        'Known' { Write-DatabaseList ''; if (Test-Keyboard) { [void](Read-Host "`n  Enter = back to the list") } }
        'Changes' { Invoke-ChangeKey $live $pick.Value; [void](Read-Host "`n  Enter = back to the list") }
        'Own' { Invoke-OwnKey; [void](Read-Host "`n  Enter = back to the list") }
        'MSI' { [void](Write-LobResult $live.Rows[$pick.Value].Name $pick.Value); [void](Read-Host "`n  Enter = back to the list") }
        'Stay' { $next = 'B'; if ($pick.Note) { Write-Host "  $($pick.Note)" -ForegroundColor Yellow } }
        default { $next = Start-Watch $live $pick.Value ($pick.Kind -eq 'Name') }
    }
}
Hide-Notice -Now
if ($ownPick) { Remove-Item -LiteralPath $ownPick -Force -ErrorAction SilentlyContinue }

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCB/DY1+y/1j/UIN
# 6r0xATBWj8swfFHqWGselbq9S/v94aCCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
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
# MSIEIArjyyPrSNCekbKmoJpU03EUX21/tnf27eaS5rtHfTt0MA0GCSqGSIb3DQEB
# AQUABIIBgBTrt3z/4Ep16XdJDEj1z7YtBuL7/dN5kyYcz2jxf5XJtMPmM/cMZQ9t
# lTQq1stIDhyfdJfo2VOZbvdcwbt6C6/T0Y4ThuNgSJnHJQpaD7OkRy0d+Lbd06Xr
# EFVCXNsEh71NWUbclFHcxW93UR9v8tX6kIgbHoLl9Qq7ESRmlx+VO63ziIwTmm+N
# VpGc0HsxwcmBSE+wzc7v1eDSVJgyREgKI36E2T2bygPF2eip0xoYtrWGpWspUowJ
# qSQb0tZaAmJh/6oJBK4CgKh8w0STYBasfnK7i5cTuNEURo5t6eIQlKAfOi/b424Z
# JXSFUSEQEzFjOzdgLCu+uv9qAbA9eiPj/e7oueHabtoa0RxLLocF1OQb9Mt4DXUn
# 2PPyr2DR9mIS8EHU+Vqmxc2z3fSm0toRkX96/LZ/yXHfai3uJv5lgp1Ic9Uxer10
# zj1Znew1Y6t4XcW1ujVLnrfPr3RQooDO5tt/yLvvfycb3jOqcrg0IPDs2kvzJJQF
# oRWJGkUFfA==
# SIG # End signature block
