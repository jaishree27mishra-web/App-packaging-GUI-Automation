# Windows.ps1 - the question at the start and the second window.
# Two windows: the live window writes the picked app into a small file in the profile of the user, the analysis window reads it.

function Select-View {
    # Returns View (Live, App, Both, Quit) and Name.
    Set-WindowTitle 'Intune App Watch'; Write-Host ''; Write-ToolName; Write-Host ''; Write-Host '  What do you want to do?' -ForegroundColor Cyan
    Write-Host '  1 = Live: see every app that Intune installs on this device'
    Write-Host '  2 = One app: type its name and watch it'
    Write-Host '  3 = Both, in two windows'
    $a = (Read-Host '  Number or app name (Enter = 3, Q = quit)').Trim()
    $view = switch ($a) { '' { 'Both' } '1' { 'Live' } '2' { 'App' } '3' { 'Both' } 'q' { 'Quit' } default { 'App' } }
    return [pscustomobject]@{ View = $view; Name = $(if ($a -notin '', '1', '2', '3', 'q') { $a }) }
}

# The name that every screen, window title and report shows.
$script:Author = 'Jaishree'

function Set-WindowTitle {
    # The title stays visible while the text scrolls, so the name is at its beginning. Without a text the last title is set again,
    # because programs like winget or Copilot change it.
    param([string]$Text)
    if ($Text) { $script:TitleText = "$script:Author - $Text" }
    if ($script:TitleText) { try { $Host.UI.RawUI.WindowTitle = $script:TitleText } catch { Write-Verbose 'No window title.' } }
}

function Write-ToolName { Write-Host '  Intune App Watch' -ForegroundColor White -NoNewline; Write-Host " by $script:Author" -ForegroundColor Magenta }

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
    Write-Host '  T = track own setup  C = AI help  ? = known errors  Q = quit' -ForegroundColor Cyan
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

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDEVFPDwJM3ppeN
# h5u+t+88yJOMT7Ms0J9TYZrj2vKblqCCBBEwggQNMIICdaADAgECAgkA86de/ZMB
# UgowDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMTE3MDcyMFoXDTMxMTIxMjE3MDcyMFowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAnfWsf8iN6F9J0zF5qq2vJHa5J8dAGG9A
# e9+0MkGDaB0RkI5AmHi/i7Dpto8DPMiRneZVGpL0roCejHfc7zzKgxO9dNiY/o2g
# I8NDlvP7UnacRgAHO1GwRKmCf3uRe+0k8m7Rkbzau8QxHPYMbiOuYmp0CqWAKGLO
# Mnxy/TGt1cLbVjA5Z+8iF7GsH8O7gtaXvfEuaOnacVfRvJyi0SWR2WZyf7sWlk+V
# Zop6rGEHhlllVS5aey/Q3muBUOvEy0l2lfBlS29EyMaQnONNaRuWtM5P10AewNud
# XU7UrUH+Vz5875RnHy44uGExZkjIpiCoyDfNTY797ORLm/Le7jsjRR7iSOBXsY9d
# xpgN3wc+ug71H+ckeeR49JKUuI7LXvmTFUrHpWJEkHwtSlIbN9jvgMjK6ekG2VIW
# /tjZ5l5DTSmxLgLJtlqnDUtUtq7pBZ3paQCADHqnslRq5K0mm4mQJs9cr0+D402C
# L3PiQ2yb8Jbh118loTpme1GHfeKljFF1AgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQCNxtmgOxzaxwNn94VYI65H4+F86Xvu/ql0qqzkx28dkRpAIhb/
# IepqJHVfUoXhBUOe2+0uLw6c85/rZPyqUMEZUNRyHoYKsBcAs85clu9+4RjW0awt
# g63rtJ4A/bsyA/xYgshHjGxFTaxBXGcDUCbVtcADCb8EpWq8IeXo1MHWu+deRjS6
# GoVdr54duNmZhaMXm6+U17n8522uJZRkmiwYomptDwhWM4H0jTzuoVAODjG3C4Z0
# 30yawIVmXz62LcGCiZgzNrWs20Jds80DstBz26MVKTXvvP0NTo88nVF9buI0gTQV
# J4BWKMJqBB1EJJCjAEE8E+kwBHGTpqOlZlG2b/1ctXM3GmMypSLIGeAK1s2o+Aps
# XF7k2sx93iVCf7CJB8+JsGsQlpahflalUhPGeSQjmpRP/Pq7izon/3qO02z81oLb
# 5JaEEvm4ySaOGgJ/YNKLGwIVVJbffUry/0fcJ80WOXM4bIeeu0+RuqJVCI3i13OJ
# 3l3RQ+SL32aLSsYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAPOnXv2TAVIKMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIGEuw3wGZmish7ArvxUYhfJH2b1G8Y6fqG5MsZ0CX+HMMA0GCSqGSIb3DQEB
# AQUABIIBgDxsNcI7bJxZ92hw4IodjhwO9Wzvs0obpVfX9LQSu0qQRUnNiHnNSiSy
# YdzEYMZ9G1by+wFyCbSSrT64At1wGV2OaCVoBHa7zFrxFwm2J/RQbhkg8VMVs0PP
# 5l3C8grUMGeKXayIvj0iXz7wyYJ/F8xjZXL1NbQpkv5AVsfCQKoPYx0aBhMTBP0v
# nf3YCJAW1gAMuK6Yb+jF2qDgjcNF+n5GJ+19d+1EZ52uYqhe681ECCGClXVZAGBr
# OHcFEWwQXTqW7YTdB3MGPWgceboJv3baCgiKjAl1x3P2KM98X77hYJv/aIicv2Ga
# prsusquBsbHr7hhp12BcQ1sZeCuk2KWuUawcrddJ2oiB88l+ZUzEzWHO/TOWjqM9
# km4+O6eSZmVZoEf+8hHbGjQQq7rAk1+/X5n7kk/jtrzk8BQq99LTE4RtwqVjmpP9
# P589SvtJMLVytXTLaYEUEOfFkW/0ZW5/19Ki7FRAumW0dOWgusVVabIC7S7AH5Fi
# VxKJeTSajQ==
# SIG # End signature block
