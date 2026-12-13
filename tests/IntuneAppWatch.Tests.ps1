#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Run: Invoke-Pester .\tests     (Pester 5 or newer)

BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off
    . (Join-Path $PSScriptRoot 'Fixtures.ps1')
    # The tests never touch the Copilot settings of the user.
    function Get-CopilotFolder { Join-Path $TestDrive 'copilot-profile' }
    function Get-LocalAiFile { Join-Path $TestDrive 'ai-profile\localai.json' }
    $script:ToolLogFile = Join-Path $TestDrive 'tool-errors.log'
    function Get-Result {
        # Full path of a copied log folder: load, replay, verdict.
        param([string]$Folder, [string]$Name = 'contoso', [datetime]$Now = '2026-12-10 12:00:00')
        $s = New-Session $Folder 30; $p = @(Find-App $Name $s.Policies)[0]
        $state = Get-AppState $s $p.Id
        [pscustomobject]@{ Session = $s; State = $state; Verdict = (Get-Verdict $state $Now) }
    }
    function Get-Scenario { param([string[]]$Steps, $Policies) $d = Join-Path $TestDrive ([guid]::NewGuid()); if ($Policies) { [void](New-FakeLog $d $Steps $Policies) } else { [void](New-FakeLog $d $Steps) }; Get-Result $d }
}

Describe 'Error codes' {
    It 'understands <In>' -ForEach @(
        @{ In = '1603'; Hex = '0x00000643'; W = 1603; Title = 'Fatal error*' }
        @{ In = '0x80070643'; Hex = '0x80070643'; W = 1603; Title = 'Fatal error*' }
        @{ In = '-2147023293'; Hex = '0x80070643'; W = 1603; Title = 'Fatal error*' }
        @{ In = '-2016345060'; Hex = '0x87D1041C'; W = $null; Title = 'Installed, but not detected' }
        @{ In = '60008'; Hex = '0x0000EA68'; W = 60008; Title = 'PSADT*' }
        @{ In = '0x8A150011'; Hex = '0x8A150011'; W = $null; Title = 'WinGet: *hash*' }
    ) { $r = Get-ErrorInfo $In; $r.Hex | Should -Be $Hex; $r.Win32 | Should -Be $W; $r.Title | Should -BeLike $Title }
    It 'says honestly when a code is unknown' { $r = Get-ErrorInfo 48213; $r.Known | Should -BeFalse; $r.Why | Should -Match 'installer itself' }
    It 'ignores text that is not a code' { Get-ErrorInfo 'abc' | Should -BeNullOrEmpty }
}

Describe 'Name on every screen' {
    It 'is in the live header at every width, and the line still fits' -ForEach @(@{ W = 60 }, @{ W = 80 }, @{ W = 120 }, @{ W = 220 }) {
        $l = [pscustomobject]@{ Session = [pscustomobject]@{ Live = $true }; Tick = 1 }; $h = @(Get-LiveHead $l $W); $x = -join $h.T
        $x | Should -Match 'Intune App Watch by Jaishree'; $x | Should -Match 'WATCHING all apps'; $x | Should -Match '\d\d:\d\d:\d\d$'; $x.Length | Should -BeLessOrEqual ([math]::Max(70, [math]::Min(170, $W - 1)))
    }
    It 'is at the beginning of the window title, also after another program changed it' { $old = $TitleText; Set-WindowTitle 'Intune App Watch - one app'; $script:TitleText | Should -Be 'Jaishree - Intune App Watch - one app'; Set-WindowTitle; $script:TitleText | Should -Be 'Jaishree - Intune App Watch - one app'; $script:TitleText = $old }
    It 'stays at the top of every report' { $h = Get-ReportHead 'x'; $h | Should -Match '\.by\{position:sticky;top:0'; $h | Should -Match '<div class="by">Intune App Watch by <b>Jaishree</b></div>' }
}

Describe 'Windows notifications' {
    BeforeAll {
        function New-Told {
            # A live list with the result of these steps.
            param([string[]]$Steps) $d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $d $Steps); $script:LastDir = $d; New-LiveList (New-Session $d 30) 30 }
        $early = [datetime]'2026-12-10 09:00:00'
    }
    It 'reports a failure once, after it was the same in two rounds' {
        $l = New-Told (@($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed)
        @(Get-Notice $l $early).Count | Should -Be 0; $n = @(Get-Notice $l $early); $n.Count | Should -Be 1; $n[0].Title | Should -Be 'Failed: Contoso Reader 1.0'; $n[0].Text | Should -Match '1603'
        @(Get-Notice $l $early).Count | Should -Be 0
    }
    It 'reports a success' { $l = New-Told (@($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found); [void](Get-Notice $l $early); @(Get-Notice $l $early)[0].Title | Should -Be 'Installed: Contoso Reader 1.0' }
    It 'says nothing about results from before the start' { $l = New-Told (@($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed); [void](Get-Notice $l (Get-Date)); @(Get-Notice $l (Get-Date)).Count | Should -Be 0 }
    It 'says nothing while the installer runs, or when Intune only checked the app' {
        $l = New-Told (@($Begin) + $Run); 1..3 | ForEach-Object { @(Get-Notice $l $early).Count | Should -Be 0 }
        $l = New-Told ('[Win32App][V3Processor] Processing subgraph with app ids: {A}', $Found); 1..3 | ForEach-Object { @(Get-Notice $l $early).Count | Should -Be 0 }
    }
    It 'can be switched off and on' {
        $old = $env:LOCALAPPDATA; $env:LOCALAPPDATA = Join-Path $TestDrive 'notice'
        try { Test-NoticeOn | Should -BeTrue; Set-NoticeOn $false; Test-NoticeOn | Should -BeFalse; Set-NoticeOn $true; Test-NoticeOn | Should -BeTrue; $NoNotice = $true; Test-NoticeOn | Should -BeFalse } finally { $env:LOCALAPPDATA = $old }
    }
    It 'draws its icon' { $i = New-ToolIcon 32; $i.Width | Should -Be 32 }
}

Describe 'Feedback by e-mail' {
    It 'writes a mail to Jaishree without names of the computer or user' {
        $m = Get-FeedbackMail 'Idea' '  A dark & light mode?  '; $m.To | Should -Be 'jaishree-singh@hcl.com'; $m.Subject | Should -Be 'Intune App Watch feedback: Idea'; $m.Body | Should -Match '^A dark & light mode\?'
        $m.Body | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME)); $m.Body | Should -Not -Match ([regex]::Escape($env:USERNAME))
    }
    It 'cannot be changed by the text' {
        $l = ConvertTo-MailLink (Get-FeedbackMail 'Problem' "x&cc=a@b.example?bcc=c@d.example`" & calc `n second"); ($l -split '[?&]').Count | Should -Be 3; $l | Should -Match '^mailto:jaishree-singh@hcl\.com\?subject=[^&"\s]+&body=[^&"\s]+$'; $l | Should -Match '%0D%0A'
    }
    It 'stays short enough for Windows and keeps the last line' {
        $l = ConvertTo-MailLink (Get-FeedbackMail 'Problem' (([string][char]0x00E4) * 1500)); $l.Length | Should -BeLessOrEqual 1950; [uri]::UnescapeDataString($l) | Should -Match 'Intune App Watch \d'
    }
}

Describe 'Apps of Configuration Manager' {
    BeforeAll {
        $script:Dt = '44444444-dddd-4ddd-8ddd-444444444444'; $script:Ref = "ScopeId_55555555-EEEE-4EEE-8EEE-555555555555/DeploymentType_$Dt"
        function Get-CmStart { param($Action = 'Install', $Content = 'C:\WINDOWS\ccmcache\1', $Name = 'Contoso Launcher', $Command = 'setup.exe /s') "+++ Starting $Action enforcement for App DT `"$Name`" ApplicationDeliveryType - $Ref, Revision - 3, ContentPath - $Content, Execution Context - System"; "    App enforcement environment: `r`n`tContext: Machine`r`n`tCommand line: $Command`r`n`tAllow user interaction: No`r`n`tUI mode: 1`r`n`tContent path: $Content`r`n`tWorking directory: " }
        $script:CmWait = '    Waiting for process 4711 to finish.  Timeout = 120 minutes.'; $script:CmYes = "+++ Discovered application [AppDT Id: $Ref, Revision: 3]"; $script:CmNo = "+++ Application not discovered. [AppDT Id: $Ref, Revision: 3]"
        $script:CmOk = @('    Process 4711 terminated with exitcode: 0', '    Looking for exit code 0 in exit codes table...', '    Matched exit code 0 to a Success entry in exit codes table.')
        $script:CmEnd = "++++++ App enforcement completed (21 seconds) for App DT `"Contoso Launcher`" [$Ref], Revision: 3, User SID: ] ++++++"
        function Get-CmResult { param([string[]]$Steps) $d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $d $Steps -File 'AppEnforce.log' -NoPolicy); $s = New-Session $d 30; $st = Get-AppState $s $Dt; [pscustomobject]@{ Folder = $d; Session = $s; State = $st; Verdict = (Get-Verdict $st ([datetime]'2026-12-10 10:05:00')) } }
    }
    It 'shows an installation' {
        $r = Get-CmResult ((Get-CmStart) + $CmNo + $CmWait + '+30' + $CmOk + $CmYes + $CmEnd); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Be 'App was installed'; $r.Verdict.Tested | Should -BeTrue
        $l = New-LiveList $r.Session 7; $l.Rows[$Dt].Name | Should -Be 'Contoso Launcher'; $l.Rows[$Dt].Seen | Should -Contain 'SCCM'; @(Get-Installation $l $Dt).Count | Should -Be 1
        @(Find-App 'launcher' $r.Session.Policies).Count | Should -Be 1; (Get-LiveDetail $l $Dt).Meta | Should -Match '^Configuration Manager'
    }
    It 'says that a repair is not an installation, with the command' {
        $r = Get-CmResult ((Get-CmStart 'Repair' '' -Command 'launcher.exe') + $CmYes + $CmWait + $CmOk + $CmYes + $CmEnd); $r.Verdict.Headline | Should -Be 'App was repaired'; $w = $r.Verdict.Why -join ' '
        $w | Should -Match 'not a new installation.*launcher\.exe.*Nothing was downloaded'; $w | Should -Not -Match 'Intune'
    }
    It 'an unknown exit code is a failure, also when the app was there before' {
        $r = Get-CmResult ((Get-CmStart 'Repair') + $CmYes + $CmWait + '    Process 4711 terminated with exitcode: 1603' + '!    Unmatched exit code (1603) is considered an execution failure.' + $CmEnd)
        $r.Verdict.Status | Should -Be 'FAILED'; $r.Verdict.Code.Win32 | Should -Be 1603; $r.Verdict.Why -join ' ' | Should -Match 'Configuration Manager treats it as failed'
    }
    It 'success without detection is a failure with the code of Configuration Manager' { $r = Get-CmResult ((Get-CmStart) + $CmNo + $CmWait + $CmOk + $CmNo + $CmEnd); $r.Verdict.Status | Should -Be 'FAILED'; $r.Verdict.Code.Hex | Should -Be '0x87D00324' }
    It 'shows an uninstallation' { $r = Get-CmResult ((Get-CmStart 'Uninstall') + $CmYes + $CmWait + $CmOk + $CmNo + $CmEnd); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Be 'App was removed' }
    It 'knows a restart code' { $r = Get-CmResult ((Get-CmStart) + $CmNo + $CmWait + '    Process 4711 terminated with exitcode: 3010' + '    Matched exit code 3010 to a PendingSoftReboot entry in exit codes table.' + $CmYes + $CmEnd); $r.Verdict.Headline | Should -Be 'App was installed, restart needed' }
    It 'an app that is already there is not counted as an installation' { $r = Get-CmResult ((Get-CmStart) + $CmYes + $CmEnd); $r.State.Attempts.Count | Should -Be 0; $r.Verdict.Headline | Should -Match 'did not need to run' }
    It 'follows an installation live, and after a restart of the client in another thread' {
        $r = Get-CmResult ((Get-CmStart) + $CmNo + $CmWait); $r.Verdict.Status | Should -Be 'IN PROGRESS'; $r.Verdict.Stage | Should -Be 'Installer'; $l = New-LiveList $r.Session 7
        $x = New-Object Text.StringBuilder; foreach ($m in @('    Reconnecting to - Process Id: 4711, MaxRunTime: 7200000', $CmWait) + $CmOk + $CmYes + $CmEnd) { [void]$x.Append("<![LOG[$m]LOG]!><time=`"10:03:00.000-330`" date=`"12-10-2026`" component=`"AppEnforce`" context=`"`" type=`"1`" thread=`"99`" file=`"a.cpp:1`">`r`n") }
        [IO.File]::AppendAllText("$($r.Folder)\AppEnforce.log", $x.ToString()); Update-LiveList $l | Should -Contain $Dt; $l.Rows[$Dt].Status | Should -Be 'SUCCESS'; $r.State.Attempts[0].Runs.Count | Should -Be 1
    }
    It 'takes the name of the application, as in the Company Portal' {
        $r = Get-CmResult ((Get-CmStart) + $CmNo + $CmWait); $r.Session.Live = $true; $script:Dts = @{ 'Contoso Launcher Pack 2.0' = 'x/DeploymentType_99999999-dddd-4ddd-8ddd-444444444444'; 'Contoso Launcher 2.0.0' = $Ref }
        Mock Get-CmApp { foreach ($k in $Dts.Keys) { New-Object Microsoft.Management.Infrastructure.CimInstance 'Fake' | Add-Member -NotePropertyName Name -NotePropertyValue $k -PassThru } }
        Mock Get-CimInstance { [pscustomobject]@{ AppDTs = @([pscustomobject]@{ Id = $Dts[$InputObject.Name] }) } }; Set-CmName $r.Session $r.State; $r.State.Name | Should -Be 'Contoso Launcher 2.0.0'
    }
    It 'never keeps a password of an install command' {
        $r = Get-CmResult ((Get-CmStart -Command 'setup.exe -PSK abc123== /password:geheim /s') + $CmNo + $CmWait + $CmOk + $CmYes + $CmEnd); $an = Invoke-Analysis $r.Session $r.State $r.Verdict
        $f = (Save-LogFolder $r.Session 'x' $an '' @() "$($r.Folder)\out").Path; $all = (Get-ChildItem $f -Recurse -File | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"
        $all | Should -Match 'SECRET'; $all | Should -Not -Match 'abc123|geheim'; $all | Should -Match 'LOGS AND SOLUTION' -Because 'the tab Logs & solution also works for Configuration Manager apps'
        $sol = Get-Solution $an; $sol.Logs.Name | Should -Contain 'AppEnforce.log'; "$(Get-SolutionText $sol)" | Should -Not -Match 'abc123|geheim'; Get-Content "$f\Information.txt" -Raw | Should -Match 'Installed by: +Configuration Manager'; Test-Path "$f\Configuration Manager logs\AppEnforce.log" | Should -BeTrue
    }
}

Describe 'Download logs' {
    BeforeAll {
        $script:base = Join-Path $TestDrive 'bundle'; $logs = "$base\logs"; [void](New-FakeLog $logs (@($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed))
        Set-Content "$logs\Contoso_Reader_1.0_Install.log" 'error: something failed'; Set-Content "$logs\Northwind_Viewer_Install.log" 'another app'
        $r = Get-Result $logs; $script:ses = $r.Session; $script:an = Invoke-Analysis $r.Session $r.State $r.Verdict
        $hold = [IO.File]::Open("$logs\AppWorkload.log", 'Open', 'ReadWrite', 'ReadWrite')
        try { $script:res = Save-LogFolder $ses 'Contoso Reader: 1.0 / "x"' $an '' @("$logs\gone.log") "$base\desk" } finally { $hold.Dispose() }
    }
    It 'puts everything in one new folder' {
        Split-Path $res.Path | Should -Be "$base\desk"; Split-Path $res.Path -Leaf | Should -Match '^Contoso_Reader_1\.0_x_logs_\d{8}-\d{6}$'
        Get-Content "$($res.Path)\Report.html" -Raw | Should -Match 'Contoso Reader 1\.0'; Get-Content "$($res.Path)\Information.txt" -Raw | Should -Match '(?s)Jaishree.*FAILED.*Not included'
    }
    It 'copies a log that Intune is writing to, byte by byte' { (Get-FileHash "$($res.Path)\Intune logs\AppWorkload.log").Hash | Should -Be (Get-FileHash "$base\logs\AppWorkload.log").Hash }
    It 'takes the installer logs of this app only' { (Get-ChildItem "$($res.Path)\Installer logs").Name | Should -Be 'Contoso_Reader_1.0_Install.log' }
    It 'says what is missing' { $res.Missing.Count | Should -Be 1; $res.Missing[0] | Should -Match '^gone\.log' }
    It 'does not read this computer for logs of another device' { Test-Path "$($res.Path)\Installed programs.csv" | Should -BeFalse; Test-Path "$($res.Path)\Event logs" | Should -BeFalse }
    It 'keeps paths short enough for Windows Explorer' {
        $deep = Join-Path $base ('d' * 60); $f = Join-Path $base "$('n' * 120).log"; Set-Content -LiteralPath $f 'a'; Copy-LogFile $f $deep | Should -BeNullOrEmpty; Copy-LogFile $f $deep | Should -BeNullOrEmpty
        $all = @(Get-ChildItem -LiteralPath $deep); $all.Count | Should -Be 2; ($all | ForEach-Object { $_.FullName.Length } | Measure-Object -Maximum).Maximum | Should -BeLessThan 260
    }
    It 'saves event logs that the Event Viewer can open' {
        $miss = @(Export-EventFile "$base\ev" 1); $miss | Should -Not -Contain 'Event log Application'; { Get-WinEvent -ListLog Application -ErrorAction Stop } | Should -Not -Throw; (Get-Item "$base\ev\Application.evtx").Length | Should -BeGreaterThan 1000
    }
    It 'writes no formulas into the lists' { Export-TextList @([pscustomobject]@{ Name = '=1+1'; N = -5 }) "$base\l.csv"; $x = Import-Csv "$base\l.csv" -UseCulture; $x.Name | Should -Be "'=1+1"; $x.N | Should -Be '-5' }
    It 'uses the reports folder when the desktop is write-protected' { Mock Get-WritableFolder { Join-Path $TestDrive 'other' }; Set-Content "$base\file" 'x'; Split-Path (New-LogFolder 'App' "$base\file") | Should -Be (Join-Path $TestDrive 'other') }
}

Describe 'Graphical window' {
    It 'gives the title bar the right colour' { ConvertTo-TitleColour ([pscustomobject]@{ R = [byte]0x18; G = [byte]0x19; B = [byte]0x1B }) | Should -Be 0x1B1918 }
    It 'shows the best hint first' {
        $s = [pscustomobject]@{ Named = $true; Line = 'x.dll is missing'; Certainty = 'high'; Source = 'Event'; Quote = 'q'; Checks = @('c'); Hints = @(); Others = @(); Fix = @('do it') }
        $v = [pscustomobject]@{ Status = 'FAILED'; Final = $true; Why = @('because'); Fix = @('first', 'second') }
        $a = [pscustomobject]@{ Suspect = $s; Verdict = $v; Known = $null; Saved = ''; Ai = $null; PackageLogs = @(); Web = [pscustomobject]@{ Online = $true; Articles = @([pscustomobject]@{ Title = 'T'; Url = 'https://learn.microsoft.com/x'; Tier = 'Microsoft'; Source = 'Learn' }, [pscustomobject]@{ Title = 'Bad'; Url = 'file:///c:/x.exe'; Tier = 'x'; Source = 'y' }) } }
        $b = @(Get-ResultBlock $a); $b.Title | Should -Be 'Suspected file', 'Why', 'What to do', 'Logs & solution' -Because 'articles and the AI moved to the tab Logs & solution'; $b[2].Lines.Mark | Should -Be '1', '2'
        $b[3].Lines[0].Text | Should -Match '^2 articles fit, AI: not asked'
        (New-Line 'T' -Url 'https://learn.microsoft.com/x').HasUrl | Should -BeTrue; (New-Line 'Bad' -Url 'file:///c:/x.exe').HasUrl | Should -BeFalse -Because 'only https links can be clicked'
        $s.Named = $false; @(Get-ResultBlock $a).Title | Should -Be 'Why', 'What to do', 'Suspected file', 'Logs & solution'
    }
    It 'uses short words in the list' {
        Get-StatusWord 'SUCCESS' 'App was installed' | Should -Be 'Installed'; Get-StatusWord 'SUCCESS' 'App was installed, restart needed' | Should -Be 'Installed, restart needed'; Get-StatusWord 'SUCCESS' 'App was removed' | Should -Be 'Removed'
        Get-StatusWord 'SUCCESS' 'App is installed, the installer did not need to run' | Should -Be 'Already installed'; Get-StatusWord 'FAILED' '1603: Fatal error' | Should -Be 'Failed: 1603: Fatal error'
    }
    It 'turns the console result of an MSI app into blocks' {
        $out = @(& { Write-Host ('=' * 78); Write-Host '  FAILED  -  Contoso'; Write-Host ('=' * 78); Write-Host '  State in the registry: failed'; Write-Host ''; Write-Host '  ARTICLES FOR THIS ERROR'; Write-Host '  - A title that is'; Write-Host '    wrapped'; Write-Host '    https://learn.microsoft.com/y' } 6>&1)
        $b = @(ConvertFrom-ConsoleText $out); $b.Title | Should -Be 'Result', 'Articles for this error'; $b[0].Lines[0].Text | Should -Be 'State in the registry: failed'
        $b[1].Lines.Count | Should -Be 1; $b[1].Lines[0].Text | Should -Be 'A title that is wrapped'; $b[1].Lines[0].Url | Should -Be 'https://learn.microsoft.com/y'
    }
    It 'works from the start to the result, with the name always visible' {
        if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { Set-ItResult -Skipped -Because 'a window needs an STA thread'; return }
        $d = Join-Path $TestDrive 'window'; $old = $env:LOCALAPPDATA; $env:LOCALAPPDATA = "$d\profile"; [void](New-FakeLog "$d\logs" (@($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed))
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing
        $opt = @{ LogPath = "$d\logs"; LookbackDays = 30; PollSeconds = 2; Ai = 'Off'; NoWeb = $true; DatabasePath = "$d\t.db"; ReportPath = "$d\rep"; LogFolder = "$d\desk"; NoChanges = $true }
        # The same type as $PSBoundParameters of the real start.
        $real = New-Object 'Collections.Generic.Dictionary[string,object]'; foreach ($k in $opt.Keys) { $real[$k] = $opt[$k] }
        New-ToolWindow (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') $real ''; $u = $script:Ui; $win = $u.Window
        $win.WindowStartupLocation = 'Manual'; $win.Left = -6000; $win.ShowInTaskbar = $false; $win.ShowActivated = $false
        $wait = { param($until) $end = (Get-Date).AddSeconds(60); while ((Get-Date) -lt $end) { $win.Dispatcher.Invoke([action] {}, [Windows.Threading.DispatcherPriority]::Background); if (& $until) { return $true }; Start-Sleep -Milliseconds 20 }; return $false }
        try {
            $win.Show(); Start-ToolWindow
            & $wait { $u.Loaded } | Should -BeTrue; $u.Table.DefaultView.Count | Should -Be 1; $u.Table.DefaultView[0]['Sub'] | Should -Match '^Failed: 1603'
            $u.Find.Text = 'fabrikm'; & $wait { $u.Table.DefaultView.Count -eq 1 -and $u.Table.DefaultView[0]['Name'] -eq 'Fabrikam Tool 2.0' } | Should -BeTrue -Because 'a typing error still finds the app'
            $u.Find.Text = 'zzzz'; & $wait { $u.None.Text -like 'No app like*' } | Should -BeTrue
            $u.Find.Text = ''; & $wait { $u.Table.DefaultView.Count -eq 1 -and $u.Table.DefaultView[0]['Name'] -eq 'Contoso Reader 1.0' } | Should -BeTrue
            $u.Apps.SelectedIndex = 0; & $wait { $u.Results[$AppA] } | Should -BeTrue; & $wait { $u.Body.ItemsSource } | Should -BeTrue
            $u.Status.Text | Should -Be 'Failed'; $u.AppName.Text | Should -Be 'Contoso Reader 1.0'; @($u.Body.ItemsSource).Title | Should -Contain 'What to do'; $u.Logs.Visibility | Should -Be 'Visible'
            Mock Open-Outside { $script:Opened = $Target }; $u.Logs.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))); $u.Logs.IsEnabled | Should -BeFalse -Because 'a second click must not start it twice'
            & $wait { $u.Logs.IsEnabled } | Should -BeTrue; $script:Opened | Should -BeLike "$d\desk\Contoso_Reader_1.0_logs_*"; Test-Path "$script:Opened\Report.html" | Should -BeTrue; Test-Path "$script:Opened\Intune logs\AppWorkload.log" | Should -BeTrue; Get-Content -LiteralPath "$script:Opened\Logs and solution.txt" -Raw | Should -Match 'LOGS AND SOLUTION'
            $u.TabStory.IsChecked = $true; @($u.Body.ItemsSource)[0].Lines[0].Text | Should -Match '1603'
            $u.TabCommands.Content | Should -Be 'Commands'; $u.Tabs.Children.IndexOf($u.TabCommands) | Should -Be ($u.Tabs.Children.IndexOf($u.TabChanges) + 1) -Because 'the new tab is right of Changes'
            $u.TabSolution.Content | Should -Be 'Logs & solution'; $u.Tabs.Children.IndexOf($u.TabSolution) | Should -Be ($u.Tabs.Children.IndexOf($u.TabCommands) + 1) -Because 'the tab is right of Commands'
            $u.TabSolution.IsChecked = $true; & $wait { @($u.Body.ItemsSource).Title -contains 'Logs analysed' } | Should -BeTrue
            @($u.Body.ItemsSource).Title | Should -Contain 'Solution'; $u.SolutionBar.Visibility | Should -Be 'Visible'; $u.Sent.Visibility | Should -Be 'Visible'; $u.Worked.Visibility | Should -Be 'Visible'
            Send-Job 'SelfCheck' ''; & $wait { $u.AppName.Text -eq 'Self-check' } | Should -BeTrue; @($u.Body.ItemsSource)[0].Lines.Count | Should -Be 8
            Send-Job 'Overview' ''; & $wait { $u.AppName.Text -eq 'Device overview' } | Should -BeTrue; $u.PageBar.Visibility | Should -Be 'Visible'; $u.Tabs.Visibility | Should -Be 'Collapsed'
            Show-App $AppA; & $wait { $u.Detail } | Should -BeTrue
            Show-FeedbackPage; $u.FeedbackBar.Visibility | Should -Be 'Visible'; $u.AppName.Text | Should -Be 'Feedback'; $u.Headline.Text | Should -Match 'jaishree-singh@hcl\.com'; $u.Tabs.Visibility | Should -Be 'Collapsed'
            Mock Send-Feedback { $script:SentKind = $Kind; $true }; Submit-Feedback; Should -Invoke Send-Feedback -Times 0 -Exactly; $u.FeedbackText.Text = 'Nice'; $u.KindPraise.IsChecked = $true; Submit-Feedback; Should -Invoke Send-Feedback -Times 1 -Exactly; $script:SentKind | Should -Be 'Praise'
            Show-App $AppA; $u.FeedbackBar.Visibility | Should -Be 'Collapsed'; $u.Tabs.Visibility | Should -Be 'Visible'
            foreach ($look in 'Light', 'Dark', 'Contrast') { Set-WindowLook $look; $win.Resources['Ink'] | Should -Not -BeNullOrEmpty }
            $u.Author.Text | Should -Be 'Jaishree'; $u.Author.Parent.IsVisible | Should -BeTrue; $win.Title | Should -Match '^Jaishree'
            $u.Problems.Count | Should -Be 0 -Because ($u.Problems -join '; ')
        } finally { $win.Close(); Stop-ToolWindow; $env:LOCALAPPDATA = $old }
        @($u.Workers | Where-Object { -not $_.Handle.IsCompleted }).Count | Should -Be 0 -Because 'both workers stop with the window'
    }
}

Describe 'Finding the app' {
    BeforeAll { $d = Join-Path $TestDrive 'find'; [void](New-FakeLog $d @()); $script:pol = (New-Session $d 30).Policies }
    It 'finds by part of the name, in any case' { (Find-App 'READER' $pol).Id | Should -Be $AppA }
    It 'finds by words in any order' { (Find-App '2.0 fabrikam' $pol).Id | Should -Be $AppB }
    It 'finds by app ID' { (Find-App $AppB $pol).Name | Should -Be 'Fabrikam Tool 2.0' }
    It 'returns nothing for an unknown name' { @(Find-App 'Northwind' $pol).Count | Should -Be 0; @(Find-SimilarApp 'Northwind' $pol).Count | Should -Be 0 }
    Context 'One word and a confirmation' {
        BeforeAll {
            $script:many = @{}; $n = 0
            foreach ($x in 'Contoso 7-Zip 26.1 x64', 'Contoso Visual Studio Code 1.148', 'Contoso Launcher Frontend 2.0.0.15', 'Contoso Launcher Backend 2.0', 'Fabrikam Reader') { $n++; $id = "0000000$n-0000-4000-8000-000000000000"; $many[$id] = [pscustomobject]@{ Id = $id; Name = $x; Intent = 1 } }
            function Use-Answer { param([string[]]$Text) $script:ans = New-Object System.Collections.Queue; foreach ($a in $Text) { $ans.Enqueue($a) } }
        }
        BeforeEach { $script:asked = 0; Mock Read-Host { $script:asked++; if ($ans.Count) { $ans.Dequeue() } else { throw 'asked too often' } } }
        It 'finds a similar name: <T>' -ForEach @(@{ T = '7zip'; R = '*7-Zip*' }, @{ T = 'vsc'; R = '*Visual*' }, @{ T = 'Frontand'; R = '*Frontend*' }, @{ T = 'fabrikan'; R = 'Fabrikam*' }, @{ T = 'Fabrikam Viewer'; R = 'Fabrikam*' }) { @(Find-App $T $many).Count | Should -Be 0; @(Find-SimilarApp $T $many)[0].Name | Should -BeLike $R }
        It 'does not call everything similar: <T>' -ForEach @(@{ T = 'xy' }, @{ T = '---' }, @{ T = 'Northwind Traders' }, @{ T = 'app version' }) { @(Find-SimilarApp $T $many).Count | Should -Be 0 }
        It 'asks for one match, and takes a no' { $f = @(Find-App 'frontend' $many); Use-Answer ''; (Select-Policy $f $true 'frontend').Name | Should -BeLike '*Frontend*'; Use-Answer 'n'; Select-Policy $f $true 'frontend' | Should -BeNullOrEmpty; $asked | Should -Be 2 }
        It 'does not ask for a full name or an ID' { $f = @(Find-App 'fabrikam reader' $many); (Select-Policy $f $true 'fabrikam READER').Name | Should -Be 'Fabrikam Reader'; $id = "$($f[0].Id)"; (Select-Policy @(Find-App "{$id}" $many) $true "{$id}").Id | Should -Be $id; $asked | Should -Be 0 }
        It 'takes a number, one more word, or none of them' {
            $f = @(Find-App 'launcher' $many); $f.Count | Should -Be 2; Use-Answer '2'; (Select-Policy $f $true 'launcher').Name | Should -BeLike '*Frontend*'
            Use-Answer 'front', ''; (Select-Policy $f $true 'launcher').Name | Should -BeLike '*Frontend*'; Use-Answer '9', 'zzz', '0'; Select-Policy $f $true 'launcher' | Should -BeNullOrEmpty
        }
    }
    Context 'An app that is not in the logs yet' {
        BeforeAll { $d = Join-Path $TestDrive 'late'; [void](New-FakeLog $d @()); $script:lv = New-LiveList (New-Session $d 30) 30; $PollSeconds = 1 }
        It 'starts by itself when Intune writes the name' { $s = $lv.Session; $script:t = 0; Mock Wait-Key { '' }; Mock Update-LiveList { $script:t++; if ($t -eq 2) { $s.Policies['late'] = [pscustomobject]@{ Id = 'late'; Name = 'Wingtip Launcher 3'; Intent = 1 } } }; Wait-App $lv 'wingtip' '' | Should -Be 'late'; $t | Should -Be 2; $s.Policies.Remove('late') }
        It 'offers an app with another name, and takes it only with Y' {
            $script:keyQ = New-Object System.Collections.Queue; foreach ($x in 'Y', '', 'Y') { $keyQ.Enqueue($x) }; $script:t = 0; Mock Wait-Key { $keyQ.Dequeue() }
            $lv.Rows['other'] = [pscustomobject]@{ Key = 'other'; Name = 'ALF 2'; Status = 'IN PROGRESS'; Kind = 'Win32' }; Mock Update-LiveList { $script:t++; if ($t -eq 2) { 'other' } }
            Wait-App $lv 'wingtip' '' | Should -Be 'other'; $keyQ.Count | Should -Be 0; $lv.Rows.Remove('other')
        }
        It 'can be left' { Mock Update-LiveList { }; Mock Wait-Key { 'B' }; Wait-App $lv 'wingtip' '' | Should -Be 'B'; Mock Wait-Key { 'Q' }; Wait-App $lv 'wingtip' '' | Should -Be 'Q' }
    }
}

Describe 'Verdicts' {
    It 'success with a detection line after the install' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 0' + $Found); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Be 'App was installed' }
    It 'success when only the install step is confirmed' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 0' + '[Win32App][ExecutionActionHandler] Handler completed with action status: Success.'); $r.Verdict.Status | Should -Be 'SUCCESS' }
    It 'success with restart (3010)' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 3010' + $Found); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Match 'restart' }
    It 'app was already there, so the package was not tested' { $r = Get-Scenario @($Begin[0], $Found); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Match 'did not need to run'; "$($r.Verdict.Fix)" | Should -Match 'not a real test' }
    It 'fails with 1603' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed); $r.Verdict.Status | Should -Be 'FAILED'; $r.Verdict.Code.Win32 | Should -Be 1603 }
    It 'explains an exit code that is not in the return code list' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 1' + '[Win32App] Admin did NOT set mapping for lpExitCode: 1 of app: {A}' + $Failed); $r.Verdict.Status | Should -Be 'FAILED'; "$($r.Verdict.Why)" | Should -Match 'not in the return code list' }
    It 'waits while Intune retries 1618' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 1618' + '[Win32App] lpExitCode is defined as Retry'); $r.Verdict.Status | Should -Be 'IN PROGRESS'; $r.Verdict.Code.Win32 | Should -Be 1618 }
    It 'fails when all 1618 retries are used' {
        $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 1618' + '+300' + '[Win32App] ===Step=== Execute retry 1' + '[Win32App] lpExitCode 1618' + '[Win32App] App with id: {A} could not be installed after 4 attempts.' + $Failed)
        $r.Verdict.Status | Should -Be 'FAILED'; "$($r.Verdict.Why)" | Should -Match 'started the installer 2 times'
    }
    It 'installed but not detected' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 0' + $NotFound + $Failed); $r.Verdict.Status | Should -Be 'FAILED'; $r.Verdict.Stage | Should -Be 'Detection'; $r.Verdict.Code.Hex | Should -Be '0x87D1041C' }
    It 'unzip failure before the installer started' { $r = Get-Scenario ($Begin + $Run[0] + '[Win32App] Downloading app content' + '![Win32App] Failed to unzip content, error 0x87D30067' + $Failed); $r.Verdict.Status | Should -Be 'FAILED'; $r.Verdict.Stage | Should -Be 'Download'; $r.Verdict.Code.Hex | Should -Be '0x87D30067' }
    It 'shows the download progress' { $r = Get-Scenario ($Begin + $Run[0] + '[Win32App] Downloading app {A} bytes 52428800/104857600'); $r.Verdict.Status | Should -Be 'IN PROGRESS'; $r.Verdict.Headline | Should -Match '50%' }
    It 'requirements not met' { $r = Get-Scenario ($Begin[0..1] + '[Win32App][ApplicabilityActionHandler] Applicability check for policy with id: {A} resulted in action status: Success and applicability state: MinimumOSVersionNotMet.'); $r.Verdict.Status | Should -Be 'NOT APPLICABLE' }
    It 'a check that did not work is not "requirements not met"' {
        $r = Get-Scenario ($Begin[0], '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Failed and detection state: NotComputed.', '[Win32App][ApplicabilityActionHandler] Applicability check for policy with id: {A} resulted in action status: Failed and applicability state: NotComputed.')
        $r.Verdict.Status | Should -Be 'FAILED'; $r.Verdict.Stage | Should -Be 'Check'; $r.Verdict.Headline | Should -Be 'Intune could not check the app'; $r.Verdict.Tested | Should -BeFalse; "$($r.Verdict.Why)" | Should -Match 'never started'
        ($r.State.Timeline.Text -join ' ') | Should -Not -Match 'NOT met|not found'
    }
    It 'names the error of a Store app that is not in the Store' {
        $p = New-FakePolicy -Intent 1; $p.InstallerData = '{"PackageIdentifier":"9CONTOSO0001","SourceName":"msstore"}'; $d = Join-Path $TestDrive 'store'
        $no = "[Win32App][WinGetApp][WinGetApp{0}Executor] Completed {1} for app with id: {A}.`r`nWinGet operation result:`r`nInstaller Error code =  (0x0)`r`nExtended error code = -2016215017 (0x87d30017)`r`nAction status: Failed`r`n{2} state: NotComputed`r`nError code: -2016215017"
        [void](New-FakeLog $d @($Begin[0], $no.Replace('{0}', 'Detection').Replace('{1}', 'detection').Replace('{2}', 'Detection'), $no.Replace('{0}', 'Applicability').Replace('{1}', 'applicability check').Replace('{2}', 'Applicability')) @($p))
        [void](New-FakeLog $d @('ExecutorLog AgentExecutor gets invoked', 'Search result status: Ok (0x0).', 'Found 0 app packages.', "Completed Detection for app with id: 0 and package id: 9CONTOSO0001.`r`nResult: AppPackageNotFound", 'ExecutorLog AgentExecutor gets invoked', 'Found 1 app packages.', "Completed Detection for app with id: 0 and package id: 9CONTOSO0002.`r`nResult: Ok") -File 'AgentExecutor.log' -NoPolicy)
        $r = Get-Result $d 'contoso' '2026-12-10 10:05:00'; $r.Verdict.Code.Hex | Should -Be '0x87D30017'; $r.Verdict.Headline | Should -Be 'Intune could not check the app: Package not found in the Microsoft Store'
        ($r.State.Timeline.Text -join ' ') | Should -Match 'could not check if the app is installed \(error 0x87D30017\)'
        $an = Invoke-Analysis $r.Session $r.State $r.Verdict; $an.Verdict.Why[0] | Should -Match 'worked, but it found 0 packages with the ID 9CONTOSO0001'; "$($an.Verdict.Fix)" | Should -Match 'winget search --id 9CONTOSO0001'; $an.Suspect | Should -BeNullOrEmpty
        $x = Get-StoreSearch $d '9CONTOSO0002'; $x.Result | Should -Be 'Ok'; $x.Found | Should -Be 1; Get-StoreSearch $d '9CONTOSO' | Should -BeNullOrEmpty
    }
    It 'shows a failed check once in the list and tells it once, not at every check' {
        $d = Join-Path $TestDrive 'checkfail'; $bad = $Begin[0], '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Failed and detection state: NotComputed.', '[Win32App][ApplicabilityActionHandler] Applicability check for policy with id: {A} resulted in action status: Failed and applicability state: NotComputed.'
        [void](New-FakeLog $d ($bad + '+3600' + $bad)); $l = New-LiveList (New-Session $d 30) 7; $l.Rows.Count | Should -Be 1; $l.Rows[$AppA].Status | Should -Be 'FAILED'; $l.Rows[$AppA].Time | Should -Be ([datetime]'2026-12-10 10:00:03')
        $since = [datetime]'2026-12-10 09:00'; @(Get-Notice $l $since).Count | Should -Be 0; @(Get-Notice $l $since).Title | Should -Be 'Failed: Contoso Reader 1.0'
        [void](New-FakeLog $d $bad -Start '2026-12-10 13:00:00' -NoPolicy); [void](Update-LiveList $l); @(Get-Notice $l $since).Count | Should -Be 0; @(Get-Notice $l $since).Count | Should -Be 0; $l.Rows[$AppA].Time | Should -Be ([datetime]'2026-12-10 10:00:03')
        [void](New-FakeLog $d @($Begin[0], $Found, $Begin[2]) -Start '2026-12-10 14:00:00' -NoPolicy); [void](Update-LiveList $l); $l.Rows[$AppA].Status | Should -Be 'SUCCESS'; $l.Session.States[$AppA].CheckFailed | Should -BeNullOrEmpty
        (New-LiveList (New-Session $d 30) 7).Rows.Count | Should -Be 0 -Because 'a check that worked again is no result'
    }
    It 'says "before the uninstallation" for an uninstall assignment' { ((Get-Scenario $Begin @((New-FakePolicy -Intent 4))).State.Timeline.Text -join ' ') | Should -Match 'not found before the uninstallation' }
    It 'held back by the 24 hour rule' { $r = Get-Scenario ($Begin + '[Win32App][GRSManager] App with id: {A} is not expired. | Hash = abc | GRSTimeUTC = 12/10/2026 2:27:23 AM' + '[Win32App][ActionProcessor] App with id: {A} to install is in GRS. The app will not be enforced.'); $r.Verdict.Status | Should -Be 'WAITING'; $r.Verdict.Headline | Should -Match '24 hour' }
    It 'installer still running' { $d = Join-Path $TestDrive 'run'; [void](New-FakeLog $d ($Begin + $Run)); (Get-Result $d 'contoso' '2026-12-10 10:20:00').Verdict.Status | Should -Be 'IN PROGRESS' }
    It 'installer hangs' { $d = Join-Path $TestDrive 'hang'; [void](New-FakeLog $d ($Begin + $Run)); $v = (Get-Result $d 'contoso' '2026-12-10 13:00:00').Verdict; $v.Status | Should -Be 'FAILED'; $v.Headline | Should -Match 'did not finish' }
    It 'uninstall assignment, app removed' { $r = Get-Scenario (@($Begin[0], $Found) + $Run + '[Win32App] lpExitCode 0' + $Begin[1]) @((New-FakePolicy -Intent 4)); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Be 'App was removed' }
    It 'app not assigned' { $r = Get-Scenario $Begin @((New-FakePolicy -Intent 0)); $r.Verdict.Status | Should -Be 'NOT ASSIGNED' }
    It 'store app fails with a WinGet code' { $r = Get-Scenario (@($Begin[0]) + '[Win32App][WinGetApp][WinGetAppExecutionExecutor] Starting execution of app with id: {A} and context: System.' + "[Win32App][WinGetApp][WinGetAppExecutionExecutor] Completed execution for app with id: {A}.`r`nOperation result = InstallError`r`nInstaller Error code = (0x0)`r`nExtended error code = -1978335215 (0x8a150011)`r`nReboot required = False"); $r.Verdict.Status | Should -Be 'FAILED'; $r.Verdict.Code.Hex | Should -Be '0x8A150011' }
    It 'failed earlier, installed by something else later' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed + '+3600' + $Begin[0] + $Found); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Match 'had failed' }
    It 'worked earlier, removed later' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 0' + $Found + '+3600' + $Begin); $r.Verdict.Status | Should -Not -Be 'FAILED' }
    It 'does not take the exit code of another app' { $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 0' + $Found + ($Begin -replace '\{A\}', '{B}') + ($Run -replace '\{A\}', '{B}') + '[Win32App] lpExitCode 1603'); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.State.Attempts.Count | Should -Be 1 }
    It 'does not take script or process monitor codes as installer codes' { $r = Get-Scenario ($Begin + $Run + '[ProcessMonitor] Process got lpExitCode: 5, lastWin32Error: 1008' + '[Win32App] SideCarScriptDetectionManager got lpExitCode 1' + '[Win32App] lpExitCode 0' + $Found); $r.State.Attempts[0].Runs[0].ExitCode | Should -Be 0 }
}

Describe 'Live watching' {
    It 'sees new lines, half-written lines and a log rotation' {
        $d = Join-Path $TestDrive 'live'; [void](New-FakeLog $d $Begin); $r = Get-Result $d; $q = 100
        $r.State.Attempts.Count | Should -Be 0
        $log = Join-Path $d 'AppWorkload.log'
        [void](New-FakeLog $d $Run -Start '2026-12-10 10:05:00' -NoPolicy)
        [void](Update-Session $r.Session)
        $r.State.Attempts.Count | Should -Be 1
        [IO.File]::AppendAllText($log, '<![LOG[[Win32App] lpExitCode 16')
        [void](Update-Session $r.Session)
        $r.State.Attempts[0].Runs[0].ExitCode | Should -BeNullOrEmpty
        [IO.File]::AppendAllText($log, "03]LOG]!><time=`"10:07:00.0000000`" date=`"12-10-2026`" component=`"AppWorkload`" context=`"`" type=`"1`" thread=`"12`" file=`"`">`r`n")
        Rename-Item $log 'AppWorkload-20261210-100800.log'
        [void](New-FakeLog $d @($Failed) -Start '2026-12-10 10:08:00' -NoPolicy)
        [void](Update-Session $r.Session)
        $r.State.Attempts[0].Runs[0].ExitCode | Should -Be 1603
        (Get-Verdict $r.State '2026-12-10 10:09:00').Status | Should -Be 'FAILED'
    }
}

Describe 'Detection rules on this device' {
    BeforeAll {
        function Test-Rule { param([int]$Type, [hashtable]$Rule) $p = New-FakePolicy -Detection (ConvertTo-Json -Compress -InputObject @(@{ DetectionType = $Type; DetectionText = (ConvertTo-Json -Compress -InputObject $Rule) })); Test-DetectionRule ([pscustomobject]$p) $true }
        $script:cv = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    }
    It 'registry value exists' { (Test-Rule 0 @{ Path = $cv; KeyName = 'ProductName'; DetectionType = 1; Operator = 0; Check32BitOn64System = 0 }).Result | Should -Be 'Match' }
    It 'registry integer compare' { (Test-Rule 0 @{ Path = $cv; KeyName = 'CurrentMajorVersionNumber'; DetectionType = 4; Operator = 5; DetectionValue = '10' }).Result | Should -Be 'Match' }
    It 'missing registry key' { (Test-Rule 0 @{ Path = 'HKLM\SOFTWARE\ContosoDoesNotExist'; KeyName = 'x'; DetectionType = 1 }).Result | Should -Be 'No match' }
    It 'file version greater or equal' { (Test-Rule 2 @{ Path = '%windir%\System32'; FileOrFolderName = 'notepad.exe'; DetectionType = 4; Operator = 5; DetectionValue = '6.0' }).Result | Should -Be 'Match' }
    It 'warns about an exact version rule' { (Test-Rule 2 @{ Path = '%windir%\System32'; FileOrFolderName = 'notepad.exe'; DetectionType = 4; Operator = 1; DetectionValue = '1.0' }).Hint | Should -Match 'greater than or equal' }
    It 'warns about a user path in a SYSTEM app' { (Test-Rule 2 @{ Path = '%LOCALAPPDATA%\Contoso'; FileOrFolderName = 'a.exe'; DetectionType = 1 }).Hint | Should -Match 'SYSTEM' }
    It 'unknown MSI product code' { (Test-Rule 1 @{ ProductCode = '{00000000-0000-0000-0000-00000000ABCD}' }).Result | Should -Be 'No match' }
    It 'shows a detection script but does not run it' { $flag = Join-Path $TestDrive 'ran.txt'; $s = "Set-Content '$flag' 1"; $r = Test-Rule 3 @{ ScriptBody = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($s)) }; $r.Script | Should -Be $s; Test-Path $flag | Should -BeFalse }
}

Describe 'Installer logs' {
    BeforeAll {
        $script:msi = @('=== Verbose logging started: 12/10/2026', 'MSI (s) (44:08): Executing op: CustomActionSchedule(Action=InstallDriver)', 'CustomAction InstallDriver returned actual error code 1603', 'Error 1722. There is a problem with this Windows Installer package.', 'Action ended 10:01:10: InstallFinalize. Return value 3.', 'MSI (s) (44:08): Product: Contoso Reader -- Error 1722. There is a problem.', 'MainEngineThread is returning 1603') -join "`r`n"
    }
    It 'finds the real cause in an MSI log (<Enc>)' -ForEach @(@{ Enc = 'Unicode' }, @{ Enc = 'UTF8' }) {
        $d = Join-Path $TestDrive "msi$Enc"; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed))
        $f = Join-Path $d 'Contoso_Reader_1.0.log'; [IO.File]::WriteAllText($f, $msi, [Text.Encoding]::$Enc); (Get-Item $f).LastWriteTime = [datetime]'2026-12-10 10:01:15'
        $r = Get-Result $d; $an = Invoke-Analysis $r.Session $r.State $r.Verdict
        $an.PackageLogs.Count | Should -Be 1; $an.PackageLogs[0].ExitCode | Should -Be 1603; $an.PackageLogs[0].Code | Should -Be 1722; $an.Verdict.Headline | Should -Match 'A program started by the MSI failed'; "$($an.Verdict.Why)" | Should -Match '1722'
    }
    It 'ignores a log of another app in the same minute' {
        $d = Join-Path $TestDrive 'other'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed))
        $f = Join-Path $d 'Northwind.log'; [IO.File]::WriteAllText($f, ($msi -replace 'Contoso Reader', 'Northwind')); (Get-Item $f).LastWriteTime = [datetime]'2026-12-10 10:01:15'
        $r = Get-Result $d; (Invoke-Analysis $r.Session $r.State $r.Verdict).PackageLogs.Count | Should -Be 0
    }
}

Describe 'Intune registry keys' {
    # Uses a test key under HKCU with the same layout. It is removed afterwards.
    BeforeAll { $script:root = "Software\IntuneAppWatchTest_$PID"; $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$root\00000000-0000-0000-0000-000000000000\${AppA}_1\EnforcementStateMessage"); $k.SetValue('EnforcementStateMessage', '{"EnforcementState":5000,"ErrorCode":-2016345060}'); $k.Close()
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$root\00000000-0000-0000-0000-000000000000\${AppA}_1\ComplianceStateMessage"); $k.SetValue('ComplianceStateMessage', '{"Applicability":0,"ComplianceState":2,"DesiredState":2}'); $k.Close() }
    AfterAll { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($root, $false) }
    It 'reads the stored result' { $r = @(Get-ImeRegistryState $AppA 'CurrentUser' $root); $r.Count | Should -Be 1; $r[0].Scope | Should -Be 'Device'; $r[0].Compliance | Should -Be 'Not installed'; $r[0].Enforcement | Should -Be 'Error'; (Get-ErrorInfo $r[0].ErrorCode).Hex | Should -Be '0x87D1041C' }
    It 'returns one row per user and nothing when there is nothing' {
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$root\99999999-9999-4999-8999-999999999999\${AppA}_1\ComplianceStateMessage"); $k.SetValue('ComplianceStateMessage', '{"ComplianceState":1}'); $k.Close()
        $r = @(Get-ImeRegistryState $AppA 'CurrentUser' $root); $r.Count | Should -Be 2; @($r | Where-Object { $_.Compliance -eq 'Installed' }).Count | Should -Be 1
        @(Get-ImeRegistryState $AppB 'CurrentUser' $root).Count | Should -Be 0; @(Get-ImeRegistryState $AppA 'CurrentUser' 'Software\DoesNotExist_IAW').Count | Should -Be 0
    }
}

Describe 'Without administrator rights' {
    It 'names an event log that cannot be read' {
        Mock Get-WinEvent { Write-Error -Message 'Could not retrieve information about the Provider/Admin log. Attempted to perform an unauthorized operation.' -ErrorId 'LogInfoUnavailable' -ErrorAction Stop }
        $s = New-AppState ([pscustomobject](New-FakePolicy)); (Get-RelatedEvent $s (Get-Date).AddHours(-1) (Get-Date)).NotReadable | Should -Contain 'Device Management (Admin)'
    }
    It 'does not complain about an empty event log' { Mock Get-WinEvent { Write-Error -Message 'No events were found.' -ErrorId 'NoMatchingEventsFound' -ErrorAction Stop }; $s = New-AppState ([pscustomobject](New-FakePolicy)); @((Get-RelatedEvent $s (Get-Date).AddHours(-1) (Get-Date)).NotReadable).Count | Should -Be 0 }
}

Describe 'Download' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $d @($Begin[0..2])) }
    It 'sees the start of a Delivery Optimization job' { [void](New-FakeLog $d $DoStart -Start '2026-12-10 10:01:00' -File 'IntuneManagementExtension.log' -NoPolicy); $r = Get-Result $d 'contoso' '2026-12-10 10:02:00'; $r.Verdict.Status | Should -Be 'IN PROGRESS'; $r.Verdict.Headline | Should -Be 'Content is downloading'; $r.State.Download.WaitMinutes | Should -Be 30 }
    It 'sees the end of it' { [void](New-FakeLog $d ($DoStart + '+90' + $DoEnd) -Start '2026-12-10 10:01:00' -File 'IntuneManagementExtension.log' -NoPolicy); $r = Get-Result $d 'contoso' '2026-12-10 10:04:00'; $r.Verdict.Headline | Should -Match 'Content is ready'; @($r.State.Timeline | Where-Object { $_.Stage -eq 'Download' })[0].Text | Should -Be 'Download started' }
    It 'says when Intune waits too long' { [void](New-FakeLog $d $DoStart -Start '2026-12-10 10:01:00' -File 'IntuneManagementExtension.log' -NoPolicy); "$((Get-Result $d 'contoso' '2026-12-10 11:00:00').Verdict.Why)" | Should -Match 'waits 30 minutes' }
    It 'sees a failed download with its code' { [void](New-FakeLog $d ($DoStart + '[Win32App][Win32AppDownloadExecutor] Execution completed with action status: Failed, enforcement state: ErrorDownloadingContent, error code: -2016214710, and download running in background: False.') -Start '2026-12-10 10:01:00' -File 'IntuneManagementExtension.log' -NoPolicy); $v = (Get-Result $d).Verdict; $v.Status | Should -Be 'FAILED'; $v.Stage | Should -Be 'Download'; $v.Code.Hex | Should -Be '0x87D3014A' }
    It 'does not take a report line for a download' { [void](New-FakeLog $d @('[Win32App][ReportingCacheManager] Found unchanged cached reports for user with id: x. Reports: {A} "DownloadStartTime":null') -Start '2026-12-10 10:01:00' -NoPolicy); (Get-Result $d).State.Download | Should -BeNullOrEmpty }
    It 'explains a result when the installation lines are already overwritten' { [void](New-FakeLog $d ($DoStart + $DoEnd) -Start '2026-12-10 10:01:00' -File 'IntuneManagementExtension.log' -NoPolicy); [void](New-FakeLog $d @($Begin[0], $Found) -Start '2026-12-10 11:00:00' -NoPolicy); $v = (Get-Result $d).Verdict; $v.Headline | Should -Be 'App is installed'; "$($v.Why)" | Should -Match 'overwritten'; $v.Tested | Should -BeFalse }
}

Describe 'Live list' {
    BeforeAll {
        $script:AppC = '44444444-dddd-4ddd-8ddd-444444444444'
        function New-TestLive { param([string]$Folder) New-LiveList (New-Session $Folder 30) 7 }
        function Get-LiveRow { param($Live, [string]$Id) $Live.Rows[$Id] }
        function ConvertTo-Key { param([string]$Char, [string]$Key = 'A') New-Object ConsoleKeyInfo ([char]$Char, [ConsoleKey]$Key, $false, $false, $false) }
        function New-FakeEvent { param([int]$Id, [object[]]$Values) [pscustomobject]@{ Id = $Id; TimeCreated = [datetime]'2026-12-10 10:00:00'; Properties = @($Values | ForEach-Object { [pscustomobject]@{ Value = $_ } }) } }
    }
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid()) }
    It 'shows only apps that Intune really works on, newest first' {
        [void](New-FakeLog $d ($Begin + $Begin.Replace('{A}', '{B}') + $Run + '[Win32App] lpExitCode 1603' + $Failed)); $l = New-TestLive $d
        $l.Rows.Count | Should -Be 1; $r = Get-LiveRow $l $AppA; $r.Number | Should -Be 1; $r.Status | Should -Be 'FAILED'; $r.Text | Should -Match '^1603: '
    }
    It 'follows an app from download to result and keeps its number' {
        [void](New-FakeLog $d $Begin); $l = New-TestLive $d; $l.Rows.Count | Should -Be 0
        [void](New-FakeLog $d $DoStart -Start '2026-12-10 10:01:00' -File 'IntuneManagementExtension.log' -NoPolicy); @(Update-LiveList $l) | Should -Be @($AppA); (Get-LiveRow $l $AppA).Text | Should -Match 'downloading'
        [void](New-FakeLog $d $DoEnd -Start '2026-12-10 10:02:00' -File 'IntuneManagementExtension.log' -NoPolicy); [void](Update-LiveList $l); (Get-LiveRow $l $AppA).Text | Should -Match 'ready'
        [void](New-FakeLog $d ($Run | ForEach-Object { $_.Replace('{A}', '{B}') }) -Start '2026-12-10 10:02:30' -NoPolicy); [void](Update-LiveList $l); (Get-LiveRow $l $AppB).Number | Should -Be 2
        [void](New-FakeLog $d $Run -Start '2026-12-10 10:03:00' -NoPolicy); [void](Update-LiveList $l); (Get-LiveRow $l $AppA).Text | Should -Match 'Installer runs for'
        [void](New-FakeLog $d @('[Win32App] lpExitCode 0', $Found) -Start '2026-12-10 10:05:00' -NoPolicy); @(Update-LiveList $l) | Should -Contain $AppA
        (Get-LiveRow $l $AppA).Status | Should -Be 'SUCCESS'; (Get-LiveRow $l $AppA).Number | Should -Be 1; (Get-LiveRow $l $AppB).Status | Should -Be 'IN PROGRESS'
    }
    It 'shows an app that Intune sends while the tool runs' {
        [void](New-FakeLog $d $Begin); $l = New-TestLive $d
        [void](New-FakeLog $d @() @((New-FakePolicy), (New-FakePolicy -Id $AppC -Name 'Northwind Viewer 3.0')) -Start '2026-12-10 10:10:00'); [void](Update-LiveList $l)
        $l.Rows.Count | Should -Be 1; (Get-LiveRow $l $AppC).Status | Should -Be 'NEW'; (Get-LiveRow $l $AppC).Name | Should -Be 'Northwind Viewer 3.0'
    }
    It 'the in-depth analysis uses the same live data' { [void](New-FakeLog $d ($Begin + $Run)); $l = New-TestLive $d; $st = Get-AppState $l.Session $AppA; [void](New-FakeLog $d @('[Win32App] lpExitCode 1603', $Failed) -Start '2026-12-10 10:05:00' -NoPolicy); [void](Update-LiveList $l); (Get-Verdict $st '2026-12-10 10:06:00').Status | Should -Be 'FAILED' }
    It 'reads the download progress from Delivery Optimization' {
        Mock Get-DeliveryOptimizationStatus { [pscustomobject]@{ FileId = "501FCB7D-A970-4E34-A753-4B48FE5D8BEF_x-intunewin-bin_${AppA}_1"; FileSize = 209715200; TotalBytesDownloaded = 94371840 }, [pscustomobject]@{ FileId = 'bd53d10621'; FileSize = 1; TotalBytesDownloaded = 1 } }
        $p = Get-DownloadProgress; $p.Count | Should -Be 1; $p[$AppA].Percent | Should -Be 45; $p[$AppA].TotalMB | Should -Be 200
    }
    It 'understands MSI app event <Id>' -ForEach @(
        @{ Id = 1905; Values = @('{AAAAAAAA-1111-4111-8111-111111111111}', 'S-0-0-00', '{BBBBBBBB-1111-4111-8111-111111111111}'); Status = 'IN PROGRESS'; Code = $null }
        @{ Id = 1909; Values = @('S-0-0-00', '{AAAAAAAA-1111-4111-8111-111111111111}'); Status = 'WAITING'; Code = $null }
        @{ Id = 1922; Values = @('{AAAAAAAA-1111-4111-8111-111111111111}', 'S-0-0-00', 0); Status = 'SUCCESS'; Code = $null }
        @{ Id = 1924; Values = @('C:\x\app.log', 'msiexec /i {CCCCCCCC-1111-4111-8111-111111111111}.msi', '{aaaaaaaa-1111-4111-8111-111111111111}', 'S-0-0-00', -2147023293); Status = 'FAILED'; Code = '-2147023293' }
    ) { $e = ConvertFrom-LobEvent (New-FakeEvent $Id $Values); $e.ProductCode | Should -Be '{AAAAAAAA-1111-4111-8111-111111111111}'; $e.Status | Should -Be $Status; $e.Code | Should -Be $Code }
    It 'ignores the event that Windows repeats at every sync (1903)' { ConvertFrom-LobEvent (New-FakeEvent 1903 @('{AAAAAAAA-1111-4111-8111-111111111111}', 'S-0-0-00')) | Should -BeNullOrEmpty }
    It 'adds an MSI app from the event log and a Windows Installer result to the right app' {
        [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed)); $l = New-TestLive $d
        Mock Get-LobEvent { [pscustomobject]@{ Time = [datetime]'2026-12-10 10:02:00'; Id = 1924; ProductCode = '{AAAAAAAA-1111-4111-8111-111111111111}'; Status = 'FAILED'; Text = 'The installation failed'; Code = '-2147023293'; LogFile = '' } }
        Mock Get-LobName { 'Fabrikam MSI' }
        Mock Get-MsiEvent { [pscustomobject]@{ Time = [datetime]'2026-12-10 10:01:20'; Key = '1'; Removed = $false; Name = 'Contoso Reader'; Version = '1.0'; Result = '1603' }, [pscustomobject]@{ Time = [datetime]'2026-12-10 08:00:00'; Key = '2'; Removed = $false; Name = 'Other product'; Version = '9'; Result = '0' } }
        [void](Update-LiveEvent $l); [void](Update-LiveEvent $l)
        $m = Get-LiveRow $l '{AAAAAAAA-1111-4111-8111-111111111111}'; $m.Status | Should -Be 'FAILED'; $m.Events.Count | Should -Be 1; $m.Text | Should -Match 'Fatal error'
        $ev = @((Get-AppState $l.Session $AppA).Timeline | Where-Object { $_.Stage -eq 'Event Viewer' }); $ev.Count | Should -Be 1; $ev[0].Text | Should -Match 'Contoso Reader 1.0 installed, result 1603'; (Get-LiveRow $l $AppA).Seen | Should -Contain 'Event'
    }
    It 'notices a program that appears in the registry while the installer runs' {
        [void](New-FakeLog $d ($Begin + $Run)); $l = New-TestLive $d; Mock Get-LobMsi { }; Mock Get-UninstallEntry { }; [void](Update-LiveRegistry $l)
        Mock Get-UninstallEntry { [pscustomobject]@{ Key = 'ContosoReader'; Name = 'Contoso Reader'; Version = '1.0.0'; Scope = 'Machine 64-bit' } }; [void](Update-LiveRegistry $l)
        "$((Get-AppState $l.Session $AppA).Timeline.Text)" | Should -Match 'Windows now lists: Contoso Reader 1.0.0'; (Get-LiveRow $l $AppA).Seen | Should -Contain 'Reg'
    }
    It 'fits into a window of <W> x <H>' -ForEach @(@{ W = 80; H = 15 }, @{ W = 120; H = 30 }, @{ W = 220; H = 60 }) {
        $pol = 1..40 | ForEach-Object { New-FakePolicy -Id ('55555555-eeee-4eee-8eee-{0:d12}' -f $_) -Name "Contoso application with a very long product name number $_" }
        [void](New-FakeLog $d @($pol | ForEach-Object { $Run[0].Replace('{A}', $_.Id); $Run[2] }) $pol); $l = New-TestLive $d; $l.Rows.Count | Should -Be 40
        $s = Get-LiveScreen $l $W $H; ($s.Count + 1) | Should -BeLessOrEqual $H; foreach ($x in $s) { ("$(@($x | ForEach-Object { $_.T }) -join '')").TrimEnd().Length | Should -BeLessThan $W }
    }
    It 'reads the input line' {
        [void](New-FakeLog $d ($Begin + $Run)); $l = New-TestLive $d
        foreach ($k in (ConvertTo-Key '1' 'D1'), (ConvertTo-Key 'x'), (ConvertTo-Key ([char]8) 'Backspace')) { Add-LiveKey $l $k | Should -BeNullOrEmpty }; $l.Typed | Should -Be '1'
        $r = Add-LiveKey $l (ConvertTo-Key ([char]13) 'Enter'); $r.Text | Should -Be '1'; $l.Typed | Should -Be ''
        $c = Resolve-LiveCommand $l $r.Text; $c.Kind | Should -Be 'Win32'; $c.Value | Should -Be $AppA
        (Resolve-LiveCommand $l '9').Note | Should -Match 'no number 9'; (Resolve-LiveCommand $l 'q').Kind | Should -Be 'Quit'; (Resolve-LiveCommand $l '?').Kind | Should -Be 'Known'; (Resolve-LiveCommand $l 'C').Kind | Should -Be 'Copilot'; (Resolve-LiveCommand $l '7-zip').Kind | Should -Be 'Name'; (Resolve-LiveCommand $l ' ').Kind | Should -Be 'Stay'
    }
}

Describe 'Article filter' {
    It 'accepts a page about the code' { Get-CodeExcerpt 'Intune app failed with exit code 1603 during install' @('1603') | Should -Match '1603' }
    It 'rejects the number in another meaning' { Get-CodeExcerpt 'Configuration Manager build 1603 was released in March' @('1603') | Should -BeNullOrEmpty }
    It 'rejects a part of a longer number' { Get-CodeExcerpt 'error code 216034' @('1603') | Should -BeNullOrEmpty }
    It 'does not count a link in a related posts list as a hit, but offers the linked article' {
        $post = [pscustomobject]@{ title = [pscustomobject]@{ rendered = 'Lists stop loading' }; link = 'https://blog.example/a/'; date = '2026-01-01'
            content = [pscustomobject]@{ rendered = '<p>Intune lists.</p><pre>exit 60008</pre><a href="https://blog.example/b/">How to fix Intune error 0x87D30067 for Win32 apps</a>' } }
        $i = @(ConvertFrom-Post $post 'https://blog.example')
        $i.Count | Should -Be 2
        ($i | Where-Object { $_.Url -like '*/a/' }).Text | Should -Not -Match '0x87D30067|60008'
        ($i | Where-Object { $_.Url -like '*/b/' }).Text | Should -Match '0x87D30067'
    }
    It 'keeps MSI message 1722 and Windows error 1722 apart' { (Get-MsiMessageInfo 1722).Title | Should -Be 'A program started by the MSI failed'; (Get-ErrorInfo 1722).Title | Should -Not -Be 'A program started by the MSI failed' }
    It 'accepts only https links' { Test-ArticleUrl 'javascript:alert(1)' | Should -BeFalse; Test-ArticleUrl 'http://x.example' | Should -BeFalse; Test-ArticleUrl 'https://x.example/a' | Should -BeTrue }
}

Describe 'AI fallback' {
    It 'masks names, IDs and addresses' {
        $w = Get-RedactionList @('Wingtip') 'Contoso Reader 1.0'
        $t = Protect-Text "$env:COMPUTERNAME wingtip jane.doe@wingtip.example S-1-5-21-1-2-3-1001 C:\Users\jdoe\x \\srv01\share 10.1.2.3 $AppA https://intranet.example/a Contoso Reader 1.0 version 24.9.1.2" $w
        foreach ($bad in $env:COMPUTERNAME, 'wingtip', 'jane', 'S-1-5-21', 'jdoe', 'srv01', '10.1.2.3', $AppA, 'intranet', 'Contoso Reader') { $t | Should -Not -Match ([regex]::Escape($bad)) }
        $t | Should -Match '24\.9\.1\.2'
    }
    It 'refuses a model that is not on this device: <U>' -ForEach @(@{ U = 'https://api.example.com' }, @{ U = 'http://10.0.0.5:11434' }, @{ U = 'http://localhost.example.com' }) { { Find-LocalAi $U '' } | Should -Throw '*this device*' }
    It 'skips cloud and embedding models' { Select-ChatModel @('nomic-embed-text', 'gpt-oss:120b-cloud', 'phi4-mini:latest') '' | Should -Be 'phi4-mini:latest'; Select-ChatModel @('gpt-oss:120b-cloud') '' | Should -BeNullOrEmpty }
}

Describe 'Local AI setup' {
    BeforeAll {
        $script:Catalog = '[{"alias":"phi-4-mini","name":"Phi-4-mini-instruct-generic-cpu","fileSizeMb":4915,"license":"MIT"},{"alias":"phi-4-mini","name":"Phi-4-mini-instruct-generic-gpu","fileSizeMb":3809,"license":"MIT"},{"alias":"qwen2.5-1.5b","name":"q15","fileSizeMb":1822,"license":"apache-2.0"},{"alias":"other","name":"o","fileSizeMb":1}]'
        function Set-Pc { param($Memory, $Free = 100) $script:pc = [pscustomobject]@{ Memory = $Memory; Free = $Free; Drive = 'C:\' } }
    }
    BeforeEach {
        Remove-Item (Get-LocalAiFile) -ErrorAction SilentlyContinue; Set-Pc 16
        $script:have = $true; $script:ran = @(); $script:code = 0; $script:answers = @{}; $script:loaded = '[]'; $script:cached = '[]'; $script:asked = @()
        Mock Find-Foundry { if ($script:have) { 'C:\x\foundry.exe' } else { '' } }
        Mock Get-Hardware { $script:pc }; Mock Get-FoundryUrl { 'http://127.0.0.1:5272' }; Mock Get-Process { }
        # An older Foundry Local: no JSON lists on the command line, but the addresses /openai/... and /foundry/list.
        Mock Get-FoundryList { }
        Mock Invoke-Tool { $script:ran += $Arguments; $script:loaded = $script:cached; '' }
        Mock Invoke-Console { $script:ran += "$Arguments"; if ("$Arguments" -match '^install') { $script:have = $true } elseif ($script:code -eq 0) { $script:cached = '["Phi-4-mini-instruct-generic-cpu","whisper-tiny"]' }; $script:code }
        Mock Read-Host { $script:asked += "$Prompt"; foreach ($k in $script:answers.Keys) { if ("$Prompt" -like "*$k*") { return $script:answers[$k] } }; '' }
        Mock Invoke-LocalApi {
            if ($Url -like '*/foundry/list') { return $script:Catalog }; if ($Url -like '*/openai/loadedmodels') { return $script:loaded }; if ($Url -like '*/openai/models') { return $script:cached }
            if ($Url -like '*/v1/chat/completions') { $script:body = $Body; return '{"choices":[{"message":{"content":"READY"}}]}' }; throw 'Status 404'
        }
    }
    It 'installs nothing without a yes' { $script:have = $false; Connect-LocalAi | Should -BeFalse; "$asked" | Should -Match 'Install Microsoft Foundry Local now'; $ran.Count | Should -Be 0; Get-LocalAiModel | Should -Be '' }
    It 'installs, downloads, loads and tests the model, and remembers only its name' {
        $script:have = $false; $script:answers = @{ 'Install Microsoft' = 'y'; 'Number' = '1' }
        Connect-LocalAi | Should -BeTrue
        $ran[0] | Should -Be 'install --id Microsoft.FoundryLocal --exact --source winget'; $ran[1] | Should -Be 'model download phi-4-mini'; $ran[2] | Should -Be 'model load Phi-4-mini-instruct-generic-cpu'
        (ConvertFrom-Json $body).model | Should -Be 'Phi-4-mini-instruct-generic-cpu'; [IO.File]::ReadAllText((Get-LocalAiFile)) | Should -Be '{"Model":"phi-4-mini"}'
        (Get-LocalAiState).Ready | Should -BeTrue
    }
    It 'says when winget is missing or the installation is blocked' { $script:have = $false; $script:answers = @{ 'Install Microsoft' = 'y' }; Mock Get-Command { }; Connect-LocalAi | Should -BeFalse; $ran.Count | Should -Be 0; Mock Get-Command { [pscustomobject]@{ Source = 'C:\x\winget.exe' } }; Mock Invoke-Console { -1978335212 }; Connect-LocalAi | Should -BeFalse }
    It 'downloads nothing when no model is chosen: <A>' -ForEach @(@{ A = '' }, @{ A = '9' }, @{ A = 'x' }, @{ A = '0' }) { $script:answers = @{ 'Number' = $A }; Connect-LocalAi | Should -BeFalse; $ran.Count | Should -Be 0 }
    It 'is not on when the download or the test fails' {
        $script:answers = @{ 'Number' = '1' }; $script:code = 1; Connect-LocalAi | Should -BeFalse; Get-LocalAiModel | Should -Be ''
        $script:code = 0; Mock Invoke-LocalQuestion { [pscustomobject]@{ Engine = ''; Model = ''; Answer = ''; Problem = 'too slow' } }; Connect-LocalAi | Should -BeFalse; Get-LocalAiModel | Should -Be ''
    }
    It 'asks again when the drive is nearly full' { Set-Pc 16 5; $script:answers = @{ 'Number' = '1' }; Connect-LocalAi | Should -BeFalse; "$asked" | Should -Match 'Continue\?'; $ran.Count | Should -Be 0 }
    It 'advises the model that fits <M> GB memory' -ForEach @(@{ M = 32; R = 'phi-4-mini' }, @{ M = 8; R = 'qwen2.5-1.5b' }, @{ M = 2; R = 'qwen2.5-1.5b' }, @{ M = 0; R = 'phi-4-mini' }) {
        Set-Pc $M; $o = @(Get-ModelOffer 'http://127.0.0.1:5272' $pc); $o.Name | Should -Be @('phi-4-mini', 'qwen2.5-1.5b'); @($o | Where-Object { $_.Advice }).Name | Should -Be $R
        Get-SizeText $o[0] | Should -Be '3.7 to 4.8 GB, depends on the hardware'; Get-SizeText $o[1] | Should -Be '1.8 GB'; $o[0].License | Should -Be 'MIT'
    }
    It 'offers the known names without a size when the list is not readable' { Mock Invoke-LocalApi { throw 'x' }; $o = @(Get-ModelOffer 'http://127.0.0.1:5272' $pc); $o.Count | Should -Be 3; Get-SizeText $o[0] | Should -Be 'size not known' }
    It 'uses the model in memory without loading another one' { $script:loaded = '["qwen2.5-1.5b-instruct-generic-cpu"]'; (Find-LocalAi '' '').Model | Should -Be 'qwen2.5-1.5b-instruct-generic-cpu'; $ran.Count | Should -Be 0 }
    It 'prefers the model that was set up here' { Set-LocalAiModel 'qwen2.5-1.5b'; $script:cached = '["Phi-4-mini-instruct-generic-cpu","qwen2.5-1.5b-instruct-generic-cpu"]'; $f = Find-LocalAi '' ''; $f.Model | Should -Be 'qwen2.5-1.5b-instruct-generic-cpu'; $f.Url | Should -Be 'http://127.0.0.1:5272/v1/chat/completions' }
    It 'still works when the server does not list its models' { Set-LocalAiModel 'phi-4-mini'; (Find-LocalAi '' '').Model | Should -Be 'phi-4-mini'; "$ran" | Should -Be 'model load phi-4-mini' }
    It 'finds nothing when no model was downloaded' { Find-LocalAi '' '' | Should -BeNullOrEmpty; $ran.Count | Should -Be 0 }
    It 'ignores a saved name that is not a model name' { Set-LocalAiModel 'x" & calc'; Get-LocalAiModel | Should -Be '' }
    It 'shows both choices in the menu, and starts nothing by itself' {
        $script:have = $false; Mock Write-Host { $script:text += "$Object`n" }; $script:text = ''; Mock Connect-LocalAi { $script:went = 'local' }; Mock Show-CopilotMenu { $script:went = 'copilot' }; $script:went = ''
        Set-CopilotSetting $false ''; Show-AiMenu ''; $text | Should -Match '1 = Local AI: not installed'; $text | Should -Match '2 = Copilot: not signed in'; $went | Should -Be ''; $ran.Count | Should -Be 0
        $script:answers = @{ 'Number' = '1' }; Show-AiMenu ''; $went | Should -Be 'local'; $script:answers = @{ 'Number' = '2' }; Show-AiMenu ''; $went | Should -Be 'copilot'
    }
    It 'key C offers the setup, then explains the error with the local model' {
        $d = Join-Path $TestDrive 'lai'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 48213' + $Failed)); $cr = Get-Result $d; Set-CopilotSetting $false ''; $Ai = 'Off'; $an = Invoke-Analysis $cr.Session $cr.State (Get-Verdict $cr.State '2026-12-10 12:00:00')
        $Ai = 'Auto'; $script:have = $false; Invoke-AiKey $an ''; $an.Ai | Should -BeNullOrEmpty; $ran.Count | Should -Be 0
        $script:answers = @{ 'Install Microsoft' = 'y'; 'Number' = '1' }; Invoke-AiKey $an ''
        $an.Ai.Used | Should -BeTrue; $an.Ai.Cloud | Should -BeFalse; $an.Ai.Answer | Should -Match 'READY'; $body | Should -Match '48213'; $body | Should -Not -Match 'Contoso Reader'
    }
}

Describe 'Local AI with Foundry Local 0.14 (lists as JSON, the old addresses are gone)' {
    BeforeAll {
        $script:GpuId = 'Phi-4-mini-instruct-generic-gpu:5'; $script:CpuId = 'Phi-4-mini-instruct-generic-cpu:5'
        function New-Variant { param($Id, $Device, $Alias = 'phi-4-mini', $Loaded = $false, $Size = 3809, $Type = 'Chat') [pscustomobject]@{ alias = $Alias; variantId = $Id; type = $Type; device = $Device; fileSizeMb = $Size; loaded = $Loaded; license = 'MIT' } }
    }
    AfterAll { $script:LocalAiProblem = ''; $script:LocalAiChecked = @{} }
    BeforeEach {
        Remove-Item (Get-LocalAiFile) -ErrorAction SilentlyContinue; $script:LocalAiChecked = @{}; $script:LocalAiProblem = ''
        $script:ran = @(); $script:asked = @(); $script:answers = @{}; $script:posted = @(); $script:says = @{ $GpuId = 'LOIGEDUNKIGLORS GUIDIN'; $CpuId = 'READY' }
        $script:catalog = @((New-Variant $GpuId 'Gpu'), (New-Variant $CpuId 'Cpu' -Size 4915)); $script:cache = @((New-Variant $GpuId 'Gpu' -Loaded $true))
        Mock Find-Foundry { 'C:\x\foundry.exe' }; Mock Get-FoundryUrl { 'http://127.0.0.1:53028' }; Mock Get-Process { }; Mock Get-Hardware { [pscustomobject]@{ Memory = 32; Free = 100; Drive = 'C:\' } }
        Mock Invoke-Tool { $script:ran += $Arguments; $o = if ($Arguments -like 'cache list*') { @{ variants = @($script:cache) } } elseif ($Arguments -like 'model list*') { @{ variants = @($script:catalog) } }; if ($o) { "$(ConvertTo-Json $o -Depth 5 -Compress)`r`nwarning text" } else { '' } }
        Mock Invoke-Console { $script:ran += "$Arguments"; $id = if ("$Arguments" -match 'cpu') { $CpuId } else { $GpuId }; $script:cache = @($script:cache) + @($script:catalog | Where-Object { $_.variantId -eq $id -and $script:cache.variantId -notcontains $id }); 0 }
        Mock Read-Host { $script:asked += "$Prompt"; foreach ($k in $script:answers.Keys) { if ("$Prompt" -like "*$k*") { return $script:answers[$k] } }; '' }
        Mock Invoke-LocalApi { if ($Url -notlike '*/v1/chat/completions') { throw 'Status 404' }; $m = (ConvertFrom-Json $Body).model; $script:posted += $m; if ($script:says[$m] -eq 'SLOW') { throw [TimeoutException]::new('elapsing') }; (@{ choices = @(@{ message = @{ content = $script:says[$m] } }) } | ConvertTo-Json -Depth 5) }
    }
    It 'finds a downloaded model without a saved choice, by its full name' { $script:says[$GpuId] = 'Ready.'; $f = Find-LocalAi '' ''; $f.Model | Should -Be $GpuId; $f.Url | Should -Be 'http://127.0.0.1:53028/v1/chat/completions'; "$ran" | Should -Not -Match 'model load' }
    It 'never uses a model that is only in the catalog' { $script:cache = @(); Find-LocalAi '' '' | Should -BeNullOrEmpty; $posted.Count | Should -Be 0; (Invoke-LocalQuestion $null 'x').Problem | Should -Match 'No local AI model' }
    It 'skips a model for speech' { $script:cache = @((New-Variant 'whisper-tiny-cpu:4' 'Cpu' 'whisper-tiny' -Type 'Speech')); Find-LocalAi '' '' | Should -BeNullOrEmpty; $posted.Count | Should -Be 0 }
    It 'notices unreadable text and takes the version for the processor' {
        [void](Find-LocalAi '' ''); Get-LocalAiAvoid | Should -Be $GpuId; "$($ran -join ';')" | Should -Match "model unload $([regex]::Escape($GpuId))"
        # The bad version is remembered, also in a new window.
        $script:cache += New-Variant $CpuId 'Cpu'; $script:LocalAiChecked = @{}; $script:posted = @(); (Find-LocalAi '' '').Model | Should -Be $CpuId; $posted | Should -Not -Contain $GpuId
        "$($ran -join ';')" | Should -Match "model load $([regex]::Escape($CpuId))"
    }
    It 'says the real reason when only the unreadable version is there' { $x = Find-LocalAi '' ''; $x | Should -BeNullOrEmpty; $p = (Invoke-LocalQuestion $x 'x').Problem; $p | Should -Match 'unreadable text'; $p | Should -Match 'AI settings'; $p | Should -Not -Match 'No local AI model' }
    It 'does not call a slow model unreadable' { $script:says[$GpuId] = 'SLOW'; (Invoke-LocalQuestion (Find-LocalAi '' '') 'x').Problem | Should -Match 'did not answer the short test'; $script:says[$GpuId] = 'READY'; (Find-LocalAi '' '').Model | Should -Be $GpuId }
    It 'tests a model only once in a window' { $script:says[$GpuId] = 'READY'; [void](Find-LocalAi '' ''); [void](Find-LocalAi '' ''); $posted.Count | Should -Be 1 }
    It 'accepts a model that thinks first' { $script:says[$GpuId] = '<think> Okay, the user'; (Find-LocalAi '' '').Model | Should -Be $GpuId }
    It 'offers only the version for the processor, with its size' { $o = @(Get-ModelOffer 'http://127.0.0.1:53028' ([pscustomobject]@{ Memory = 32 }) 'C:\x\foundry.exe'); $o.Count | Should -Be 1; $o[0].Id | Should -Be $CpuId; Get-SizeText $o[0] | Should -Be '4.8 GB' }
    It 'prefers the version for the processor, also when the other one is in memory' { $script:cache = @((New-Variant $GpuId 'Gpu' -Loaded $true), (New-Variant $CpuId 'Cpu')); (Find-LocalAi '' '').Model | Should -Be $CpuId; $posted | Should -Not -Contain $GpuId }
    It 'changes the model: a new choice replaces the old one' {
        $script:catalog += New-Variant 'qwen2.5-1.5b-instruct-generic-cpu:4' 'Cpu' 'qwen2.5-1.5b' -Size 1822; $script:cache = @((New-Variant $CpuId 'Cpu' -Loaded $true), $script:catalog[-1]); $script:says['qwen2.5-1.5b-instruct-generic-cpu:4'] = 'READY'
        Set-LocalAiModel 'phi-4-mini'; (Find-LocalAi '' '').Model | Should -Be $CpuId; $script:answers = @{ 'Number' = '2' }; Connect-LocalAi | Should -BeTrue
        Get-LocalAiModel | Should -Be 'qwen2.5-1.5b'; (Find-LocalAi '' '').Model | Should -Be 'qwen2.5-1.5b-instruct-generic-cpu:4'; (Find-LocalAi '' 'phi-4-mini').Model | Should -Be $CpuId; Get-LocalAiModel | Should -Be 'qwen2.5-1.5b'
    }
    It 'setup downloads only the version for the processor, and remembers the choice' {
        $script:cache = @(); $script:answers = @{ 'Number' = '1' }; Connect-LocalAi | Should -BeTrue
        @($ran -like 'model download*') | Should -Be @("model download $CpuId"); Get-LocalAiModel | Should -Be 'phi-4-mini'; (Get-LocalAiState).Ready | Should -BeTrue
        $script:LocalAiChecked = @{}; (Find-LocalAi '' '').Model | Should -Be $CpuId
    }
}

Describe 'Connection to the local AI' {
    It 'asks without "Expect: 100-continue", which Foundry Local 0.14 answers with a broken header' {
        $l = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0; $l.Start(); $port = $l.LocalEndpoint.Port
        $ps = [powershell]::Create().AddScript({ param($l)
                $c = $l.AcceptTcpClient(); $s = $c.GetStream(); $s.ReadTimeout = 1500; $b = New-Object byte[] 8192; $t = ''
                while ($t -notmatch 'PING' -and ($n = $(try { $s.Read($b, 0, 8192) } catch { 0 })) -gt 0) { $t += [Text.Encoding]::ASCII.GetString($b, 0, $n) }
                $o = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: 2`r`nConnection: close`r`n`r`nOK"); $s.Write($o, 0, $o.Length); $c.Close(); $t }).AddArgument($l)
        $h = $ps.BeginInvoke()
        try { Invoke-LocalApi "http://127.0.0.1:$port/x" 'PING' 10 | Should -Be 'OK'; "$($ps.EndInvoke($h))" | Should -Not -Match 'Expect:' } finally { $l.Stop(); $ps.Dispose() }
    }
    It 'names the real reason when the connection fails' { { Invoke-LocalApi 'http://127.0.0.1:9/x' 'PING' 10 } | Should -Throw; try { Invoke-LocalApi 'http://127.0.0.1:9/x' 'PING' 10 } catch { $_.Exception.GetBaseException().Message | Should -Not -Match 'Status 0' } }
}

Describe 'Ask AI in the window' {
    It 'shows at once that the AI is asked, and says why there is no answer' {
        $d = Join-Path $TestDrive 'askwin'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 48213' + $Failed)); $cr = Get-Result $d; $Ai = 'Off'; $an = Invoke-Analysis $cr.Session $cr.State (Get-Verdict $cr.State '2026-12-10 12:00:00')
        $Ai = 'Auto'; $script:sent = @(); Mock Send-Window { $script:sent += [pscustomobject]@{ Kind = $Kind; Data = $Data } }; Mock Update-LiveList { }; Mock Get-AiAnswer { $script:sent += [pscustomobject]@{ Kind = 'ASKED'; Data = '' }; [pscustomobject]@{ Used = $false; Cloud = $false; Engine = ''; Model = ''; Answer = ''; Problem = 'The reason.'; Prompt = 'x' } }
        Invoke-DeepJob $null ([pscustomobject]@{ Session = $cr.Session; Rows = @{} }) @{ k = [pscustomobject]@{ An = $an; Core = 'c' } } ([pscustomobject]@{ Kind = 'Ask'; Key = 'k'; Text = '' })
        $sent[0].Kind | Should -Be 'Solution'; "$($sent[0].Data.Blocks[0].Lines.Text)" | Should -Match 'Asking the AI'; $sent[0].Data.CanAsk | Should -BeFalse; $sent[1].Kind | Should -Be 'ASKED'
        "$(@($sent | Where-Object { $_.Kind -eq 'Note' }).Data)" | Should -Match 'no answer.*The reason'; @($sent | Where-Object { $_.Kind -eq 'Solution' })[-1].Data.CanAsk | Should -BeTrue
    }
}

Describe 'Finding the Foundry program' {
    It 'does not start a program that is not signed by Microsoft' { $d = Join-Path $TestDrive 'fpath'; [void](New-Item -ItemType Directory $d -Force); [IO.File]::WriteAllText("$d\foundry.exe", 'x'); Mock Get-ProgramFolder { $d }; Find-Foundry | Should -Not -Be "$d\foundry.exe" }
    It 'sees a closed port' { Test-LocalPort 'http://127.0.0.1:9' | Should -BeFalse }
}

Describe 'Copilot (optional)' {
    BeforeAll { $d = Join-Path $TestDrive 'cop'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 48213' + $Failed)); $script:cr = Get-Result $d }
    BeforeEach { Mock Set-Clipboard { $script:clip = "$Value" }; Mock Start-Process { $script:url = "$ArgumentList" }; $script:clip = ''; $script:url = '' }
    It 'is not used unless it is chosen: <Mode>' -ForEach @(@{ Mode = 'Off' }, @{ Mode = 'Auto' }) { $Ai = $Mode; Mock Find-LocalAi { $null }; [void](Invoke-Analysis $cr.Session $cr.State (Get-Verdict $cr.State '2026-12-10 12:00:00')); Should -Invoke Start-Process -Times 0 -Exactly; Should -Invoke Set-Clipboard -Times 0 -Exactly }
    It 'copies the masked prompt and opens the page without data in the address' {
        $Ai = 'Copilot'; $an = Invoke-Analysis $cr.Session $cr.State (Get-Verdict $cr.State '2026-12-10 12:00:00')
        $script:clip | Should -Match '48213'; $script:clip | Should -Not -Match 'Contoso Reader'; $script:url | Should -Be 'https://m365.cloud.microsoft/chat'; $an.Ai.Problem | Should -Match 'Ctrl\+V'; $an.Ai.Used | Should -BeFalse
    }
    It 'does not open Copilot when an article was found' { $Ai = 'Copilot'; $NoWeb = $false; Mock Find-Article { [pscustomobject]@{ Articles = @([pscustomobject]@{ Title = 'x'; Url = 'https://x.example'; Source = 'x'; Tier = 'Community'; Excerpt = ''; Date = '' }); Online = $true; NoAnswer = @(); Query = 'x' } }; [void](Invoke-Analysis $cr.Session $cr.State (Get-Verdict $cr.State '2026-12-10 12:00:00')); Should -Invoke Start-Process -Times 0 -Exactly }
    It 'says what to do when the clipboard is blocked' { Mock Set-Clipboard { throw 'blocked' }; (Open-Copilot 'x').Message | Should -Match 'Copy the prompt from the report' }
}

Describe 'Copilot with a saved sign-in' {
    BeforeAll {
        # A small stand-in for copilot.exe. It writes down what it was started with and answers as told.
        $src = @'
using System; using System.IO; using System.Collections;
class P { static int Main(string[] a) {
    string d = AppDomain.CurrentDomain.BaseDirectory; string mode = File.ReadAllText(d + "mode.txt").Trim();
    File.WriteAllLines(d + "args.txt", Array.ConvertAll(a, x => x.Replace("\r", "").Replace("\n", "|")));
    using (var w = new StreamWriter(d + "env.txt")) foreach (DictionaryEntry e in Environment.GetEnvironmentVariables()) w.WriteLine(e.Key + "=" + e.Value);
    File.WriteAllText(d + "cwd.txt", Environment.CurrentDirectory);
    if (a.Length > 0 && a[0] == "login") return mode == "loginfail" ? 1 : 0;
    if (mode == "nosignin") { Console.Error.WriteLine("Error: No authentication information found."); return 1; }
    if (mode == "policy") { Console.Error.WriteLine("Error: Access denied by policy settings"); return 1; }
    if (mode == "hang") System.Threading.Thread.Sleep(60000);
    if (mode == "empty") return 0;
    var o = Console.OpenStandardOutput(); var b = new System.Text.UTF8Encoding(false).GetBytes("\u001b[31mThe MSI is m\u00fcssing a runtime.\u001b[0m\u0007\nCheck 1"); o.Write(b, 0, b.Length); return 0;
} }
'@
        $script:cd = Join-Path $TestDrive 'fake cli'; [void](New-Item -ItemType Directory $cd -Force); [IO.File]::WriteAllText("$cd\p.cs", $src)
        $csc = "$env:windir\Microsoft.NET\Framework64\v4.0.30319\csc.exe"; & $csc /nologo "/out:$cd\copilot.exe" "$cd\p.cs" | Out-Null
        $script:exe = "$cd\copilot.exe"
        function Set-Mode { param([string]$M) [IO.File]::WriteAllText("$cd\mode.txt", $M) }
        $d = Join-Path $TestDrive 'cop2'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 48213' + $Failed)); $script:cr = Get-Result $d
        function Get-Failed { Invoke-Analysis $cr.Session $cr.State (Get-Verdict $cr.State '2026-12-10 12:00:00') }
    }
    BeforeEach { $CopilotPath = $exe; Set-Mode 'ok'; Remove-Item "$cd\args.txt" -ErrorAction SilentlyContinue; Set-CopilotSetting $true ''; Mock Write-Host { } ; Mock Find-LocalAi { $null } }

    It 'is asked by itself after the sign-in, with masked data' {
        $Ai = 'Auto'; $an = Get-Failed; $an.Ai.Used | Should -BeTrue; $an.Ai.Cloud | Should -BeTrue
        $an.Ai.Answer | Should -Be "The MSI is m$([char]0xFC)ssing a runtime.`nCheck 1"
        $a = [IO.File]::ReadAllLines("$cd\args.txt"); $a[0] | Should -Be '-p'; $a[1] | Should -Match '48213'; $a[1] | Should -Not -Match 'Contoso Reader'
        Should -Invoke Find-LocalAi -Times 0 -Exactly
    }
    It 'is not asked without a sign-in, or with -Ai Local or Off: <Mode>' -ForEach @(@{ Mode = 'Auto'; On = $false }, @{ Mode = 'Local'; On = $true }, @{ Mode = 'Off'; On = $true }) { Set-CopilotSetting $On ''; $Ai = $Mode; [void](Get-Failed); Test-Path "$cd\args.txt" | Should -BeFalse }
    It 'gives Copilot no tools, no foreign settings and an empty folder' {
        $env:COPILOT_ALLOW_ALL = 'true'; $env:GH_TOKEN = 'abc'; $env:COPILOT_PROVIDER_BASE_URL = 'https://x.example'
        try { [void](Invoke-CopilotAsk $exe 'x') } finally { Remove-Item Env:COPILOT_ALLOW_ALL, Env:GH_TOKEN, Env:COPILOT_PROVIDER_BASE_URL }
        $a = [IO.File]::ReadAllLines("$cd\args.txt"); $a | Should -Contain '--available-tools=view'; $a | Should -Contain '--deny-tool=read,write,shell,url,memory'; $a | Should -Contain '--disable-builtin-mcps'; $a -match '--allow|--yolo' | Should -BeNullOrEmpty
        $e = [IO.File]::ReadAllText("$cd\env.txt"); $e | Should -Not -Match 'COPILOT_ALLOW_ALL|GH_TOKEN|COPILOT_PROVIDER'; $e | Should -Match 'COPILOT_HOME=.*copilot-profile'
        $w = [IO.File]::ReadAllText("$cd\cwd.txt"); $w | Should -Match 'copilot-profile\\work$'; @(Get-ChildItem $w).Count | Should -Be 0
    }
    It 'passes quotes, backslashes and line breaks unchanged, and never attaches a file' {
        $p = "setup.exe /v`"/qn DIR=\`"C:\Program Files\A\\`"`" @C:\secret.txt`nline 2 \"; [void](Invoke-CopilotAsk $exe $p)
        [IO.File]::ReadAllLines("$cd\args.txt")[1] | Should -Be $p.Replace('@', '(at)').Replace("`n", '|')
    }
    It 'asks for a new sign-in when the old one is not valid any more' { Set-Mode 'nosignin'; $Ai = 'Auto'; $an = Get-Failed; $an.Ai.Used | Should -BeFalse; $an.Ai.Problem | Should -Match 'Press C to sign in again'; (Get-CopilotSetting).On | Should -BeFalse }
    It 'uses the local model when Copilot fails: <M>' -ForEach @(@{ M = 'policy'; T = 'denied by policy' }, @{ M = 'empty'; T = 'no answer' }) { Set-Mode $M; $Ai = 'Auto'; $an = Get-Failed; $an.Ai.Problem | Should -Match $T; $an.Ai.Problem | Should -Match 'No local AI model'; (Get-CopilotSetting).On | Should -BeTrue; Should -Invoke Find-LocalAi -Times 1 -Exactly }
    It 'stops waiting' { Set-Mode 'hang'; $t = Get-Date; (Invoke-CopilotAsk $exe 'x' '' 2).Problem | Should -Match 'within 2 seconds'; ((Get-Date) - $t).TotalSeconds | Should -BeLessThan 15 }
    It 'signs in once and remembers it without saving a token' {
        Set-CopilotSetting $false ''; Mock Read-Host { if ("$Prompt" -like '*Number*') { '1' } else { '' } }; Mock Invoke-CopilotConsole { $script:login = $Arguments; 0 }
        Connect-Copilot $exe | Should -BeTrue; "$login" | Should -Be 'login'; (Get-CopilotSetting).On | Should -BeTrue
        [IO.File]::ReadAllText((Join-Path (Get-CopilotFolder) 'settings.json')) | Should -Match '^\{("On":true|"GitHub":""|,)+\}$'
    }
    It 'stays off when the sign-in fails' { Set-CopilotSetting $false ''; Mock Read-Host { if ("$Prompt" -like '*Number*') { '1' } else { '' } }; Mock Invoke-CopilotConsole { 1 }; Connect-Copilot $exe | Should -BeFalse; (Get-CopilotSetting).On | Should -BeFalse }
    It 'accepts only a GitHub address: <U>' -ForEach @(@{ U = 'https://github.com'; R = $true }, @{ U = 'https://contoso.ghe.com'; R = $true }, @{ U = 'http://contoso.ghe.com'; R = $false }, @{ U = 'https://ghe.com.evil.example'; R = $false }, @{ U = 'https://github.com@evil.example'; R = $false }) { Test-GitHubAddress $U | Should -Be $R }
    It 'does not start a program that is not signed by GitHub or Microsoft' { $old = $env:Path; try { $env:Path = "$cd;$old"; $f = Find-Copilot; $f.Path | Should -Not -Be $exe; if (-not $f.Path) { $f.Problem | Should -Match 'not signed|not installed' } } finally { $env:Path = $old } }
    It 'says in the report that data was sent' { $Ai = 'Auto'; $an = Get-Failed; $h = [IO.File]::ReadAllText((New-HtmlReport $an (Join-Path $TestDrive 'c.html'))); $h | Should -Match 'GitHub Copilot with your account. The masked prompt was sent'; $h | Should -Not -Match 'no data was sent out' }
}

Describe 'Start question and two windows' {
    It 'understands the answer <A>' -ForEach @(@{ A = ''; V = 'Both'; N = '' }, @{ A = '1'; V = 'Live'; N = '' }, @{ A = '2'; V = 'App'; N = '' }, @{ A = '3'; V = 'Both'; N = '' }, @{ A = 'Q'; V = 'Quit'; N = '' }, @{ A = ' 7-Zip '; V = 'App'; N = '7-Zip' }) { $script:ans = $A; Mock Read-Host { $script:ans }; Mock Write-Host { }; $r = Select-View; $r.View | Should -Be $V; "$($r.Name)" | Should -Be $N }
    It 'opens the second window with the same options, and text stays text' {
        Mock Start-Process { $script:line = "$ArgumentList" }
        [void](New-AnalysisWindow "C:\Tom's tools\Watch-IntuneApp.ps1" @{ View = 'Both'; NoWeb = [switch]$true; OpenReport = [switch]$false; RedactWord = @('A B', "x'; calc; '"); LookbackDays = 14 } 'C:\p\pick.txt' 'Reader "X"')
        $cmd = [regex]::Match($line, '^-NoProfile -Command "(.*)"$').Groups[1].Value.Replace('\"', '"'); $e = $null; $ast = [Management.Automation.Language.Parser]::ParseInput($cmd, [ref]$null, [ref]$e); $e.Count | Should -Be 0
        @($ast.FindAll({ param($x) $x -is [Management.Automation.Language.CommandAst] }, $true)).Count | Should -Be 1
        foreach ($x in "'C:\Tom''s tools\Watch-IntuneApp.ps1'", "-View 'App'", "-PickFile 'C:\p\pick.txt'", "-AppName 'Reader `"X`"'", "-RedactWord 'A B','x''; calc; '''", '-NoWeb', "-LookbackDays '14'") { $cmd | Should -BeLike "*$x*" }; $cmd | Should -Not -Match 'OpenReport|Both'
    }
    It 'hands a picked app over once' { $f = Join-Path $TestDrive 'picks\pick-1.txt'; Receive-Pick $f | Should -BeNullOrEmpty; Send-Pick $f 'first'; Send-Pick $f "$AppA`r`n$([char]27)"; $PickFile = $f; Wait-Key 5 | Should -Be 'B'; Receive-Pick $f | Should -Be $AppA; Receive-Pick $f | Should -BeNullOrEmpty }
}

Describe 'Setup and signatures' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot; . (Join-Path $root 'app\Setup-IntuneAppWatch.ps1')
        $script:sd = Join-Path $TestDrive 'signed'; [void](New-Item -ItemType Directory "$sd\lib" -Force)
        [IO.File]::WriteAllText("$sd\a.ps1", "'a'`r`n"); [IO.File]::WriteAllText("$sd\lib\b.ps1", "'b'`r`n")
        $script:keys = { @(Get-ChildItem "$env:APPDATA\Microsoft\Crypto" -Recurse -File -Force -ErrorAction SilentlyContinue).Count }
        $script:before = & $keys; $script:text = & (Join-Path $root 'build\Sign-Tool.ps1') -Folder $sd; $script:cert = Get-ToolCertificate "$sd\IntuneAppWatch.cer"
    }
    It 'signs every script and leaves no private key behind' { $text | Should -Match $cert.Thumbprint; @(Test-ToolFile $sd $cert.Thumbprint).Count | Should -Be 0; $cert.HasPrivateKey | Should -BeFalse; (& $keys) | Should -Be $before }
    It 'puts nothing into the certificate stores' { @(Get-ChildItem Cert:\CurrentUser -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $cert.Thumbprint }).Count | Should -Be 0 }
    It 'finds a changed, an unsigned and a foreign script' {
        $c = Join-Path $TestDrive 'changed'; Copy-Item $sd $c -Recurse; [IO.File]::WriteAllText("$c\a.ps1", [IO.File]::ReadAllText("$c\a.ps1").Replace("'a'", "'x'")); [IO.File]::WriteAllText("$c\new.ps1", "'n'")
        $r = @(Test-ToolFile $c $cert.Thumbprint); ($r.Name | Sort-Object) -join ',' | Should -Be 'a.ps1,new.ps1'; @(Test-ToolFile $sd ('0' * 40)).Count | Should -Be 2
    }
    It 'sets RemoteSigned when there is no policy, keeps another one, and names a Group Policy: <Now>/<Gpo>' -ForEach @(
        @{ Now = 'Undefined'; Gpo = 'Undefined'; Sets = 1; Ok = $true; T = 'RemoteSigned' }, @{ Now = 'AllSigned'; Gpo = 'Undefined'; Sets = 0; Ok = $true; T = 'AllSigned' }
        @{ Now = 'Undefined'; Gpo = 'AllSigned'; Sets = 1; Ok = $true; T = 'Group Policy' }, @{ Now = 'Undefined'; Gpo = 'Restricted'; Sets = 1; Ok = $false; T = 'Only your IT' }
    ) {
        $script:now = $Now; $script:gpo = $Gpo
        Mock Get-ExecutionPolicy { if ("$Scope" -eq 'CurrentUser') { $script:now } elseif ("$Scope" -eq 'MachinePolicy') { $script:gpo } else { 'Undefined' } }
        Mock Set-ExecutionPolicy { $script:now = 'RemoteSigned'; throw 'overridden by a policy defined at a more specific scope' }
        $r = Set-ToolPolicy; $r.Ok | Should -Be $Ok; $r.Text | Should -Match $T; Should -Invoke Set-ExecutionPolicy -Times $Sets -Exactly
    }
}

Describe 'HTML report' {
    It 'encodes text from logs' {
        $d = Join-Path $TestDrive 'html'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed) @((New-FakePolicy -Name 'Contoso <script>alert(1)</script> Reader')))
        $r = Get-Result $d; $f = New-HtmlReport (Invoke-Analysis $r.Session $r.State $r.Verdict) (Join-Path $TestDrive 'r.html'); $h = [IO.File]::ReadAllText($f)
        $h | Should -Not -Match '<script>alert'; $h | Should -Match 'FAILED'; $h | Should -Match '</html>'
    }
}

Describe 'Apps that belong together' {
    It 'ignores the status of another app that only names this app' {
        $j = '{"ApplicationId":"{B}","EnforcementState":5000,"EnforcementErrorCode":-2147023293,"ReportingImpact":{"ImpactingApps":[{"AppId":"{A}","RelationshipType":1}]}}'
        $r = Get-Scenario ($Begin + "[Win32App][ReportingManager] Sending status to company portal based on report: $j"); $r.State.Report | Should -BeNullOrEmpty; $r.Verdict.Status | Should -Not -Be 'FAILED'
    }
    It 'app is replaced by a newer app' {
        $r = Get-Scenario ($Begin + "[Win32App][ActionProcessor] App with id: {A}, targeted intent: RequiredInstall, and enforceability: Enforceable has projected enforcement classification: InstalledOrNotInstalled with desired state: NotPresent. Current state is:`r`nDetection = NotDetected" + '[Win32App][V3Processor] Done processing subgraph.')
        $r.Verdict.Status | Should -Be 'REPLACED'
    }
}

Describe 'Database of known errors' {
    # The test logs are copied logs. Only these tests save them, as if they came from this computer.
    AfterAll { $script:SaveCopiedLogs = $false }
    BeforeAll {
        $script:SaveCopiedLogs = $true
        $script:n = 0
        function New-TestDb { $script:n++; $f = Join-Path $TestDrive "db$($script:n)\test.db"; $r = Initialize-Database $f @(); $r.Problem | Should -BeNullOrEmpty; $r.Created | Should -BeTrue; $f }
        function Get-Row { param([string]$Sql) @(Invoke-Db { param($q) & $q $Sql }) }
        function Invoke-Test {
            # One complete test of an app: log, optional installer log, analysis, save.
            param([datetime]$At, [string[]]$End, [string]$Msi, $Policy = (New-FakePolicy))
            $d = Join-Path $TestDrive ([guid]::NewGuid()); $script:AppA = $Policy.Id; $last = New-FakeLog $d ($Begin + $Run + $End) @($Policy) $At; $script:AppA = '11111111-aaaa-4aaa-8aaa-111111111111'
            if ($Msi) { $f = Join-Path $d "$(($Policy.Name -split ' ')[0..1] -join '_').log"; [IO.File]::WriteAllText($f, $Msi, [Text.Encoding]::Unicode); (Get-Item $f).LastWriteTime = $last }
            $r = Get-Result $d $Policy.Id $last.AddMinutes(5); Invoke-Analysis $r.Session $r.State $r.Verdict
        }
        $script:F1603 = '[Win32App] lpExitCode 1603', $Failed
        $script:Ok = '[Win32App] lpExitCode 0', $Found
        function Get-Msi { param([string]$Line) "=== Verbose logging started: 1`r`nMSI (s) (44:08): step`r`n$Line`r`nAction ended 10:01:10: InstallFinalize. Return value 3.`r`nMainEngineThread is returning 1603" }
        $script:day = [datetime]'2026-12-01 10:00:00'
    }
    AfterAll { $script:DbPath = $null }

    It 'creates a real SQLite file' { $f = New-TestDb; $b = [IO.File]::ReadAllBytes($f); [Text.Encoding]::ASCII.GetString($b, 0, 15) | Should -Be 'SQLite format 3'; (Initialize-Database $f @()).Created | Should -BeFalse }
    It 'the same error twice becomes one known error' {
        [void](New-TestDb)
        $a = Invoke-Test $day $F1603 (Get-Msi 'Error 1722. A program failed. Location: C:\Temp\a1.exe'); $a.Saved | Should -BeLike 'Noted.*'; $a.Known.Issue | Should -BeNullOrEmpty
        $b = Invoke-Test $day.AddDays(1) $F1603 (Get-Msi 'Error 1722. A program failed. Location: C:\Temp\b2.exe'); $b.Saved | Should -BeLike 'Saved as known error, seen 2 times*'; $b.Known.Issue.Seen | Should -Be 1
        $rows = @(Get-Row 'SELECT * FROM Issue'); $rows.Count | Should -Be 1; $rows[0].Seen | Should -Be 2; $rows[0].Title | Should -Be 'A program started by the MSI failed'
    }
    It 'the same exit code with another cause is another error' {
        [void](New-TestDb); [void](Invoke-Test $day $F1603 (Get-Msi 'Error 1722. A program failed.')); [void](Invoke-Test $day.AddDays(1) $F1603 (Get-Msi 'Error 1920. Service X failed to start.'))
        @(Get-Row 'SELECT * FROM Issue').Count | Should -Be 2
    }
    It 'does not count the same attempt twice' { [void](New-TestDb); [void](Invoke-Test $day $F1603); (Invoke-Test $day $F1603).Saved | Should -BeLike '*already in the database*'; (Get-Row 'SELECT Seen FROM Issue')[0].Seen | Should -Be 1 }
    It 'a new app version still finds the old knowledge' {
        [void](New-TestDb); [void](Invoke-Test $day $F1603); $p = New-FakePolicy -Id '33333333-cccc-4ccc-8ccc-333333333333' -Name 'Contoso Reader 2.5 x64'
        (Invoke-Test $day.AddDays(1) $F1603 '' $p).Known.Issue.Seen | Should -Be 1
    }
    It 'saves no noise: <What>' -ForEach @(
        @{ What = 'already installed'; Steps = @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Success and detection state: Detected.') }
        @{ What = 'requirements not met'; Steps = @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', '[Win32App][ApplicabilityActionHandler] Applicability check for policy with id: {A} resulted in action status: Success and applicability state: MinimumOSVersionNotMet.') }
        @{ What = 'installer still running'; Steps = @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', '[Win32App][GRSManager] Reset GRS value for app: {A} and user: x.', '[Win32App] ===Step=== Execute retry 0') }
    ) {
        [void](New-TestDb); $r = Get-Scenario $Steps; $an = Invoke-Analysis $r.Session $r.State (Get-Verdict $r.State $r.State.LastEntry.AddMinutes(1))
        $an.Saved | Should -BeNullOrEmpty; @(Get-Row 'SELECT * FROM Attempt').Count | Should -Be 0; @(Get-Row 'SELECT * FROM Issue').Count | Should -Be 0
    }
    It 'temporary errors need three attempts' {
        [void](New-TestDb); $e = '[Win32App] lpExitCode 1618', '[Win32App] App with id: {A} could not be installed after 4 attempts.', $Failed
        (Invoke-Test $day $e).Saved | Should -BeLike 'Noted.*temporary*'; (Invoke-Test $day.AddDays(1) $e).Saved | Should -BeLike 'Noted.*'; (Invoke-Test $day.AddDays(2) $e).Saved | Should -BeLike 'Saved as known error, seen 3 times*'
    }
    It 'learns what solved the error, and reminds you when it comes back' {
        [void](New-TestDb); [void](Invoke-Test $day $F1603); $p = New-FakePolicy; $p.InstallCommandLine = 'msiexec /i "ContosoReader.msi" /qn REBOOT=R PASSWORD=geheim123'
        $s = Invoke-Test $day.AddDays(1) $Ok '' $p; $s.Verdict.Status | Should -Be 'SUCCESS'; $s.Saved | Should -BeLike 'Solved:*Install command:*REBOOT=R*'
        $row = (Get-Row 'SELECT * FROM Issue')[0]; $row.FixedOn | Should -Not -BeNullOrEmpty; "$($row.FixFound)$($row.Settings)" | Should -Not -Match 'geheim'
        Set-IssueNote $s 'Added REBOOT=R' | Should -BeTrue
        $again = Invoke-Test $day.AddDays(2) $F1603; $again.Known.Issue.FixFound | Should -Match 'REBOOT=R'; (Get-KnownText $again) -join ' ' | Should -Match 'Your note: Added REBOOT=R'
    }
    It 'shows the same specific cause from another app, but not a plain 1603' {
        [void](New-TestDb); $other = New-FakePolicy -Id '44444444-dddd-4ddd-8ddd-444444444444' -Name 'Northwind Viewer 3'
        [void](Invoke-Test $day $F1603 (Get-Msi 'Error 1722. A program failed.') $other); (Invoke-Test $day.AddDays(1) $F1603 (Get-Msi 'Error 1722. A program failed.')).Known.Others[0].Name | Should -Be 'Northwind Viewer 3'
        [void](New-TestDb); [void](Invoke-Test $day $F1603 '' $other); @((Invoke-Test $day.AddDays(1) $F1603).Known.Others).Count | Should -Be 0
    }
    It 'forgets a one-time error after 90 days, keeps known errors' {
        $f = New-TestDb; [void](Invoke-Test ([datetime]'2026-01-05 10:00:00') $F1603 (Get-Msi 'Error 1722. A program failed.')); [void](Invoke-Test ([datetime]'2026-01-06 10:00:00') $F1603); [void](Invoke-Test ([datetime]'2026-01-07 10:00:00') $F1603)
        @(Get-Row 'SELECT * FROM Issue').Count | Should -Be 2; [void](Initialize-Database $f @()); $x = @(Get-Row 'SELECT Seen FROM Issue'); $x.Count | Should -Be 1; $x[0].Seen | Should -Be 2
    }
    It 'survives a damaged file and text that looks like SQL' {
        $f = New-TestDb; [IO.File]::WriteAllText($f, ('this is not a database ' * 100)); $r = Initialize-Database $f @(); $r.Ok | Should -BeTrue; @(Get-ChildItem (Split-Path $f) -Filter '*.damaged-*').Count | Should -Be 1
        $p = New-FakePolicy -Name "Robert'); DROP TABLE Issue;-- Tool"; [void](Invoke-Test $day $F1603 '' $p); (Get-Row 'SELECT * FROM App')[0].Name | Should -Be $p.Name
    }
    It 'treats versions of one app as the same app: <A> = <B>' -ForEach @(@{ A = 'Contoso Reader 1.0 x64'; B = 'contoso reader 2.5.1' }, @{ A = '7-Zip 24.09'; B = '7-Zip 25.01 (x64)' }) { Get-AppKey $A | Should -Be (Get-AppKey $B) }
    It 'keeps different apps apart' { Get-AppKey '7-Zip 24.09' | Should -Not -Be (Get-AppKey 'WinZip 24.09') }
}

Describe 'Live window' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $d ($Begin + $Run)); $script:l = New-LiveList (New-Session $d 30) 7 }
    It 'shows that it keeps watching and asks for nothing' {
        $s = Get-LiveScreen $l 100 30; $t = ($s | ForEach-Object { ($_ | ForEach-Object { $_.T }) -join '' }) -join "`n"
        $t | Should -Match 'WATCHING'; $t | Should -Match '\d\d:\d\d:\d\d'; $t | Should -Match 'Keeps watching by itself'; $t | Should -Not -Match '(?m)^\s*>'
    }
    It 'shows the latest activity, newest first' {
        $s = Get-LiveScreen $l 120 30; $t = @($s | ForEach-Object { ($_ | ForEach-Object { $_.T }) -join '' }); $i = [array]::IndexOf($t, '  Latest activity'); $i | Should -BeGreaterThan 0; $t[$i + 1] | Should -Match 'Installer started'
    }
    It 'fits into <W>x<H>' -ForEach @(@{ W = 80; H = 15 }, @{ W = 80; H = 25 }, @{ W = 120; H = 30 }, @{ W = 200; H = 50 }) {
        $s = Get-LiveScreen $l $W $H; ($s.Count + 1) | Should -BeLessOrEqual $H
        foreach ($x in $s) { (($x | ForEach-Object { $_.T }) -join '').Length | Should -BeLessThan $W }
    }
    It 'one line for a growing number' { Add-Feed $l (Get-Date) 'a 1' 'Gray' 'k'; $n = $l.Feed.Count; Add-Feed $l (Get-Date) 'a 2' 'Gray' 'k'; $l.Feed.Count | Should -Be $n; $l.Feed[$n - 1].Text | Should -Be 'a 2' }
    It 'understands <T>' -ForEach @(@{ T = 'L1'; Kind = 'Changes' }, @{ T = 'l 1'; Kind = 'Changes' }, @{ T = 'L'; Kind = 'Changes' }, @{ T = 't'; Kind = 'Own' }, @{ T = '1'; Kind = 'Win32' }, @{ T = 'L99'; Kind = 'Stay' }, @{ T = 'LibreOffice'; Kind = 'Name' }) {
        $r = Resolve-LiveCommand $l $T; $r.Kind | Should -Be $Kind; if ($Kind -in 'Changes', 'Win32') { $r.Value | Should -Be $AppA }
    }
}

Describe 'What an installation changes' {
    BeforeAll {
        Import-ChangeSource
        function New-Fact { param([string]$Group, [string]$State, [string]$Kind, [string]$Path, [string]$Detail = '', [string]$Version = '', [long]$Size = 1000, [bool]$Late = $false, [string]$Bits = '')
            $f = New-Object IntuneAppWatch.FileFact; $f.Group = $Group; $f.State = $State; $f.Kind = $Kind; $f.Path = $Path; $f.Folder = $(if ($Group -eq 'File') { [IntuneAppWatch.Files]::Group($Path) } else { $Kind }); $f.Detail = $Detail; $f.Version = $Version; $f.Size = $Size; $f.Late = $Late; $f.Bits = $Bits; $f.Time = [datetime]'2026-12-10 10:00:30'; $f }
        function New-TestRecord { param([object[]]$Items, [object[]]$Programs = @(), [string]$Action = 'Install', [string]$Id = 'own-1', [datetime]$Start = '2026-12-10 10:00:00', [string]$Name = 'Contoso Reader')
            $l = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'; foreach ($i in $Items) { $l.Add($i) }
            [pscustomobject]@{ Id = $Id; Name = $Name; Kind = 'Win32'; Action = $Action; Start = $Start; End = $Start.AddMinutes(1); From = $Start; To = $Start.AddMinutes(2); ExitCode = '0'; Context = 'System'; Limit = 60; Live = $true; Complete = $true; Before = $true; Admin = $true; Programs = $Programs; Items = $l; File = '' } }
        function New-TestProgram { param([hashtable]$Set) $p = @{ Name = 'Contoso Reader'; Version = '1.0.5'; Publisher = 'Contoso'; Key = 'ContosoReader'; Path = 'x'; Is32 = $false; User = $false; Msi = $false; Hidden = $false; Uninstall = ''; Quiet = ''; Icon = ''; Folder = ''; SizeKB = '100' }; foreach ($k in $Set.Keys) { $p[$k] = $Set[$k] }; [pscustomobject]$p }
        $script:ownSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    }
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-Item -ItemType Directory $d) }

    It 'notes new, changed, removed, temporary and moved files while they are written' {
        $in = Join-Path $d 'app'; [void](New-Item -ItemType Directory "$d\side\deep" -Force); [void](New-Item -ItemType Directory $in); 'a' | Set-Content "$in\old.txt"; 'b' | Set-Content "$in\gone.txt"; 'm' | Set-Content "$d\side\deep\moved.dll"
        $t = New-Object IntuneAppWatch.FileTrace -ArgumentList ([string[]]@($in)), '^$'
        try {
            Start-Sleep -Milliseconds 200; $from = Get-Date; 'x' | Set-Content "$in\new.dll"; 'y' | Add-Content "$in\old.txt"; Remove-Item "$in\gone.txt"; 'z' | Set-Content "$in\short.tmp"; Remove-Item "$in\short.tmp"; Move-Item "$d\side" "$in\moved"; $end = Get-Date
            Start-Sleep -Seconds 3; 'l' | Set-Content "$in\late.exe"; Start-Sleep -Milliseconds 500; $r = $t.Get($from, (Get-Date), $end, [datetime[]]@()); $h = @{}; foreach ($i in $r.Items) { $h[(Split-Path $i.Path -Leaf)] = $i }
        } finally { $t.Dispose() }
        $h['new.dll'].State | Should -Be 'New'; $h['old.txt'].State | Should -Be 'Changed'; $h['gone.txt'].State | Should -Be 'Removed'; $h['short.tmp'].State | Should -Be 'Temporary'; $h['moved.dll'].State | Should -Be 'New'
        $h['late.exe'].Late | Should -BeTrue; $h['new.dll'].Late | Should -BeFalse; $h.ContainsKey('moved') | Should -BeFalse
    }
    It 'takes another installation shortly before not for a foreign program' {
        $t = New-Object IntuneAppWatch.FileTrace -ArgumentList ([string[]]@($d)), '^$'
        try { Start-Sleep -Milliseconds 200; $a = Get-Date; 'x' | Set-Content "$d\a.dll"; Start-Sleep -Milliseconds 300; $b = Get-Date; Remove-Item "$d\a.dll"; Start-Sleep -Milliseconds 300; $c = Get-Date
            $t.Get($b, $c, $c, [datetime[]]@()).Items[0].Noise | Should -BeTrue; $r = $t.Get($b, $c, $c, [datetime[]]@($a, $b)); $r.Items[0].Noise | Should -BeFalse; $r.Items[0].State | Should -Be 'Removed' } finally { $t.Dispose() }
    }
    It 'finds files afterwards by their creation time' {
        # Windows stamps files some milliseconds behind the clock, so the start gets a margin.
        $from = (Get-Date).AddSeconds(-1); 'x' | Set-Content "$d\new.dll"; $to = (Get-Date).AddSeconds(1); $old = "$d\old.dll"; 'x' | Set-Content $old; (Get-Item $old).CreationTime = $from.AddDays(-1); (Get-Item $old).LastWriteTime = $from.AddDays(-1)
        $r = [IntuneAppWatch.Files]::Search([string[]]@($d), '^$', $from, $to, $to, 10); @($r.Items).Count | Should -Be 1; $r.Items[0].Path | Should -Be "$d\new.dll"; $r.Complete | Should -BeTrue
    }
    It 'reads version, manufacturer and bits of a DLL' { Copy-Item "$env:windir\System32\version.dll" "$d\v.dll"; $l = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'; $l.Add((New-Fact 'File' 'New' '' "$d\v.dll")); [IntuneAppWatch.Files]::Describe($l, 5); $l[0].Version | Should -Match '^\d+\.\d+\.\d+\.\d+$'; $l[0].Company | Should -Match 'Microsoft'; $l[0].Bits | Should -BeIn 'x64', 'ARM64'; $l[0].Kind | Should -Be 'DLL' }
    It '<P> is <Skip>' -ForEach @(
        @{ P = 'C:\Program Files\Contoso\a.dll'; Skip = 'shown' }, @{ P = 'C:\Windows\System32\a.dll'; Skip = 'shown' }, @{ P = 'C:\Windows\System32\drivers\a.sys'; Skip = 'shown' }, @{ P = 'C:\Windows\System32\Tasks\Contoso\Update'; Skip = 'shown' }
        @{ P = 'C:\Users\Public\Desktop\a.lnk'; Skip = 'shown' }, @{ P = 'C:\Users\x\AppData\Local\Programs\App\a.exe'; Skip = 'shown' }, @{ P = 'C:\Users\x\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\a.lnk'; Skip = 'shown' }
        @{ P = 'C:\ProgramData\Contoso\a.ini'; Skip = 'shown' }, @{ P = 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\a.lnk'; Skip = 'shown' }, @{ P = 'C:\Windows\Installer\1a.msi'; Skip = 'shown' }, @{ P = 'C:\Windows\System32\config\systemprofile\AppData\Local\Contoso\a.ini'; Skip = 'shown' }
        @{ P = 'C:\Windows\Prefetch\A.pf'; Skip = 'left out' }, @{ P = 'C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\a.log'; Skip = 'left out' }, @{ P = 'C:\Windows\System32\config\SOFTWARE.LOG1'; Skip = 'left out' }, @{ P = 'C:\Windows\CCM\Logs\a.log'; Skip = 'left out' }
        @{ P = 'C:\Users\x\AppData\Local\Microsoft\Edge\User Data\a'; Skip = 'left out' }, @{ P = 'C:\$Recycle.Bin\a'; Skip = 'left out' }, @{ P = 'C:\Windows\SoftwareDistribution\a'; Skip = 'left out' }
    ) { [regex]::IsMatch($P, $script:FileSkip, 'IgnoreCase') | Should -Be ($Skip -eq 'left out') }
    It 'puts <P> into the area <Area>' -ForEach @(
        @{ P = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\X'; Area = 'Installed program' }, @{ P = 'HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Area = 'Autostart' }, @{ P = 'HKLM\SYSTEM\CurrentControlSet\Services\ContosoSvc'; Area = 'Service' }
        @{ P = 'HKLM\SYSTEM\CurrentControlSet\Services\bam\State'; Area = 'Windows' }, @{ P = 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'; Area = 'Environment' }, @{ P = 'HKLM\SOFTWARE\Classes\CLSID\{1}'; Area = 'COM' }, @{ P = 'HKLM\SOFTWARE\Classes\.abc'; Area = 'File type or link' }
        @{ P = 'HKLM\SOFTWARE\Policies\Contoso'; Area = 'Policy' }, @{ P = 'HKLM\SOFTWARE\Contoso\Reader'; Area = 'Program settings' }, @{ P = 'HKLM\SOFTWARE\Microsoft\Office\Outlook\Addins\Contoso'; Area = 'Office add-in' }, @{ P = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\X'; Area = 'Windows' }
    ) { [IntuneAppWatch.RegScan]::Area($P) | Should -Be $Area }
    It 'sees new, changed and removed registry keys, and hides license keys' {
        $k = "HKCU:\Software\IawPester$PID"; $place = [string[]]@("HKU\$ownSid\Software\IawPester$PID")
        try {
            [void](New-Item "$k\Old" -Force); [void](New-Item "$k\Gone\Below" -Force); Start-Sleep -Milliseconds 50; $a = [IntuneAppWatch.RegScan]::Start($place); $a.Wait(20) | Should -BeTrue
            Start-Sleep -Milliseconds 50; $from = Get-Date; [void](New-Item "$k\New"); Set-ItemProperty "$k\New" 'LicenseKey' 'ABC-123'; Set-ItemProperty "$k\New" 'Folder' 'C:\x'; Set-ItemProperty "$k\Old" 'v' 1; Remove-Item "$k\Gone" -Recurse
            $b = [IntuneAppWatch.RegScan]::Start($place); $b.Wait(20) | Should -BeTrue; $r = $b.Compare($a, $from, (Get-Date), (Get-Date), [datetime[]]@($from.AddHours(-1), (Get-Date))); [IntuneAppWatch.RegScan]::Describe($r, 5)
        } finally { Remove-Item $k -Recurse -Force }
        $h = @{}; foreach ($i in $r) { $h[(Split-Path $i.Path -Leaf)] = $i }
        $h['New'].State | Should -Be 'New'; $h['Old'].State | Should -Be 'Changed'; $h['Gone'].State | Should -Be 'Removed'; $h['Gone'].Detail | Should -Match '1 key'; $h['New'].Detail | Should -Match 'Folder = C:\\x'; $h['New'].Detail | Should -Not -Match 'ABC-123'
        $w = $b.Compare($null, $from, (Get-Date), (Get-Date), [datetime[]]@()); @($w | Where-Object { $_.State -ne 'Written' }).Count | Should -Be 0; @($w).Count | Should -BeGreaterThan 0
    }
    It 'compares services, PATH and other settings' {
        $a = New-Object IntuneAppWatch.SystemState; $b = New-Object IntuneAppWatch.SystemState; $a.Items["Service`tOld"] = 'manual'; $b.Items["Service`tOld"] = 'automatic'; $a.Items["PATH`tMachine: C:\gone"] = ''; $b.Items["Autostart`tAll users, Run: X"] = 'x.exe'
        $r = @($b.Compare($a, (Get-Date))); $r.Count | Should -Be 3; ($r | Where-Object { $_.Kind -eq 'Service' }).Detail | Should -Match 'before: manual'; ($r | Where-Object { $_.Kind -eq 'PATH' }).State | Should -Be 'Removed'; ($r | Where-Object { $_.Kind -eq 'Autostart' }).State | Should -Be 'New'
    }
    It 'reads the real state of this device without an error' { $s = [IntuneAppWatch.SystemState]::Read(); @($s.Items.Keys | Where-Object { $_ -like "Service`t*" }).Count | Should -BeGreaterThan 20; @($s.Items.Keys | Where-Object { $_ -like "PATH`t*" }).Count | Should -BeGreaterThan 0 }
    It 'saves and reads a list without loss' {
        $r = New-TestRecord @((New-Fact 'File' 'New' 'DLL' 'C:\Program Files\C\a.dll' "tab`there" '1.2' 5 $true 'x64')) @((New-TestProgram @{ Msi = $true }))
        $s = Save-ChangeRecord $r $d; $s.File | Should -Exist; $x = Find-ChangeRecord $d 'own-1' $r.Start; $x.Name | Should -Be 'Contoso Reader'; $x.Start | Should -Be $r.Start; $x.Programs[0].Msi | Should -BeTrue
        $i = $x.Items[0]; $i.Path | Should -Be 'C:\Program Files\C\a.dll'; $i.Detail | Should -Be 'tab here'; $i.Late | Should -BeTrue; $i.Size | Should -Be 5; $i.Time | Should -Be $r.Items[0].Time; Find-ChangeRecord $d 'own-1' $r.Start.AddHours(1) | Should -BeNullOrEmpty
    }
    It 'keeps the newest 10 lists of an app' { 1..12 | ForEach-Object { [void](Save-ChangeRecord (New-TestRecord @() @() 'Install' 'own-1' ([datetime]'2026-12-10').AddHours($_)) $d) }; [void](Save-ChangeRecord (New-TestRecord @() @() 'Install' 'own-2') $d); @(Get-ChangeHead $d 'own-1').Count | Should -Be 10; @(Get-ChangeHead $d 'own-1')[0].Start.Hour | Should -Be 12; @(Get-ChangeHead $d 'own-2').Count | Should -Be 1 }
    It 'shows what an uninstallation leaves behind' {
        'x' | Set-Content "$d\stays.dll"; $in = New-TestRecord @((New-Fact 'File' 'New' 'DLL' "$d\stays.dll"), (New-Fact 'File' 'New' 'DLL' "$d\gone.dll"), (New-Fact 'System' 'New' 'Service' 'IawNoSuchService'))
        # The test folder is below Temp, and temporary files do not count as left behind.
        $left = [IntuneAppWatch.ChangeFile]::StillThere($in.Items, (New-Object IntuneAppWatch.SystemState)); if ($d -match '\\Temp\\') { $left.Count | Should -Be 0 } else { $left.Count | Should -Be 1 }
        $st = New-Object IntuneAppWatch.SystemState; $st.Items["Service`tIawNoSuchService"] = 'automatic'; $left = [IntuneAppWatch.ChangeFile]::StillThere($in.Items, $st); @($left | Where-Object { $_.Kind -eq 'Service' }).Count | Should -Be 1
        $never = New-TestRecord @() @() 'Uninstall' 'own-9'; $never = Save-ChangeRecord $never $d; "$((Get-PackageAdvice $never).Checks.Text)" | Should -Match 'not known'
        [void](Save-ChangeRecord $in $d); $u = Save-ChangeRecord (New-TestRecord @() @() 'Uninstall' 'own-1' ([datetime]'2026-12-10 11:00:00')) $d; "$((Get-PackageAdvice $u).Checks.Text)" | Should -Match 'Clean uninstallation'
    }
    It 'knows start and end of every installation and stops before the next app' {
        [void](New-FakeLog $d ($Begin + '[Win32App] ===Step=== Execute retry 0' + '+30' + '[Win32App] lpExitCode 0' + $Found + '+10' + ($Begin | ForEach-Object { $_.Replace('{A}', '{B}') }) + '[Win32App] ===Step=== Execute retry 0' + '+5'))
        $l = New-LiveList (New-Session $d 30) 7; $a = @(Get-Installation $l); $a.Count | Should -Be 2; $a[0].Id | Should -Be $AppA; ($a[0].End - $a[0].Start).TotalSeconds | Should -Be 31; $a[0].To | Should -Be $a[1].Start; $a[1].End | Should -BeNullOrEmpty; $a[1].To | Should -BeNullOrEmpty
    }
    It 'suggests a detection rule and uninstall command: <What>' -ForEach @(
        @{ What = 'MSI'; Set = @{ Msi = $true; Key = '{AAAAAAAA-1111-4111-8111-111111111111}' }; Rule = 'Type MSI.*1\.0\.5'; Cmd = '^msiexec /x "\{AAAAAAAA-.*" /qn /norestart$' }
        @{ What = '32-bit EXE'; Set = @{ Is32 = $true; Quiet = '"C:\x\u.exe" /S' }; Rule = 'Type Registry.*Uninstall\\ContosoReader.*1\.0\.5.*clients: Yes'; Cmd = '/S$' }
        @{ What = 'Inno Setup'; Set = @{ Uninstall = '"C:\x\unins000.exe"' }; Rule = 'clients: No'; Cmd = '/VERYSILENT' }
    ) {
        $a = Get-PackageAdvice (New-TestRecord @((New-Fact 'File' 'New' 'Program' 'C:\Program Files\Contoso\reader.exe' '' '1.0.5.0'), (New-Fact 'File' 'New' 'Program' 'C:\Program Files\Contoso\updater.exe' '' '9.9.9.9' 99999)) @((New-TestProgram $Set)))
        ($a.Facts | Where-Object { $_.Name -eq 'Detection rule (recommended)' }).Value | Should -Match $Rule; ($a.Facts | Where-Object { $_.Name -eq 'Uninstall command' }).Value | Should -Match $Cmd; ($a.Facts | Where-Object { $_.Name -like '*alternative*' }).Value | Should -Match 'reader\.exe'
    }
    It 'warns about <What>' -ForEach @(
        @{ What = 'an updater'; Fact = @('System', 'New', 'Service', 'ContosoUpdate'); Text = 'own updater' }, @{ What = 'a root certificate'; Fact = @('System', 'New', 'Certificate', 'Trusted root: 1', 'CN=Contoso'); Text = 'CN=Contoso' }
        @{ What = 'an open port'; Fact = @('System', 'New', 'Firewall rule', 'Contoso (incoming, TCP 80)'); Text = 'incoming connections' }, @{ What = 'a desktop shortcut'; Fact = @('File', 'New', 'Shortcut', 'C:\Users\Public\Desktop\a.lnk'); Text = 'Desktop shortcut' }
        @{ What = 'a DLL written late'; Fact = @('File', 'New', 'DLL', 'C:\Program Files\C\a.dll', '', '1', 5, $true); Text = 'after the installer had already returned' }, @{ What = 'a replaced system DLL'; Fact = @('File', 'Changed', 'DLL', 'C:\Windows\System32\a.dll'); Text = 'Shared files were replaced' }
        @{ What = 'files for SYSTEM only'; Fact = @('File', 'New', 'Other', 'C:\Windows\System32\config\systemprofile\AppData\Local\C\a.ini'); Text = 'profile of SYSTEM' }, @{ What = 'a restart'; Fact = @('System', 'New', 'Waits for a restart', 'C:\x.dll'); Text = 'restart is needed' }
    ) { $f = New-Fact @Fact; "$((Get-PackageAdvice (New-TestRecord @($f))).Checks.Text)" | Should -Match $Text }
    It 'writes a report without foreign HTML and a safe Excel list' {
        $f = Save-ChangeReport (New-TestRecord @((New-Fact 'File' 'New' 'DLL' 'C:\Program Files\<script>alert(1)</script>\a.dll' '' '=cmd|1'), (New-Fact 'Registry' 'New' 'Program settings' 'HKLM\SOFTWARE\C' 'a = <b>')) @()) $d
        $h = Get-Content $f -Raw; $h | Should -Not -Match '<script>alert'; $h | Should -Match '&lt;script&gt;alert'; $h | Should -Match "default-src 'none'"; $h | Should -Match 'Registry keys \(1\)'
        $c = Get-Content ([IO.Path]::ChangeExtension($f, '.csv')) -Raw; $c | Should -Match "'=cmd"; $c | Should -Match 'HKLM\\SOFTWARE\\C'
    }
    It 'adds the changes to the normal report' { [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 0' + $Found)); $r = Get-Result $d 'contoso' '2026-12-10 10:05:00'; $s = $r.Session; $an = Invoke-Analysis $s $r.State $r.Verdict; $an.Changes = New-TestRecord @((New-Fact 'File' 'New' 'DLL' 'C:\Program Files\C\a.dll')); $an.ChangeLink = 'a b.html'; $h = Get-Content (New-HtmlReport $an "$d\r.html") -Raw; $h | Should -Match 'What this installation changed'; $h | Should -Match 'href="a%20b\.html"' }
    It 'does not search this device for logs of another device' { Mock Search-ChangeRecord { throw 'must not run' }; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 0')); $l = New-LiveList (New-Session $d 30) 7; Show-ChangeReport $l $AppA $d $d -NoOpen | Should -BeNullOrEmpty; Should -Invoke Search-ChangeRecord -Times 0 }
    Context 'What was checked' {
        BeforeAll { function Get-Note { param([string[]]$Steps, [object[]]$Policies = @((New-FakePolicy))) $f = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $f $Steps $Policies); $s = New-Session $f 30; $s.Live = $true; $l = New-LiveList $s 7; (Find-AppChange $l $AppA $f -NoSearch) } }
        It 'says why there are no changes: <N>' -ForEach @(
            @{ N = 'already installed'; S = 1; T = '^Nothing was changed\. The app was already installed, so Intune did not start the installer\. The installation logs go back to 10 Dec 10:00\.$' }
            @{ N = 'requirements'; S = 2; T = '^Nothing was changed\. The device does not meet the requirements' }
            @{ N = 'check failed'; S = 3; T = '^Nothing was changed\. Intune could not check the app, so it never started the installer' }
            @{ N = 'not started yet'; S = 4; T = '^Nothing was changed so far' }
            @{ N = 'overwritten'; S = 5; T = 'on 9 Dec 2026, but the log lines of that installation are already overwritten' }) {
            $steps = switch ($S) { 1 { $Begin[0], $Found } 2 { $Begin[0], $Begin[1], '[Win32App][ApplicabilityActionHandler] Applicability check for policy with id: {A} resulted in action status: Success and applicability state: MinimumOSVersionNotMet.' }
                3 { $Begin[0], '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Failed and detection state: NotComputed.' } 4 { $Begin }
                5 { $Begin + '[Win32App][GRSManager] App with id: {A} is not expired. | Hash = abc | GRSTimeUTC = 12/9/2026 2:27:23 AM' } }
            $r = Get-Note $steps; $r.Record | Should -BeNullOrEmpty; $r.CanSearch | Should -BeFalse; $r.Note | Should -Match $T
        }
        It 'lists logs, event logs, registry, files and DLLs with numbers' {
            [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 0' + $Found)); $r = Get-Result $d 'contoso' '2026-12-10 10:05:00'; $an = Invoke-Analysis $r.Session $r.State $r.Verdict
            (Get-CheckedList $an $null | Where-Object { $_.Area -eq 'Logs' }).Detail | Should -Match 'AppWorkload\.log \(\d+\)'; (Get-CheckedList $an $null).Text | Should -Contain 'Not checked, because the logs were copied from another device'
            $an.Live = $true; $an.EventsNotReadable = @('AppLocker'); $an.Events = @((New-Object psobject -Property @{ Time = [datetime]'2026-12-10 10:00:30'; Log = 'Application'; Id = 1; Level = 'Error'; Provider = 'x'; Message = 'a'; Related = $true; Block = $false }), (New-Object psobject -Property @{ Time = [datetime]'2026-12-10 10:00:31'; Log = 'Application'; Id = 2; Level = 'Error'; Provider = 'x'; Message = 'b'; Related = $false; Block = $false }))
            $late = New-Fact 'File' 'Changed' 'Other' 'C:\Foreign\x.dat'; $late.Noise = $true
            $l = Get-CheckedList $an (New-TestRecord @((New-Fact 'File' 'New' 'DLL' 'C:\Program Files\C\a.dll'), (New-Fact 'File' 'New' 'Program' 'C:\Program Files\C\a.exe'), (New-Fact 'Registry' 'New' 'Program settings' 'HKLM\SOFTWARE\C'), $late)); $t = ($l | ForEach-Object { "$($_.Area): $($_.Text) | $($_.Detail)" }) -join "`n"
            $t | Should -Match 'Event Viewer: \d+ event logs, 2 events, 1 of them about this app \| .*Events in: Application \(2\)\. Nothing in: .*Device Management \(Admin\)'; $t | Should -Match 'Event Viewer: Not readable: AppLocker'; $t | Should -Not -Match 'Nothing in:[^\n]*AppLocker'
            $t | Should -Match 'Files and DLLs: 2 files changed, 1 DLL and 1 program or driver file among them \| All local drives, noted live'; $t | Should -Match 'Registry changes: 1 key \| HKLM\\SOFTWARE, Services'; $t | Should -Match 'Windows settings: 0 changes'; $t | Should -Match 'Not counted: 1 change of Windows or of other programs \| C:\\Foreign'
            $b = Get-CheckedBlock $l; $b.Title | Should -Be 'What was checked'; $b.Lines.Count | Should -Be @($l).Count
            $h = Get-Content (New-HtmlReport $an "$d\r.html") -Raw; $h | Should -Match '<h2>What was checked</h2>'; $h | Should -Match 'Not readable: AppLocker'
        }
        It 'does not say that files were compared when the tool was not recording' {
            $x = New-TestRecord @((New-Fact 'File' 'New' 'DLL' 'C:\Program Files\C\a.dll')); $x.Live = $false; $x.Before = $false; $x.Complete = $false; $x.Admin = $false; $t = (Get-CheckedList $null $x | ForEach-Object { "$($_.Area): $($_.Text) | $($_.Detail)" }) -join "`n"
            $t | Should -Match 'searched afterwards'; $t | Should -Match 'files can be missing'; $t | Should -Match 'Windows settings: Not compared'; $t | Should -Match 'your own user\. Keys written in that time'
        }
        It 'shows the time, and says when nothing was changed' {
            $b = @(Get-ChangeBlock (New-TestRecord @() @([pscustomobject]@{}))); $b[0].Lines[0].Text | Should -Be '10 Dec 10:00:00 to 10:01:00'; $b[0].Lines[1].Text | Should -Match '^No file, registry key'; @($b.Lines | Where-Object { $_.Sub -eq 'Installed program' }).Count | Should -Be 0
            $x = New-TestRecord @((New-Fact 'File' 'New' 'DLL' 'C:\Program Files\C\a.dll'), (New-Fact 'System' 'New' 'Service' 'ContosoSvc')); $x | Add-Member Repair $true; $b = @(Get-ChangeBlock $x); $b[0].Title | Should -Be 'This repair'; $b[0].Lines.Text | Should -Contain '1 Windows setting'; $b[0].Lines[1].Text | Should -Match '^1 new file'
        }
    }
    It 'does not record an installation that ran before the tool was started' {
        [void](New-FakeLog $d ($Begin + '[Win32App] ===Step=== Execute retry 0' + '[Win32App] lpExitCode 0' + $Found)); $l = New-LiveList (New-Session $d 30) 7
        $script:Recorder = [pscustomobject]@{ Folder = $d; Started = (Get-Date); Job = $null; Done = @{}; Checked = (Get-Date); Own = @(); States = @(); Scans = @([pscustomobject]@{ Done = $false; Finished = (Get-Date) }) }
        try { Mock Get-InstallFile { throw 'must not run' }; { Update-Recorder $l } | Should -Not -Throw; $script:Recorder.Job | Should -BeNullOrEmpty } finally { $script:Recorder = $null }
    }
}

Describe 'Suspected file' {
    BeforeAll {
        function New-Ev { param($Provider, $Id, $Message, $Data = @(), $Log = 'Application', [switch]$Block, [bool]$Related = $false, $Time = '2026-12-10 10:00:40') [pscustomobject]@{ Time = [datetime]$Time; Log = $Log; Id = $Id; Level = 'Error'; Provider = $Provider; Data = @($Data); Message = $Message; Related = $Related; Block = [bool]$Block } }
        function New-Popup { param($Title, $Text, $Time = '2026-12-10 10:00:40') New-Ev 'Application Popup' 26 "Application popup: $Title : $Text" @($Title, $Text) 'System' -Time $Time }
        function New-An {
            param($Events = @(), $Logs = @(), $Changes = $null, $Code = 1603, $Setup = 'ContosoReader.exe', $Stage = 'Installer', $Headline = 'x', [bool]$Live = $true)
            $s = New-AppState ([pscustomobject](New-FakePolicy -Setup $Setup)); $s.Policy.InstallCommandLine = "$Setup /S"
            $why = New-Object System.Collections.Generic.List[string]; $fix = New-Object System.Collections.Generic.List[string]
            $v = [pscustomobject]@{ Status = 'FAILED'; Headline = $Headline; Why = $why; Fix = $fix; Code = $(if ($Code) { Get-ErrorInfo $Code }); Stage = $Stage; Final = $true; Tested = $true; From = [datetime]'2026-12-10 10:00:00'; To = [datetime]'2026-12-10 10:01:00' }
            [pscustomobject]@{ State = $s; Verdict = $v; Live = $Live; IsAdmin = $false; Rules = @(); ScriptRun = $null; PackageLogs = @($Logs); Events = @($Events); EventsNotReadable = @(); Registry = @(); Installed = @(); Coverage = @(); Related = @(); Web = $null; Ai = $null; Known = $null; Saved = ''; Changes = $Changes; ChangeLink = ''; Suspect = $null }
        }
        function New-Log { param($Text, $Kind = 'MSI log') [pscustomobject]@{ File = 'x.log'; Name = 'x.log'; Time = [datetime]'2026-12-10 10:01:00'; InWindow = $true; Kind = $Kind; Code = $null; ExitCode = $null; Lines = @(); Files = @(Get-LogSuspect $Text $Kind 'x.log') } }
        function New-Rec {
            param([object[]]$Rows, [bool]$Live = $true)
            Import-ChangeSource; $l = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'
            foreach ($r in $Rows) { $f = New-Object IntuneAppWatch.FileFact; $f.Path = $r[0]; $f.State = $r[1]; $f.Kind = [IntuneAppWatch.Files]::KindOf($r[0]); if ($r.Count -gt 2) { $f.Version = $r[2]; $f.Bits = $r[3] }; $l.Add($f) }
            [pscustomobject]@{ Items = $l; Live = $Live; Name = 'x'; Start = [datetime]'2026-12-10 10:00:00' }
        }
        $script:Gone = 'The code execution cannot proceed because {0} was not found. Reinstalling the program may fix this problem. '
        $script:BadImage = '{0} is either not designed to run on Windows or it contains an error. Try installing the program again using the original installation media or contact your system administrator or the software vendor for support. Error status 0xc000012f. '
    }
    Context 'Application Popup' {
        It 'names the missing DLL of the own setup with high certainty' {
            $s = Get-Suspect (New-An (New-Popup 'ContosoReader.exe - System Error' ($Gone -f 'zzqcore.dll')))
            $s.Named | Should -BeTrue; $s.Name | Should -Be 'zzqcore.dll'; $s.Kind | Should -Be 'Missing'; $s.Certainty | Should -Be 'high'
            $s.Line | Should -Be 'zzqcore.dll was not found when ContosoReader.exe started.'; $s.Source | Should -Match 'Application Popup 26'
            ($s.Checks -join ' ') | Should -Match 'On the device now: zzqcore.dll is missing'
        }
        It 'is less certain when the program is only a usual setup program' { (Get-Suspect (New-An (New-Popup 'msiexec.exe - System Error' ($Gone -f 'zzqcore.dll')))).Certainty | Should -Be 'medium' }
        It 'is not certain when another program shows the message' { $s = Get-Suspect (New-An (New-Popup 'Fabrikam.exe - System Error' ($Gone -f 'zzqcore.dll'))); $s.Certainty | Should -Be 'low'; Get-CertaintyText 'low' | Should -Match 'another program' }
        It 'trusts the message when the exit code says the same' { (Get-Suspect (New-An (New-Popup 'part2.exe - System Error' ($Gone -f 'zzqcore.dll')) -Code '-1073741515')).Certainty | Should -Be 'high' }
        It 'knows who brings <File>' -ForEach @(
            @{ File = 'VCRUNTIME140.dll'; Owner = 'v14 Redistributable' }, @{ File = 'VCRUNTIME140_1.dll'; Owner = 'v14 Redistributable' }, @{ File = 'MSVCP140_ATOMIC_WAIT.dll'; Owner = 'v14 Redistributable' }, @{ File = 'mfc140u.dll'; Owner = 'v14 Redistributable' }
            @{ File = 'MSVCR120.dll'; Owner = '2013' }, @{ File = 'msvcp110.dll'; Owner = '2012' }, @{ File = 'MSVCR100.dll'; Owner = '2010' }, @{ File = 'mfc90u.dll'; Owner = '2008' }, @{ File = 'VCRUNTIME140D.dll'; Owner = 'debug' }, @{ File = 'ucrtbased.dll'; Owner = 'debug' }, @{ File = 'd3dx9_43.dll'; Owner = 'DirectX' }
        ) { $s = Get-Suspect (New-An (New-Popup 'ContosoReader.exe - System Error' ($Gone -f $File))); $s.Name | Should -Be $File; ($s.Fix -join ' ') | Should -Match ([regex]::Escape($Owner)) }
        It 'understands a damaged file and a wrong version' {
            $s = Get-Suspect (New-An (New-Popup 'ContosoReader.exe - Bad Image' ($BadImage -f 'C:\Program Files\Zzq App\zzq core.dll'))); $s.Name | Should -Be 'zzq core.dll'; $s.Path | Should -Be 'C:\Program Files\Zzq App\zzq core.dll'; $s.Kind | Should -Be 'Broken'
            $s = Get-Suspect (New-An (New-Popup 'ContosoReader.exe - Entry Point Not Found' 'The procedure entry point DoIt could not be located in the dynamic link library C:\Zzq\zzqcore.dll. ')); $s.Kind | Should -Be 'Version'; $s.Name | Should -Be 'zzqcore.dll'
        }
        It 'works with a German message' { $s = Get-Suspect (New-An (New-Popup 'ContosoReader.exe - Systemfehler' "Die Codeausf$([char]252)hrung kann nicht fortgesetzt werden, da zzqcore.dll nicht gefunden wurde. Durch eine Neuinstallation des Programms kann das Problem m$([char]246)glicherweise behoben werden.")); $s.Name | Should -Be 'zzqcore.dll'; $s.Kind | Should -Be 'Missing' }
        It 'says that a hidden message can stop the installer' { ((Get-Suspect (New-An (New-Popup 'ContosoReader.exe - System Error' ($Gone -f 'zzqcore.dll')) -Code $null -Headline 'The installer did not finish within 60 minutes')).Hints -join ' ') | Should -Match 'waits? for a click' }
        It 'ignores what happened before the installation' { (Get-Suspect (New-An (New-Popup 'ContosoReader.exe - System Error' ($Gone -f 'zzqcore.dll') '2026-12-10 09:58:30'))).Named | Should -BeFalse }
    }
    Context 'Reading the events' {
        It 'asks Windows for the event and keeps the fields' {
            Mock Get-WinEvent { if ($FilterHashtable.ProviderName -eq 'Application Popup') {
                    [pscustomobject]@{ LogName = 'System'; RecordId = 1; Id = 26; ProviderName = 'Application Popup'; TimeCreated = (Get-Date); LevelDisplayName = 'Information'; Message = 'Application popup: a.exe - System Error : b.dll was not found'; Properties = @([pscustomobject]@{ Value = 'a.exe - System Error' }, [pscustomobject]@{ Value = 'b.dll was not found' }) }
                    [pscustomobject]@{ LogName = 'System'; RecordId = 2; Id = 26; ProviderName = 'Application Popup'; TimeCreated = (Get-Date); LevelDisplayName = 'Information'; Message = 'Application popup: Windows - Low On Registry Space : The system has reached the maximum size'; Properties = @() } } }
            $r = Get-RelatedEvent (New-AppState ([pscustomobject](New-FakePolicy))) (Get-Date).AddHours(-1) (Get-Date)
            $r.Events.Count | Should -Be 1; $r.Events[0].Provider | Should -Be 'Application Popup'; $r.Events[0].Data[0] | Should -Be 'a.exe - System Error'
        }
    }
    Context 'Other sources' {
        It 'names the crashed file of the app, but not a part of Windows' {
            $crash = { param($mod, $modPath) New-Ev 'Application Error' 1000 'Faulting application' @('ContosoReader.exe', '1.0', 'x', $mod, '2.0', 'y', 'c0000005', '0', '1', '2', 'C:\Zzq\ContosoReader.exe', $modPath) }
            $s = Get-Suspect (New-An (& $crash 'zzqcore.dll' 'C:\Zzq\zzqcore.dll')); $s.Kind | Should -Be 'Crash'; $s.Name | Should -Be 'zzqcore.dll'; $s.Certainty | Should -Be 'medium'
            $s = Get-Suspect (New-An (& $crash 'ntdll.dll' 'C:\Windows\System32\ntdll.dll')); $s.Named | Should -BeFalse; ($s.Hints -join ' ') | Should -Match 'ntdll.dll, a part of Windows'
        }
        It 'ignores the crash of another program' { $s = Get-Suspect (New-An (New-Ev 'Application Error' 1000 'Faulting application' @('FabrikamViewer.exe', '7', 'x', 'FabrikamViewer.exe', '7', 'y', 'c0000409', '0', '1', '2', 'C:\Program Files\Fabrikam\FabrikamViewer.exe', 'C:\Program Files\Fabrikam\FabrikamViewer.exe'))); $s.Named | Should -BeFalse; $s.Hints.Count | Should -Be 0 }
        It 'reads the missing part from a .NET message' {
            $s = Get-Suspect (New-An (New-Ev '.NET Runtime' 1026 "Application: ContosoReader.exe Framework Version: v4.0.30319 Description: The process was terminated due to an unhandled exception. Exception Info: System.IO.FileNotFoundException: Could not load file or assembly 'Zzq.Core, Version=1.2.0.0, Culture=neutral, PublicKeyToken=null' or one of its dependencies. The system cannot find the file specified."))
            $s.Name | Should -Be 'Zzq.Core.dll'; $s.Kind | Should -Be 'Load'; $s.Certainty | Should -Be 'medium'; $s.Line | Should -Match 'or a file that it needs'
        }
        It 'does not invent a name when .NET gives none' { $s = Get-Suspect (New-An (New-Ev '.NET Runtime' 1026 'Application: ContosoReader.exe CoreCLR Version: 8.0.13 Exception Info: System.DllNotFoundException: Dll was not found. at Main()')); $s.Named | Should -BeFalse; ($s.Hints -join ' ') | Should -Match 'no file name' }
        It 'reads a missing Windows component' {
            $s = Get-Suspect (New-An (New-Ev 'SideBySide' 33 'Activation context generation failed for "C:\Zzq\ContosoReader.exe". Dependent Assembly Microsoft.VC90.CRT,processorArchitecture="x86",publicKeyToken="1fc8b3b9a1e18e3b",type="win32",version="9.0.99999.8" could not be found.'))
            $s.Name | Should -Be 'Microsoft.VC90.CRT'; $s.Kind | Should -Be 'Component'; ($s.Fix -join ' ') | Should -Match '2008'
        }
        It 'names the blocked file, not the program that wanted it' {
            $s = Get-Suspect (New-An (New-Ev 'Microsoft-Windows-CodeIntegrity' 3077 'x' @('57', '\Device\HarddiskVolume3\Zzq\zzqcore.dll', '50', '\Device\HarddiskVolume3\Windows\System32\msiexec.exe') 'App Control (WDAC)' -Block -Related $true))
            $s.Name | Should -Be 'zzqcore.dll'; $s.Kind | Should -Be 'Blocked'; $s.Path | Should -Be "$env:SystemDrive\Zzq\zzqcore.dll"
        }
        It 'reads errors of Windows Installer from the event log' { $s = Get-Suspect (New-An (New-Ev 'MsiInstaller' 11904 'Product: Contoso Reader -- Error 1904. Module C:\Zzq\zzq.ocx failed to register. HRESULT -2147024770. Contact your support personnel.' -Related $true)); $s.Name | Should -Be 'zzq.ocx'; $s.Kind | Should -Be 'RegisterNeeds'; $s.Certainty | Should -Be 'high'; $s.Source | Should -Match 'MsiInstaller 11904' }
    }
    Context 'Installer logs' {
        It 'reads <Name>' -ForEach @(
            @{ Name = '1722'; Line = 'MSI (s) (A4:B8) [10:00:00:123]: Product: Contoso -- Error 1722. There is a problem with this Windows Installer package. A program run as part of the setup did not finish as expected. Contact your support personnel or package vendor. Action InstallDriver, location: C:\Program Files\Contoso\drv setup.exe, command: /q'; File = 'drv setup.exe'; Kind = 'Started' }
            @{ Name = '1722 behind cmd.exe'; Line = 'Error 1722. Action RunIt, location: C:\Windows\System32\cmd.exe, command: /c "C:\Zzq\post.bat"'; File = 'post.bat'; Kind = 'Started' }
            @{ Name = '1723'; Line = 'Error 1723. There is a problem with this Windows Installer package. A DLL required for this install to complete could not be run. Action CheckIt, entry: Run, library: C:\Windows\Installer\MSI3F2A.tmp'; File = 'MSI3F2A.tmp'; Kind = 'Action' }
            @{ Name = '1904 in German'; Line = 'Fehler 1904. Modul C:\Zzq\zzq.ocx konnte nicht registriert werden. HRESULT -2147220473.'; File = 'zzq.ocx'; Kind = 'Register' }
            @{ Name = '1335'; Line = "Error 1335.The cabinet file 'Data1.cab' required for this installation is corrupt and cannot be used."; File = 'Data1.cab'; Kind = 'Source' }
            @{ Name = '1306'; Line = "Error 1306. Another application has exclusive access to the file 'C:\Zzq\a.exe'. Please shut down all other applications."; File = 'a.exe'; Kind = 'Locked' }
        ) { $x = @(Get-LogSuspect $Line 'MSI log' 'a.log'); $x.Count | Should -Be 1; $x[0].Name | Should -Be $File; $x[0].Kind | Should -Be $Kind }
        It 'does not read a file from lines without an error' {
            $t = "Property(S): X = C:\a.dll not found`r`nMSI (s): Executing op: FileCopy(SourceName=a.dll) not found error`r`nMSI (s): Note: 1: 2262 2: a.dll cannot be found error`r`nMainEngineThread is returning 1603`r`nMSI (s): Error 1603. Fatal error during installation setup.exe`r`nOld file C:\old.dll not found, nothing to remove (0 errors)`r`nLooking for b.dll ... not found"
            @(Get-LogSuspect $t 'MSI log' 'a.log').Count | Should -Be 0; @(Get-LogSuspect $t 'Installer log' 'a.log').Count | Should -Be 0
        }
        It 'reads the words of other installers' { $x = @(Get-LogSuspect "10:00 INFO start`r`n10:01 ERROR: Cannot load zzqcore.dll: The specified module could not be found." 'Installer log' 'a.log'); $x.Count | Should -Be 1; $x[0].Name | Should -Be 'zzqcore.dll'; $x[0].Certainty | Should -Be 'medium' }
        It 'reads a big log quickly' { $sb = New-Object Text.StringBuilder; 1..40000 | ForEach-Object { [void]$sb.AppendLine("MSI (s) (A4:B8) [10:00:00:123]: Executing op: FileCopy(SourceName=file$_.dll,SourceCabKey=x,DestName=file$_.dll,Attributes=512)") }; [void]$sb.AppendLine('Error 1904. Module C:\Zzq\zzq.ocx failed to register. HRESULT -1.'); $sw = [Diagnostics.Stopwatch]::StartNew(); @(Get-LogSuspect $sb.ToString() 'MSI log' 'a.log').Count | Should -Be 1; $sw.Elapsed.TotalSeconds | Should -BeLessThan 8 }
        It 'is filled for the logs of the app' { $d = Join-Path $TestDrive 'sus'; [void](New-Item -ItemType Directory $d); Set-Content "$d\ContosoReader.log" "=== Verbose logging started`r`nError 1904. Module C:\Zzq\zzq.ocx failed to register. HRESULT -1.`r`nReturn value 3"; $p = @(Get-PackageLog (New-AppState ([pscustomobject](New-FakePolicy))) $d @() (Get-Date).AddMinutes(-1) $null); $p.Count | Should -Be 1; @($p[0].Files)[0].Name | Should -Be 'zzq.ocx' }
    }
    Context 'Comparison with the file tracking' {
        BeforeAll { $script:Pop = { New-Popup 'ContosoReader.exe - System Error' ($Gone -f 'zzqcore.dll') } }
        It 'says when the installation did not write the file' { ((Get-Suspect (New-An (& $Pop) -Changes (New-Rec @(, @('C:\Zzq\a.dll', 'New'))))).Checks -join ' ') | Should -Match 'did not write zzqcore.dll' }
        It 'says when the file was removed again' { $c = (Get-Suspect (New-An (& $Pop) -Changes (New-Rec @(, @('C:\Zzq\zzqcore.dll', 'Temporary'))))).Checks -join ' '; $c | Should -Match 'removed it again: C:\\Zzq\\zzqcore.dll'; $c | Should -Match 'rollback' }
        It 'shows version and bits of the installed file' { $c = (Get-Suspect (New-An (& $Pop) -Changes (New-Rec @(, @('C:\Zzq\zzqcore.dll', 'New', '3.1.0.0', 'x86'))))).Checks -join ' '; $c | Should -Match 'installed by this app: C:\\Zzq\\zzqcore.dll \(version 3.1.0.0, 32-bit\)' }
        It 'recognises that only the other bit version is there' {
            $d = Join-Path $TestDrive 'bits'; [void](New-Item -ItemType Directory $d); Copy-Item "$env:windir\SysWOW64\where.exe" "$d\ContosoReader.exe"; Copy-Item "$env:windir\System32\version.dll" "$d\zzqcore.dll"
            $c = (Get-Suspect (New-An (& $Pop) -Changes (New-Rec @(@("$d\ContosoReader.exe", 'New'), @("$d\zzqcore.dll", 'New', '1.0', 'x64'))))).Checks -join ' '
            $c | Should -Match 'ContosoReader.exe is a 32-bit program'; $c | Should -Match 'only the 64-bit version is there, the 32-bit version is missing'
        }
        It 'uses the list to see that a program belongs to the app' { (Get-Suspect (New-An (New-Popup 'helper7.exe - System Error' ($Gone -f 'zzqcore.dll')) -Changes (New-Rec @(, @('C:\Zzq\helper7.exe', 'Temporary'))))).Certainty | Should -Be 'high' }
        It 'does not check this device for logs of another device' { $c = (Get-Suspect (New-An (& $Pop) -Live $false)).Checks -join ' '; $c | Should -Match 'from another device'; $c | Should -Not -Match 'On the device now' }
    }
    Context 'No guessing' {
        It 'says that nothing names a file and suggests Process Monitor' { $s = Get-Suspect (New-An); $s.Named | Should -BeFalse; $s.Line | Should -Match 'does not guess'; ($s.Fix -join ' ') | Should -Match 'Process Monitor'; ($s.Fix -join ' ') | Should -Match 'Process Name is ContosoReader.exe' }
        It 'suggests msiexec.exe for an MSI' { ((Get-Suspect (New-An -Setup 'a.msi')).Fix -join ' ') | Should -Match 'Process Name is msiexec.exe' }
        It 'explains the exit code without a name' { $s = Get-Suspect (New-An -Code '-1073741515'); $s.Named | Should -BeFalse; ($s.Hints -join ' ') | Should -Match 'DLL that the program needs was not found' }
        It 'stays silent when the cause is not a file (<Code>)' -ForEach @(@{ Code = 1618 }, @{ Code = 1602 }, @{ Code = 1625 }) { Get-Suspect (New-An -Code $Code) | Should -BeNullOrEmpty }
        It 'stays silent for detection and download errors' { Get-Suspect (New-An -Code '0x87D1041C' -Stage 'Detection') | Should -BeNullOrEmpty; Get-Suspect (New-An -Stage 'Download') | Should -BeNullOrEmpty }
        It 'prefers the certain file' { $s = Get-Suspect (New-An @((New-Popup 'Other.exe - System Error' ($Gone -f 'other.dll')), (New-Popup 'ContosoReader.exe - System Error' ($Gone -f 'zzqcore.dll')))); $s.Name | Should -Be 'zzqcore.dll'; ($s.Others -join ' ') | Should -Match 'other.dll' }
    }
    Context 'AI, report and database' {
        It 'tells the AI what is known' { $an = New-An (New-Popup 'ContosoReader.exe - System Error' ($Gone -f 'zzqcore.dll')); $an.Suspect = Get-Suspect $an; $p = New-AiPrompt $an @(); $p | Should -Match 'Suspected file: zzqcore.dll was not found'; $p | Should -Match 'which product or runtime' }
        It 'asks the AI about the file although articles for the code exist' {
            $d = Join-Path $TestDrive 'susai'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed)); Set-Content "$d\ContosoReader.log" "=== Verbose logging started`r`nError 1904. Module C:\Zzq\zzq.ocx failed to register. HRESULT -1.`r`nReturn value 3"; (Get-Item "$d\ContosoReader.log").LastWriteTime = [datetime]'2026-12-10 10:01:20'
            $NoWeb = $false; $Ai = 'Auto'; Mock Get-KnownIssue { }; Mock Save-TestResult { '' }; Mock Find-Article { [pscustomobject]@{ Articles = @([pscustomobject]@{ Title = 'x' }); Online = $true; Asked = 1; NoAnswer = @(); Query = 'x' } }; Mock Get-AiAnswer { [pscustomobject]@{ Used = $true; Answer = 'ok' } }
            $r = Get-Result $d; $an = Invoke-Analysis $r.Session $r.State $r.Verdict; $an.Suspect.Name | Should -Be 'zzq.ocx'; $an.Ai.Answer | Should -Be 'ok'
            $Ai = 'Off'; (Invoke-Analysis $r.Session $r.State $r.Verdict).Ai | Should -BeNullOrEmpty
        }
        It 'forbids the AI to name a file when there is none' { $an = New-An; $an.Suspect = Get-Suspect $an; New-AiPrompt $an @() | Should -Match 'Do not name a file as the cause' }
        It 'marks file names that the AI invented' {
            $ai = [pscustomobject]@{ Used = $true; Prompt = 'Suspected file: zzqcore.dll'; Answer = 'zzqcore.dll needs libfoo.dll. Run procmon.exe and install VC_redist.x64.exe.' }
            (Add-AiFileNote $ai).Answer | Should -Match 'names libfoo.dll\. No log'; $ai.Answer | Should -Not -Match 'names .*procmon'
            $ok = [pscustomobject]@{ Used = $true; Prompt = 'zzqcore.dll'; Answer = 'ZZQCORE.DLL is missing.' }; (Add-AiFileNote $ok).Answer | Should -Be 'ZZQCORE.DLL is missing.'
        }
        It 'shows it in the report, encoded' {
            $an = New-An (New-Popup 'ContosoReader.exe - <b>System Error' ($Gone -f 'zzqcore.dll')); $an.Suspect = Get-Suspect $an; $f = New-HtmlReport $an (Join-Path $TestDrive 'sus.html'); $h = [IO.File]::ReadAllText($f)
            $h | Should -Match '<h2>Suspected file</h2>'; $h | Should -Match 'zzqcore.dll was not found when ContosoReader.exe started'; $h | Should -Not -Match '<b>System Error'
        }
        It 'uses the file as fingerprint of the error' {
            $an = New-An (New-Popup 'ContosoReader.exe - System Error' ($Gone -f 'ZZQcore.dll')); $an.Suspect = Get-Suspect $an; $g = Get-IssueSignature $an; $g.Fingerprint | Should -Be 'Installer|1603|file:Missing:zzqcore.dll'; $g.Specific | Should -BeTrue
            $an = New-An; $an.Suspect = Get-Suspect $an; (Get-IssueSignature $an).Fingerprint | Should -Be 'Installer|1603|'
        }
    }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDbgKU77sLlbCxu
# +itZn3zs2JcpWAuc5EVUevAfoBaBaaCCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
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
# MSIEIE6NIF+jiGqoqPS8+oOIB9/FbMts5BVx1DKznRkdQazOMA0GCSqGSIb3DQEB
# AQUABIIBgLCbdMiljZFfIhX3MwftjHJ8QigFKyj8jegxpFfMsV4FNhnp3CHHfist
# OzQSYhuINBHPCifNwCKLRF6Q/hg2avXiVBSmfCcS60I02CLqybItMfD4sVdbcOQb
# A2yqJT/6dwXnJGLoHaXnsWqp0HwJ4bmhohFXh5KRQx8/m6Wgy3W8fEqopmDx0qNc
# b+oJCmw5BZy/33fQ5a+pWvzvQacn2S6nTbe+8MCF+AcznXxu2wiXHfm05CVMSt/A
# 1j2IruC5v3AMZZrYmnzRLLC0cr+vP7/KdXgMFZZvmvS021QgJlGSTeebrSpbbTzS
# 5kliLCkG/C4RckufxfYykgfQchvYfjkeRhHcD/g66D6S/BQlCoEQgZXyUeVGraaQ
# /EEzgPTa7G9Zcf9NUrohHZJQze1dWnD1eOm1OS5Y0GX1cLLkY10Le0WSSqhME/Ir
# R+kgB1m62KkgaqPZyFQNACZn/srxHbej3RLe07m07vQ7keg7vm80OIKgB5LT816I
# iULpYDpjdw==
# SIG # End signature block
