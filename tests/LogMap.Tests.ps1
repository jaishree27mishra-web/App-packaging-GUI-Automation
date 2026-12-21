#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# The tab "Log map": which logs are shown, where the error is, the lines of a log, copy, and the same map in the report. All names are invented.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
    . (Join-Path $PSScriptRoot 'Fixtures.ps1')
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing
    $script:ToolLogFile = Join-Path $TestDrive 'tool-errors.log'
    function Get-MapCase {
        param([string[]]$Steps, [hashtable]$Logs = @{})
        $d = Join-Path $TestDrive ([guid]::NewGuid()); $last = New-FakeLog $d $Steps @(New-FakePolicy)
        foreach ($k in $Logs.Keys) { $f = Join-Path $d $k; [IO.File]::WriteAllText($f, $Logs[$k], (New-Object Text.UTF8Encoding $false)); (Get-Item $f).LastWriteTime = $last }
        $s = New-Session $d 30; $p = @(Find-App 'Contoso Reader 1.0' $s.Policies)[0]; $st = Get-AppState $s $p.Id
        Invoke-Analysis $s $st (Get-Verdict $st ([datetime]'2026-12-10 12:00:00'))
    }
    $script:Fail = @($Begin) + $Run + '[Win32App] lpExitCode 1603' + $Failed
    $script:Msi = "=== Verbose logging started: 12/10/2026  10:00:30  Build type: SHIP UNICODE 5.00.10011.00 ===`r`nMSI (s) (10:00:31:000): Product: Contoso Reader`r`nMSI (s) (10:00:32:000): Command Line: SERVERPASSWORD=Hunter2Secret`r`nCustomAction CA_CheckLicense returned actual error code 1603 (note this may not be 100% accurate if translation happened inside sandbox)`r`nAction ended 10:00:33: InstallFinalize. Return value 3.`r`nMSI (s) (10:00:34:000): Product: Contoso Reader -- Installation failed.`r`n"
    function Wait-Window { param([double]$Seconds) $f = New-Object Windows.Threading.DispatcherFrame; $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [timespan]::FromSeconds($Seconds); $t.Tag = $f; $t.add_Tick({ param($s, $e) $s.Stop(); $s.Tag.Continue = $false }); $t.Start(); [Windows.Threading.Dispatcher]::PushFrame($f) }
    function Send-Click { param($Button) $Button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
}

Describe 'Log map' {
    It 'shows every log that was read and marks the one with the first real error' {
        $an = Get-MapCase $Fail @{ 'ContosoReader.msi.log' = $Msi }; $m = Get-LogMap $an
        $m.Status | Should -Be 'FAILED'; @($m.Nodes.Name) | Should -Contain 'AppWorkload.log'; @($m.Nodes.Name) | Should -Contain 'ContosoReader.msi.log'
        $c = @($m.Nodes | Where-Object { $_.Cause }); $c.Count | Should -Be 1; $m.Nodes[0].Cause | Should -BeTrue -Because 'the log with the error comes first'
        $first = Get-DecisiveLine $an | Where-Object { $_.First }; $c[0].Name | Should -Be $first.File; $hit = @($c[0].Lines | Where-Object { $_.First }); $hit.Count | Should -Be 1; $hit[0].Tone | Should -Be 'Bad'; $hit[0].Text | Should -Match ([regex]::Escape($first.Text.TrimEnd('.')))
        @($m.Nodes.Id | Select-Object -Unique).Count | Should -Be $m.Nodes.Count
    }
    It 'gives the lines of the Intune log their real line numbers' {
        $an = Get-MapCase $Fail; $n = (Get-LogMap $an).Nodes | Where-Object { $_.Name -eq 'AppWorkload.log' }; $rows = [IO.File]::ReadAllLines($n.Path)
        $x = $n.Lines | Where-Object { $_.Text -match 'lpExitCode 1603' }; $x | Should -Not -BeNullOrEmpty; $rows[$x.Line - 1] | Should -Match 'lpExitCode 1603'
    }
    It 'masks passwords in the lines, in the copied text and in the report' {
        $an = Get-MapCase $Fail @{ 'ContosoReader.msi.log' = $Msi }; $m = Get-LogMap $an; $n = $m.Nodes | Where-Object { $_.Name -eq 'ContosoReader.msi.log' }
        @($n.Lines.Text) -join ' ' | Should -Match 'SERVERPASSWORD'; Get-MapText $m $n | Should -Not -Match 'Hunter2Secret'; Get-MapHtml $m | Should -Not -Match 'Hunter2Secret'
    }
    It 'shows no cause for an app that was installed' {
        $m = Get-LogMap (Get-MapCase (@($Begin) + $Run + '[Win32App] lpExitCode 0' + $Found)); $m.Status | Should -Be 'SUCCESS'; @($m.Nodes | Where-Object { $_.Cause }).Count | Should -Be 0; $m.Nodes.Count | Should -BeGreaterThan 0
    }
    It 'names the logs that have no place in the picture' {
        $an = Get-MapCase $Fail @{ 'ContosoReader.msi.log' = $Msi }; $m = Get-LogMap $an -MaxNodes 1; $m.Nodes.Count | Should -Be 1; $m.More.Count | Should -BeGreaterThan 0; $m.Nodes[0].Cause | Should -BeTrue
    }
    It 'shortens a long log but keeps the error and says how many lines are left out' {
        $l = @(1..900 | ForEach-Object { [pscustomobject]@{ Text = "$_"; Tone = ''; First = ($_ -eq 100) } }); $r = Select-MapLine $l 300
        $r.Lines.Count | Should -Be 300; $r.Left | Should -Be 600; @($r.Lines | Where-Object { $_.First }).Count | Should -Be 1; $r.Lines[-1].Text | Should -Be '900'; $r.Lines.Text | Should -Contain '99'
    }
    It 'places no log on another one' {
        foreach ($count in 1, 2, 5, 14) {
            $m = [pscustomobject]@{ Nodes = @(1..$count | ForEach-Object { [pscustomobject]@{ Id = "log$_"; Kind = 'Intune log' } }) }; $p = Get-MapPlace $m; $p.Spots.Count | Should -Be $count
            @($p.Spots | ForEach-Object { "$($_.X)|$($_.Y)" } | Select-Object -Unique).Count | Should -Be $count; foreach ($s in $p.Spots) { $s.Y | Should -BeGreaterOrEqual 0; ($s.Y + 50) | Should -BeLessOrEqual $p.Height }
        }
    }
    It 'puts the logs in one column when the window is narrow' {
        $m = [pscustomobject]@{ Nodes = @(1..5 | ForEach-Object { [pscustomobject]@{ Id = "log$_"; Kind = 'Intune log' } }) }; $p = Get-MapPlace $m -Narrow
        $p.Width | Should -BeLessThan 300; @($p.Spots.X | Select-Object -Unique).Count | Should -Be 1; @($p.Spots.Y | Select-Object -Unique).Count | Should -Be 5; $p.Spots[0].Y | Should -BeGreaterThan 72; $p.Spots[-1].Y + 50 | Should -Be $p.Height; $p.Spots[0].Node.Id | Should -Be 'log1' -Because 'the log with the error is on top'
    }
    It 'has the map in the report and in a file to share, with a link and a Copy button for every log' {
        $an = Get-MapCase $Fail @{ 'ContosoReader.msi.log' = $Msi }; $m = Get-LogMap $an
        foreach ($f in (New-HtmlReport $an (Join-Path $TestDrive 'report.html')), (Save-LogMap $an (Join-Path $TestDrive 'share'))) {
            $h = [IO.File]::ReadAllText($f); $h | Should -Match 'id="logmap"'; foreach ($n in $m.Nodes) { $h | Should -Match "href=`"#$($n.Id)`""; $h | Should -Match "<details class=`"maplog`" id=`"$($n.Id)`"" }
            $h | Should -Match 'data-copy="log1"'; $h | Should -Not -Match '<script[^>]+src='
        }
    }
    It 'writes text of a log as text, never as HTML' {
        $an = Get-MapCase (@($Begin) + $Run + '![Win32App] {A} <img src=x onerror=alert(1)> failed' + '[Win32App] lpExitCode 1603' + $Failed); $h = Get-MapHtml (Get-LogMap $an); $h | Should -Match '&lt;img'; $h | Should -Not -Match '<img'
    }
}

Describe 'Log map in the window' {
    BeforeEach { if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { Set-ItResult -Skipped -Because 'a window needs an STA thread'; return }; New-ToolWindow 'x.ps1' @{} '' }
    AfterEach { if ($script:Ui) { Stop-Glide; $script:Ui.Window.Close(); $script:Ui = $null } }
    It 'opens at the error, shows another log after a click, and copies its lines' {
        $script:Copied = ''; Mock Set-MapClipboard { $script:Copied = $Text }; $an = Get-MapCase $Fail @{ 'ContosoReader.msi.log' = $Msi }
        $x = $Ui.Window; $x.WindowStartupLocation = 'Manual'; $x.Left = -6000; $x.ShowInTaskbar = $false; $x.ShowActivated = $false; $x.Show(); Wait-Window 0.2
        Show-App $AppA; $Ui.Detail = [pscustomobject]@{ Key = $AppA; Core = 'c'; Ran = $true; Settled = $true; Blocks = @(); Story = @(); Sig = 's'; Status = 'FAILED' }
        $msg = New-SolutionMessage $AppA 'c' $an 'Done'; Receive-Message ([pscustomobject]@{ Kind = 'Solution'; Data = $msg }); "$($Ui.MapView.Visibility)" | Should -Be 'Collapsed'
        $Ui.TabMap.IsChecked = $true; Wait-Window 0.3; "$($Ui.MapView.Visibility)" | Should -Be 'Visible'; $Ui.MapButtons.Count | Should -Be $msg.Map.Nodes.Count; $Ui.MapNode.Cause | Should -BeTrue
        $other = $msg.Map.Nodes | Where-Object { -not $_.Cause } | Select-Object -First 1; Send-Click $Ui.MapButtons[$other.Id]; $Ui.MapTitle.Text | Should -Be $other.Name
        Send-Click $Ui.MapCopy; $Copied | Should -Match ([regex]::Escape($other.Name)); $Copied | Should -Match ([regex]::Escape($other.Lines[0].Text)); $Ui.ToastText.Text | Should -Match '^Copied'
        # New facts must not close the log that is open.
        Receive-Message ([pscustomobject]@{ Kind = 'Solution'; Data = (New-SolutionMessage $AppA 'c' $an 'Done') }); $Ui.MapTitle.Text | Should -Be $other.Name
        $x.Width = 800; Wait-Window 0.3; $Ui.MapNarrow | Should -BeTrue; $Ui.MapTitle.Text | Should -Be $other.Name; $x.Width = 1160; Wait-Window 0.3; $Ui.MapNarrow | Should -BeFalse
        $Ui.TabResult.IsChecked = $true; "$($Ui.MapView.Visibility)" | Should -Be 'Collapsed'; $Ui.Problems.Count | Should -Be 0
    }
}
