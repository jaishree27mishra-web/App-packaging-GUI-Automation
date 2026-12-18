#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Bug 11: the facts that decide the cause must be in the question for the AI. Made-up apps and files only.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
    . (Join-Path $PSScriptRoot 'Fixtures.ps1')
    function Get-Case {
        param([string[]]$Steps, $Policy = (New-FakePolicy))
        $d = Join-Path $TestDrive ([guid]::NewGuid()); [void](New-FakeLog $d $Steps @($Policy) ([datetime]'2026-12-10 10:00:00'))
        $s = New-Session $d 30; $p = @(Find-App $Policy.Name $s.Policies)[0]; $st = Get-AppState $s $p.Id
        Invoke-Analysis $s $st (Get-Verdict $st ([datetime]'2026-12-10 12:00:00'))
    }
    $script:Fail1603 = @($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed
}

Describe 'Facts for the AI (bug 11)' {
    It 'says why the tool came to the result, but not the general text about the error code' {
        $an = Get-Case $Fail1603; $an.Verdict.Why.Clear(); foreach ($x in "$($an.Verdict.Code.Why)", 'The installer returned 1603, which is set as Failed in the app.', 'The detection rule matches NOW. zqwhy') { $an.Verdict.Why.Add($x) }
        $e = (New-AiFacts $an).Evidence -join "`n"; $e | Should -Match 'Reason of the result: The detection rule matches NOW\. zqwhy'; ([regex]::Matches($e, 'Reason of the result')).Count | Should -Be 1
    }
    It 'gives the hint of a rule that does not match' {
        $an = Get-Case $Fail1603; $an.Rules = @([pscustomobject]@{ Type = 'File'; Rule = 'File C:\Program Files\Contoso\a.exe exists'; Actual = 'not found'; Result = 'NotMatch'; Hint = 'The file exists here: C:\Program Files (x86)\Contoso\a.exe'; Script = $null })
        (New-AiFacts $an).Evidence -join "`n" | Should -Match 'Result: NotMatch\. The file exists here: C:\\Program Files \(x86\)'
    }
    It 'gives the uninstall command when it was an uninstallation' {
        $p = New-FakePolicy -Intent 4; $p.UninstallCommandLine = 'msiexec /x zqremove.msi /qn'; $an = Get-Case $Fail1603 -Policy $p; $an.State.Intent | Should -Be 4
        $e = (New-AiFacts $an).Evidence -join "`n"; $e | Should -Match 'Uninstall command: msiexec /x zqremove'; $e | Should -Match 'This was an uninstallation'; $e | Should -Not -Match '(?m)^Install command'
    }
    It 'names all suspected files and no help text of the window' {
        $an = Get-Case $Fail1603; $an.Suspect = [pscustomobject]@{ Named = $true; Kind = 'Named'; Line = 'zqfirst.dll is named.'; Certainty = 'low'; Source = 'MSI log'; Quote = 'zqfirst.dll failed'; Hints = @()
            Checks = @('File tracking: there is no list of changes for this installation. Press L to search for it, or keep the live window open during the next test.', 'Not on this device.'); Others = @('zqruntime.dll is missing. Certainty: high.') }
        $e = (New-AiFacts $an).Evidence -join "`n"; $e | Should -Match 'zqruntime\.dll'; $e | Should -Not -Match 'Press L'
    }
    It 'does not write the same message twice, and asks the right question about a locked file' {
        $an = Get-Case $Fail1603; $q = 'Error 1306. Another application has exclusive access to the file zqcore.dll'; $an.Verdict.Why.Clear(); $an.Verdict.Why.Add($q)
        $an.Suspect = [pscustomobject]@{ Named = $true; Kind = 'Locked'; Line = 'zqcore.dll is locked.'; Certainty = 'high'; Source = 'MSI log'; Quote = $q; Hints = @(); Checks = @(); Others = @() }
        $p = New-AiPrompt $an @(); ([regex]::Matches($p, 'Another application has exclusive access')).Count | Should -Be 1; $p | Should -Match 'which program can hold it open'; $p | Should -Not -Match 'runtime normally installs it'
    }
    It 'keeps two product codes apart, and still masks them' {
        $p = New-FakePolicy -Intent 4; $p.UninstallCommandLine = 'msiexec /x {AAAAAAAA-0000-0000-0000-0000000000A1} /qn'; $an = Get-Case $Fail1603 -Policy $p
        $an.Rules = @([pscustomobject]@{ Type = 'MSI'; Rule = 'MSI {BBBBBBBB-0000-0000-0000-0000000000B2}'; Actual = 'installed'; Result = 'NotMatch'; Hint = ''; Script = $null })
        $x = New-AiPrompt $an @(); $x | Should -Match '<GUID 1>'; $x | Should -Match '<GUID 2>'; $x | Should -Not -Match '0000000000(A1|B2)'
    }
    It 'says no suspected file only as an instruction, not as a numbered fact' {
        $an = Get-Case $Fail1603; $an.Suspect = Get-Suspect $an; $x = New-AiPrompt $an @(); $x | Should -Match '(?m)^Suspected file: none'; $x | Should -Not -Match '(?m)^E\d+: Suspected file: none'
    }
    It 'does not take a harmless line of the Intune agent as the first error' { $script:NoiseRx.IsMatch('Failed to read the reporting cache, will continue') | Should -BeTrue }
}
