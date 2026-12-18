# Windows.ps1 - the question at the start and the second window.
# Two windows: the live window writes the picked app into a small file in the profile of the user, the analysis window reads it.

function Select-View {
    # Returns View (Live, App, Both, Quit) and Name.
    Set-WindowTitle; Write-Host ''; Write-ToolName; Write-Host ''; Write-Host '  What do you want to do?' -ForegroundColor Cyan
    Write-Host '  1 = Live: see every app that Intune installs on this device'
    Write-Host '  2 = One app: type its name and watch it'
    Write-Host '  3 = Both, in two windows'
    $a = (Read-Host '  Number or app name (Enter = 3, Q = quit)').Trim()
    $view = switch ($a) { '' { 'Both' } '1' { 'Live' } '2' { 'App' } '3' { 'Both' } 'q' { 'Quit' } default { 'App' } }
    return [pscustomobject]@{ View = $view; Name = $(if ($a -notin '', '1', '2', '3', 'q') { $a }) }
}

# The name that every screen, window title and report shows. The developer is named only on the About page.
$script:ToolName = 'Intune App Log Analyzer+AI'
$script:Developer = 'Jaishree Singh'

function Set-WindowTitle {
    # The title stays visible while the text scrolls, so the name is at its beginning. Without a text the last title is set again,
    # because programs like winget or Copilot change it.
    param([string]$Text)
    if ($Text) { $script:TitleText = "$script:ToolName - $Text" } elseif (-not $script:TitleText) { $script:TitleText = $script:ToolName }
    if ($script:TitleText) { try { $Host.UI.RawUI.WindowTitle = $script:TitleText } catch { Write-Verbose 'No window title.' } }
}

function Write-ToolName { Write-Host "  $script:ToolName" -ForegroundColor White }

function ConvertTo-ScriptCall {
    # Builds the PowerShell command that starts the tool again with the same options.
    param([string]$Script, [Collections.IDictionary]$Options)
    $quote = { param($x) "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent("$x") + "'" }
    $t = "& $(& $quote $Script)"
    foreach ($k in ($Options.Keys | Sort-Object)) {
        $v = $Options[$k]
        if ($v -is [switch] -or $v -is [bool]) { if ($v) { $t += " -$k" } }
        elseif ($v -is [array]) { if ($v.Count) { $t += " -$k " + (@($v | ForEach-Object { & $quote $_ }) -join ',') } }
        elseif ("$v" -ne '') { $t += " -$k $(& $quote $v)" }
    }
    return $t
}

function New-AnalysisWindow {
    # Opens the second window with the same rights as this one.
    param([string]$Script, [Collections.IDictionary]$Bound, [string]$PickFile, [string]$Name)
    $o = @{}; foreach ($k in $Bound.Keys) { if ($k -notin 'AppName', 'View', 'PickFile', 'Once', 'ShowDatabase') { $o[$k] = $Bound[$k] } }
    $o.View = 'App'; $o.PickFile = $PickFile; if ($Name) { $o.AppName = $Name }
    $exe = (Get-Process -Id $PID).Path
    return Start-Process -FilePath $exe -ArgumentList ('-NoProfile -Command ' + (ConvertTo-NativeArgument (ConvertTo-ScriptCall $Script $o))) -PassThru
}

function Send-Pick {
    param([string]$File, [string]$Text)
    $d = Split-Path $File; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
    [IO.File]::WriteAllText("$File.new", $Text)
    Move-Item -LiteralPath "$File.new" -Destination $File -Force
}

function Receive-Pick {
    # Returns the app picked in the live window, or nothing. The text is only used to search for an app.
    param([string]$File)
    if (-not $File -or -not (Test-Path -LiteralPath $File)) { return }
    try { $t = [IO.File]::ReadAllText($File); Remove-Item -LiteralPath $File -Force -ErrorAction Stop } catch { return }
    $t = ($t -replace '[^\x20-\x7E\xA0-\uFFFD]', '').Trim(); if ($t.Length -gt 100) { $t = $t.Substring(0, 100) }
    return $t
}

function Read-AppName {
    # Asks for an app in the analysis window. A pick in the live window answers the question too.
    param($Live, [string]$PickFile)
    Set-WindowTitle; Write-Host ''; Write-ToolName; Write-Host '  One word of the app name is enough.  L + name = everything the app changed' -ForegroundColor Cyan
    Write-Host '  T = analyze app before packaging  C = AI settings  ? = known errors  Q = quit' -ForegroundColor Cyan
    if ($PickFile) { Write-Host '  Or type a number, or L and a number, in the live window.' -ForegroundColor DarkGray }
    if (-not (Test-Keyboard)) { return (Read-Host '  >') }
    $Live.Typed = ''; [Console]::Write('  > ')
    while ($true) {
        $p = Receive-Pick $PickFile; if ($p) { Write-Host '(picked in the live window)' -ForegroundColor DarkGray; return $p }
        while ([Console]::KeyAvailable) {
            $r = Add-LiveKey $Live ([Console]::ReadKey($true))
            if ($r) { Write-Host ''; if ($r.Text) { return $r.Text }; [Console]::Write('  > '); continue }
            [Console]::Write("`r  > $($Live.Typed.PadRight(62))`r  > $($Live.Typed)")
        }
        Start-Sleep -Milliseconds 100
    }
}

