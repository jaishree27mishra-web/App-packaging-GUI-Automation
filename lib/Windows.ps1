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
# h5u+t+88yJOMT7Ms0J9TYZrj2vKblqCCBBEwggQNMIICdaADAgECAgkA/cDR8bL0
# YiAwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMjA4Mjk1M1oXDTMxMTIxMzA4Mjk1M1owKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEA27CJxI4me+XvaIJqj5+aFGaUipNFzkS2
# cWe4TsjC8tCpDhZU49zFwjHspUSIJ3Qi78dhqzK45KLGCPh+5xOlVJbgBNFYIb6i
# TInpCAJeCQm69aTVJnR8wuU898xETfqGYJQfCOf85fqJaGFn2OQYYhrviVEHMgh7
# DcX+eKQDAsML7EfTAy/n3KdFWt6Tbes9n0UdWoahACpxjWuRi2voYbAx24MjBKV0
# iG3pejQuD5pKeFsVfQ8Bx81NjNqftXv92a9Ru4iIwPfZ7QvXp9TdNwQQZBCIyp+8
# Nvll47f9QcyNRWx18ixBEOVnnlM4P/cS+/BjhOKtNl/1NUC2M6jxCq7pLJRFpKRO
# 85gCi0+UsqoCO7cN1tWPS69wcBrI/cBqQxq6WM/Jo1WF8DzmNpQtuELhavLLParC
# bl2RFqFxbSY2D1ehieIdD02ak/t1uGsQz0yZigCM+uwHyM5TfLisVO4Z4BS4l+f2
# 9bI+8FiJ/5cqV/UMuhykYbL0wN22CXqRAgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQDBSkVyY4XMKfWQ5aLfJv7iVI00nYunayfPeQ3nK5Dvwiv2Mpaq
# XNAWNSZBLqknfl6hTs1FMu23XP6Nhi4QO2x0RchVNMlPIwyYYLDZGiikl5IPmBIo
# e4s9/pNLeLP0X/Id3R8CsPCG9/Md6Q9L8tvwWX5OHeLsLWOwviMmXdU6NyRENxQy
# pNrncBUeWaZxC+h2s7CGLUfl/otwx5ZpJv+0S96wDwDmIJ9Ck7CrfBvG/zw1Jjp/
# eiDa7fAZfgUywi6lyo/30ZSpp5jitbnx6Vkq+fKdmbHif1JVCv8TFd1nzF/5vTso
# Gtdd6N6GXzghAZFiUzM8Mqk4pQOQNQN1MEzSdAHOK/igNE411ILzyr1Bh4f51oNg
# KIjYtIm5fm6Q5gNPBQJzu0wjcF5qaw26iHk3RqT1wVowwxD6rSnGcgTQxotEUerF
# JQ5JQJIweHDjf0rfHJH87+09nLmGQFAnOnHAZJJ6XN8IwyheQiq8jGNFrc0SRm1T
# xkDVdY2JzIV8gUYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAP3A0fGy9GIgMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIGEuw3wGZmish7ArvxUYhfJH2b1G8Y6fqG5MsZ0CX+HMMA0GCSqGSIb3DQEB
# AQUABIIBgKbIGLkBcgaEkCes71u/kMTwXq+m00Q85PsOjK1gBMkxJexCVqLf8z9Q
# 06OwOeLuhGManSMmY4KzOHMHfnps/LuJ1FueQXKR6SPZZOjanBr4sr6l3N1biwYq
# zcCJc4ZfEMRKwAZzqC12c63osMJmhxr2KOpfz/tNxD7QT9RgaXMbpue1TCVYiBf7
# 523AIDaduFmM9BOdngGcs8m6Md/hapdDJVigCoyKqe2fnL9IoyAJ4gQr5wBTDVuW
# ZWd2oyA/J1z1IOuTW24Xd32FTDnBAh3+vm5HBFPZdaCif/iWoZ55yUVJnwyY7OZS
# dhMrpl2GyX9JkTvi7gGHO+cPHeepOQ+xfFs9qP8F3oZeuwlen0nmOtafbiIBYPKM
# oxkDKey02xQae4DFAswRkCk6xpfFGO4K2NaF+1o4CAdxbES4iQH7aSqNdIIoNbOm
# W6f2HWxLQ6jpok3q3kSjqbhYkuADQMfu7xkzqIfBdVPfmymWsOQhHWXgn21Y1X2m
# P5xGi4kJPA==
# SIG # End signature block
