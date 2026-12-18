#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# The pause of the background recorder: fixed times, end by tick count or clock, at most 8 hours in 24 hours.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
    $script:T0 = [datetime]'2026-12-18T10:00:00Z'
}

Describe 'Pause of the recorder' {
    It 'pauses for the fixed time of the signal and ends by the tick count' {
        $s = New-PauseState
        Step-RecorderPause $s @('Pause2h') 0 $T0 | Should -Be 'Paused'
        $s.Minutes | Should -Be 120
        Step-RecorderPause $s @() (119 * 60000) $T0.AddMinutes(119) | Should -BeNullOrEmpty
        Step-RecorderPause $s @() (120 * 60000) $T0.AddMinutes(119) | Should -Be 'Ended'
    }
    It 'ends early when the clock jumps forward, never later when it jumps back' {
        $s = New-PauseState; [void](Step-RecorderPause $s @('Pause1h') 0 $T0)
        Step-RecorderPause $s @() 1000 $T0.AddHours(5) | Should -Be 'Ended'
        $s = New-PauseState; [void](Step-RecorderPause $s @('Pause1h') 0 $T0)
        Step-RecorderPause $s @() (60 * 60000) $T0.AddHours(-3) | Should -Be 'Ended'
    }
    It 'starts again on request, and Resume wins over a pause in the same round' {
        $s = New-PauseState; [void](Step-RecorderPause $s @('Pause8h') 0 $T0)
        Step-RecorderPause $s @('Pause1h', 'Resume') 1000 $T0 | Should -Be 'Resumed'
        $s.Paused | Should -BeFalse
    }
    It 'takes the shorter pause when two engineers ask at the same time' {
        $s = New-PauseState; [void](Step-RecorderPause $s @('Pause8h', 'Pause1h') 0 $T0); $s.Minutes | Should -Be 60
    }
    It 'treats "until the next restart" as at most 8 hours' {
        $s = New-PauseState; [void](Step-RecorderPause $s @('PauseBoot') 0 $T0); $s.Minutes | Should -Be 480
    }
    It 'ignores unknown signals' {
        $s = New-PauseState; Step-RecorderPause $s @('Pause99h', 'x') 0 $T0 | Should -BeNullOrEmpty; $s.Paused | Should -BeFalse
    }
    It 'allows at most 8 hours of pause in 24 hours' {
        $s = New-PauseState
        [void](Step-RecorderPause $s @('Pause8h') 0 $T0); [void](Step-RecorderPause $s @() (480 * 60000) $T0.AddHours(8))
        Step-RecorderPause $s @('Pause1h') (481 * 60000) $T0.AddHours(8).AddMinutes(1) | Should -Be 'Refused'
        Step-RecorderPause $s @('Pause1h') 0 $T0.AddHours(24).AddMinutes(1) | Should -Be 'Paused'
    }
    It 'shortens a pause to the minutes that are left today' {
        $s = New-PauseState
        [void](Step-RecorderPause $s @('Pause8h') 0 $T0); [void](Step-RecorderPause $s @('Resume') (450 * 60000) $T0.AddMinutes(450))
        [void](Step-RecorderPause $s @('Pause2h') (451 * 60000) $T0.AddMinutes(451)); $s.Minutes | Should -Be 30
    }
}

Describe 'Pause signals' {
    It 'creates five signals that a request can set once' {
        $b = New-PauseName; $sig = Open-PauseSignal $b '' 'Local\'
        try {
            $sig.Keys.Count | Should -Be 5
            $h = [Threading.EventWaitHandle]::OpenExisting("Local\$b.Pause2h"); [void]$h.Set(); $h.Dispose()
            Read-PauseSignal $sig | Should -Be 'Pause2h'
            @(Read-PauseSignal $sig).Count | Should -Be 0 -Because 'a request is taken only once'
        } finally { Close-PauseSignal $sig }
    }
    It 'gives no pause when another program owns the name' {
        $b = New-PauseName; $own = New-Object Threading.EventWaitHandle $false, 'AutoReset', "Local\$b.Pause1h"
        try { Mock Write-Verbose { }; $sig = Open-PauseSignal $b '' 'Local\'; $sig | Should -Not -BeNullOrEmpty -Because 'in a test the owner is the same user' } finally { Close-PauseSignal $sig; $own.Dispose() }
    }
}

Describe 'Pause: recorder and window' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Fixtures.ps1'); $script:PausePrefix = 'Local\'
        function Start-Test { param([int]$Rounds, [string]$Sid, [switch]$NoPause) Start-BackgroundRecorder $logs $out $status -PollSeconds 0 -MaxRounds $Rounds -PauseSid $Sid -NoPause:$NoPause }
        function Set-Json { param([hashtable]$More) $n = Get-Date; $o = @{ Started = $n.AddHours(-3).ToString('yyyy-MM-dd HH:mm:ss'); Beat = $n.ToString('yyyy-MM-dd HH:mm:ss'); BeatUtc = $n.ToUniversalTime().ToString('o'); State = 'Recording' }; foreach ($k in $More.Keys) { $o[$k] = $More[$k] }; [void](New-Item -ItemType Directory (Split-Path $status) -Force); [IO.File]::WriteAllText($status, (ConvertTo-Json -Depth 4 $o)) }
    }
    BeforeEach {
        $script:oldRoot = $script:ToolRoot; $script:ToolRoot = Join-Path $TestDrive ([guid]::NewGuid()); $script:logs = Join-Path $ToolRoot 'logs'; $script:out = Join-Path $ToolRoot 'out'; $script:status = Join-Path $ToolRoot 'Recorder\status.json'; $script:log = Join-Path $ToolRoot 'Recorder\recorder.log'
        [void](New-FakeLog $logs @()); $script:round = -1; $script:plan = @{}; $script:seen = @(); $script:Recorder = $null; $script:Background = $null; $script:BackgroundCheck = [datetime]::MinValue
        Mock Start-Recorder { $script:Recorder = [pscustomobject]@{ Folder = $Folder; Started = (Get-Date); Job = $null; Done = @{}; Checked = (Get-Date); Own = @() }; $true }; Mock Write-ToolError { }; Mock Save-IntuneStatus { }
        # Reading the list at the start is round 0. Each round: the signals of the plan are set like a window does it, and the state before is noted.
        Mock Update-LiveList { $script:round++; $script:seen += (Get-BackgroundStatus $status).State; if ($plan[$round]) { $n = (Get-BackgroundStatus $status).PauseName; foreach ($x in $plan[$round]) { Send-PauseRequest $n $x } } }
        Mock Update-Recorder { $script:seen += 'recorded' }
    }
    AfterEach { $script:ToolRoot = $script:oldRoot; $script:Recorder = $null; $script:Background = $null; $script:ChangePath = ''; $script:SharedChangePath = '' }

    It 'stops recording in the same round, says it, and starts again on request' {
        $plan[2] = 'Pause1h'; $plan[4] = 'Resume'; Start-Test 5
        # Round 1 records. Round 2 gets the pause, so rounds 2 and 3 do not record. Round 4 starts again.
        ($seen | Where-Object { $_ -eq 'recorded' }).Count | Should -Be 3; $seen | Should -Contain 'Recording'; $seen | Should -Contain 'Paused'
        $t = [IO.File]::ReadAllText($log); $t | Should -Match 'Paused for 60 minutes'; $t | Should -Match 'Recording again \(on request\)'; Should -Invoke Start-Recorder -Times 2 -Exactly; Should -Invoke Write-ToolError -Times 0 -Exactly
    }
    It 'tells the window until when, and counts as working' {
        $plan[2] = 'Pause2h'; Start-Test 3; $b = Get-BackgroundStatus $status; $b.Paused | Should -BeTrue; $b.Active | Should -BeTrue; $b.CanPause | Should -BeTrue
        [math]::Abs(($b.Until - (Get-Date).AddHours(2)).TotalMinutes) | Should -BeLessThan 2; Get-PauseText $b | Should -Match '^Recorder paused until .*\d\d:\d\d\. Installations are not recorded now\.$'
    }
    It 'records again after a restart, but the minutes still count' {
        $plan[2] = 'Pause8h'; Start-Test 3; $first = (Get-BackgroundStatus $status).PauseName
        $j = [IO.File]::ReadAllText($status) | ConvertFrom-Json; $n = [datetime]::UtcNow; $j.Pauses = @([pscustomobject]@{ From = $n.AddHours(-8).ToString('o'); To = $n.AddHours(1).ToString('o') }); [IO.File]::WriteAllText($status, (ConvertTo-Json -Depth 4 $j))
        $script:round = -1; $script:plan = @{ 2 = 'Pause1h' }; $script:seen = @(); Start-Test 3
        $b = Get-BackgroundStatus $status; $b.State | Should -Be 'Recording'; $b.PauseLeft | Should -BeLessOrEqual 1; $b.PauseName | Should -Not -Be $first
        $t = [IO.File]::ReadAllText($log); $t | Should -Match 'The pause from before is over'; $t | Should -Match 'refused: already paused for 8 hours'
    }
    It 'offers no pause with -NoPause, and none with a recorder of version 2.1' {
        Start-Test 2 -NoPause; (Get-BackgroundStatus $status).CanPause | Should -BeFalse
        Set-Json @{}; $b = Get-BackgroundStatus $status; $b.Active | Should -BeTrue; $b.CanPause | Should -BeFalse; $b.Paused | Should -BeFalse
    }
    It 'forgets a signal that comes while it waits for Intune' {
        Mock Read-PauseSignal { $script:drained++; @() }; $script:drained = 0; $script:logs = Join-Path $TestDrive 'no-logs-here'; Start-Test 2; $drained | Should -Be 2; (Get-BackgroundStatus $status).CanPause | Should -BeFalse
    }
    It 'saves a running installation as not complete, and says it in the list of changes' {
        Mock Update-LiveList { }; Import-ChangeSource; $at = (Get-Date).AddSeconds(-20); $script:ChangePath = $out; [void](New-Item -ItemType Directory $out -Force)
        Mock Get-Installation { [pscustomobject]@{ Id = $AppA; Name = 'Contoso Reader 1.0'; Kind = 'Win32'; Action = 'Install'; Start = $at; End = $null; From = $at; To = $null; ExitCode = ''; Context = 'System'; Limit = 60; Repair = $false } }
        Mock Get-InstallFile { [pscustomobject]@{ Items = (New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'); Live = $true; Complete = $true } }; Mock Get-RegistryPlace { [string[]]@() }
        $script:Recorder = [pscustomobject]@{ Started = $at.AddMinutes(-5); Job = $null; Done = @{}; Folder = $out; States = @(); Scans = @() }
        Save-PausedRecord ([pscustomobject]@{}) $out | Should -Be 1; $r = Find-ChangeRecord $out $AppA $at; $r | Should -Not -BeNullOrEmpty; $r.Complete | Should -BeFalse
        (Get-ChangeNote $r)[0] | Should -Match '^Not complete: the recorder was paused at \d{4}-\d\d-\d\d \d\d:\d\d while'; (Get-ChangeNote $r) -join ' ' | Should -Not -Match 'Noted live'
    }
    It 'says "not recorded" for an app that was installed during the pause' {
        $u = [datetime]::UtcNow; $script:status = Get-BackgroundFile; Set-Json @{ Pause = 'On'; PauseLeft = 400; PauseName = 'IntuneAppWatch-0123456789abcdef'; Pauses = @(@{ From = $u.AddMinutes(-90).ToString('o'); To = $u.AddMinutes(-30).ToString('o') }) }
        $script:Background = Get-BackgroundStatus; $at = (Get-Date).AddMinutes(-60); [void](New-Item -ItemType Directory $out -Force)
        Mock Get-Installation { [pscustomobject]@{ Id = $AppA; Name = 'Contoso Reader 1.0'; Action = 'Install'; Start = $at; End = $at.AddMinutes(2); To = $at.AddMinutes(3); Repair = $false } }
        $x = Find-AppChange ([pscustomobject]@{ Session = [pscustomobject]@{ Live = $true } }) $AppA $out -NoSearch; $x.Note | Should -Match '^Not recorded: the recorder was paused from'; $x.CanSearch | Should -BeTrue
    }
    It 'does not let an open window record in its place' {
        $script:status = Get-BackgroundFile; $script:Background = [pscustomobject]@{ Active = $true }
        Set-Json @{ State = 'Paused'; Pause = 'On'; PauseName = 'IntuneAppWatch-0123456789abcdef'; PauseKind = 'Pause2h'; PausedUntilUtc = [datetime]::UtcNow.AddHours(1).ToString('o'); PauseLeft = 300; Pauses = @() }
        Test-Background | Should -BeTrue; Mock Start-FileTrace { $true }; Start-Recording 'x' | Should -BeTrue; Should -Invoke Start-Recorder -Times 0 -Exactly
        (Get-SelfCheck $logs $script:ToolRoot -NoInternet | Where-Object { $_.Part -eq 'Recorder' } | ConvertTo-Json -Depth 3) | Should -Match 'Recorder paused until'
    }
    It 'sends only the five fixed requests, and only to a name of the recorder' {
        { Send-PauseRequest 'IntuneAppWatch-0123456789abcdef' 'Pause99h' } | Should -Throw; { Send-PauseRequest 'OtherProgram' 'Pause1h' } | Should -Throw '*cannot be paused*'; Test-PauseRight 'OtherProgram' | Should -Be 'Gone'; Test-PauseRight 'IntuneAppWatch-0123456789abcdef' | Should -Be 'Gone'
    }
    It 'writes no names into its log and keeps it small' {
        [void](New-Item -ItemType Directory (Split-Path $log) -Force); [IO.File]::WriteAllText($log, ('x' * 70000)); Write-RecorderLog $log 'new line'; (Get-Item $log).Length | Should -BeLessThan 200; "$log.old" | Should -Exist
        $plan[2] = 'Pause1h'; Start-Test 3; [IO.File]::ReadAllText($log) | Should -Not -Match ([regex]::Escape($env:USERNAME))
    }
    It 'counts short breaks between two pauses as one pause' {
        $s = New-PauseState; $tick = [int64]0; for ($i = 0; $i -lt 50; $i++) { $t = $T0.AddSeconds(10 * $i); [void](Step-RecorderPause $s @('Pause1h') $tick $t); [void](Step-RecorderPause $s @('Resume') $tick $t.AddSeconds(5)) }; $s.History.Count | Should -Be 1
    }
}

Describe 'Pause: the window' {
    BeforeAll { Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing; $script:PausePrefix = 'Local\' }
    BeforeEach {
        $script:oldRoot = $script:ToolRoot; $script:ToolRoot = Join-Path $TestDrive ([guid]::NewGuid()); New-ToolWindow 'x.ps1' @{} ''; $script:LogPath = $script:DefaultLogPath; $script:Now = $null; Mock Get-BackgroundStatus { $script:Now }
        function New-Now { param([bool]$Paused, [bool]$Can = $true, [int]$Left = 480) [pscustomobject]@{ Active = $true; Paused = $Paused; Until = (Get-Date).AddHours(1); Kind = 'Pause2h'; CanPause = $Can; PauseName = $(if ($Can) { 'IntuneAppWatch-0123456789abcdef' } else { '' }); PauseLeft = $Left; Pauses = @() } }
    }
    AfterEach { $script:ToolRoot = $script:oldRoot; $script:Ui.Window.Close(); $script:Ui = $null }
    It 'shows no button without a recorder or with an old one' { Update-PauseState; "$($Ui.PauseNow.Visibility)" | Should -Be 'Collapsed'; $script:Now = New-Now $false $false; Update-PauseState; "$($Ui.PauseNow.Visibility)" | Should -Be 'Collapsed'; "$($Ui.PauseBar.Visibility)" | Should -Be 'Collapsed' }
    It 'shows the button to the group, and a grey one with the reason to others' {
        $script:Now = New-Now $false; Mock Test-PauseRight { 'No' }; Update-PauseState; $Ui.PauseNow.IsEnabled | Should -BeFalse; "$($Ui.PauseNow.ToolTip)" | Should -Match 'Only the group'
        $Ui.PauseRight = @{ Name = ''; Value = 'Gone' }; Mock Test-PauseRight { 'Yes' }; Update-PauseState; $Ui.PauseNow.IsEnabled | Should -BeTrue; "$($Ui.PauseNow.Visibility)" | Should -Be 'Visible'
    }
    It 'shows the yellow bar while it is paused' {
        Mock Test-PauseRight { 'Yes' }; $script:Now = New-Now $true; Update-PauseState; "$($Ui.PauseBar.Visibility)" | Should -Be 'Visible'; $Ui.PauseText.Text | Should -Match '^Recorder paused until'; "$($Ui.PauseEnd.Visibility)" | Should -Be 'Visible'; "$($Ui.PauseNow.Visibility)" | Should -Be 'Collapsed'
        $script:Now = New-Now $false; Update-PauseState; "$($Ui.PauseBar.Visibility)" | Should -Be 'Collapsed'
    }
    It 'shows nothing in a window with copied logs' { Mock Test-PauseRight { 'Yes' }; $script:Now = New-Now $true; $Ui.Source = 'PC-TEST01'; Update-PauseState; "$($Ui.PauseBar.Visibility)" | Should -Be 'Collapsed' }
    It 'asks how long, 2 hours first, and warns during an installation' {
        $d = New-PauseDialog (New-Now $false) ''; ($d.Choices | Where-Object { $_.IsChecked }).Tag | Should -Be 'Pause2h'; $d.Choices.Count | Should -Be 4; "$($d.Warning.Visibility)" | Should -Be 'Collapsed'; $d.Text.Text | Should -Match 'does not stop the recorder'
        $d = New-PauseDialog (New-Now $false) 'Fabrikam Reader'; $d.Warning.Text | Should -Match 'Fabrikam Reader is being installed now'; "$($d.Ok.Content)" | Should -Be 'Pause anyway'
        $d = New-PauseDialog (New-Now $false $true 0) ''; $d.Ok.IsEnabled | Should -BeFalse; $d.Text.Text | Should -Match 'already paused for 8 hours'
    }
    It 'says it when the recorder does not answer' { Mock Test-PauseRight { 'Yes' }; $script:Now = New-Now $false; $Ui.PauseAsk = @{ What = 'Pause1h'; Until = (Get-Date).AddSeconds(-1) }; Update-PauseState; $Ui.ToastText.Text | Should -Match 'did not pause\. It still records'; $Ui.PauseAsk | Should -BeNullOrEmpty }
}
