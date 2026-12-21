#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Packager accuracy: the remaining issues of the review of 13 December 2026. Invented apps, real log format.

BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off
    . (Join-Path $PSScriptRoot 'Fixtures.ps1')
    function Get-CopilotFolder { Join-Path $TestDrive 'copilot-profile' }
    function Get-LocalAiFile { Join-Path $TestDrive 'ai-profile\localai.json' }
    $script:ToolLogFile = Join-Path $TestDrive 'tool-errors.log'
    function Get-Scenario {
        param([string[]]$Steps, $Policies, [datetime]$Now = '2026-12-10 12:00:00')
        $d = Join-Path $TestDrive ([guid]::NewGuid()); if ($Policies) { [void](New-FakeLog $d $Steps $Policies) } else { [void](New-FakeLog $d $Steps) }
        $s = New-Session $d 30; $p = @(Find-App 'contoso' $s.Policies)[0]; $state = Get-AppState $s $p.Id
        [pscustomobject]@{ Session = $s; State = $state; Verdict = (Get-Verdict $state $Now) }
    }
    function Get-Case {
        param([string[]]$Steps, $Policy = (New-FakePolicy), [hashtable]$Logs = @{}, [datetime]$At = '2026-12-10 10:00:00')
        $d = Join-Path $TestDrive ([guid]::NewGuid()); $last = New-FakeLog $d $Steps @($Policy) $At
        foreach ($k in $Logs.Keys) { $f = Join-Path $d $k; [IO.File]::WriteAllText($f, $Logs[$k], (New-Object Text.UTF8Encoding $false)); (Get-Item $f).LastWriteTime = $last }
        $s = New-Session $d 30; $p = @(Find-App $Policy.Name $s.Policies)[0]; $st = Get-AppState $s $p.Id
        Invoke-Analysis $s $st (Get-Verdict $st ([datetime]'2026-12-10 12:00:00'))
    }
    function Get-Item2 { param($Check, [string]$Area, [string]$Like) , @($Check.Items | Where-Object { $_.Area -eq $Area -and $_.Text -like $Like }) }
    $script:Fail1603 = @($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed
    $script:NotFoundNow = '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Success and detection state: NotDetected.'
}

Describe 'P1-1 Restart pending is not a failure' {
    AfterEach { $script:BootTime = $null }
    It 'shows RESTART PENDING after 3010 when detection fails before a restart' {
        $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 3010' + $NotFoundNow)
        $r.Verdict.Status | Should -Be 'RESTART PENDING'; $r.Verdict.Tested | Should -BeFalse; ($r.Verdict.Why -join ' ') | Should -Match 'Soft'
    }
    It 'shows FAILED when detection still fails after a later boot' {
        $script:BootTime = [datetime]'2026-12-10 10:30:00'
        $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 3010' + $NotFoundNow + '+3600' + $Begin)
        $r.Verdict.Status | Should -Be 'FAILED'; ($r.Verdict.Why -join ' ') | Should -Match 'restarted'
    }
    It 'shows RESTART PENDING for report state <S> without an attempt' -ForEach @(@{ S = 6002 }, @{ S = 2008 }, @{ S = 6010 }, @{ S = 2011 }) {
        $rep = '[Win32App][ReportingManager] Sending status to company portal based on report: {"ApplicationId":"{A}","ResultantAppState":2,"EnforcementState":' + $S + ',"EnforcementErrorCode":0}'
        $r = Get-Scenario ($Begin + $rep); $r.Verdict.Status | Should -Be 'RESTART PENDING'
    }
    It 'reads the pending restart markers without changing anything' { { Get-PendingRestart } | Should -Not -Throw }
}

Describe 'P1-2 Appended installer logs are split into runs' {
    BeforeAll {
        $script:OldMsi = "=== Verbose logging started: 12/9/2026  08:00:01  Build type: SHIP UNICODE 5.00.10011.00  Calling process: C:\Windows\system32\msiexec.exe ===`r`nMSI (s) (A0:B4) [08:00:02:100]: Product: Contoso Reader -- Error 1925. You do not have sufficient privileges.`r`nAction ended 08:00:03: InstallFinalize. Return value 3.`r`nMSI (s) (A0:B4) [08:00:04:000]: MainEngineThread is returning 1603`r`n"
        $script:NewMsi = "=== Verbose logging started: 12/10/2026  10:00:21  Build type: SHIP UNICODE 5.00.10011.00  Calling process: C:\Windows\system32\msiexec.exe ===`r`nMSI (s) (A0:B4) [10:00:22:100]: Product: Contoso Reader -- Installation completed successfully.`r`nMSI (s) (A0:B4) [10:00:23:000]: MainEngineThread is returning 0`r`n"
    }
    It 'uses the run inside the attempt time, not the old failure' {
        $s = Select-InstallerSession ($OldMsi + $NewMsi) ([datetime]'2026-12-10 10:00:00') ([datetime]'2026-12-10 10:05:00')
        $s.Note | Should -Match 'holds 2 runs. Run 2'; $f = Get-InstallerFinding $s.Text; $f.Code | Should -BeNullOrEmpty; $f.ExitCode | Should -Be 0
    }
    It 'says so when no run is inside the attempt time' { $s = Select-InstallerSession ($OldMsi + $NewMsi) ([datetime]'2026-12-11 10:00:00') $null; $s.Note | Should -Match 'may be older' }
    It 'keeps a log with one run as it is' { (Select-InstallerSession $NewMsi $null $null).Note | Should -Be '' }
    It 'splits a legacy PSADT log at the toolkit start line' {
        $old = "[12-09-2026 08:00:00.000] [Initialization] [Deploy-Application] [Info] :: [Contoso Reader] setup started.`r`n[12-09-2026 08:00:05.000] [Installation] [Execute-MSI] [Error] :: Execution failed with exit code [1603].`r`n"
        $new = "[12-10-2026 10:00:30.000] [Initialization] [Deploy-Application] [Info] :: [Contoso Reader] setup started.`r`n[12-10-2026 10:01:00.000] [Installation] [Execute-MSI] [Info] :: Execution completed successfully with exit code [0].`r`n[12-10-2026 10:01:05.000] [Finalization] [Exit-Script] [Info] :: Contoso Reader Installation completed with exit code [0].`r`n"
        $s = Select-InstallerSession ($old + $new) ([datetime]'2026-12-10 10:00:00') $null; $f = Get-InstallerFinding $s.Text
        $f.Code | Should -BeNullOrEmpty; $f.ExitCode | Should -Be 0; $s.Note | Should -Match 'Run 2'
    }
}

Describe 'P1-3 Return codes' {
    It 'is High when 1603, 1 or -1 counts as success' {
        $p = New-FakePolicy; $p.ReturnCodes = '[{"ReturnCode":0,"Type":1},{"ReturnCode":1603,"Type":1},{"ReturnCode":1,"Type":1},{"ReturnCode":3010,"Type":2},{"ReturnCode":1641,"Type":3},{"ReturnCode":1618,"Type":4},{"ReturnCode":1707,"Type":1}]'
        $i = Get-Item2 (Get-Case $Fail1603 $p).Check 'Return codes' '*error codes count as success: 1603, 1*'; $i.Count | Should -Be 1; $i[0].Severity | Should -Be 'High'
    }
    It 'is Medium when 3010 or 1641 is remapped' {
        $p = New-FakePolicy; $p.ReturnCodes = '[{"ReturnCode":0,"Type":1},{"ReturnCode":1707,"Type":1},{"ReturnCode":3010,"Type":1},{"ReturnCode":1641,"Type":3},{"ReturnCode":1618,"Type":4}]'
        $i = Get-Item2 (Get-Case $Fail1603 $p).Check 'Return codes' 'Restart codes have another meaning: 3010 = success*'; $i.Count | Should -Be 1; $i[0].Severity | Should -Be 'Medium'
    }
    It 'uses the table of a proven Inno Setup installer for the headline, Windows only as an alternative' {
        $p = New-FakePolicy -Setup 'ContosoReader.exe'; $p.InstallCommandLine = 'ContosoReader.exe /VERYSILENT /SUPPRESSMSGBOXES'
        $log = "Log opened. (Time zone: UTC+01:00)`r`nSetup version: Inno Setup version 6.2.2`r`nOriginal Setup EXE: C:\Windows\IMECache\x\ContosoReader.exe`r`nSetup command line: /VERYSILENT`r`n"
        $an = Get-Case (@($Begin) + $Run + '[Win32App] lpExitCode 2' + $Failed) $p @{ 'ContosoReader_setup.log' = $log }
        $an.Verdict.Headline | Should -Match '^Inno Setup exit code 2: The user clicked Cancel'; ($an.Verdict.Why -join ' ') | Should -Match 'Alternative'
    }
}

Describe 'P1-4 Weak detection rules' {
    BeforeAll {
        function New-Rule { param([int]$Type, [hashtable]$Text) ConvertTo-Json -Compress -InputObject @(@{ DetectionType = $Type; DetectionText = (ConvertTo-Json -Compress -InputObject $Text) }) }
        function ConvertTo-B64 { param([string]$s) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($s)) }
        $script:Ok0 = @($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found
    }
    It 'flags a 32-bit detection script that reads HKLM:\SOFTWARE' {
        $p = New-FakePolicy -Detection (New-Rule 3 @{ ScriptBody = (ConvertTo-B64 "if (Test-Path 'HKLM:\SOFTWARE\Contoso\Reader') { Write-Output 'Found'; exit 0 }"); RunAs32Bit = 1; EnforceSignatureCheck = 0 })
        (Get-Item2 (Get-Case $Ok0 $p).Check 'Detection rule' '*32-bit process*').Count | Should -Be 1
    }
    It 'flags a detection script that writes text in more than one branch' {
        $p = New-FakePolicy -Detection (New-Rule 3 @{ ScriptBody = (ConvertTo-B64 "if (Test-Path 'C:\Contoso') { Write-Output 'Found' } else { Write-Output 'Missing' }`r`nexit 0"); RunAs32Bit = 0 })
        (Get-Item2 (Get-Case $Ok0 $p).Check 'Detection rule' '*more than one place*').Count | Should -Be 1
    }
    It 'flags a String compare of a version value' {
        $p = New-FakePolicy -Detection (New-Rule 0 @{ Path = 'HKEY_LOCAL_MACHINE\SOFTWARE\Contoso'; KeyName = 'Version'; DetectionType = 3; Operator = 5; DetectionValue = '10.2.1'; Check32BitOn64System = $false })
        (Get-Item2 (Get-Case $Ok0 $p).Check 'Detection rule' '*as text*').Count | Should -Be 1
    }
    It 'flags an existence-only rule when the recording shows a version' {
        Mock Select-MainProgram { [pscustomobject]@{ Name = 'Contoso Reader'; Version = '2.4.0.0' } }; Mock Get-PackageAdvice { $null }
        $p = New-FakePolicy -Detection (New-Rule 2 @{ Path = '%ProgramFiles%\Contoso'; FileOrFolderName = 'reader.exe'; DetectionType = 1; Operator = 0; Check32BitOn64System = $false })
        $an = Get-Case $Ok0 $p; $an.Changes = [pscustomobject]@{ Action = 'Install' }
        (Get-Item2 (Get-PackageCheck $an) 'Detection rule' '*only checks that something exists*').Count | Should -Be 1
    }
    It 'says "Not checked", not "Passed", when no rule was evaluated on a live device' {
        $an = Get-Case $Ok0; $an.Live = $true; foreach ($r in $an.Rules) { $r.Result = 'Not tested'; $r.Hint = '' }
        $c = Get-PackageCheck $an; @($c.Items | Where-Object { $_.Area -eq 'Detection rule' -and $_.Status -eq 'Passed' }).Count | Should -Be 0
        (Get-Item2 $c 'Detection rule' 'No rule could be evaluated*').Count | Should -Be 1
    }
}

Describe 'P1-5 Old runs use the revision of their own time' {
    It 'maps the exit code with the return codes of the revision that ran' {
        $p1 = New-FakePolicy; $p1.Version = 1; $p1.ReturnCodes = '[{"ReturnCode":0,"Type":1},{"ReturnCode":42,"Type":1}]'
        $p2 = New-FakePolicy; $p2.Version = 2; $p2.ReturnCodes = '[{"ReturnCode":0,"Type":1}]'
        $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 42' + $Found + '+600' + ('Get policies = ' + (ConvertTo-Json -InputObject @($p2) -Depth 6 -Compress))) -Policies @($p1)
        $r.State.Attempts[0].Revision | Should -Be 1; $r.Verdict.Status | Should -Be 'SUCCESS'; ($r.Verdict.Why -join ' ') | Should -Match 'revision 1 of the app'
    }
    It 'keeps one history entry per revision, not one per check-in' {
        $h = @{}; $pol = @{}; $p = New-FakePolicy; $line = '<![LOG[Get policies = ' + (ConvertTo-Json -InputObject @($p) -Depth 6 -Compress) + ']LOG]!><time="10:00:00.0000000" date="12-10-2026" component="x" context="" type="1" thread="1" file="">'
        [void](Import-PolicyText ($line + $line) $pol $h); $h[$AppA.ToLowerInvariant()].Count | Should -Be 1
    }
}

Describe 'P1-6 A failing dependency is shown with its own code and time' {
    It 'names the child, its code and its time instead of a general text' {
        $pa = New-FakePolicy; $pa.FlatDependencies = @(@{ AppId = $AppA; ChildId = $AppB; Type = 0; Action = 10 })
        $pb = New-FakePolicy -Id $AppB -Name 'Fabrikam Tool 2.0'
        $steps = @('[Win32App][V3Processor] Processing subgraph with app ids: {A}, {B}', '[Win32App][GRSManager] Reset GRS value for app: {B} and user: 00000000-0000-0000-0000-000000000000.', '[Win32App] ===Step=== Execute retry 0', '+30', '[Win32App] lpExitCode 1603', '[Win32App][ExecutionActionHandler] Handler completed with action status: Failed.',
            '[Win32App][ReportingManager] Sending status to company portal based on report: {"ApplicationId":"{A}","ResultantAppState":2,"EnforcementState":6001,"EnforcementErrorCode":0}')
        $d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $d $steps @($pa, $pb))
        $s = New-Session $d 30; $st = Get-AppState $s $AppA; $an = Invoke-Analysis $s $st (Get-Verdict $st ([datetime]'2026-12-10 12:00:00'))
        $an.Verdict.Headline | Should -Match '^The dependency Fabrikam Tool 2\.0 failed'; ($an.Verdict.Why -join ' ') | Should -Match '1603'; ($an.Verdict.Why -join ' ') | Should -Match '2026-12-10 10:00'
    }
}

Describe 'P1-7 PSADT prompts, time-outs and deferrals' {
    BeforeAll {
        $script:PsadtPol = New-FakePolicy -Setup 'Invoke-AppDeployToolkit.exe'; $PsadtPol.InstallCommandLine = 'Invoke-AppDeployToolkit.exe -DeploymentType Install'
        function Get-PsadtLog { param([string[]]$Body) (@('[12-10-2026 10:00:25.000] [Initialization] [Open-ADTSession] [Info] :: [Contoso Reader 1.0] install started.') + $Body) -join "`r`n" }
    }
    It 'explains 1618 from a timed-out prompt, not as a parallel MSI' {
        $log = Get-PsadtLog @('[12-10-2026 10:00:30.000] [Pre-Install] [Show-ADTInstallationWelcome] [Info] :: The following processes are running: [winword]', '[12-10-2026 10:05:30.000] [Pre-Install] [Show-ADTInstallationWelcome] [Warning] :: Installation not actioned before the timeout value.', '[12-10-2026 10:05:31.000] [Finalization] [Close-ADTSession] [Info] :: [Contoso Reader 1.0] install completed in [306] seconds with exit code [1618].')
        $an = Get-Case (@($Begin) + $Run + '[Win32App] lpExitCode 1618' + $Failed) $PsadtPol @{ 'Contoso_Reader_1.0_PSAppDeployToolkit_Install.log' = $log }
        $an.Verdict.Headline | Should -Match 'prompt timed out'; ($an.Verdict.Why -join ' ') | Should -Match 'winword'; ($an.Verdict.Why -join ' ') | Should -Match 'does not mean that another MSI'
    }
    It 'explains 60012 from a deferral' {
        $log = Get-PsadtLog @('[12-10-2026 10:00:40.000] [Pre-Install] [Show-InstallationWelcome] [Info] :: Installation deferred by the user.', '[12-10-2026 10:00:41.000] [Pre-Install] [Show-InstallationWelcome] [Info] :: 2 deferrals remaining', '[12-10-2026 10:00:42.000] [Finalization] [Exit-Script] [Info] :: Contoso Reader 1.0 Installation completed with exit code [60012].')
        $an = Get-Case (@($Begin) + $Run + '[Win32App] lpExitCode 60012' + $Failed) $PsadtPol @{ 'Contoso_Reader_1.0_PSAppDeployToolkit_Install.log' = $log }
        $an.Verdict.Headline | Should -Match 'deferred'; ($an.Verdict.Why -join ' ') | Should -Match 'Deferrals left: 2'
    }
}

Describe 'P1-8 Requirement rules against the device' {
    BeforeAll { $script:Facts = [pscustomobject]@{ Arch = 'x64'; Build = '10.0.19045'; FreeMB = 500; MemoryMB = 8192; Cpus = 4; SpeedMHz = 2400 } }
    It 'decodes the rules and compares them with the device values' {
        $p = New-FakePolicy; $p['RequirementRules'] = '{"RequiredOSArchitecture":3,"MinimumWindows10BuildNumer":"10.0.22621","MinimumFreeDiskSpaceInMB":1000,"MinimumMemoryInMB":4096,"RunAs32Bit":false}'
        $r = @(Get-RequirementCheck $p $Facts)
        ($r | Where-Object { $_.Rule -eq 'Architecture: x86, x64' }).Result | Should -Be 'Met'
        ($r | Where-Object { $_.Rule -like 'Windows*' }).Result | Should -Be 'Not met'; ($r | Where-Object { $_.Rule -like 'Free disk*' }).Result | Should -Be 'Not met'; ($r | Where-Object { $_.Rule -like 'Memory*' }).Result | Should -Be 'Met'
    }
    It 'says "Not checked" for copied logs' { $p = New-FakePolicy; $p['RequirementRules'] = '{"RequiredOSArchitecture":2}'; @(Get-RequirementCheck $p $null)[0].Result | Should -Be 'Not checked' }
    It 'reads additional rules in the format of detection rules' {
        $p = New-FakePolicy; $p['ExtendedRequirementRules'] = ConvertTo-Json -Compress -InputObject @(@{ DetectionType = 2; DetectionText = (ConvertTo-Json -Compress -InputObject @{ Path = 'C:\ContosoNowhere'; FileOrFolderName = 'need.txt'; DetectionType = 1; Operator = 0; Check32BitOn64System = $false }) })
        $r = @(Get-RequirementCheck $p $Facts); $r[0].Rule | Should -Match '^File rule: C:\\ContosoNowhere'; $r[0].Result | Should -Be 'Not met'
    }
    It 'flags "allows x86" when the package installs only 64-bit programs' {
        Mock Get-ChangeSummary { [pscustomobject]@{ Binaries = @([pscustomobject]@{ Bits = 'x64' }, [pscustomobject]@{ Bits = 'x64' }) } }; Mock Get-PackageAdvice { $null }; Mock Select-MainProgram { $null }
        $p = New-FakePolicy; $p['RequirementRules'] = '{"RequiredOSArchitecture":3}'
        $an = Get-Case (@($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found) $p; $an.Changes = [pscustomobject]@{ Action = 'Install' }
        (Get-Item2 (Get-PackageCheck $an) 'Requirements' '*allows 32-bit Windows*').Count | Should -Be 1
    }
}

Describe 'P2-9 Silent switches per installer type' {
    BeforeAll { function Get-T { param([string]$Key, [bool]$Sure = $true) $t = $script:InstallerInfo[$Key].PSObject.Copy(); $t | Add-Member Key $Key; $t | Add-Member Sure $Sure; $t } }
    It '<Cmd> is <Want>' -ForEach @(
        @{ Cmd = 'msiexec /i "a.msi" /qn+'; Key = 'MSI'; Want = 'No' }, @{ Cmd = 'msiexec /i "a.msi" /qb+'; Key = 'MSI'; Want = 'No' }, @{ Cmd = 'msiexec /i "a.msi" /qf'; Key = 'MSI'; Want = 'No' }
        @{ Cmd = 'msiexec /i "a.msi" /qb'; Key = 'MSI'; Want = 'Partly' }, @{ Cmd = 'msiexec /i "a.msi" /qn'; Key = 'MSI'; Want = 'Yes' }
        @{ Cmd = 'setup.exe /S'; Key = 'NSIS'; Want = 'Yes' }, @{ Cmd = 'setup.exe /s'; Key = 'NSIS'; Want = 'No' }
        @{ Cmd = 'setup.exe /s /v"/qn"'; Key = 'InstallShield'; Want = 'Yes' }, @{ Cmd = 'setup.exe /s /f1"c:\a.iss"'; Key = 'InstallShield'; Want = 'Yes' }, @{ Cmd = 'setup.exe /s'; Key = 'InstallShield'; Want = 'Partly' }
        @{ Cmd = 'setup.exe /VERYSILENT /SUPPRESSMSGBOXES'; Key = 'Inno'; Want = 'Yes' }, @{ Cmd = 'setup.exe /SILENT'; Key = 'Inno'; Want = 'Partly' }
        @{ Cmd = 'bundle.exe /quiet'; Key = 'Burn'; Want = 'Yes' }, @{ Cmd = 'bundle.exe /passive'; Key = 'Burn'; Want = 'Partly' }
        @{ Cmd = 'tool.exe -s'; Key = 'Exe'; Want = 'Unknown' }, @{ Cmd = 'tool.exe -q'; Key = 'Exe'; Want = 'Unknown' }
    ) { (Test-SilentCommand $Cmd (Get-T $Key)).Silent | Should -Be $Want }
    It 'recognises a small /s and Inno /SILENT in the install command' {
        $p = New-FakePolicy -Setup 'x.exe'; $p.InstallCommandLine = 'x.exe /SILENT'; (Get-InstallerType $p @() $null).Key | Should -Be 'Inno'
        $p.InstallCommandLine = 'x.exe /s'; (Get-InstallerType $p @() $null).Key | Should -Be 'NSIS'; (Test-SilentCommand $p.InstallCommandLine (Get-InstallerType $p @() $null)).Silent | Should -Be 'Unknown'
    }
}

Describe 'P2-10 Command-line pitfalls and secret masking' {
    It 'masks bare KEY= and /key:' { $t = Hide-Secret 'setup.exe KEY=ABCD-1234 /key:XYZ-9 LICKEY="Q W"'; $t | Should -Not -Match 'ABCD|XYZ|Q W'; $t | Should -Match 'KEY=<SECRET>' }
    It 'flags <Want>' -ForEach @(
        @{ Cmd = 'powershell.exe -ExecutionPolicy Bypass -File install.ps1'; Kind = 'install'; Want = '*without %SystemRoot%\Sysnative*' }
        @{ Cmd = 'C:\Windows\System32\cmd.exe /c install.cmd'; Kind = 'install'; Want = '*without %SystemRoot%\Sysnative*' }
        @{ Cmd = '"%ProgramFiles%\Contoso\unins000.exe" /VERYSILENT'; Kind = 'uninstall'; Want = '*uses the variable %ProgramFiles%*' }
        @{ Cmd = 'C:\Program Files\Contoso\uninstall.exe /S'; Kind = 'uninstall'; Want = '*spaces but no quotes*' }
        @{ Cmd = 'uninstall.exe /S /PASSWORD=Geheim1'; Kind = 'uninstall'; Want = '*password or key*' }
    ) { @(Get-CommandPitfall $Cmd $Kind | Where-Object { $_.Text -like $Want }).Count | Should -Be 1 }
    It 'accepts %SystemRoot%\Sysnative' { @(Get-CommandPitfall '%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -File a.ps1' 'install').Count | Should -Be 0 }
}

Describe 'P2-11 Standard-user installation' {
    BeforeAll {
        Mock Get-PackageAdvice { $null }; Mock Select-MainProgram { $null }
        function New-UserCase { param([int]$RunAs, [object[]]$Items) $p = New-FakePolicy; $p.InstallEx = '{"RunAs":' + $RunAs + ',"MaxRunTimeInMinutes":60,"DeviceRestartBehavior":2}'; $an = Get-Case (@($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found) $p; $an.Changes = [pscustomobject]@{ Action = 'Install'; Items = $Items }; $an }
    }
    It 'says the test is not valid for standard users when the user is a local admin' {
        Mock Test-UserAdmin { [pscustomobject]@{ Admin = $true; User = 'x'; How = 'token' } }
        $an = New-UserCase 0 @(); $an.Live = $true; (Get-Item2 (Get-PackageCheck $an) 'Standard user' '*not valid for standard users*').Count | Should -Be 1
    }
    It 'flags Program Files and service writes of a user install' {
        $an = New-UserCase 0 @([pscustomobject]@{ Group = 'File'; State = 'New'; Kind = 'Program'; Path = 'C:\Program Files\Contoso\r.exe'; Noise = $false }, [pscustomobject]@{ Group = 'System'; State = 'New'; Kind = 'Service'; Path = 'ContosoSvc'; Noise = $false })
        (Get-Item2 (Get-PackageCheck $an) 'Run as' '*installs as User, but*2 items*').Count | Should -Be 1
    }
    It 'flags HKU\.DEFAULT\Software writes of a SYSTEM install and suggests Active Setup' {
        $an = New-UserCase 1 @([pscustomobject]@{ Group = 'Registry'; State = 'New'; Kind = 'App'; Path = 'HKU\.DEFAULT\Software\Contoso\Reader'; Noise = $false })
        $i = Get-Item2 (Get-PackageCheck $an) 'Run as' '*HKU\.DEFAULT\Software*'; $i.Count | Should -Be 1; $i[0].Fix | Should -Match 'Active Setup'
    }
}

Describe 'P2-12 Privilege escalation' {
    BeforeAll {
        Mock Get-UserWritable { if ($Folder -like '*Writable*') { 'Users' } }
        $script:TaskDir = Join-Path $TestDrive 'Tasks'; [void](New-Item -ItemType Directory -Path (Join-Path $TaskDir 'Contoso') -Force)
        $xml = '<?xml version="1.0" encoding="UTF-16"?><Task xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task"><Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals><Actions Context="Author"><Exec><Command>C:\ContosoWritable\update.exe</Command></Exec></Actions></Task>'
        [IO.File]::WriteAllText((Join-Path $TaskDir 'Contoso\Updater'), $xml)
        function New-Rec { param([object[]]$Items) [pscustomobject]@{ Items = $Items } }
    }
    It 'flags a service in a folder that users can write, and an unquoted path with spaces' {
        $r = @(Get-EscalationRisk (New-Rec @([pscustomobject]@{ Group = 'System'; State = 'New'; Kind = 'Service'; Path = 'ContosoSvc'; Detail = 'automatic, LocalSystem, C:\ContosoWritable\My App\svc.exe -run' })) $TaskDir)
        @($r | Where-Object { $_.Severity -eq 'High' -and $_.Text -match 'Users can write' }).Count | Should -Be 1; @($r | Where-Object { $_.Severity -eq 'Medium' -and $_.Text -match 'no quotes' }).Count | Should -Be 1
    }
    It 'reads principal and action of a new task and flags a writable program folder' {
        $r = @(Get-EscalationRisk (New-Rec @([pscustomobject]@{ Group = 'System'; State = 'New'; Kind = 'Scheduled task'; Path = '\Contoso\Updater'; Detail = '' })) $TaskDir)
        $r[0].Severity | Should -Be 'High'; $r[0].Text | Should -Match 'S-1-5-18 \(HighestAvailable\)'; $r[0].Evidence | Should -Match 'update\.exe'
    }
    It 'flags a PATH folder that users can write' {
        $r = @(Get-EscalationRisk (New-Rec @([pscustomobject]@{ Group = 'System'; State = 'New'; Kind = 'PATH'; Path = 'Machine: C:\ContosoWritable\bin'; Detail = '' })) $TaskDir)
        $r[0].Severity | Should -Be 'High'
    }
    It 'reads the rights of a real folder without changing them' { { Get-UserWritable $TestDrive } | Should -Not -Throw }
}

Describe 'P2-13 Signatures of every new program' {
    It 'counts unsigned, broken and not read files' {
        $d = Join-Path $TestDrive 'sig'; [void](New-Item -ItemType Directory $d -Force); $a = Join-Path $d 'a.exe'; Set-Content $a 'x'
        Mock Get-ChangeSummary { [pscustomobject]@{ Binaries = @([pscustomobject]@{ Path = $a }, [pscustomobject]@{ Path = 'C:\ContosoNowhere\b.dll' }) } }
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'NotSigned' } }
        $r = Get-SignatureCheck ([pscustomobject]@{ Items = @() }); $r.Total | Should -Be 2; $r.Unsigned.Count | Should -Be 1; $r.NotRead.Count | Should -Be 1
    }
    It 'says "Not checked: N of M not read" in the package check' {
        Mock Get-SignatureCheck { [pscustomobject]@{ Total = 5; Read = 3; Unsigned = @(); Invalid = @(); NotRead = @('x', 'y') } }; Mock Get-PackageAdvice { $null }; Mock Select-MainProgram { $null }; Mock Get-AppStartCheck { $null }; Mock Get-EscalationRisk { }
        $an = Get-Case (@($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found); $an.Live = $true; $an.Changes = [pscustomobject]@{ Action = 'Install'; Items = @() }
        $c = Get-PackageCheck $an; (Get-Item2 $c 'Signatures' 'Not checked: 2 of 5 files not read.').Count | Should -Be 1 -Because (($c.Items | ForEach-Object { "$($_.Area)/$($_.Status)/$($_.Text)" }) -join ' | ')
    }
}

Describe 'P2-14 App starts' {
    BeforeAll { Mock Get-ChangeSummary { [pscustomobject]@{ Binaries = @() } }; Mock Select-MainProgram { $null }; Mock Select-MainFile { [pscustomobject]@{ Path = 'C:\Program Files\Contoso\ContosoReader.exe' } } }
    It 'flags a crash of the main program after the installation' {
        Mock Get-WinEvent { if ($FilterHashtable.LogName -eq 'Application') { [pscustomobject]@{ ProviderName = 'Application Error'; Id = 1000; TimeCreated = [datetime]'2026-12-10 10:10:00'; Message = 'Faulting application name: ContosoReader.exe' } } }
        $r = Get-AppStartCheck ([pscustomobject]@{ Items = @() }) ([datetime]'2026-12-10 10:00:00'); $r.Severity | Should -Be 'High'; $r.Text | Should -Match 'crashed'
    }
    It 'says "start the app once" without events' {
        Mock Get-WinEvent { }
        $r = Get-AppStartCheck ([pscustomobject]@{ Items = @() }) ([datetime]'2026-12-10 10:00:00'); $r.Status | Should -Be 'Not checked'; $r.Text | Should -Match 'start ContosoReader\.exe once'
    }
}

Describe 'P2-15 MSI error analysis' {
    BeforeAll {
        function Get-MsiLog { param([string]$Err) "=== Verbose logging started: 12/10/2026  10:00:25  Build type: SHIP UNICODE 5.00.10011.00  Calling process: C:\Windows\system32\msiexec.exe ===`r`nMSI (s) (A0:B4) [10:00:26:000]: Note: 1: 2205 2:  3: Error`r`nMSI (s) (A0:B4) [10:00:27:000]: Rollback: Copying new files`r`nMSI (s) (A0:B4) [10:00:28:000]: Product: ContosoReader -- $Err`r`nAction ended 10:00:29: InstallFinalize. Return value 3.`r`nMSI (s) (A0:B4) [10:00:30:000]: MainEngineThread is returning 1603`r`n" }
        $script:Fail1603Msi = @($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed
    }
    It 'skips rollback lines when it looks back from Return value 3' { $f = Get-MsiFinding (Get-MsiLog 'Error 1925. You do not have sufficient privileges.'); ($f.Lines -join ' ') | Should -Not -Match 'Rollback'; $f.Code | Should -Be 1925 }
    It 'explains 1925 with install behavior User' {
        $p = New-FakePolicy; $p.InstallEx = '{"RunAs":0,"MaxRunTimeInMinutes":60,"DeviceRestartBehavior":2}'
        $an = Get-Case $Fail1603Msi $p @{ 'ContosoReader_install.log' = (Get-MsiLog 'Error 1925. You do not have sufficient privileges to complete this installation for all users of the machine.') }
        ($an.Verdict.Why -join ' ') | Should -Match 'install behavior User'
    }
    It 'gives medium certainty for a failed custom action (1722)' {
        $an = Get-Case $Fail1603Msi (New-FakePolicy) @{ 'ContosoReader_install.log' = (Get-MsiLog 'Error 1722. There is a problem with this Windows Installer package. A program run as part of the setup did not finish as expected.') }
        (Get-Solution $an).Certainty | Should -Be 'medium'
    }
}

Describe 'P2-16 Installer log discovery' {
    It 'reads the log path from <Cmd>' -ForEach @(
        @{ Cmd = 'msiexec /i "a.msi" /qn /l*v "C:\Logs\Contoso.log"'; Want = 'C:\Logs\Contoso.log' }
        @{ Cmd = 'setup.exe /VERYSILENT /LOG="C:\Logs\Contoso Inno.log"'; Want = 'C:\Logs\Contoso Inno.log' }
        @{ Cmd = 'bundle.exe /quiet /log C:\Logs\bundle.log'; Want = 'C:\Logs\bundle.log' }
        @{ Cmd = 'setup.exe /s /v"/qn /l*v \"C:\Logs\is.log\""'; Want = 'C:\Logs\is.log' }
        @{ Cmd = 'setup.exe /s /f1"C:\a.iss" /f2"C:\Logs\is2.log"'; Want = 'C:\Logs\is2.log' }
        @{ Cmd = 'tool.exe -log C:\Logs\tool.txt'; Want = 'C:\Logs\tool.txt' }
    ) { @(Get-CommandLogPath $Cmd) | Should -Contain $Want }
    It 'says where it searched instead of a fixed sentence' {
        $an = Get-Case $Fail1603; $an | Add-Member LogSearch ([pscustomobject]@{ Named = @('C:\ContosoNowhere\x.log'); Places = @('C:\Windows\Logs\Software', 'C:\Windows\SystemTemp') }) -Force
        $m = @(Get-MissingLog $an) -join ' '; $m | Should -Match 'Searched: C:\\Windows\\Logs\\Software; C:\\Windows\\SystemTemp'; $m | Should -Match 'named in the install command, not there'
    }
}

Describe 'P2-17 AppLocker and App Control events' {
    It 'marks an audit event as "would be blocked", not as a block' {
        Mock Get-WinEvent { if ($FilterHashtable -and $FilterHashtable.LogName -eq 'Microsoft-Windows-AppLocker/EXE and DLL' -and 8003 -in $FilterHashtable.Id) { [pscustomobject]@{ TimeCreated = [datetime]'2026-12-10 10:01:00'; LogName = 'Microsoft-Windows-AppLocker/EXE and DLL'; RecordId = 1; Id = 8003; LevelDisplayName = 'Warning'; ProviderName = 'Microsoft-Windows-AppLocker'; Properties = @(); Message = 'C:\Windows\IMECache\' + $AppA + '_1\ContosoReader.msi was allowed to run but would have been prevented from running if the AppLocker policy were enforced.' } } }
        $st = New-AppState (New-FakePolicy); $r = Get-RelatedEvent $st ([datetime]'2026-12-10 10:00:00') ([datetime]'2026-12-10 10:10:00')
        $e = @($r.Events | Where-Object { $_.Id -eq 8003 }); $e.Count | Should -Be 1; $e[0].Audit | Should -BeTrue; $e[0].Block | Should -BeFalse; $e[0].Related | Should -BeTrue
    }
    It 'never excludes a block when the AppLocker log is missing' {
        $an = Get-Case $Fail1603; $an.Live = $true; $an.EventsNotReadable = @('AppLocker'); $n = Get-NextTest $an
        ($n.Excluded -join ' ') | Should -Not -Match 'App Control'; ($n.Tests.Text -join ' ') | Should -Match 'not excluded: AppLocker'
    }
}

Describe 'P2-18 32-bit or 64-bit execution' {
    BeforeAll { $script:Hint32 = @([pscustomobject]@{ Result = 'No match'; Hint = "The value exists in the 32-bit registry. Change 'Associated with a 32-bit app on 64-bit clients' to Yes." }) }
    It 'names the 32-bit process as the cause when the value is only in WOW6432Node' {
        $p = New-FakePolicy; $p.InstallCommandLine = 'powershell.exe -ExecutionPolicy Bypass -File .\install.ps1'
        $b = Get-BitnessCause $p $Hint32; $b.Headline | Should -Match '32-bit process'; $b.Fix | Should -Match 'Sysnative\\WindowsPowerShell'
    }
    It 'does not blame the bitness when Sysnative is used or the rule gives no 32-bit hint' {
        $p = New-FakePolicy; $p.InstallCommandLine = '%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe -File install.ps1'; Get-BitnessCause $p $Hint32 | Should -BeNullOrEmpty
        $p.InstallCommandLine = 'powershell.exe -File install.ps1'; Get-BitnessCause $p @([pscustomobject]@{ Result = 'No match'; Hint = 'The product code changes.' }) | Should -BeNullOrEmpty
    }
}

Describe 'P3 Uninstall through dependency or supersedence' {
    It 'judges an uninstall of a superseded app as a removal, not as a failed install' {
        $r = Get-Scenario @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', $Found,
            '[Win32App][ActionProcessor] App with id: {A}, targeted intent: RequiredInstall, and enforceability: Enforceable has projected enforcement classification: InstalledOrNotInstalled with desired state: NotPresent. Current state is:', 
            '[Win32App][GRSManager] Reset GRS value for app: {A} and user: 00000000-0000-0000-0000-000000000000.', '[Win32App] ===Step=== Execute retry 0', '+20', '[Win32App] lpExitCode 0', $NotFoundNow, '[Win32App][ExecutionActionHandler] Handler completed with action status: Success.')
        $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Be 'App was removed'; ($r.Verdict.Why -join ' ') | Should -Match 'supersedence'
    }
    It 'treats report state <S> as a successful removal' -ForEach @(@{ S = 1016 }, @{ S = 1018 }) {
        $rep = '[Win32App][ReportingManager] Sending status to company portal based on report: {"ApplicationId":"{A}","ResultantAppState":1,"EnforcementState":' + $S + ',"EnforcementErrorCode":0}'
        $r = Get-Scenario ($Begin + $rep); $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Match 'removed by supersedence'
    }
}

Describe 'P3 Run time of retries' {
    It 'measures a retry from its own start, not from the first try or the download' {
        # Limit 60 minutes. First try at 10:01, retry at 11:30, now 12:00: the retry runs 30 minutes, not 2 hours.
        $r = Get-Scenario ($Begin + $Run + '[Win32App] lpExitCode 1618' + '[Win32App] lpExitCode is defined as Retry' + '+5300' + '[Win32App] ===Step=== Execute retry 1') -Now '2026-12-10 12:00:00'
        $r.Verdict.Status | Should -Be 'IN PROGRESS'; $r.Verdict.Headline | Should -Match 'Installer runs for (2[0-9]|3[0-9]) min'
    }
}

Describe 'P3 Rotated and overwritten logs' {
    It 'says the log lines are overwritten when Intune ran the app before the first log line' {
        $r = Get-Scenario @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', '[Win32App][GRSManager] App with id: {A} is not expired. | GRSTimeUTC = 12/1/2026 08:00:00 AM', $Found, '[Win32App][V3Processor] Done processing subgraph.')
        $r.Verdict.Status | Should -Be 'SUCCESS'; $r.Verdict.Headline | Should -Match 'overwritten'; $r.Verdict.Headline | Should -Not -Match 'did not need to run'
    }
}

Describe 'P3 Eight-hour re-evaluation' {
    It 'says that the detection result is old when Intune skipped the app' {
        $r = Get-Scenario @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', $Found, '[Win32App][V3Processor] Done processing subgraph.', '+7200', '[Win32App][ReevaluationScheduleManager] Skipping processing for app {A}, not due for re-evaluation yet.') -Now '2026-12-10 20:30:00'
        $r.Verdict.Status | Should -Be 'SUCCESS'; ($r.Verdict.Why -join ' ') | Should -Match 'about every 8 hours and skipped it'; ($r.State.Timeline.Text -join ' ') | Should -Match 'skipped the app'
    }
}

Describe 'P3 Copied logs: time and time zone' {
    It 'reads the time zone of the source device from Information.txt' {
        $d = Join-Path $TestDrive 'bundle'; [void](New-Item -ItemType Directory (Join-Path $d 'Intune logs') -Force)
        Set-Content (Join-Path $d 'Information.txt') "Intune App Watch`r`nTime zone:      W. Europe Standard Time, UTC+01:00`r`nComputer:       TESTVM01"
        $i = Get-SourceInfo (Join-Path $d 'Intune logs'); $i.TimeZone | Should -Be 'W. Europe Standard Time, UTC+01:00'; $i.Computer | Should -Be 'TESTVM01'
    }
    It 'says when the time zone is not known' {
        $an = Get-Case $Fail1603; ($an.Verdict.Why -join ' ') | Should -Match 'time zone of the source device is not known'
    }
}

Describe 'P3 Several Windows users' {
    It 'says that attempts of several users are in the logs' {
        $u1 = 'aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa'; $u2 = 'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb'
        $r = Get-Scenario ($Begin + "[Win32App][GRSManager] Reset GRS value for app: {A} and user: $u1." + '[Win32App] ===Step=== Execute retry 0' + '[Win32App] lpExitCode 0' + $Found + '+60' + $Begin + "[Win32App][GRSManager] Reset GRS value for app: {A} and user: $u2." + '[Win32App] ===Step=== Execute retry 0' + '[Win32App] lpExitCode 1603' + $Failed)
        ($r.Verdict.Why -join ' ') | Should -Match "2 different users.*$u2"
    }
    It 'tests a per-user registry rule in HKU of the signed-in user' {
        Mock Get-SignedInSid { 'S-1-5-21-1-2-3-1001' }; Mock Open-RegKey { $null }
        $rule = ConvertTo-Json -Compress -InputObject @(@{ DetectionType = 0; DetectionText = (ConvertTo-Json -Compress -InputObject @{ Path = 'HKEY_CURRENT_USER\Software\Contoso'; KeyName = 'Version'; DetectionType = 1; Operator = 0; Check32BitOn64System = $false }) })
        $p = New-FakePolicy -Detection $rule; $p.InstallEx = '{"RunAs":0}'
        $r = @(Test-DetectionRule $p $true)[0]; $r.Rule | Should -Match 'tested in HKU\\S-1-5-21-1-2-3-1001'; $r.Result | Should -Be 'No match'
        Should -Invoke Open-RegKey -ParameterFilter { $Hive -eq 'Users' -and $Path -eq 'S-1-5-21-1-2-3-1001\Software\Contoso' }
    }
}

Describe 'P3 ESP and Autopilot phases' {
    It 'recognises the Device setup phase and explains it' {
        $r = Get-Scenario (@('[Win32App][EspManager] The EspPhase: DeviceSetup in session for app {A}') + $Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed)
        $r.State.EspPhase | Should -Be 'DeviceSetup'; ($r.Verdict.Why -join ' ') | Should -Match 'Enrollment Status Page phase DeviceSetup'; ($r.State.Timeline.Text -join ' ') | Should -Match 'Device setup'
    }
}

Describe 'P4 Diagnostics ZIP import' {
    BeforeAll {
        Mock Get-ZipRoot { Join-Path $TestDrive 'zipout' }
        $src = Join-Path $TestDrive 'diag'; $logs = Join-Path $src 'FoldersFiles ProgramData_Microsoft_IntuneManagementExtension_Logs'; [void](New-Item -ItemType Directory $logs -Force)
        [void](New-FakeLog $logs ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed))
        $reg = "Windows Registry Editor Version 5.00`r`n`r`n[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps\00000000-0000-0000-0000-000000000000\$($AppA)_1\EnforcementStateMessage]`r`n`"EnforcementStateMessage`"=`"{\`"EnforcementState\`":5000,\`"ErrorCode\`":-2147023293}`"`r`n"
        [IO.File]::WriteAllText((Join-Path $src 'Win32Apps.reg'), $reg, [Text.Encoding]::Unicode)
        Set-Content (Join-Path $src 'Installed programs.csv') "Name;Version;Scope`r`nContoso Reader;1.0;64-bit`r`nFabrikam Other;2.0;64-bit" -Encoding UTF8
        $script:Zip = Join-Path $TestDrive 'diag.zip'; Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::CreateFromDirectory($src, $Zip)
    }
    It 'unpacks the ZIP to the TEMP folder of the tool and finds the Intune logs' {
        $p = Resolve-LogPath $Zip; $p | Should -BeLike (Join-Path $TestDrive 'zipout\diag-*\Intune logs'); Test-Path (Join-Path $p 'AppWorkload.log') | Should -BeTrue
    }
    It 'reads the registry export and the programs list of the package, labelled as such' {
        $root = Get-CollectedRoot (Resolve-LogPath $Zip)
        $r = @(Get-PackageRegistry $AppA $root); $r[0].Scope | Should -Be 'Device (from the collected package)'; $r[0].Enforcement | Should -Be 'Error'
        $i = @(Get-PackageProgram 'Contoso Reader 1.0' $root); $i.Count | Should -Be 1; $i[0].Source | Should -Be 'from the collected package'
    }
    It 'finds AppEnforce.log of Download logs next to the Intune logs' {
        $d = Join-Path $TestDrive 'dl'; [void](New-Item -ItemType Directory (Join-Path $d 'Intune logs'), (Join-Path $d 'Configuration Manager logs') -Force); [void](New-FakeLog (Join-Path $d 'Intune logs') $Begin)
        Set-Content (Join-Path $d 'Configuration Manager logs\AppEnforce.log') ''
        $s = New-Session (Join-Path $d 'Intune logs') 30; $s.Cm.Folder | Should -Be (Join-Path $d 'Configuration Manager logs')
    }
}

Describe 'P4 Approval facts in the test record' {
    BeforeAll { $script:SaveCopiedLogs = $true; $script:n4 = 0; function New-P4Db { $script:n4++; $f = Join-Path $TestDrive "p4db$($script:n4)\test.db"; (Initialize-Database $f @()).Ok | Should -BeTrue; $f } }
    AfterAll { $script:DbPath = $null; $script:SaveCopiedLogs = $false }
    It 'upgrades a version 2 database in place to version 3 and keeps old runs' {
        $f = New-P4Db
        Invoke-Db { param($sql) & $sql 'DROP TABLE TestRun'; & $sql "CREATE TABLE TestRun (AttemptKey TEXT PRIMARY KEY, AppKey TEXT NOT NULL, Name TEXT NOT NULL, Version TEXT NOT NULL DEFAULT '', Started TEXT NOT NULL, Computer TEXT NOT NULL, Result TEXT NOT NULL, ExitCode TEXT NOT NULL DEFAULT '', Minutes TEXT NOT NULL DEFAULT '', Findings TEXT NOT NULL DEFAULT '', Note TEXT NOT NULL DEFAULT '', Stage TEXT NOT NULL DEFAULT '', Headline TEXT NOT NULL DEFAULT '')"; & $sql "INSERT INTO TestRun (AttemptKey, AppKey, Name, Started, Computer, Result) VALUES ('old', 'contoso reader', 'Contoso Reader 0.9', '2020-01-01 10:00:00', 'PC1', 'SUCCESS')"; & $sql "UPDATE Info SET Value = '2' WHERE Name = 'SchemaVersion'" } | Out-Null
        (Initialize-Database $f @()).Ok | Should -BeTrue
        @(Invoke-Db { param($sql) & $sql "SELECT Value FROM Info WHERE Name = 'SchemaVersion'" })[0].Value | Should -Be '3'
        $cols = @(Invoke-Db { param($sql) & $sql 'PRAGMA table_info(TestRun)' }).name; foreach ($c in 'Action', 'Intent', 'RunAs', 'AppId', 'Revision', 'OsBuild', 'Arch', 'ImeVersion', 'TestedAs', 'Elevated', 'Tool', 'ReportHash', 'Checks', 'CheckTable') { $cols | Should -Contain $c }
        @(Get-TestRecord)[0].AttemptKey | Should -Be 'old' -Because 'runs older than a year stay: they are the approval evidence'
    }
    It 'saves action, intent, run as, app ID, revision, device and tool facts with each run' {
        Mock Test-UserAdmin { [pscustomobject]@{ Admin = $false; User = 'x'; How = 'test' } }; Mock Get-ImeVersion { '1.93.102.0' }
        [void](New-P4Db); $an = Get-Case $Fail1603; [void](Save-TestResult $an); $r = @(Get-TestRecord)[0]
        $r.Action | Should -Be 'Install'; $r.Intent | Should -Be 'Required'; $r.RunAs | Should -Be 'System'; $r.AppId | Should -Be $AppA; $r.Revision | Should -Be '1'
        $r.OsBuild | Should -Match '^\d+(\.\d+)?$'; $r.Arch | Should -Not -BeNullOrEmpty; $r.ImeVersion | Should -Be '1.93.102.0'; $r.Tool | Should -Be $script:ToolVersion
        $r.TestedAs | Should -Be 'Standard user'; $r.Elevated | Should -BeIn 'Yes', 'No'
        $r.CheckTable | Should -Not -BeNullOrEmpty -Because 'the package check table goes into the approval'
    }
    It 'adds the SHA-256 of the saved report' {
        [void](New-P4Db); $an = Get-Case $Fail1603; [void](Save-TestResult $an)
        $f = Join-Path $TestDrive 'r1.html'; Set-Content $f 'report'; Set-TestReportHash $an $f | Should -BeTrue
        @(Get-TestRecord)[0].ReportHash | Should -Be (Get-FileHash $f -Algorithm SHA256).Hash
    }
    It 'exports one app as HTML, CSV and JSON with the facts and the package check' {
        [void](New-P4Db); $an = Get-Case $Fail1603; [void](Save-TestResult $an)
        $f = Export-TestRecord @(Get-TestRecord -App 'Contoso Reader') (Join-Path $TestDrive 'rec4') 'Contoso Reader'
        $h = Get-Content -LiteralPath $f -Raw; $h | Should -Match 'Intune App Log Analyzer\+AI'; $h | Should -Not -Match 'Jaishree'; $h | Should -Match 'Run as'; $h | Should -Match 'Package check'; $h | Should -Match ([regex]::Escape($AppA))
        $csv = [IO.Path]::ChangeExtension($f, 'csv'); $json = [IO.Path]::ChangeExtension($f, 'json'); Test-Path $csv | Should -BeTrue; Test-Path $json | Should -BeTrue
        $j = Get-Content $json -Raw | ConvertFrom-Json; $j.HtmlSha256 | Should -Be (Get-FileHash $f -Algorithm SHA256).Hash; $j.Runs[0].AppId | Should -Be $AppA
    }
    It 'saves a note with tick boxes and keeps secrets out' {
        [void](New-P4Db); $an = Get-Case $Fail1603; [void](Save-TestResult $an); $k = @(Get-TestRecord)[0].AttemptKey
        Set-TestNote $k 'Checked with password=Geheim123' -Checks 'Standard user', 'Uninstall clean' | Should -BeTrue
        $r = @(Get-TestRecord)[0]; $r.Note | Should -Not -Match 'Geheim123'; $r.Checks | Should -Be 'Standard user; Uninstall clean'
        Set-TestNote $k '' -Checks 'Bogus' | Should -BeTrue; @(Get-TestRecord)[0].Checks | Should -Be '' -Because 'only the known tick boxes are kept'
        @(Get-TestNoteCheck).Count | Should -Be 4
    }
}

Describe 'P4 Evidence files of several test devices' {
    AfterAll { $script:DbPath = $null; $script:EvidencePath = '' }
    It 'writes one JSON file per run and merges the runs of other devices' {
        $script:SaveCopiedLogs = $true; $f = Join-Path $TestDrive 'ev\test.db'; [void](Initialize-Database $f @())
        $script:EvidencePath = Join-Path $TestDrive 'evidence'; $an = Get-Case $Fail1603; [void](Save-TestResult $an)
        $files = @(Get-ChildItem $script:EvidencePath -Filter '*.json'); $files.Count | Should -Be 1
        $other = Get-Content $files[0].FullName -Raw | ConvertFrom-Json; $other.Computer = 'VM-OTHER'; $other.AttemptKey = 'x|2026-12-11 10:00:00'; $other.Started = '2026-12-11 10:00:00'
        [IO.File]::WriteAllText((Join-Path $script:EvidencePath 'other.json'), ($other | ConvertTo-Json -Depth 4))
        [IO.File]::WriteAllText((Join-Path $script:EvidencePath 'broken.json'), '{ not json')
        $all = @(Get-TestRecord); $all.Count | Should -Be 2; $all[0].Computer | Should -Be 'VM-OTHER'; $all[0].Origin | Should -Be 'Evidence file'
        @(Get-TestRecord | Where-Object { $_.Computer -eq $env:COMPUTERNAME }).Count | Should -Be 1 -Because 'the own run is in the database and in its file, but shown once'
    }
}

Describe 'P4 Upgrade and supersedence' {
    It 'flags a replaced app that is still detected after the new version was installed' {
        $old = New-FakePolicy -Id $AppB -Name 'Contoso Reader 0.9' -Intent 0 -Detection (ConvertTo-Json -Compress -InputObject @(@{ DetectionType = 2; DetectionText = (ConvertTo-Json -Compress -InputObject @{ Path = $env:windir; FileOrFolderName = 'notepad.exe'; Check32BitOn64System = $false; DetectionType = 1; Operator = 0; DetectionValue = $null }) }))
        $new = New-FakePolicy; $new.FlatDependencies = @(@{ AppId = $AppA; ChildId = $AppB; Type = 1; Action = 3; Level = 0 })
        $d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $d (@($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found) @($new, $old))
        $s = New-Session $d 30; $s.Live = $true; $st = Get-AppState $s $AppA; $an = Invoke-Analysis $s $st (Get-Verdict $st ([datetime]'2026-12-10 12:00:00'))
        $r = @($an.Related | Where-Object { $_.Kind -eq 'Replaces' })[0]; $r.StillDetected | Should -BeTrue
        @(Get-Item2 $an.Check 'Upgrade' '*previous version*still detected*').Count | Should -Be 1
    }
    It 'flags two versions of the same program' {
        $an = Get-Case (@($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found)
        $an.Installed = @([pscustomobject]@{ Name = 'Contoso Reader'; Version = '0.9' }, [pscustomobject]@{ Name = 'Contoso Reader'; Version = '1.0' })
        $c = Get-PackageCheck $an; @(Get-Item2 $c 'Upgrade' '*Two versions*').Count | Should -Be 1
    }
}

Describe 'P4 Compare two versions of a change record' {
    BeforeAll {
        $mk = { param($g, $k, $p, $v = '') [pscustomobject]@{ Group = $g; Kind = $k; Path = $p; State = 'New'; Version = $v; Folder = ''; Noise = $false } }
        $script:RecA = [pscustomobject]@{ Id = 'id-1'; Name = 'Contoso Reader 1.0'; Action = 'Install'; Start = [datetime]'2026-12-01 10:00:00'; Programs = @(); Items = @((& $mk 'File' 'DLL' 'C:\Program Files\Contoso\core.dll' '1.0.0.0'), (& $mk 'File' 'Program' 'C:\Program Files\Contoso\old.exe' '1.0.0.0'), (& $mk 'System' 'Service' 'ContosoSvc'), (& $mk 'System' 'Installed program' 'Contoso Reader 1.0')) }
        $script:RecB = [pscustomobject]@{ Id = 'id-2'; Name = 'Contoso Reader 1.1'; Action = 'Install'; Start = [datetime]'2026-12-05 10:00:00'; Programs = @(); Items = @((& $mk 'File' 'DLL' 'C:\Program Files\Contoso\core.dll' '1.1.0.0'), (& $mk 'System' 'Scheduled task' '\Contoso Update'), (& $mk 'System' 'Firewall rule' 'Contoso Reader in'), (& $mk 'System' 'Installed program' 'Contoso Reader 1.1')) }
    }
    It 'lists files, DLL versions, services, tasks, uninstall entries and firewall rules' {
        $d = @(Compare-ChangeRecord $RecA $RecB); $t = ($d | ForEach-Object { "$($_.Area): $($_.Text)" }) -join "`n"
        $t | Should -Match 'DLL versions: core\.dll 1\.0\.0\.0 -> 1\.1\.0\.0'; $t | Should -Match 'Files: no longer installed.*old\.exe'
        $t | Should -Match 'Services: no longer installed.*ContosoSvc'; $t | Should -Match 'Scheduled tasks: new.*Contoso Update'; $t | Should -Match 'Firewall rules: new'; $t | Should -Match 'Uninstall entries'
    }
    It 'matches two records by name when the app ID changed' {
        Mock Get-ChangeHead { @([pscustomobject]@{ Id = 'id-2'; Name = 'Contoso Reader 1.1'; Start = [datetime]'2026-12-05'; File = 'b' }, [pscustomobject]@{ Id = 'id-1'; Name = 'Contoso Reader 1.0'; Start = [datetime]'2026-12-01'; File = 'a' }, [pscustomobject]@{ Id = 'id-9'; Name = 'Fabrikam Tool'; Start = [datetime]'2026-12-03'; File = 'c' }) }
        Mock Read-ChangeRecord { if ($File -eq 'a') { $RecA } else { $RecB } }
        $p = Find-ChangePair 'x' 'Contoso Reader 1.1'; $p.Old.Id | Should -Be 'id-1'; $p.New.Id | Should -Be 'id-2'
    }
}

Describe 'P4 Certainty rules are published and votes count only when they fit' {
    It 'publishes the rules as a table and names the rule that was met' {
        @(Get-CertaintyRule).Count | Should -BeGreaterThan 3
        $sol = Get-Solution (Get-Case $Fail1603); $sol.CertaintyRule | Should -Not -BeNullOrEmpty
    }
    It 'raises the certainty with a vote only for a specific error and the same version' {
        $an = Get-Case $Fail1603; $vote = { param($ver) @([pscustomobject]@{ Result = 'worked'; Version = $ver; App = ''; Steps = @('x') }) }
        Mock Get-IssueSignature { [pscustomobject]@{ Fingerprint = 'Installer|1603|MSI1925'; Specific = $true } }
        (Get-SolutionCertainty $an @() @() (& $vote '1.0')).Level | Should -Be 'high'
        $c = Get-SolutionCertainty $an @() @() (& $vote '0.9'); $c.Level | Should -Be 'medium'; $c.Why | Should -Match 'another version'
        Mock Get-IssueSignature { [pscustomobject]@{ Fingerprint = 'Installer|1603|'; Specific = $false } }
        (Get-SolutionCertainty $an @() @() (& $vote '1.0')).Level | Should -Be 'medium'
    }
    It 'keeps the origin with each step' {
        $sol = Get-Solution (Get-Case $Fail1603); @($sol.Steps | Where-Object { -not $_.PSObject.Properties['Origin'] -or -not $_.Origin }).Count | Should -Be 0
    }
}

Describe 'New tab: install, uninstall, detection and cleanup commands' {
    BeforeAll {
        $script:V3Log = @('[12-10-2026 10:00:25.000] [Initialization] [Deploy-Application] [Info] :: Script [Deploy-Application.ps1] version is [3.9.3]',
            '[12-10-2026 10:00:26.000] [Pre-Installation] [Remove-MSIApplications] [Info] :: Remove-MSIApplications: Uninstall application [Contoso Reader 0.9]',
            '[12-10-2026 10:00:27.000] [Pre-Installation] [Execute-Process] [Info] :: Executing [C:\Windows\System32\msiexec.exe /x {11111111-2222-3333-4444-555555555555} /qn]...',
            '[12-10-2026 10:00:28.000] [Pre-Installation] [Execute-Process] [Info] :: Execution completed successfully with exit code [0].',
            '[12-10-2026 10:00:29.000] [Installation] [Execute-MSI] [Info] :: Executing [C:\Windows\System32\msiexec.exe /i "ContosoReader.msi" /qn /L*v "C:\Windows\Logs\Software\ContosoReader.log" LICENSEKEY=AAAA-BBBB]...',
            '[12-10-2026 10:00:50.000] [Installation] [Execute-MSI] [Error] :: Execution failed with exit code [1603].',
            '[12-10-2026 10:00:51.000] [Post-Installation] [Remove-File] [Info] :: Deleting file [C:\Users\Public\Desktop\Contoso Reader.lnk].',
            '[12-10-2026 10:00:52.000] [Finalization] [Exit-Script] [Info] :: Contoso Reader 1.0 Installation completed with exit code [60001].') -join "`r`n"
        $script:V4Log = @('<![LOG[[Initialization] :: [PSAppDeployToolkit] module version is [4.0.6].]LOG]!><time="10:00:25.000+60" date="12-10-2026" component="Open-ADTSession" context="NT AUTHORITY\SYSTEM" type="1" thread="1" file="">',
            '<![LOG[[Pre-Install] :: Removing application [Contoso Reader 0.9].]LOG]!><time="10:00:26.000+60" date="12-10-2026" component="Uninstall-ADTApplication" context="NT AUTHORITY\SYSTEM" type="1" thread="1" file="">',
            '<![LOG[[Install] :: Executing [C:\Windows\System32\msiexec.exe /i "ContosoReader.msi" /qn]...]LOG]!><time="10:00:27.000+60" date="12-10-2026" component="Start-ADTMsiProcess" context="NT AUTHORITY\SYSTEM" type="1" thread="1" file="">',
            '<![LOG[[Install] :: Execution completed successfully with exit code [0].]LOG]!><time="10:00:40.000+60" date="12-10-2026" component="Start-ADTMsiProcess" context="NT AUTHORITY\SYSTEM" type="1" thread="1" file="">',
            '<![LOG[[Post-Install] :: Deleting folder [C:\ProgramData\Contoso\Temp].]LOG]!><time="10:00:41.000+60" date="12-10-2026" component="Remove-ADTFolder" context="NT AUTHORITY\SYSTEM" type="1" thread="1" file="">') -join "`r`n"
        $script:PsadtPol3 = New-FakePolicy -Setup 'Deploy-Application.exe'; $PsadtPol3.InstallCommandLine = 'Deploy-Application.exe -DeploymentType Install -DeployMode Silent'; $PsadtPol3.UninstallCommandLine = 'Deploy-Application.exe -DeploymentType Uninstall -DeployMode Silent'
    }
    It 'reads the hooks of a PSADT 3 log: version, phases, commands and cleanup' {
        $t = Get-PsadtTrace $V3Log; $t.Version | Should -Be '3.9.3'; $t.Major | Should -Be 3
        @($t.Steps.Phase | Select-Object -Unique) | Should -Be @('Pre-Installation', 'Installation', 'Post-Installation')
        @($t.Steps | Where-Object { $_.Cleanup }).Count | Should -Be 2; @($t.Steps | Where-Object { $_.ExitCode -eq '1603' }).Count | Should -Be 1
        "$($t.Steps.Text)" | Should -Not -Match 'AAAA-BBBB' -Because 'keys are masked before anything is shown'
    }
    It 'reads the hooks of a PSADT 4 log in CMTrace format' {
        $t = Get-PsadtTrace $V4Log; $t.Version | Should -Be '4.0.6'; $t.Major | Should -Be 4
        @($t.Steps | Where-Object { $_.Cleanup } | ForEach-Object { $_.Function }) | Should -Be @('Uninstall-ADTApplication', 'Remove-ADTFolder')
    }
    It 'scores a command with the rules of the package check, in small print' {
        $good = Get-CommandScore 'msiexec /i "ContosoReader.msi" /qn /l*v "C:\Windows\Logs\Software\ContosoReader.log"' 'Install' $script:InstallerInfo['MSI']
        $bad = Get-CommandScore 'setup.exe' 'Install' $script:InstallerInfo['Exe']
        $good.Score | Should -BeGreaterOrEqual 80; $bad.Score | Should -BeLessThan 60; $bad.Notes -join ' ' | Should -Match 'silent'
        $good.Text | Should -Match '^Score \d+/100 \(rules\)'
    }
    It 'shows install, uninstall, detection and cleanup for an app without PSADT' {
        $an = Get-Case $Fail1603; $b = @(Get-CommandBlock $an); $t = ($b | ForEach-Object { $_.Title; $_.Lines | ForEach-Object { "$($_.Text) $($_.Sub)" } }) -join "`n"
        $t | Should -Match 'Install command'; $t | Should -Match 'Uninstall command'; $t | Should -Match 'Detection'; $t | Should -Match 'Cleanup'; $t | Should -Match 'Score \d+/100'
    }
    It 'shows the PSADT version and the hooks seen in its log' {
        $an = Get-Case $Fail1603 $PsadtPol3 @{ 'Contoso_Reader_1.0_PSAppDeployToolkit_Install.log' = $V3Log }
        $t = (@(Get-CommandBlock $an) | ForEach-Object { $_.Title; $_.Lines | ForEach-Object { "$($_.Text) $($_.Sub)" } }) -join "`n"
        $t | Should -Match 'PSAppDeployToolkit 3\.9\.3'; $t | Should -Match 'Pre-Installation'; $t | Should -Match 'Remove-MSIApplications'; $t | Should -Match 'Post-Uninstallation' -Because 'the hooks of the version are listed as reference'
        $t | Should -Not -Match 'AAAA-BBBB'
    }
    It 'says where the PSADT log was expected when it is missing' {
        $an = Get-Case $Fail1603 $PsadtPol3; $t = (@(Get-CommandBlock $an) | ForEach-Object { $_.Lines | ForEach-Object { $_.Text } }) -join "`n"
        $t | Should -Match 'No toolkit log of this attempt'
    }
    It 'builds a masked AI prompt with the commands, the error and the articles' {
        $an = Get-Case $Fail1603 $PsadtPol3 @{ 'Contoso_Reader_1.0_PSAppDeployToolkit_Install.log' = $V3Log }
        $an.Web = [pscustomobject]@{ Articles = @([pscustomobject]@{ Title = 'MSI error 1603'; Url = 'https://learn.microsoft.com/x'; Source = 'Microsoft Learn'; Tier = 'Microsoft'; Excerpt = 'A fatal error occurred.'; Fits = $true }); Online = $true }
        $p = New-CommandAiPrompt $an (Get-RedactionList @('Contoso') ''); $p | Should -Match 'Install command'; $p | Should -Match 'MSI error 1603'; $p | Should -Match 'SCORE INSTALL'; $p | Should -Not -Match 'AAAA-BBBB'; $p | Should -Not -Match 'Contoso'
    }
    It 'reads the AI scores and suggestions and drops unsafe advice' {
        $a = "SCORE INSTALL: 55`nSCORE UNINSTALL: 80`nSCORE DETECTION: 40`nSUGGESTION: [E2] Add /L*v to the MSI command.`nSUGGESTION: Disable Windows Defender during the install.`nSUGGESTION: [A1] Use a registry rule with a version check."
        $r = ConvertFrom-CommandAiAnswer $a; $r.Scores.Install | Should -Be 55; $r.Scores.Detection | Should -Be 40; $r.Suggestions.Count | Should -Be 2; $r.Warnings.Count | Should -Be 1
    }
    It 'asks the local AI only on the button, and says why when no AI is there' {
        $an = Get-Case $Fail1603
        Mock Find-LocalAi { $null }; Mock Get-CopilotSetting { [pscustomobject]@{ On = $false; GitHub = '' } }
        $r = Invoke-CommandAi $an; $r.Used | Should -BeFalse; $r.Problem | Should -Not -BeNullOrEmpty
        $Ai = 'Local'; $r = Invoke-CommandAi $an; $r.Used | Should -BeFalse; $r.Problem | Should -Not -BeNullOrEmpty
        Mock Find-LocalAi { [pscustomobject]@{ Engine = 'Foundry Local'; Model = 'test-model'; Url = 'http://127.0.0.1:5272' } }
        Mock Invoke-LocalQuestion { [pscustomobject]@{ Engine = 'Foundry Local'; Model = 'test-model'; Answer = "SCORE INSTALL: 70`nSUGGESTION: [E1] Add a log switch."; Problem = '' } }
        $r = Invoke-CommandAi $an; $r.Used | Should -BeTrue; $r.Scores.Install | Should -Be 70
        $t = (@(Get-CommandBlock $an $r) | ForEach-Object { $_.Title; $_.Lines | ForEach-Object { "$($_.Text) $($_.Sub)" } }) -join "`n"; $t | Should -Match 'AI score 70/100'; $t | Should -Match 'Add a log switch'
    }
}

Describe 'Windows PowerShell 5.1: lists with empty parts' {
    It 'keeps the exit code in the PSADT detail when phase and command are empty' {
        $f = Get-PsadtFinding '[12-10-2026 10:00:42.000] [Finalization] [Exit-Script] [Info] :: Contoso Reader 1.0 Installation completed with exit code [60012].'
        $f.Detail | Should -Match 'ended with exit code 60012' -Because '5.1 drops the rest of a list after two empty $(if) parts'
    }
}


Describe 'Folder layout: only start and setup files at the top' {
    It 'keeps no script at the top, and the start files call app\' {
        $top = Split-Path $PSScriptRoot
        @(Get-ChildItem -LiteralPath $top -File -Filter *.ps1) | Should -HaveCount 0
        foreach ($c in Get-ChildItem -LiteralPath $top -File -Filter *.cmd) { [IO.File]::ReadAllText($c.FullName) | Should -Match '%~dp0app\\' }
    }
    It 'keeps Database, Reports, Changes and Logs in the folder above app' {
        $script:ToolRoot | Should -Be (Split-Path $PSScriptRoot)
    }
}

Describe 'Logs analysed starts closed' {
    It 'marks a block with -Fold as closed, with the note in the title' {
        $b = New-Block 'Logs analysed' @(New-Line 'AppWorkload.log') -Fold '1 log. Click to show.'
        $b.Fold | Should -BeTrue; $b.Open | Should -BeFalse; $b.FoldNote | Should -Be '1 log. Click to show.'
        (New-Block 'Result' @(New-Line 'x')).Fold | Should -BeFalse
    }
    It 'keeps a block open that the user opened, when the tab fills again' {
        $script:OpenFold = @{ 'Logs analysed' = $true }
        $out = Set-FoldState @((New-Block 'Logs analysed' @(New-Line 'a') -Fold 'n'), (New-Block 'Other' @(New-Line 'b') -Fold 'n'), $null)
        $out | Should -HaveCount 2; $out[0].Open | Should -BeTrue; $out[1].Open | Should -BeFalse
        $script:OpenFold = @{}
    }
}


Describe 'Analyze logs of another machine: fast and visible' {
    It 'unpacks only what the tool reads' {
        Get-ZipTarget '(64) FoldersFiles ProgramData_Microsoft_IntuneManagementExtension_Logs/appworkload.log' | Should -Be 'Intune logs\appworkload.log'
        Get-ZipTarget '(45) Events Application Events.evtx' | Should -Not -BeNullOrEmpty
        Get-ZipTarget '(77) FoldersFiles windir_ccm_logs_log/AppEnforce.log' | Should -Be 'Configuration Manager logs\AppEnforce.log'
        Get-ZipTarget '(77) FoldersFiles windir_ccm_logs_log/CcmExec.log' | Should -BeNullOrEmpty
        Get-ZipTarget '(63) FoldersFiles windir_Logs_WindowsUpdate_etl/a.etl' | Should -BeNullOrEmpty
        Get-ZipTarget 'Contoso_logs_x/Intune logs/AppWorkload.log' | Should -Not -BeNullOrEmpty
    }
    It 'writes nothing outside its folder, and does not unpack the same ZIP twice' {
        Mock Get-ZipRoot { Join-Path $TestDrive 'zip2' }
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zip = Join-Path $TestDrive 'evil.zip'; $fs = [IO.File]::Open($zip, 'Create'); $a = New-Object IO.Compression.ZipArchive $fs, ([IO.Compression.ZipArchiveMode]::Create)
        foreach ($n in 'X_IntuneManagementExtension_Logs/AppWorkload.log', '../X_IntuneManagementExtension_Logs/outside.log', 'big/trace.etl') { $w = New-Object IO.StreamWriter ($a.CreateEntry($n).Open()); $w.Write('<![LOG[x]LOG]!>'); $w.Dispose() }
        $a.Dispose(); $fs.Dispose()
        $steps = [System.Collections.Generic.List[string]]::new()
        $p = Resolve-LogPath $zip { param($t) $steps.Add($t) }
        Test-Path (Join-Path $p 'AppWorkload.log') | Should -BeTrue
        Test-Path (Join-Path $TestDrive 'X_IntuneManagementExtension_Logs\outside.log') | Should -BeFalse
        @(Get-ChildItem (Join-Path $TestDrive 'zip2') -Recurse -Filter '*.etl').Count | Should -Be 0
        $steps[-1] | Should -Match 'Unpacking the ZIP: \d+ of \d+ files'
        $steps.Clear(); [void](Resolve-LogPath $zip { param($t) $steps.Add($t) }); $steps.Count | Should -Be 0 -Because 'the same ZIP is not unpacked again'
    }
    It 'starts the second window with a look-back that the script accepts' {
        $max = ((Get-Command (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1')).Parameters['LookbackDays'].Attributes | Where-Object { $_ -is [ValidateRange] }).MaxRange
        (Get-Command Open-CopiedLog).ScriptBlock.ToString() -match 'LookbackDays = (\d+)' | Should -BeTrue
        [int]$Matches[1] | Should -BeLessOrEqual $max
    }
    It 'shows the Settings menu with the new names and without the test record' {
        $m = (Get-Command Open-ToolMenu).ScriptBlock.ToString()
        foreach ($x in 'Known errors on this machine', 'Analyze app before packaging', 'AI settings', 'About') { $m | Should -Match ([regex]::Escape("'$x'")) }
        $m | Should -Not -Match "'Test record"
        $script:WindowXaml | Should -Match 'AutomationProperties.Name="Settings"'; $script:WindowXaml | Should -Match 'x:Name="OtherLogs"' -Because 'the logs of another machine have their own button next to Settings'
    }
}

Describe 'Commands tab: Download' {
    BeforeAll {
        function New-Rule { param([int]$Type, [hashtable]$Text) ConvertTo-Json -Compress -InputObject @(@{ DetectionType = $Type; DetectionText = (ConvertTo-Json -Compress -InputObject $Text) }) }
        function ConvertTo-B64 { param([string]$s) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($s)) }
        $script:Keep = Join-Path $TestDrive 'keep'; $script:Ok0 = @($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found
        Mock Get-PackageScriptFolder { $script:Keep }
        $script:Cache = Join-Path $TestDrive 'IMECache'; $pkg = Join-Path $Cache "$($AppA)_2"
        foreach ($d in 'Config', 'PSAppDeployToolkit', 'Files') { [void](New-Item -ItemType Directory (Join-Path $pkg $d) -Force) }
        Set-Content (Join-Path $pkg 'Invoke-AppDeployToolkit.ps1') "Start-ADTMsiProcess -Action Install -FilePath 'ContosoReader.msi' -ArgumentList 'PASSWORD=Geheim123'"
        Set-Content (Join-Path $pkg 'Config\config.psd1') '@{ Toolkit = @{ LogPath = ''C:\Windows\Logs\Software'' } }'
        Set-Content (Join-Path $pkg 'PSAppDeployToolkit\PSAppDeployToolkit.psm1') 'module'
        Set-Content (Join-Path $pkg 'Files\ContosoReader.exe') 'binary'
        $script:Pol = New-FakePolicy -Detection (New-Rule 3 @{ ScriptBody = (ConvertTo-B64 "if (Test-Path 'C:\Contoso') { 'Found' }"); RunAs32Bit = 0 })
        $Pol.InstallCommandLine = 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
        $Pol['ExtendedRequirementRules'] = New-Rule 3 @{ ScriptBody = (ConvertTo-B64 "'Ready'") }
    }
    It 'keeps the package scripts while Intune installs: masked, without the toolkit module and files' {
        $n = @(Save-PackageScript -Cache $Cache -Seen @{})
        $n | Should -Be "$($AppA)_2"
        $kept = Join-Path $Keep "$($AppA)_2"
        Get-Content (Join-Path $kept 'Invoke-AppDeployToolkit.ps1') -Raw | Should -Not -Match 'Geheim123'
        Test-Path (Join-Path $kept 'Config\config.psd1') | Should -BeTrue
        Test-Path (Join-Path $kept 'PSAppDeployToolkit') | Should -BeFalse
        Test-Path (Join-Path $kept 'Files\ContosoReader.exe') | Should -BeFalse
        $seen = @{}; [void](Save-PackageScript -Cache $Cache -Seen $seen); @(Save-PackageScript -Cache $Cache -Seen $seen).Count | Should -Be 0 -Because 'unchanged files are not copied again'
    }
    It 'saves commands, rules, scripts and the package scripts in one folder' {
        [void](Save-PackageScript -Cache $Cache)
        $an = Get-Case $Ok0 $Pol
        $r = Save-CommandFolder $an (Join-Path $TestDrive 'out1') $null $false
        $r.Path | Should -Match '_commands_\d{8}-\d{6}$'
        Get-Content (Join-Path $r.Path 'Commands.txt') -Raw | Should -Match 'Install command: Invoke-AppDeployToolkit.exe'
        Get-Content (Join-Path $r.Path 'Detection script.ps1') -Raw | Should -Match 'Contoso'
        Get-Content (Join-Path $r.Path 'Requirement script.ps1') -Raw | Should -Match 'Ready'
        Test-Path (Join-Path $r.Path 'Package scripts\Invoke-AppDeployToolkit.ps1') | Should -BeTrue
        Get-Content (Join-Path $r.Path 'Intune settings.json') -Raw | Should -Match 'InstallCommandLine'
        Get-Content (Join-Path $r.Path 'Read me.txt') -Raw | Should -Match 'Package scripts \(revision 2'
    }
    It 'says why the package scripts are missing, and masks passwords in the commands' {
        Remove-Item $Keep -Recurse -Force -ErrorAction SilentlyContinue
        $p = New-FakePolicy; $p.InstallCommandLine = 'setup.exe /S /PASSWORD=Geheim123'
        $r = Save-CommandFolder (Get-Case $Fail1603 $p) (Join-Path $TestDrive 'out2') $null $false
        Get-Content (Join-Path $r.Path 'Read me.txt') -Raw | Should -Match 'IMECache'
        foreach ($f in Get-ChildItem $r.Path -File) { Get-Content $f.FullName -Raw | Should -Not -Match 'Geheim123' -Because $f.Name }
    }
    It 'has a Download button in the tab Commands' { $script:WindowXaml | Should -Match 'x:Name="CmdSave"[^>]*Content="Download"' }
}


Describe 'R18-1 Architecture values of the Intune logs' {
    # AppWorkload.log: "RequiredOSArchitecture: 48, ... AllowedArchitectures: Arm64, X64" and "RequiredOSArchitecture is 0 or 3, skip check."
    BeforeAll { function Get-ArchRow { param([int]$Value, [string]$Arch = 'x64') $p = New-FakePolicy; $p['RequirementRules'] = '{"RequiredOSArchitecture":' + $Value + '}'; @(Get-RequirementCheck $p ([pscustomobject]@{ Arch = $Arch; Build = '10.0.26200'; FreeMB = 9000; MemoryMB = 9000; Cpus = 8; SpeedMHz = 3000 }))[0] } }
    It 'value <V> on <A> is <Want>' -ForEach @(
        @{ V = 48; A = 'x64'; Want = 'Met'; Text = 'Architecture: x64, ARM64' }, @{ V = 48; A = 'ARM64'; Want = 'Met'; Text = 'Architecture: x64, ARM64' }, @{ V = 32; A = 'x64'; Want = 'Met'; Text = 'Architecture: x64' }
        @{ V = 16; A = 'x64'; Want = 'Not met'; Text = 'Architecture: ARM64' }, @{ V = 2; A = 'x64'; Want = 'Met'; Text = 'Architecture: x64' }, @{ V = 3; A = 'ARM64'; Want = 'Met'; Text = 'Architecture: x86, x64' }, @{ V = 1; A = 'x64'; Want = 'Not met'; Text = 'Architecture: x86' }
        @{ V = 64; A = 'x64'; Want = 'Not checked'; Text = 'Architecture: value 64, not known' }
    ) { $r = Get-ArchRow $V $A; $r.Rule | Should -Be $Text; $r.Result | Should -Be $Want }
}

Describe 'R18-2 and 3 The whole life of a package decides about "Ready for production"' {
    BeforeAll {
        $script:SaveCopiedLogs = $true
        $script:OkRun = @($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found
        $script:UnRun = @($Begin[0], $Found) + $Run + '[Win32App] lpExitCode 0' + $NotFoundNow
        $script:Clean = [pscustomobject]@{ Checks = @([pscustomobject]@{ Level = 'Good'; Text = 'Clean uninstallation: nothing that the recorded installation had brought is left.' }) }
        $script:Dirty = [pscustomobject]@{ Checks = @([pscustomobject]@{ Level = 'Warn'; Text = 'Left behind: 3 files, 0 registry keys and 0 system settings that the installation had brought.' }) }
        $script:NotCompared = [pscustomobject]@{ Checks = @([pscustomobject]@{ Level = 'Info'; Text = 'What was left behind is not known, because the tool has not recorded the installation of this app.' }) }
        Mock Select-MainProgram { $null }; Mock Get-EscalationRisk { }; Mock Get-ChangeSummary { [pscustomobject]@{ Binaries = @() } }
        Mock Get-PackageAdvice { if ($Record.Action -eq 'Uninstall') { $script:UnAdvice } else { [pscustomobject]@{ Checks = @() } } }
        Mock Get-SignatureCheck { [pscustomobject]@{ Total = 3; Read = 3; Unsigned = $script:Unsigned; Invalid = @(); NotRead = @() } }
        Mock Get-AppStartCheck { New-CheckItem 'App starts' 'Passed' -Text 'reader.exe runs now, and no crash or block event names it.' }
        function Invoke-Run {
            # One test run of a package without any fault, on a live device, saved in the test record like the tool does it.
            param([ValidateSet('Install', 'Uninstall')][string]$Do, [string]$At, [int]$Rev = 1, [string]$Id = $AppA, [switch]$Fails)
            $p = New-FakePolicy -Id $Id -Intent $(if ($Do -eq 'Uninstall') { 4 } else { 3 }); $p.Version = $Rev
            $p.InstallCommandLine = 'msiexec /i "ContosoReader.msi" /qn /norestart /l*v "C:\Windows\Logs\Software\r.log"'
            $s = @(if ($Do -eq 'Uninstall') { $UnRun } else { $OkRun }); if ($Fails) { $s = @($s[0..($s.Count - 2)] | ForEach-Object { $_ -replace 'lpExitCode 0', 'lpExitCode 1603' }) + $Failed }
            $s = @($s | ForEach-Object { $_.Replace('{A}', $Id) }); $an = Get-Case $s $p @{} ([datetime]$At)
            $an.Live = $true; $an.Changes = [pscustomobject]@{ Action = $Do; Items = @(); Start = [datetime]$At }
            foreach ($r in $an.Rules) { $r.Hint = ''; $r.Result = if ($Do -eq 'Uninstall') { 'No match' } else { 'Match' } }
            $an.Check = Get-PackageCheck $an; [void](Save-TestResult $an); $an
        }
        function Get-Area { param($An, [string]$Area) , @($An.Check.Items | Where-Object { $_.Area -eq $Area }) }
    }
    BeforeEach { $script:UnAdvice = $Clean; $script:Unsigned = @(); $f = Join-Path $TestDrive "r18$([guid]::NewGuid())\test.db"; (Initialize-Database $f @()).Ok | Should -BeTrue }
    AfterAll { $script:DbPath = $null; $script:SaveCopiedLogs = $false }
    It 'says "Ready for production" after install, clean uninstall and reinstall, and not one step earlier' {
        (Invoke-Run Install '2026-12-09 09:00:00').Check.Answer | Should -Be 'Ready with remarks'
        $u = Invoke-Run Uninstall '2026-12-09 10:00:00'; $u.Check.Answer | Should -Be 'Ready with remarks'; (Get-Area $u 'Lifecycle')[0].Text | Should -Match 'reinstall'
        $r = Invoke-Run Install '2026-12-09 11:00:00'; $r.Check.Why | Should -Be 'No serious finding, and the important checks ran.'; $r.Check.Answer | Should -Be 'Ready for production'
        (Invoke-Run Uninstall '2026-12-09 12:00:00').Check.Answer | Should -Be 'Ready for production' -Because 'the signatures of the install run are in the test record'
    }
    It 'says that a recorded uninstall was clean, not that it was never recorded' {
        $u = Invoke-Run Uninstall '2026-12-09 10:00:00'; $l = Get-Area $u 'Left behind after uninstall'; $l.Count | Should -Be 1; $l[0].Status | Should -Be 'Passed'
    }
    It 'does not call an uninstall clean when the installation was never recorded' {
        $script:UnAdvice = $NotCompared; $u = Invoke-Run Uninstall '2026-12-09 10:00:00'; (Get-Area $u 'Left behind after uninstall')[0].Status | Should -Be 'Not checked'
    }
    It 'shows what the uninstall left behind also in the later install run' {
        [void](Invoke-Run Install '2026-12-09 09:00:00'); $script:UnAdvice = $Dirty; [void](Invoke-Run Uninstall '2026-12-09 10:00:00')
        $r = Invoke-Run Install '2026-12-09 11:00:00'; $r.Check.Answer | Should -Be 'Ready with remarks'; (Get-Area $r 'Left behind after uninstall')[0].Evidence | Should -Match '2026-12-09 10:00'
    }
    It 'drops an old finding when the uninstall was tested again and is clean now' {
        [void](Invoke-Run Install '2026-12-09 09:00:00'); $script:UnAdvice = $Dirty; [void](Invoke-Run Uninstall '2026-12-09 10:00:00'); [void](Invoke-Run Install '2026-12-09 11:00:00')
        $script:UnAdvice = $Clean; [void](Invoke-Run Uninstall '2026-12-09 12:00:00'); (Invoke-Run Install '2026-12-09 13:00:00').Check.Answer | Should -Be 'Ready for production'
    }
    It 'shows a finding of the install run also in the uninstall run' {
        [void](Invoke-Run Install '2026-12-09 08:00:00'); [void](Invoke-Run Uninstall '2026-12-09 09:00:00'); $script:Unsigned = @('C:\Program Files\Contoso\x.dll'); [void](Invoke-Run Install '2026-12-09 10:00:00')
        (Get-Area (Invoke-Run Uninstall '2026-12-09 11:00:00') 'Signatures')[0].Text | Should -Match 'without a signature'
    }
    It 'does not count tests of an older revision' {
        [void](Invoke-Run Install '2026-12-09 09:00:00'); [void](Invoke-Run Uninstall '2026-12-09 10:00:00'); [void](Invoke-Run Install '2026-12-09 11:00:00')
        $r = Invoke-Run Install '2026-12-09 12:00:00' -Rev 2; $l = Get-Area $r 'Lifecycle'; $l[0].Status | Should -Be 'Not checked'; $l[0].Text | Should -Match 'a successful uninstall.*another revision'
    }
    It 'does not count tests of another app ID with the same name' {
        [void](Invoke-Run Install '2026-12-09 09:00:00' -Id $AppB); [void](Invoke-Run Uninstall '2026-12-09 10:00:00' -Id $AppB)
        (Get-Area (Invoke-Run Install '2026-12-09 11:00:00') 'Lifecycle')[0].Status | Should -Be 'Not checked'
    }
    It 'does not count a successful uninstall when a newer one failed' {
        [void](Invoke-Run Install '2026-12-09 09:00:00'); [void](Invoke-Run Uninstall '2026-12-09 10:00:00'); [void](Invoke-Run Install '2026-12-09 11:00:00'); (Invoke-Run Uninstall '2026-12-09 12:00:00' -Fails).Check.Answer | Should -Be 'Not ready'
        $r = Invoke-Run Install '2026-12-09 13:00:00'; $r.Check.Answer | Should -Be 'Ready with remarks'; (Get-Area $r 'Lifecycle')[0].Text | Should -Match 'the last one failed'
    }
    It 'judges an uninstall by a dependency or supersedence as an uninstall' {
        $s = @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', $Found,
            '[Win32App][ActionProcessor] App with id: {A}, targeted intent: RequiredInstall, and enforceability: Enforceable has projected enforcement classification: InstalledOrNotInstalled with desired state: NotPresent. Current state is:',
            '[Win32App][GRSManager] Reset GRS value for app: {A} and user: 00000000-0000-0000-0000-000000000000.', '[Win32App] ===Step=== Execute retry 0', '+20', '[Win32App] lpExitCode 0', $NotFoundNow, '[Win32App][ExecutionActionHandler] Handler completed with action status: Success.')
        $an = Get-Case $s; $an.Verdict.Headline | Should -Be 'App was removed'; foreach ($r in $an.Rules) { $r.Result = 'No match'; $r.Hint = '' }
        $c = Get-PackageCheck $an; $c.Answer | Should -Not -Be 'Not ready'; @($c.Items | Where-Object { $_.Text -like 'The rule does not match what was installed*' }).Count | Should -Be 0
    }
    It 'keeps the more complete package check when a run is analysed again' {
        $an = Invoke-Run Install '2026-12-09 09:00:00'; $sig = { (@(ConvertFrom-JsonList (@(Get-TestRecord)[0].CheckTable)) | Where-Object { $_.Area -like 'Signatures*' }).Status }
        $key = "$AppA|$($an.Verdict.From.ToString('yyyy-MM-dd HH:mm:ss'))"; Invoke-Db { param($sql) & $sql 'UPDATE TestRun SET CheckTable = ? WHERE AttemptKey = ?' '[{"Area":"Signatures and files","Status":"Not checked"},{"Area":"App starts","Status":"Not checked"},{"Area":"a","Status":"Not checked"},{"Area":"b","Status":"Not checked"}]' $key } | Out-Null
        [void](Save-TestResult $an); & $sig | Should -Be 'Passed'
        $an.Check.Items = @(1..9 | ForEach-Object { New-CheckItem "x$_" 'Not checked' -Text 'x' }); [void](Save-TestResult $an); & $sig | Should -Be 'Passed'
    }
}

Describe 'R18-4 A block counts only for a file of this app' {
    BeforeAll {
        function Get-BlockEvent { param([string]$Message, [string]$Name = 'Contoso Reader 1.0', [string]$Setup = 'ContosoReader.msi')
            $script:BlockText = $Message; Mock Get-WinEvent { if ($FilterHashtable.Id -contains 8004) { [pscustomobject]@{ LogName = 'x'; RecordId = 1; TimeCreated = [datetime]'2026-12-10 10:01:00'; Id = 8004; LevelDisplayName = 'Error'; ProviderName = 'AppLocker'; Properties = @(); Message = $script:BlockText } } else { Write-Error -Message 'No events were found.' -ErrorId 'NoMatchingEventsFound' -ErrorAction Stop } }
            $p = New-FakePolicy -Name $Name -Setup $Setup; @((Get-RelatedEvent (New-AppState $p) ([datetime]'2026-12-10 10:00:00') ([datetime]'2026-12-10 10:05:00')).Events)[0] }
    }
    It '<Why>: <Want>' -ForEach @(
        @{ Why = 'own package folder'; Want = $true; Msg = '%WINDIR%\IMECACHE\11111111-AAAA-4AAA-8AAA-111111111111_1\FILES\X.EXE was prevented from running.'; Name = 'Contoso Reader 1.0'; Setup = 'setup.exe' }
        @{ Why = 'own setup file'; Want = $true; Msg = '%OSDRIVE%\TEMP\CONTOSOREADER.MSI was prevented from running.'; Name = 'Contoso Reader 1.0'; Setup = 'ContosoReader.msi' }
        @{ Why = 'another program of the vendor'; Want = $false; Msg = '%PROGRAMFILES%\CONTOSO\UPDATER\UPDATE.EXE was prevented from running.'; Name = 'Contoso Reader'; Setup = 'ContosoReader.msi' }
        @{ Why = 'a program with nearly the same name'; Want = $false; Msg = '%PROGRAMFILES%\CONTOSO\READER CLOUD SYNC\SYNC.EXE was prevented from running.'; Name = 'Contoso Reader 1.0'; Setup = 'ContosoReader.msi' }
        @{ Why = 'a setup.exe in another folder'; Want = $false; Msg = '%OSDRIVE%\USERS\X\DOWNLOADS\SETUP.EXE was prevented from running.'; Name = 'Contoso Reader 1.0'; Setup = 'setup.exe' }
        @{ Why = 'the package folder of another app'; Want = $false; Msg = '%WINDIR%\IMECACHE\22222222-BBBB-4BBB-8BBB-222222222222_1\CONTOSOREADER.MSI was prevented from running.'; Name = 'Contoso Reader 1.0'; Setup = 'ContosoReader.msi' }
    ) { (Get-BlockEvent $Msg $Name $Setup).Related | Should -Be $Want }
    It 'counts a block of a file that this attempt wrote' {
        $st = New-AppState (New-FakePolicy); $m = '%PROGRAMFILES%\CONTOSO\UPDATER\UPDATE.EXE was prevented from running.'
        Test-OwnBlock $m $st | Should -BeFalse; Test-OwnBlock $m $st @('C:\Program Files\Contoso\Updater\update.exe') | Should -BeTrue; Test-OwnBlock $m $st @('C:\Program Files\Fabrikam\update.exe') | Should -BeFalse
    }
    It 'counts a program of the install command, but never msiexec or a missing app ID' {
        $p = New-FakePolicy -Setup ''; $p.InstallCommandLine = 'msiexec.exe /i "x.msi" && contoso-post.exe /S'; $st = New-AppState $p
        Test-OwnBlock '%WINDIR%\CCMCACHE\A\CONTOSO-POST.EXE was prevented from running.' $st | Should -BeTrue; Test-OwnBlock '%SYSTEM32%\MSIEXEC.EXE was prevented from running.' $st | Should -BeFalse
        Test-OwnBlock '%PROGRAMFILES%\FABRIKAM\F.EXE was prevented from running.' ([pscustomobject]@{ Id = ''; Policy = [pscustomobject]@{ SetUpFilePath = ''; DetectionRule = ''; InstallCommandLine = '' } }) | Should -BeFalse
    }
    It 'names the block of another program, but not as the cause' {
        $script:Ev = { param($Text, $Rel) [pscustomobject]@{ Time = [datetime]'2026-12-10 10:00:30'; Log = 'AppLocker'; Id = 8004; Level = 'Error'; Provider = 'AppLocker'; Data = @(); Message = $Text; Related = $Rel; Block = $true; Audit = $false } }
        Mock Get-PackageEvent { & $script:Ev '%PROGRAMFILES%\CONTOSO\UPDATER\UPDATE.EXE was prevented from running.' $false }
        $an = Get-Case $Fail1603; $an.Verdict.Headline | Should -Not -Match 'blocked'; ($an.Verdict.Why -join ' ') | Should -Match 'another program at the same time.*low certainty'; (Get-SolutionCertainty $an @() @() @()).Level | Should -Not -Be 'high'
    }
}

Describe 'R18-5 Copied logs: the window and the console use the same "now"' {
    It 'takes the last line of all logs, not the last line of the app' {
        $d = Join-Path $TestDrive 'r18now'; $o = New-FakeLog $d (@($Begin) + $Run[0..3]); [void](New-FakeLog $d @('[Win32App] Something about {B}') -Start $o.AddHours(5) -NoPolicy)
        $s = New-Session $d 30; $st = Get-AppState $s $AppA; Get-SessionNow $s $st | Should -Be $s.LastTime; $s.LastTime | Should -BeGreaterThan $st.LastEntry.AddHours(4)
        (Get-LiveDetail ([pscustomobject]@{ Rows = @{}; Session = $s }) $AppA.ToLowerInvariant()).Headline | Should -Match 'did not finish'
    }
    It 'uses the clock on a live device' { (Get-SessionNow ([pscustomobject]@{ Live = $true; LastTime = [datetime]'2026-01-01' }) $null) | Should -BeGreaterThan (Get-Date).AddMinutes(-1) }
}

Describe 'R18-6 The verdict of the tool is not a fact for the AI' {
    It 'gives the verdict as context without a number' {
        $an = Get-Case $Fail1603; $p = New-AiPrompt $an @(); $facts = @($p -split "`r?`n" | Where-Object { $_ -match '^E\d+:' }) -join "`n"
        $facts | Should -Not -Match 'Result: FAILED'; $facts | Should -Match '1603'
        $p | Should -Match '(?m)^- .*Result: FAILED'; $p | Should -Match 'not a fact'
    }
    It 'does not accept the verdict as evidence for a cause' {
        $an = Get-Case $Fail1603; $p = New-AiPrompt $an @()
        $r = ConvertFrom-AiAnswer "FAILURE: The installation returned 1603 [E1]`nCAUSE: A locked driver file stopped the vendor service [the tool]`nSTEP 1: Close the vendor service before the installation [E1]`nCERTAINTY: high, the tool says so" $p @() $an.Verdict 'high'
        $r.Certainty | Should -Not -Be 'high'
        $id = [regex]::Match($p, '(?m)^(E\d+): Ruled out by the tool').Groups[1].Value; $id | Should -Not -BeNullOrEmpty
        $r = ConvertFrom-AiAnswer "FAILURE: The installation returned 1603 [E1]`nCAUSE: A locked driver file stopped the vendor service [$id]`nNOT THE CAUSE: The download worked [$id]`nSTEP 1: Close the vendor service before the installation [E1]`nCERTAINTY: high, the fact says so" $p @() $an.Verdict 'high'
        $r.Certainty | Should -Be 'low'; $r.NotCauseRefs | Should -Be $id; "$($r.Warnings)" | Should -Match 'conclusion of the tool'
    }
}

Describe 'R18-7 The next test runs the real command of the app' {
    BeforeAll { function Get-TestLine { param([string]$Cmd, [string[]]$Steps = $Fail1603, [int]$Intent = 3, [string]$Un = '', [string]$Setup = 'ContosoReader.msi') $p = New-FakePolicy -Intent $Intent -Setup $Setup; $p.InstallCommandLine = $Cmd; if ($Un) { $p.UninstallCommandLine = $Un }; (@((Get-NextTest (Get-Case $Steps $p)).Tests) | ForEach-Object { $_.Command }) -join ' || ' } }
    It 'keeps transforms and properties of an MSI and adds a log' { Get-TestLine 'msiexec /i "ContosoReader.msi" TRANSFORMS=company.mst MODE=2 /qn' | Should -Match '^psexec\.exe -s -i msiexec\.exe /i "ContosoReader\.msi" TRANSFORMS=company\.mst MODE=2 /qn /l\*v "C:\\Windows\\Logs\\Software\\Contoso_Reader_1\.0\.log"' }
    It 'keeps the log that the command already writes' { $c = Get-TestLine 'msiexec /i "ContosoReader.msi" /qn /l*v "C:\Logs\own.log"'; $c | Should -Match 'own\.log'; $c | Should -Not -Match 'Logs\\Software' }
    It 'removes Sysnative, which a 64-bit psexec does not find' { Get-TestLine '"%SystemRoot%\Sysnative\msiexec.exe" /i "ContosoReader.msi" /qn' | Should -Match '^psexec\.exe -s -i msiexec\.exe /i' }
    It 'uses the uninstall command after a failed uninstall' {
        $s = @($Begin[0], $Found) + $Run + '[Win32App] lpExitCode 1603' + $Failed; Get-TestLine 'msiexec /i "ContosoReader.msi" /qn' $s 4 'msiexec /x {11111111-2222-4333-8444-555555555555} /qn' | Should -Match 'msiexec\.exe /x \{11111111-2222-4333-8444-555555555555\} /qn /l\*v' }
    It 'never shows a password' { $c = Get-TestLine 'msiexec /i "ContosoReader.msi" LICENSEKEY=ABCD-1234 /qn'; $c | Should -Not -Match 'ABCD'; $c | Should -Match '<SECRET>' }
    It 'keeps the own switches of a PSADT command and only opens its window' { $c = Get-TestLine 'Deploy-Application.exe -DeploymentType Install -DeployMode Silent -AllowRebootPassThru' -Setup 'Deploy-Application.exe'; $c | Should -Match 'psexec\.exe -s -i Deploy-Application\.exe -DeploymentType Install -DeployMode Interactive -AllowRebootPassThru' }
    It 'works when the command is not in the logs' { Get-TestLine '' | Should -Match 'msiexec\.exe /i "ContosoReader\.msi" /qn /l\*v' }
}

Describe 'Audit of 21 December 2026' {
    It 'judges an install by the intent it ran with, after the assignment changed to Uninstall' {
        $d = Join-Path $TestDrive ([guid]::NewGuid())
        [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 0' + $Found + '[Win32App][ExecutionActionHandler] Handler completed with action status: Success.'))
        $p2 = New-FakePolicy -Intent 4; $p2.Version = 2
        [void](New-FakeLog $d @('[Win32App][V3Processor] Processing subgraph with app ids: {A}', $Found) -Policies @($p2) -Start '2026-12-10 11:00:00')
        $s = New-Session $d 30; $st = Get-AppState $s $AppA; $v = Get-Verdict $st ([datetime]'2026-12-10 11:05')
        $v.Status | Should -Be 'SUCCESS'; $v.Headline | Should -Not -Match 'Uninstall'
    }
    It 'counts check-in lines as time for copied logs, so a hung installer is over its limit' {
        $d = Join-Path $TestDrive ([guid]::NewGuid())
        [void](New-FakeLog $d ($Begin + $Run + '+7200' + '[Win32App] ---------- application poller starts. ----------' + '[Win32App] Requesting required apps' + '+60' + '[Win32App] ---------- application poller stopped. ----------'))
        $s = New-Session $d 30; $st = Get-AppState $s $AppA; $v = Get-Verdict $st (Get-SessionNow $s $st)
        $v.Status | Should -Be 'FAILED'; $v.Headline | Should -Match '60 minutes'
    }
    It 'gives the ESP advice for a failed app during Autopilot' {
        $r = Get-Scenario (@('[Win32App] EspPhase: DeviceSetup {A}') + $Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed)
        $r.Verdict.Status | Should -Be 'FAILED'; @($r.Verdict.Fix | Where-Object { $_ -like 'In ESP*' }).Count | Should -Be 1
    }
    It 'does not take a PSADT command that completed successfully as the failure' {
        $t = "[12-10-2026 10:00:00.000+60] [Install] [Start-ADTProcess] [Info] :: Executing [C:\Windows\IMECache\x\Files\setup.exe /S]...`r`n[12-10-2026 10:01:00.000+60] [Install] [Start-ADTProcess] [Success] :: Execution completed successfully with exit code [1].`r`n[12-10-2026 10:01:05.000+60] [Finalization] [Close-ADTSession] [Success] :: [Contoso] install completed in [65] seconds with exit code [0]."
        $f = Get-PsadtFinding $t; $f.Code | Should -BeNullOrEmpty; $f.ExitCode | Should -Be 0
    }
    It 'finds the quoted log path <C>' -ForEach @(
        @{ C = 'msiexec /i "App.msi" /qn /l*v "C:\Windows\Logs\Software\My App Install.log"'; Want = 'C:\Windows\Logs\Software\My App Install.log' }
        @{ C = 'setup.exe /s /v"/l*v \"C:\a b\c.log\" /qn"'; Want = 'C:\a b\c.log' }
        @{ C = 'msiexec /i a.msi /l*v C:\L\a.log'; Want = 'C:\L\a.log' }
    ) { Get-CommandLogPath $C | Should -Contain $Want }
    It 'checks a 32-bit file rule on System32 in SysWOW64' -Skip:(-not [Environment]::Is64BitOperatingSystem) {
        Expand-RulePath '%windir%\System32\x.dll' $true | Should -Be (Join-Path $env:windir 'SysWOW64\x.dll')
        Expand-RulePath '%windir%\System32\drivers\etc\hosts' $true | Should -Be (Join-Path $env:windir 'System32\drivers\etc\hosts')
        Expand-RulePath '%windir%\System32\x.dll' $false | Should -Be (Join-Path $env:windir 'System32\x.dll')
    }
    It 'shows exit code 0 without a Windows error code' { (Get-ErrorInfo 0).Display | Should -Be '0' }
}

Describe 'Open audit findings of 21 December 2026' {
    It 'reads <T> on a <Culture> device as <Want>' -ForEach @(
        @{ T = '12/10/2026 2:27:23 AM'; Culture = 'en-GB'; Want = '2026-12-10' }
        @{ T = '25/12/2026 14:00:00'; Culture = 'en-US'; Want = '2026-12-25' }
        @{ T = '05/12/2026 14:00:00'; Culture = 'en-GB'; Want = '2026-12-05' }
        @{ T = '05/12/2026 14:00:00'; Culture = 'en-US'; Want = '2026-05-12' }
        @{ T = '05-12-2026 10:00:00 AM'; Culture = 'en-US'; Want = '2026-12-05' }
    ) {
        $old = [Threading.Thread]::CurrentThread.CurrentCulture
        try { [Threading.Thread]::CurrentThread.CurrentCulture = $Culture; (ConvertTo-LooseDate $T).ToUniversalTime().ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) | Should -Be $Want }
        finally { [Threading.Thread]::CurrentThread.CurrentCulture = $old }
    }
    It 'still reads an ISO date with a negative offset' { (ConvertTo-LooseDate '2026-05-12T10:00:00-05:00').ToUniversalTime().ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) | Should -Be '2026-05-12 15:00' }
    It 'keeps the registry changes of a finished scan, with 0, 1 or more items' -ForEach @(@{ N = 0 }, @{ N = 1 }, @{ N = 3 }) {
        Import-ChangeSource; $script:n = $N
        $what = [pscustomobject]@{ Id = 'own-1'; Name = 'X'; Kind = 'Own'; Action = 'Install'; Start = (Get-Date).AddMinutes(-2); End = (Get-Date).AddMinutes(-1); From = (Get-Date).AddMinutes(-2); To = (Get-Date); ExitCode = '0'; Context = 'x'; Limit = 60 }
        $scan = [pscustomobject]@{ Done = $true }; $scan | Add-Member ScriptMethod Compare { param($a, $b, $c, $d, $e) $l = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'; for ($i = 0; $i -lt $script:n; $i++) { $f = New-Object IntuneAppWatch.FileFact; $f.Group = 'Registry'; $f.State = 'Removed'; $f.Path = "HKLM\x$i"; $l.Add($f) }; , $l }
        $r = New-ChangeRecord $what (New-Object IntuneAppWatch.FileList) $scan $null; $r.Items.Count | Should -Be $N; $r.Complete | Should -BeTrue
    }
    It 'sends only plain words of an error line to the article search' {
        Mock Get-DecisiveLine { @([pscustomobject]@{ First = $true; Text = 'Exception: Login failed for user svc_contosoapp on server sqlprod01.corp.fabrikam.local' }) }
        $q = Get-ErrorQuery ([pscustomobject]@{ State = [pscustomobject]@{ Name = 'Contoso Reader 1.0' } })
        $q | Should -Not -Match 'svc_|sqlprod|fabrikam'; $q | Should -Match 'Login failed'
    }
    It 'keeps only references of the prompt and removes links in Commands AI answers' {
        $r = ConvertFrom-CommandAiAnswer "SUGGESTION: [E42] Get the fix from https://example.invalid/fix.exe`nSUGGESTION: [E2] Add /L*v to the MSI command." "[E1] x`n[E2] y"
        $r.Suggestions[0].Text | Should -Not -Match 'https'; @($r.Suggestions[0].Refs).Count | Should -Be 0; $r.Suggestions[1].Refs | Should -Be 'E2'
    }
    It 'keeps a formula in a CSV cell as text' { Protect-CsvCell '=HYPERLINK("x")' | Should -Be "'=HYPERLINK(`"x`")"; Protect-CsvCell "`t=1" | Should -Be "'`t=1"; Protect-CsvCell 'Contoso' | Should -Be 'Contoso' }
    It 'counts error events by their level number, in every language' {
        Test-ErrorEvent ([pscustomobject]@{ Level = 'Erreur'; LevelValue = 2 }) | Should -BeTrue
        Test-ErrorEvent ([pscustomobject]@{ Level = 'Avertissement'; LevelValue = 3 }) | Should -BeFalse
        Test-ErrorEvent ([pscustomobject]@{ Level = 'Error' }) | Should -BeTrue
    }
    It 'hides values of user hives and secrets by name or by text' {
        Import-ChangeSource
        [IntuneAppWatch.RegScan]::Mask('HKU\S-1-5-21-1-2-3-1001\Software\Contoso', 'Theme', 'Dark') | Should -Be '(user value, 4 characters)'
        [IntuneAppWatch.RegScan]::Mask('HKLM\SOFTWARE\Contoso', 'ConnectionString', 'Server=x') | Should -Be '(hidden)'
        [IntuneAppWatch.RegScan]::Mask('HKLM\SOFTWARE\Contoso', 'Url', 'https://bob:hunter2@srv/x') | Should -Be '(hidden)'
        [IntuneAppWatch.RegScan]::Mask('HKLM\SOFTWARE\Contoso', 'InstallDir', 'C:\Program Files\Contoso') | Should -Be 'C:\Program Files\Contoso'
        [IntuneAppWatch.RegScan]::Mask('HKLM\SOFTWARE\Contoso', 'Code', '6F9619FF-8B86-D011-B42D-00C04FC964FF') | Should -Be '6F9619FF-8B86-D011-B42D-00C04FC964FF' -Because 'a GUID is no secret'
        [IntuneAppWatch.RegScan]::Mask('HKLM\SOFTWARE\Contoso', 'Style', 'Design: compact') | Should -Be 'Design: compact'
    }
    It 'ends the setup and the programs it started, but not an older program with a reused ID' {
        $t0 = [datetime]'2026-12-21 10:00'
        Mock Get-CimInstance { @([pscustomobject]@{ Name = 'cmd.exe'; ProcessId = 10; ParentProcessId = 1; CommandLine = 'cmd.exe /d /s /c "set IAW_RUN=IntuneAppWatch-Run-abc&& setup.exe"'; CreationDate = $t0 }
            [pscustomobject]@{ Name = 'setup.exe'; ProcessId = 11; ParentProcessId = 10; CommandLine = 'setup.exe'; CreationDate = $t0.AddSeconds(1) }
            [pscustomobject]@{ Name = 'old.exe'; ProcessId = 13; ParentProcessId = 11; CommandLine = 'x'; CreationDate = $t0.AddSeconds(-50) }) }
        Mock Stop-Process { }
        Stop-SystemRunTree 'IntuneAppWatch-Run-abc'
        Should -Invoke Stop-Process -Times 2 -Exactly; Should -Invoke Stop-Process -ParameterFilter { $Id -eq 13 } -Times 0 -Exactly
    }
}
