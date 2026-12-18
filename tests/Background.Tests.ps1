# Tests of the background recorder. All app names are made up.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
    . (Join-Path $PSScriptRoot 'Fixtures.ps1')
    function Set-Status { param([string]$State = 'Recording', [int]$MinutesAgo = 0) $f = Get-BackgroundFile; [void](New-Item -ItemType Directory (Split-Path $f) -Force); $t = (Get-Date).AddMinutes(-$MinutesAgo).ToString('yyyy-MM-dd HH:mm:ss'); [IO.File]::WriteAllText($f, "{`"Started`":`"$t`",`"Beat`":`"$t`",`"State`":`"$State`"}") }
    function Add-Record { param([string]$Folder, [string]$What, [datetime]$At = '2026-12-10 10:00:00', [string]$Id = $AppA)
        [void](New-Item -ItemType Directory $Folder -Force); Import-ChangeSource; $l = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'
        [void](Save-ChangeRecord ([pscustomobject]@{ Id = $Id; Name = 'Contoso Reader 1.0'; Kind = 'Win32'; Action = 'Install'; Start = $At; End = $At.AddMinutes(1); From = $At; To = $At.AddMinutes(2); ExitCode = $What; Context = 'System'; Limit = 60; Repair = $false; Live = $true; Complete = $true; Before = $true; Admin = $true; Programs = @(); Items = $l; File = '' }) $Folder) }
}
Describe 'Background recorder' {
    BeforeEach { $script:oldRoot = $script:ToolRoot; $script:ToolRoot = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-Item -ItemType Directory $script:ToolRoot); $script:ChangePath = Join-Path $script:ToolRoot 'mine'; [void](New-Item -ItemType Directory $script:ChangePath); $script:Background = $null; $script:SharedChangePath = ''; $script:IntuneStatus = $null }
    AfterEach { $script:ToolRoot = $script:oldRoot; $script:ChangePath = ''; $script:SharedChangePath = ''; $script:Background = $null; Stop-Recorder }

    Context 'The window and the background recorder' {
        It 'works as before when the recorder is not installed' {
            Get-BackgroundStatus | Should -BeNullOrEmpty; Open-Background | Should -BeNullOrEmpty; $script:Background | Should -BeNullOrEmpty; $script:SharedChangePath | Should -Be ''
            Mock Start-Recorder { $true }; Start-Recording 'x' | Should -BeTrue; Should -Invoke Start-Recorder -Times 1 -Exactly
        }
        It 'does not record twice when the recorder works' {
            Set-Status; [void](New-Item -ItemType Directory (Get-SharedChangeFolder) -Force); Open-Background | Should -BeNullOrEmpty; $script:Background.Active | Should -BeTrue
            Mock Start-Recorder { $true }; Mock Start-FileTrace { $true }; Start-Recording 'x' | Should -BeTrue; Should -Invoke Start-Recorder -Times 0 -Exactly; Should -Invoke Start-FileTrace -Times 1 -Exactly
        }
        It 'records by itself when the recorder is <Why>' -ForEach @(@{ Why = 'silent for 10 minutes'; S = 'Recording'; M = 10 }, @{ Why = 'still waiting for Intune'; S = 'Waiting for Intune'; M = 0 }) {
            Set-Status $S $M; [void](New-Item -ItemType Directory (Get-SharedChangeFolder) -Force); [void](Open-Background); $script:Background | Should -BeNullOrEmpty; $script:SharedChangePath | Should -Be (Get-SharedChangeFolder) -Because 'older results stay useful'
        }
        It 'takes over when the recorder stops while the window is open' {
            Set-Status; [void](New-Item -ItemType Directory (Get-SharedChangeFolder) -Force); [void](Open-Background); Set-Status 'Recording' 10; $script:BackgroundCheck = (Get-Date).AddMinutes(-2)
            Mock Start-Recorder { $script:Recorder = $null; $true }; [void](New-FakeLog (Join-Path $script:ToolRoot 'logs') @()); $l = New-LiveList (New-Session (Join-Path $script:ToolRoot 'logs') 30) 7
            Update-Recorder $l; Should -Invoke Start-Recorder -Times 1 -Exactly; $script:Background | Should -BeNullOrEmpty
        }
        It 'says it when the user may not read the results, and records by itself' {
            Set-Status; Open-Background | Should -Match 'may not read'; $script:Background | Should -BeNullOrEmpty
        }
        It 'keeps the recorder after one failed read of the status file (bug 12)' {
            Set-Status; [void](New-Item -ItemType Directory (Get-SharedChangeFolder) -Force); [void](Open-Background)
            'not json {' | Set-Content (Get-BackgroundFile); $script:BackgroundCheck = (Get-Date).AddMinutes(-2)
            Test-Background | Should -BeTrue
            for ($i = 0; $i -lt 3; $i++) { $script:BackgroundCheck = (Get-Date).AddMinutes(-2); [void](Test-Background) }
            Test-Background | Should -BeFalse -Because 'three failed reads in a row mean the recorder is gone'
        }
        It 'uses the time in UTC, so a change of the time zone does not stop the recorder (bug 12)' {
            $f = Get-BackgroundFile; [void](New-Item -ItemType Directory (Split-Path $f) -Force); $old = (Get-Date).AddHours(-3).ToString('yyyy-MM-dd HH:mm:ss')
            [IO.File]::WriteAllText($f, (ConvertTo-Json -Compress @{ Started = $old; Beat = $old; BeatUtc = [datetime]::UtcNow.ToString('o'); State = 'Recording'; Version = '2.2' }))
            (Get-BackgroundStatus).Active | Should -BeTrue
        }
        It 'writes the beat also in UTC (bug 12)' {
            $f = Join-Path $TestDrive 'st.json'; Write-BackgroundStatus $f (Get-Date) 'Recording'
            (Get-Content $f -Raw | ConvertFrom-Json).BeatUtc | Should -Not -BeNullOrEmpty
        }
        It 'survives a broken status file' { Set-Status; 'not json {' | Set-Content (Get-BackgroundFile); Get-BackgroundStatus | Should -BeNullOrEmpty; Open-Background | Should -BeNullOrEmpty }
        It 'shows the records of both folders, and the one of the recorder when both have it' {
            $script:SharedChangePath = Get-SharedChangeFolder; Add-Record $script:ChangePath 'own'; Add-Record $script:SharedChangePath 'recorder'; Add-Record $script:SharedChangePath 'later' '2026-12-11 10:00:00'; Add-Record $script:ChangePath 'older' '2026-12-09 10:00:00'
            (Get-ChangeHead $script:ChangePath $AppA).ExitCode | Should -Be @('later', 'recorder', 'older'); (Find-ChangeRecord $script:ChangePath $AppA ([datetime]'2026-12-10 10:00:00')).ExitCode | Should -Be 'recorder'
            @(Get-ChangeHead $script:SharedChangePath $AppA).Count | Should -Be 2 -Because 'the recorder itself reads only its own folder'
        }
        It 'finds the package scripts that the recorder has kept' {
            $script:SharedChangePath = Get-SharedChangeFolder; foreach ($x in "$script:ChangePath\Package scripts\${AppA}_1", "$script:SharedChangePath\Package scripts\${AppA}_2") { [void](New-Item -ItemType Directory $x -Force) }
            (Get-PackageScriptCopy $AppA).Name | Should -Be "${AppA}_2"; Get-PackageScriptCopy $AppB | Should -BeNullOrEmpty
        }
        It 'does not say "not recorded" while the recorder still works on the list' {
            $now = Get-Date; $script:Background = [pscustomobject]@{ Started = $now.AddHours(-1); Active = $true }; Mock Get-Installation { [pscustomobject]@{ Name = 'Contoso'; Action = 'Install'; Repair = $false; Start = $now.AddMinutes(-3); End = $now.AddMinutes(-2); To = $now.AddMinutes(-1) } }
            (Find-AppChange ([pscustomobject]@{ Session = [pscustomobject]@{ Live = $true } }) $AppA $script:ChangePath -NoSearch).Note | Should -Match 'ready about one minute'
        }
        It 'shows the recorder in the self-check' {
            Set-Status; $r = @(Get-SelfCheck (Join-Path $TestDrive 'no') $TestDrive -NoInternet); ($r | Where-Object Part -eq 'Recorder').State | Should -Be 'Ok'
            Set-Status 'Recording' 60; $r = @(Get-SelfCheck (Join-Path $TestDrive 'no') $TestDrive -NoInternet); ($r | Where-Object Part -eq 'Recorder').State | Should -Be 'Warn'
        }
    }

    Context 'The Intune status without administrator rights' {
        BeforeAll { $script:hk = "Software\IntuneAppWatchBg_$PID"; $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$hk\00000000-0000-0000-0000-000000000000\${AppA}_1\EnforcementStateMessage"); $k.SetValue('EnforcementStateMessage', '{"EnforcementState":5000,"ErrorCode":-2147023293}'); $k.Close() }
        AfterAll { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($hk, $false) }
        It 'reads the same from the copy of the recorder as from the registry' {
            $script:SharedChangePath = Get-SharedChangeFolder; [void](New-Item -ItemType Directory $script:SharedChangePath -Force); $want = @(Get-ImeRegistryState $AppA 'CurrentUser' $hk); $want.Count | Should -Be 1
            Save-IntuneStatus $script:SharedChangePath @($AppA, $AppB) 'CurrentUser' $hk; Save-IntuneStatus $script:SharedChangePath @($AppA, $AppB) 'CurrentUser' $hk
            $got = @(Get-ImeRegistryState $AppA 'CurrentUser' "$hk\not-there"); $got.Count | Should -Be 1; $got[0].Enforcement | Should -Be $want[0].Enforcement; $got[0].ErrorCode | Should -Be $want[0].ErrorCode; $got[0].Scope | Should -Be 'Device'; @(Get-ImeRegistryState $AppB 'CurrentUser' "$hk\not-there").Count | Should -Be 0
            Test-IntuneStatus | Should -BeTrue
        }
        It 'gives nothing without the copy' { @(Get-ImeRegistryState $AppA 'CurrentUser' "$hk\not-there" | Where-Object { $_ }).Count | Should -Be 0 }
    }

    Context 'The recorder itself' {
        It 'waits when Intune is not there yet' {
            $o = Join-Path $script:ToolRoot 'out'; $f = Join-Path $script:ToolRoot 'Recorder\status.json'; Start-BackgroundRecorder (Join-Path $TestDrive 'no-such-logs') $o $f -PollSeconds 0 -MaxRounds 2; $s = Get-BackgroundStatus $f; $s.State | Should -Be 'Waiting for Intune'; $s.Active | Should -BeFalse
        }
        It 'reports, and never runs a rule, a search or the AI' {
            foreach ($c in 'Test-DetectionRule', 'Find-Article', 'Invoke-Analysis', 'Start-Process', 'Initialize-Database') { Mock $c { throw 'must not run' } }
            Mock Start-Recorder { $script:Recorder = [pscustomobject]@{ Folder = $Folder; Started = (Get-Date); Job = $null; Done = @{}; Checked = (Get-Date); Own = @(); States = @(); Scans = @([pscustomobject]@{ Done = $false; Finished = (Get-Date) }) }; $true }; Mock Write-ToolError { }
            $logs = Join-Path $script:ToolRoot 'logs'; [void](New-FakeLog $logs ($Begin + '[Win32App] ===Step=== Execute retry 0' + '[Win32App] lpExitCode 0' + $Found)); $o = Join-Path $script:ToolRoot 'out'; $f = Join-Path $script:ToolRoot 'Recorder\status.json'
            Start-BackgroundRecorder $logs $o $f -PollSeconds 0 -MaxRounds 3; (Get-BackgroundStatus $f).Active | Should -BeTrue; Join-Path $o 'intune-status.json' | Should -Exist; $script:Recorder | Should -BeNullOrEmpty
            Should -Invoke Write-ToolError -Times 0 -Exactly; foreach ($c in 'Test-DetectionRule', 'Find-Article', 'Invoke-Analysis', 'Start-Process', 'Initialize-Database') { Should -Invoke $c -Times 0 -Exactly }
        }
        It 'starts fresh after a day, but not during an installation' {
            $script:Recorder = [pscustomobject]@{ Started = (Get-Date).AddHours(-1); Job = $null }; $l = [pscustomobject]@{ Rows = @{} }; Mock Get-Installation { $script:inst }
            $script:inst = @(); Test-RecorderIdle $l | Should -BeTrue
            $script:inst = [pscustomobject]@{ Start = (Get-Date).AddMinutes(-2); To = $null }; Test-RecorderIdle $l | Should -BeFalse
            $script:inst = @(); $script:Recorder.Job = 1; Test-RecorderIdle $l | Should -BeFalse; $script:Recorder.Job = $null
            $l.Rows['a'] = [pscustomobject]@{ Status = 'IN PROGRESS'; Time = (Get-Date) }; Test-RecorderIdle $l | Should -BeFalse; $l.Rows['a'].Time = (Get-Date).AddDays(-3); Test-RecorderIdle $l | Should -BeTrue -Because 'an old run that never ended must not block this for ever'
        }
        It 'deletes only its own old records' {
            $o = Join-Path $script:ToolRoot 'out'; $old = (Get-Date).AddDays(-100); [void](New-Item -ItemType Directory "$o\Package scripts\${AppA}_1", "$o\Package scripts\${AppB}_1", "$o\Package scripts\my notes" -Force); foreach ($n in 'a.changes', 'b.changes', 'keep.txt') { 'x' | Set-Content "$o\$n" }
            foreach ($n in 'a.changes', 'keep.txt') { (Get-Item "$o\$n").LastWriteTime = $old }; foreach ($n in "${AppA}_1", 'my notes') { (Get-Item "$o\Package scripts\$n").LastWriteTime = $old }
            Remove-OldRecord $o; (Get-ChildItem $o -File).Name | Should -Be @('b.changes', 'keep.txt'); (Get-ChildItem "$o\Package scripts").Name | Sort-Object | Should -Be (@("${AppB}_1", 'my notes') | Sort-Object)
        }
    }
}

Describe 'Files with very long paths' {
    # Windows PowerShell ended without a word when a file with more than 260 characters was renamed while the tool recorded. The check runs in its own process for that reason.
    It 'records the rename and goes on' {
        $f = Join-Path $TestDrive 'long.ps1'; $root = Join-Path $TestDrive 'deep'; [void](New-Item -ItemType Directory $root)
        @'
param([string]$Lib, [string]$Root)
. (Join-Path $Lib 'app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
Add-Type -Namespace T -Name W -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool CreateDirectoryW(string p, IntPtr a); [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool MoveFileW(string a, string b); [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool CopyFileW(string a, string b, bool c);'
Import-ChangeSource; $t = New-Object IntuneAppWatch.FileTrace @(, [string[]]@($Root)), 'zzz-nothing'
$d = '\\?\' + $Root; 1..8 | ForEach-Object { $d += '\' + ('folder-' * 6) + $_; [void][T.W]::CreateDirectoryW($d, [IntPtr]::Zero) }
$src = Join-Path $Root 'a.txt'; [IO.File]::WriteAllText($src, 'x'); $made = [T.W]::CopyFileW($src, "$d\old.dll", $false) -and [T.W]::MoveFileW("$d\old.dll", "$d\new.dll"); Start-Sleep -Seconds 3
$all = $t.Get((Get-Date).AddMinutes(-1), (Get-Date), (Get-Date), @()); "made=$made length=$($d.Length) new=$(@($all.Items | Where-Object { $_.Path -like '*\new.dll' -and $_.State -eq 'New' }).Count)"; 'still alive'
'@ | Set-Content $f -Encoding ASCII
        $out = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $f -Lib (Split-Path $PSScriptRoot) -Root $root 2>&1 | Out-String
        try { $out | Should -Match 'made=True length=[3-9]\d\d new=1'; $out | Should -Match 'still alive' }
        # Windows PowerShell 5.1 cannot delete folders over 260 characters, so Pester could not clean its test drive. cmd can with \\?\.
        finally { & cmd.exe /d /c "rd /s /q `"\\?\$root`"" 2>&1 | Out-Null }
    }
}
