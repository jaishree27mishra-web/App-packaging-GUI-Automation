#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# A German Windows: dates in detection rules and German MSI logs. Made-up app and file names only.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
    $script:OldCulture = [Threading.Thread]::CurrentThread.CurrentCulture
    $u = [string][char]0xFC
    $script:GermanMsi = @(
        "=== Ausf${u}hrliche Protokollierung gestartet: 17.12.2026  09:00:00  Buildtyp: SHIP UNICODE 5.00.10011.00 ==="
        'MSI (s) (A4:10) [09:00:10:123]: Produkt: Contoso Reader -- Fehler 1722. Problem mit Paket. zqoldrun'
        "Aktion beendet um 09:00:11: InstallFinalize. R${u}ckgabewert 3."
        '=== Protokollierung beendet: 17.12.2026  09:00:12 ==='
        "=== Ausf${u}hrliche Protokollierung gestartet: 18.12.2026  10:00:00  Buildtyp: SHIP UNICODE 5.00.10011.00 ==="
        'MSI (s) (A4:10) [10:00:30:124]: Produkt: Contoso Reader -- Fehler 1306. Eine andere Anwendung hat exklusiven Zugriff auf die Datei zqcore.dll.'
        'Fehler 1306. Eine andere Anwendung hat exklusiven Zugriff auf die Datei zqcore.dll.'
        "Aktion beendet um 10:00:59: InstallFinalize. R${u}ckgabewert 3."
        '=== Protokollierung beendet: 18.12.2026  10:01:00 ===') -join "`r`n"
}
AfterAll { [Threading.Thread]::CurrentThread.CurrentCulture = $script:OldCulture }

Describe 'German Windows' {
    BeforeEach { [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('de-DE') }
    It 'compares the date of a detection rule as a date' {
        Compare-RuleValue ([datetime]'2026-12-18') '2026-12-01T00:00:00.000Z' 5 'date' | Should -BeTrue
        Compare-RuleValue ([datetime]'2026-12-18') '2026-12-01T00:00:00.000Z' 8 'date' | Should -BeFalse
        Compare-RuleValue ([datetime]'2026-03-05') '2026-04-01T00:00:00.000Z' 5 'date' | Should -BeFalse
    }
    It 'reads a dotted date day first' {
        (ConvertTo-LooseDate '05.12.2026 10:05:00').Month | Should -Be 12
    }
    It 'splits a German MSI log into its runs and takes the error of the last run' {
        $ses = Select-InstallerSession $script:GermanMsi ([datetime]'2026-12-18 10:00:00') ([datetime]'2026-12-18 10:02:00')
        $ses.Text | Should -Not -Match '1722'
        $f = Get-MsiFinding $ses.Text
        $f.Code | Should -Be 1306
    }
    It 'finds the first error of a big German MSI log' {
        $p = Join-Path $TestDrive 'big-de.log'; $u = [string][char]0xFC
        $sb = New-Object Text.StringBuilder
        [void]$sb.AppendLine("=== Ausf${u}hrliche Protokollierung gestartet: 18.12.2026  10:00:00 ===").AppendLine('Fehler 1306. Eine andere Anwendung hat exklusiven Zugriff auf die Datei zqcore.dll.').AppendLine("Aktion beendet um 10:00:59: InstallFinalize. R${u}ckgabewert 3.")
        $fill = 'MSI (s) (A4:10) [10:01:00:000]: Eigenschaft geaendert: CONTOSOPROPERTY = 1 und noch mehr Text, damit die Zeile lang wird.'
        for ($i = 0; $i -lt 120000; $i++) { [void]$sb.AppendLine($fill) }
        [IO.File]::WriteAllText($p, $sb.ToString(), [Text.Encoding]::Unicode)
        Read-InstallerLog $p 4MB | Should -Match 'Fehler 1306'
    }
}
Describe 'Long paths' {
    It 'gives one clear message for a log path over 260 characters in Windows PowerShell 5.1' -Skip:($PSVersionTable.PSVersion.Major -ge 6) {
        { Resolve-LogPath ('C:\' + ('x' * 270)) } | Should -Throw '*longer than 260 characters*'
    }
    It 'puts the Intune logs of a diagnostics ZIP into a short folder' {
        Get-ZipTarget '(64) FoldersFiles ProgramData_Microsoft_IntuneManagementExtension_Logs/AppWorkload.log' | Should -Be 'Intune logs\AppWorkload.log'
    }
    It 'unpacks the other files when one path is too long' {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zip = Join-Path $TestDrive 'DiagLogs-PC-TEST01.zip'; $z = [IO.Compression.ZipFile]::Open($zip, 'Create')
        foreach ($n in 'Intune logs/AppWorkload.log', ('Intune logs/' + ('Contoso_Reader_' * 20) + '.log')) { $w = New-Object IO.StreamWriter ($z.CreateEntry($n).Open()); $w.Write('x'); $w.Dispose() }
        $z.Dispose()
        $dest = Join-Path $TestDrive 'out'
        { Expand-LogZip $zip $dest } | Should -Not -Throw
        Test-Path -LiteralPath (Join-Path $dest 'Intune logs\AppWorkload.log') | Should -BeTrue
    }
}
Describe 'Slow list of the local AI' {
    It 'offers no model by its short name when the list of Foundry Local is slow' {
        Mock Get-FoundryList { [pscustomobject]@{ List = @(); Slow = $true } }
        Mock Invoke-LocalApi { throw 'must not be asked' }
        $o = @(Get-ModelOffer 'http://127.0.0.1:5000' ([pscustomobject]@{ Memory = 32; Free = 100 }) 'C:\x\foundry.exe')
        $o.Count | Should -Be 0
        $script:LocalAiProblem | Should -Match 'still starting'
    }
}

Describe 'MSI logs without "Return value 3" (bug 11)' {
    It 'keeps the line that says the product is not installed (exit 1605)' {
        $t = "MSI (s) (A0:B4) [10:00:01:000]: Product: Contoso Reader -- This action is only valid for products that are currently installed.`r`nThis action is only valid for products that are currently installed.`r`nMSI (s) (A0:B4) [10:00:02:000]: MainEngineThread is returning 1605"
        $f = Get-MsiFinding $t; $f.ExitCode | Should -Be 1605; ($f.Lines -join ' ') | Should -Match 'only valid for products that are currently installed'
    }
    It 'keeps the line that says another installation is running (exit 1618)' {
        $t = "MSI (s) (A0:B4) [10:00:01:000]: Another installation is in progress. You must complete that installation before continuing this one.`r`nMSI (s) (A0:B4) [10:00:01:500]: Failed to grab execution mutex. System error 258.`r`nMSI (s) (A0:B4) [10:00:02:000]: MainEngineThread is returning 1618"
        $f = Get-MsiFinding $t; ($f.Lines -join ' ') | Should -Match 'Another installation is in progress'; ($f.Lines -join ' ') | Should -Match 'execution mutex'
    }
    It 'knows MSI message 1601 as disk space' { (Get-MsiMessageInfo 1601).Title | Should -Be 'Not enough disk space' }
}
