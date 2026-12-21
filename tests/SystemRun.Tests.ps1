#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Analyze app before packaging: the setup runs as SYSTEM like Intune, and the recommended detection rule is tested live. Invented apps only.

BeforeDiscovery {
    # -Skip is decided before BeforeAll runs, so it cannot use the functions of the tool.
    $script:IsAdmin = (New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off
    $script:ToolLogFile = Join-Path $TestDrive 'tool-errors.log'
    Import-ChangeSource
    function New-Fact { param([string]$State = 'New', [string]$Kind = 'Program', [string]$Path, [string]$Version = '')
        $f = New-Object IntuneAppWatch.FileFact; $f.Group = 'File'; $f.State = $State; $f.Kind = $Kind; $f.Path = $Path; $f.Folder = [IntuneAppWatch.Files]::Group($Path); $f.Version = $Version; $f.Size = 1000; $f.Time = [datetime]'2026-12-10 10:00:30'; $f }
    function New-TestRecord { param([object[]]$Items = @(), [object[]]$Programs = @(), [string]$Action = 'Install', [datetime]$Start = '2026-12-10 10:00:00')
        $l = New-Object 'System.Collections.Generic.List[IntuneAppWatch.FileFact]'; foreach ($i in $Items) { $l.Add($i) }
        [pscustomobject]@{ Id = 'own-1a2b3c4d'; Name = 'Contoso Reader'; Kind = 'Own'; Action = $Action; Start = $Start; End = $Start.AddMinutes(1); From = $Start; To = $Start.AddMinutes(2); ExitCode = '0'; Context = 'SYSTEM, 32-bit, like the Intune agent'; Limit = 60; Repair = $false; Live = $true; Complete = $true; Before = $true; Admin = $true; Programs = $Programs; Items = $l; File = '' } }
    function New-TestProgram { param([hashtable]$Set = @{}) $p = @{ Name = 'Contoso Reader'; Version = '1.0.5'; Publisher = 'Contoso'; Key = 'ContosoReader'; Path = 'x'; Is32 = $false; User = $false; Msi = $false; Hidden = $false; Uninstall = ''; Quiet = ''; Icon = ''; Folder = ''; SizeKB = '100' }; foreach ($k in $Set.Keys) { $p[$k] = $Set[$k] }; [pscustomobject]$p }
    function Get-RuleText { param($Policy) $j = ConvertFrom-Json $Policy.DetectionRule; [pscustomobject]@{ Type = [int]$j[0].DetectionType; Text = (ConvertFrom-Json $j[0].DetectionText) } }
}

Describe 'Recommended detection rule in the form of Intune' {
    It 'builds a registry rule on the uninstall entry and a file rule on the main program' {
        $r = New-TestRecord @(New-Fact -Path 'C:\Program Files\Contoso\reader.exe' -Version '1.0.5.0') @(New-TestProgram @{ Is32 = $true })
        $rules = @(Get-RecommendedRule $r | ForEach-Object { Get-RuleText $_ })
        $rules.Count | Should -Be 2
        $rules[0].Type | Should -Be 0; $rules[0].Text.KeyName | Should -Be 'DisplayVersion'; $rules[0].Text.Operator | Should -Be 5; $rules[0].Text.Check32BitOn64System | Should -BeTrue
        $rules[0].Text.Path | Should -Be 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ContosoReader'
        $rules[1].Type | Should -Be 2; $rules[1].Text.FileOrFolderName | Should -Be 'reader.exe'; $rules[1].Text.DetectionType | Should -Be 4; $rules[1].Text.DetectionValue | Should -Be '1.0.5.0'
    }
    It 'uses the product code for an MSI' {
        $r = New-TestRecord @() @(New-TestProgram @{ Msi = $true; Key = '{11111111-2222-4333-8444-555555555555}' })
        $x = Get-RuleText @(Get-RecommendedRule $r)[0]; $x.Type | Should -Be 1; $x.Text.ProductCode | Should -Be '{11111111-2222-4333-8444-555555555555}'; $x.Text.ProductVersionOperator | Should -Be 5
    }
    It 'tests no rule for a program in one user profile' {
        $r = New-TestRecord @(New-Fact -Path 'C:\Users\x\AppData\Local\Programs\Contoso\reader.exe' -Version '1.0.5.0') @(New-TestProgram @{ User = $true })
        @(Get-RecommendedRule $r).Count | Should -Be 0
    }
    It 'gives rules that Test-DetectionRule understands' {
        $r = New-TestRecord @() @(New-TestProgram @{ Key = 'ContosoDoesNotExist' })
        $t = @(Test-DetectionRule @(Get-RecommendedRule $r)[0] $true)[0]; $t.Type | Should -Be 'Registry'; $t.Result | Should -Be 'No match'; $t.Actual | Should -Be 'Key not found'
    }
}

Describe 'Live test of the rule after a tracked setup' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-Item -ItemType Directory $d) }
    It 'expects a match after an installation' {
        Mock Test-DetectionRule { [pscustomobject]@{ Type = 'File'; Rule = 'r'; Actual = 'Not found'; Result = 'No match'; Hint = '' } }
        $r = New-TestRecord @(New-Fact -Path 'C:\Program Files\Contoso\reader.exe' -Version '1.0.5.0') @(New-TestProgram)
        $c = @(Test-RecordedRule $r $d); $c.Count | Should -Be 2; $c[0].Good | Should -BeFalse
        $r | Add-Member -NotePropertyName RuleCheck -NotePropertyValue $c
        @((Get-PackageAdvice $r).Checks | Where-Object { $_.Text -like '*does not find the app right after the setup*' }).Count | Should -BeGreaterThan 0
    }
    It 'takes the rule of the saved installation after an uninstallation, and wants no match' {
        $in = New-TestRecord @(New-Fact -Path 'C:\Program Files\Contoso\reader.exe' -Version '1.0.5.0') @(New-TestProgram)
        [void](Save-ChangeRecord $in $d)
        Mock Test-DetectionRule { [pscustomobject]@{ Type = 'Registry'; Rule = 'r'; Actual = 'Found: 1.0.5'; Result = 'Match'; Hint = '' } }
        $out = New-TestRecord -Action 'Uninstall' -Start '2026-12-10 11:00:00'
        $c = @(Test-RecordedRule $out $d); $c.Count | Should -Be 2; ($c | Where-Object { $_.Good }).Count | Should -Be 0
        $out | Add-Member -NotePropertyName RuleCheck -NotePropertyValue $c
        @((Get-PackageAdvice $out).Checks | Where-Object { $_.Text -like '*still finds the app after the uninstallation*' }).Count | Should -BeGreaterThan 0
    }
    It 'tests nothing after an uninstallation without a saved installation' { @(Test-RecordedRule (New-TestRecord -Action 'Uninstall') $d).Count | Should -Be 0 }
    It 'keeps the result in the saved record' {
        $r = New-TestRecord @(New-Fact -Path 'C:\Program Files\Contoso\reader.exe' -Version '1.0.5.0') @(New-TestProgram)
        $r | Add-Member -NotePropertyName RuleCheck -NotePropertyValue @([pscustomobject]@{ Type = 'File'; Rule = 'r'; Actual = 'Found with: 1.0.5.0'; Result = 'Match'; Good = $true; Hint = '' })
        $f = (Save-ChangeRecord $r $d).File; $back = Read-ChangeRecord $f
        @($back.RuleCheck)[0].Good | Should -BeTrue; ((Get-PackageAdvice $back).Facts | Where-Object { $_.Name -eq 'Detection rule tested (File)' }).Value | Should -Match '^Match'
    }
}

Describe 'Setup as SYSTEM, like Intune' {
    It 'needs administrator rights' { Mock Test-Admin { $false }; (Invoke-SystemRun 'cmd /c exit 0' $TestDrive).Error | Should -Match 'administrator' }
    It 'needs the package folder' { Mock Test-Admin { $true }; (Invoke-SystemRun 'setup.exe /S' (Join-Path $TestDrive 'missing')).Error | Should -Match 'not found' }
    It 'names the meaning of exit code <C>' -ForEach @(@{ C = 0; W = 'Success' }, @{ C = 3010; W = 'Soft reboot' }, @{ C = 1641; W = 'Hard reboot' }, @{ C = 1618; W = 'Retry' }, @{ C = 1603; W = 'Failed' }) { Get-ExitCodeText $C | Should -Match $W }
    It 'runs as SYSTEM in a 32-bit process and returns the exit code' -Skip:(-not $IsAdmin -or -not [Environment]::Is64BitOperatingSystem) {
        $r = Invoke-SystemRun 'if defined PROCESSOR_ARCHITEW6432 (whoami /user | find "S-1-5-18" >nul && exit 3010) else (exit 64)' $TestDrive 2
        $r.Error | Should -BeNullOrEmpty; $r.ExitCode | Should -Be 3010
        @(Get-ScheduledTask -TaskName 'IntuneAppWatch-Run-*' -ErrorAction SilentlyContinue).Count | Should -Be 0 -Because 'the one-time task is deleted after the run'
    }
    It 'stops at the time limit like Intune' -Skip:(-not $IsAdmin) {
        $r = Invoke-SystemRun 'ping -n 200 127.0.0.1 >nul' $TestDrive 1; $r.TimedOut | Should -BeTrue
    }
}
