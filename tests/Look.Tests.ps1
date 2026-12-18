#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# The look of the window: name, About page, the button for other logs, and the motion.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\app\Watch-IntuneApp.ps1') -NoWeb -Ai Off -NoDatabase
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing
    function Wait-Window { param([double]$Seconds) $f = New-Object Windows.Threading.DispatcherFrame; $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [timespan]::FromSeconds($Seconds); $t.Tag = $f; $t.add_Tick({ param($s, $e) $s.Stop(); $s.Tag.Continue = $false }); $t.Start(); [Windows.Threading.Dispatcher]::PushFrame($f) }
    function Show-Test { $x = $script:Ui.Window; $x.WindowStartupLocation = 'Manual'; $x.Left = -6000; $x.ShowInTaskbar = $false; $x.ShowActivated = $false; $x.Show(); Wait-Window 0.2 }
    function Send-Click { param($Button) $Button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
    function Send-Wheel { param($Element, [int]$Delta) $e = New-Object Windows.Input.MouseWheelEventArgs ([Windows.Input.Mouse]::PrimaryDevice), 0, $Delta; $e.RoutedEvent = [Windows.UIElement]::PreviewMouseWheelEvent; $Element.RaiseEvent($e); $e.Handled }
}

Describe 'Name and developer' {
    It 'names the developer only on the About page and in the mail address' {
        $hit = @(Get-ChildItem (Join-Path $PSScriptRoot '..') -Recurse -File -Include *.ps1, *.cmd | Where-Object { $_.FullName -notmatch '\\tests\\' } | Select-String -Pattern 'jaishree')
        @($hit.Line.Trim()) | Sort-Object | Should -Be @("`$script:Developer = 'Jaishree Singh'", "`$script:FeedbackTo = 'jaishree-singh@hcl.com'")
    }
    It 'shows the new name in every start file' { foreach ($f in Get-ChildItem (Join-Path $PSScriptRoot '..\*.cmd')) { Get-Content $f.FullName -Raw | Should -Match '(?m)^title Intune App Log Analyzer\+AI' } }
}

Describe 'The window' {
    BeforeEach { if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { Set-ItResult -Skipped -Because 'a window needs an STA thread'; return }; New-ToolWindow 'x.ps1' @{} '' }
    AfterEach { if ($script:Ui) { Stop-Glide; $script:Ui.Window.Close(); $script:Ui = $null } }
    It 'has the About page with the developer, and leaves it again' {
        Show-Test; Send-Click $Ui.About; $Ui.AppName.Text | Should -Be 'About'; $Ui.Headline.Text | Should -Be 'Intune App Log Analyzer+AI'
        $l = @($Ui.Body.ItemsSource)[0]; $l.Title | Should -Be 'Developer'; $l.Lines[0].Text | Should -Be 'Jaishree Singh'; $l.Lines[0].Sub | Should -Be 'Vibe coder'
        $Ui.Tabs.Visibility | Should -Be 'Collapsed'; Show-App '11111111-aaaa-4aaa-8aaa-111111111111'; $Ui.AppName.Text | Should -Not -Be 'About'; $Ui.Tabs.Visibility | Should -Be 'Visible'; $Ui.Problems.Count | Should -Be 0
    }
    It 'has the button for logs of another machine right of Settings' {
        Mock Open-CopiedLog { }; Show-Test; Send-Click $Ui.OtherLogs; Should -Invoke Open-CopiedLog -Times 1 -Exactly
        $Ui.OtherLogs.IsVisible | Should -BeTrue; $a = $Ui.More.TranslatePoint((New-Object Windows.Point 0, 0), $Ui.Window); $b = $Ui.OtherLogs.TranslatePoint((New-Object Windows.Point 0, 0), $Ui.Window)
        $b.Y | Should -Be $a.Y; $b.X | Should -BeGreaterThan ($a.X + $Ui.More.ActualWidth)
        $Ui.ToolName.ActualWidth | Should -BeLessThan ($Ui.About.TranslatePoint((New-Object Windows.Point 0, 0), $Ui.ToolName).X + 1) -Because 'the name must not touch the About button'
    }
    It 'fades a page in and ends exactly at its place' {
        $script:Motion = $true; Show-Test; Show-AboutPage; Wait-Window 0.05; $Ui.Page.HasAnimatedProperties | Should -BeTrue; Wait-Window 0.6
        $Ui.Page.Opacity | Should -Be 1; $Ui.Page.RenderTransform.Y | Should -Be 0
    }
    It 'glides with the mouse wheel and then costs nothing' {
        $script:Motion = $true; Show-Test; Show-AboutPage; $Ui.Body.ItemsSource = [object[]]@(New-Block 'Long' @(1..80 | ForEach-Object { New-Line "Line $_" })); Wait-Window 0.3
        Send-Wheel $Ui.Scroll -120 | Should -BeTrue; Send-Wheel $Ui.Scroll -120 | Should -BeTrue; Wait-Window 1.2
        $Ui.Scroll.VerticalOffset | Should -Be 192; $Ui.Gliding | Should -BeFalse; $Ui.Glide | Should -BeNullOrEmpty
        Send-Wheel $Ui.Scroll 1200 | Should -BeTrue; Wait-Window 1.2; $Ui.Scroll.VerticalOffset | Should -Be 0; $Ui.Problems.Count | Should -Be 0
    }
    It 'stops the ring when a page is open' { $script:Motion = $true; $Ui.Ringing = $false; Set-Ring $true; $Ui.Ringing | Should -BeTrue; Show-Test; Show-AboutPage; $Ui.Ringing | Should -BeFalse; $Ui.Ring.HasAnimatedProperties | Should -BeFalse }
    It 'lets a message fade out and shows the next one in full' {
        $script:Motion = $true; Show-Test; Show-Hint 'One'; $Ui.HintEnd = (Get-Date).AddMilliseconds(100); Update-Window; $Ui.HintFade | Should -BeTrue; Wait-Window 0.4; Update-Window; "$($Ui.Toast.Visibility)" | Should -Be 'Collapsed'
        Show-Hint 'Two'; Wait-Window 0.6; "$($Ui.Toast.Visibility)" | Should -Be 'Visible'; $Ui.Toast.Opacity | Should -Be 1
    }
    It 'uses no motion at all when Windows turned animations off' {
        $script:Motion = $false; Show-Test; Show-AboutPage; $Ui.Page.HasAnimatedProperties | Should -BeFalse; Send-Wheel $Ui.Scroll -120 | Should -BeFalse; Set-Ring $true; [bool]$Ui.Ringing | Should -BeFalse
        $x = ConvertTo-StillXaml $script:WindowXaml; $x | Should -Not -Match 'Duration="0:0:0\.\d'; $x | Should -Not -Match 'Forever'; $q = [Windows.Markup.XamlReader]::Parse($x); $q | Should -BeOfType [Windows.Window]; $q.Close()
    }
}
