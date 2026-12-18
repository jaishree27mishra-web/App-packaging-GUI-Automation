# Tests for copied logs of another device and for the choice of the local AI model. All names are made up.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
    . (Join-Path $PSScriptRoot 'Fixtures.ps1')
    function New-Variant { param([string]$Device, [bool]$Loaded) [pscustomobject]@{ alias = 'phi-4-mini'; variantId = "Phi-4-mini-instruct-generic-$($Device.ToLower()):5"; type = 'Chat'; device = $Device; loaded = $Loaded } }
}
AfterAll { $script:SourceInfo = $null }

Describe 'Name of the device that copied logs come from' {
    It 'takes it from the name of an Intune diagnostics ZIP: <Folder>' -ForEach @(
        @{ Folder = 'DiagLogs-TESTVM01-20261201T071503Z-5b9657b-8df4f8134f6ec7e\(64) FoldersFiles ProgramData_Microsoft_IntuneManagementExtension_Logs'; Name = 'TESTVM01' }
        @{ Folder = 'DiagLogs-TEST-VM-02-20261201T071503Z'; Name = 'TEST-VM-02' }
    ) { $d = Join-Path $TestDrive $Folder; [void](New-Item -ItemType Directory $d -Force); $i = Get-SourceInfo $d; $i.Computer | Should -Be $Name; $i.Collected | Should -Be ([datetime]'2026-12-01'); $i.TimeZone | Should -Be '' }
    It 'prefers Information.txt of Download logs' {
        $d = Join-Path $TestDrive 'DiagLogs-OLDNAME-20261201T071503Z'; [void](New-Item -ItemType Directory "$d\Intune logs" -Force); "Saved:          2026-12-05 08:00:00`r`nTime zone:      W. Europe Standard Time, UTC+01:00`r`nComputer:       TESTVM03" | Set-Content "$d\Information.txt"
        $i = Get-SourceInfo "$d\Intune logs"; $i.Computer | Should -Be 'TESTVM03'; $i.Collected | Should -Be ([datetime]'2026-12-05')
    }
    It 'says unknown instead of the name of this computer' {
        $d = Join-Path $TestDrive 'some logs'; [void](New-FakeLog $d $Begin); $s = New-Session $d 30; $s.Source.Computer | Should -Be ''; Get-DeviceLabel | Should -Be 'unknown device'; Get-DeviceLabel $true | Should -Be $env:COMPUTERNAME
    }
    It 'names the device in the report, the device overview, the console and the result, and masks it for the AI' {
        $d = Join-Path $TestDrive 'DiagLogs-TESTVM09-20261201T071503Z\Intune logs'; [void](New-FakeLog $d ($Begin + $Run + '[Win32App] lpExitCode 1603' + $Failed)); $s = New-Session $d 30; $st = Get-AppState $s $AppA; $an = Invoke-Analysis $s $st (Get-Verdict $st (Get-SessionNow $s $st))
        $f = Join-Path $TestDrive 'r.html'; [void](New-HtmlReport $an $f); $h = [IO.File]::ReadAllText($f); $h | Should -Match 'Copied logs of TESTVM09'; $h | Should -Not -Match ('"dim">' + [regex]::Escape($env:COMPUTERNAME))
        (@($an.Verdict.Why) -join ' ') | Should -Match 'Copied logs of TESTVM09'; (Get-OverviewBlock (Get-DeviceOverview @()))[0].Title | Should -Be 'Device TESTVM09, copied logs'
        (Get-LiveHead ([pscustomobject]@{ Session = $s; Tick = 0 })).T -join '' | Should -Match 'COPIED LOGS of TESTVM09'
        Protect-Text 'Error on TESTVM09 today' (Get-RedactionList @() 'Contoso Reader 1.0') | Should -Be 'Error on <DEVICE> today'
    }
}

Describe 'Local AI: never the version for the graphics chip' {
    BeforeEach { $script:LocalAiProblem = ''; Mock Get-FoundryUrl { 'http://127.0.0.1:5000' }; Mock Get-LocalAiModel { 'phi-4-mini' }; Mock Get-LocalAiAvoid { @() }; Mock Test-LocalModel { 'Good' }; Mock Invoke-Tool { '' } }
    It 'does not load a model when the list takes too long' {
        Find-FoundryModel 'foundry.exe' '' | Should -BeNullOrEmpty; $script:LocalAiProblem | Should -Match 'still starting'; Should -Invoke Invoke-Tool -Times 0 -Exactly -ParameterFilter { $Arguments -like 'model load*' }
    }
    It 'waits longer for the list than Foundry Local needs after a fresh start' { [void](Get-FoundryList 'foundry.exe' 'cache list'); Should -Invoke Invoke-Tool -Times 1 -Exactly -ParameterFilter { $TimeoutSec -ge 180 } }
    It 'takes the version for the processor, also when the other one is in memory' {
        Mock Get-FoundryList { [pscustomobject]@{ List = @((New-Variant 'Gpu' $true), (New-Variant 'Cpu' $false)); Slow = $false } }
        (Find-FoundryModel 'foundry.exe' '').Model | Should -Be 'Phi-4-mini-instruct-generic-cpu:5'; Should -Invoke Invoke-Tool -Times 0 -Exactly -ParameterFilter { $Arguments -match 'gpu' }
    }
    It 'says what to do when only the version for the graphics chip is there' {
        Mock Get-FoundryList { [pscustomobject]@{ List = @(New-Variant 'Gpu' $true); Slow = $false } }
        Find-FoundryModel 'foundry.exe' '' | Should -BeNullOrEmpty; $script:LocalAiProblem | Should -Match 'choose the local AI again'
    }
    It 'says it in plain words when the AI program stops during the answer' {
        Mock Invoke-LocalApi { throw 'An existing connection was forcibly closed by the remote host' }; Mock Test-LocalPort { $false }
        $r = Invoke-LocalQuestion ([pscustomobject]@{ Engine = 'Microsoft Foundry Local'; Url = 'http://127.0.0.1:5000/v1/chat/completions'; Model = 'x' }) 'q'; $r.Answer | Should -Be ''; $r.Problem | Should -Match 'stopped while it was answering'
        Mock Test-LocalPort { $true }; (Invoke-LocalQuestion ([pscustomobject]@{ Engine = 'E'; Url = 'http://127.0.0.1:5000/v1/chat/completions'; Model = 'x' }) 'q').Problem | Should -Match 'did not answer'
    }
}

Describe 'AI question and answer of a big app' {
    It 'stays short, masks passwords before it cuts, and shows the rules that do not match first' {
        $d = Join-Path $TestDrive 'big'; $pol = New-FakePolicy; $pol.InstallCommandLine = 'setup.exe /s ' + ('PROP=value ' * 300) + 'PASSWORD="zqone zqtwo zqthree" ' + ('LAST=1 ' * 30)
        [void](New-FakeLog $d ($Begin + $Run + (1..400 | ForEach-Object { "!Error line $_ " + ('long text ' * 40) }) + '[Win32App] lpExitCode 1603' + $Failed) -Policies @($pol)); $s = New-Session $d 30; $st = Get-AppState $s $AppA; $an = Invoke-Analysis $s $st (Get-Verdict $st (Get-SessionNow $s $st))
        $an.Rules = @(1..60 | ForEach-Object { [pscustomobject]@{ Rule = "File C:\Program Files\Contoso\part$_.dll " + ('x' * 400); Actual = 'found ' + ('y' * 400); Result = $(if ($_ -eq 55) { 'No match' } else { 'Match' }) } })
        $p = New-AiPrompt $an @(); $p.Length | Should -BeLessThan 12000; (@($p -split "`n" | Where-Object { $_ -match '^E\d+:' }) -join '').Length | Should -BeLessThan 6000
        $p | Should -Match 'part55\.dll'; $p | Should -Match '56 more detection rules: 56 Match'; $p | Should -Match 'setup\.exe /s'; $p | Should -Not -Match 'zq(one|two|three)'; $p | Should -Match 'There are only the facts E1 to E\d+'
    }
    It 'cuts an endless list of fact numbers and keeps the lines before it' {
        $good = "FAILURE: It failed. [E1]`nCAUSE: A file is locked. [E2, E3]`nSTEP 1: Close the app. [E2]"; Remove-AiLoop $good | Should -Be $good
        Remove-AiLoop ($good + "`nNOT THE CAUSE: " + ((1..90 | ForEach-Object { "E$_" }) -join ', ') + ', E') | Should -Be $good
        Remove-AiLoop ($good + "`nTEST: " + ('Check the file again. ' * 20)) | Should -Match 'TEST: Check the file again\.\s*$'; Remove-AiLoop '' | Should -Be ''
    }
    It 'reads the answer word by word, stops at a loop and keeps a part when the time is over' {
        $sse = { param([string[]]$x) ": keep-alive`n`n" + (($x | ForEach-Object { 'data: ' + (ConvertTo-Json -Compress -Depth 5 @{ choices = @(@{ delta = @{ content = $_ } }) }) }) -join "`n`n") + "`n`n" }
        Read-AiStream (New-Object IO.StringReader ((& $sse @('FAILURE: ', 'It failed.')) + "data: [DONE]`nrest")) 5 | Should -Be 'FAILURE: It failed.'
        $rd = New-Object IO.StringReader (& $sse (@("CAUSE: Locked. [E2]`nNOT THE CAUSE: ") + (1..500 | ForEach-Object { "E$_, " }))); Read-AiStream $rd 5 | Should -Be 'CAUSE: Locked. [E2]'; $rd.ReadToEnd().Length | Should -BeGreaterThan 1000 -Because 'it stopped early'
        { Read-AiStream (New-Object IO.StringReader 'data: {"error":{"message":"out of memory"}}') 5 } | Should -Throw '*out of memory*'
    }
    It 'finds the error of a big MSI log also when a lot of text follows it: <Name>' -ForEach @(@{ Name = 'UTF-16'; Enc = 'Unicode' }, @{ Name = 'UTF-8'; Enc = 'UTF8' }) {
        $f = Join-Path $TestDrive "big_$Enc.log"; $w = New-Object IO.StreamWriter $f, $false, ([Text.Encoding]::$Enc); $fill = 'MSI (s) (A4:10) [10:01:01:123]: Executing op: FileRemove(,FileName=file.dll,,)'
        $w.WriteLine('=== Verbose logging started: 12/9/2026  10:00:00 ==='); $w.WriteLine('Old error in zqold.dll'); $w.WriteLine('Return value 3.'); for ($i = 0; $i -lt 3000; $i++) { $w.WriteLine($fill) }
        $w.WriteLine('=== Verbose logging started: 12/10/2026  10:00:30 ==='); for ($i = 0; $i -lt 60000; $i++) { $w.WriteLine($fill) }
        $w.WriteLine('Error 1306. Another application has exclusive access to zqcore.dll'); $w.WriteLine('Action ended 10:00:59: InstallFinalize. Return value 3.'); for ($i = 0; $i -lt 130000; $i++) { $w.WriteLine($fill) }; $w.WriteLine('MainEngineThread is returning 1603'); $w.Close()
        $t = Read-InstallerLog $f; $t | Should -Match 'zqcore\.dll'; $t | Should -Match 'returning 1603'; $t | Should -Not -Match 'zqold' -Because 'that was an earlier run'; $t.IndexOf('zqcore') | Should -BeLessThan $t.IndexOf('returning 1603'); $t.Length | Should -BeLessThan 9MB
        Read-SharedText $f 8MB | Should -Not -Match 'zqcore' -Because 'else the test proves nothing'
    }
}
