# Feedback.ps1 - sends feedback about the tool by e-mail.
# The tool does not send anything itself. It opens the mail app of the user with a finished mail, and the user clicks Send there.
# So no mail password is needed, and the user sees every word before it leaves the computer.

$script:FeedbackTo = 'jaishree-singh@hcl.com'
$script:ToolVersion = '2.0'

function Get-FeedbackMail {
    # Subject and text of the mail. Only facts about the tool and Windows, no app names, logs, computer or user names.
    param([string]$Kind, [string]$Text)
    $t = $Text.Trim(); if ($t.Length -gt 1200) { $t = $t.Substring(0, 1200) + '...' }
    $os = [Environment]::OSVersion.Version
    [pscustomobject]@{ To = $script:FeedbackTo; Subject = "Intune App Watch feedback: $Kind"
        Body = "$t`r`n`r`n--`r`nIntune App Watch $script:ToolVersion, Windows build $($os.Build), PowerShell $($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor), administrator: $(if (Test-Admin) { 'yes' } else { 'no' })" }
}

function ConvertTo-MailLink {
    param($Mail)
    # Windows accepts only short links, so a long text is cut until it fits.
    $body = $Mail.Body -replace "`r?`n", "`r`n"
    while ($true) {
        $link = "mailto:$($Mail.To)?subject=$([uri]::EscapeDataString($Mail.Subject))&body=$([uri]::EscapeDataString($body))"
        if ($link.Length -le 1950) { return $link }
        $at = $body.LastIndexOf("`r`n`r`n--`r`n"); $cut = [math]::Max(0, $at - 60)
        if ($cut -gt 0 -and [char]::IsHighSurrogate($body[$cut - 1])) { $cut-- }
        $body = $body.Substring(0, $cut) + $body.Substring($at)
    }
}

function Send-Feedback {
    # Opens the mail app. Returns false when Windows has none.
    param([string]$Kind, [string]$Text)
    if (-not (Get-ItemProperty 'Registry::HKEY_CLASSES_ROOT\mailto\shell\open\command' -ErrorAction SilentlyContinue) -and -not (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\mailto\UserChoice' -ErrorAction SilentlyContinue)) { return $false }
    $link = ConvertTo-MailLink (Get-FeedbackMail $Kind $Text)
    # With Explorer the mail app does not get the administrator rights of the tool.
    try { if (Test-Admin) { Start-Process explorer.exe "`"$link`"" } else { Start-Process $link }; return $true } catch { return $false }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAOVsH6PGJ8J1DB
# p5s19umfZ8Hn1WC3OegsCzI7/SQkZaCCBBEwggQNMIICdaADAgECAgkA/cDR8bL0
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
# MSIEIDs/Enr0MJWALPOoiydDKaAmMCuURRbKNQgfmiBmnhTrMA0GCSqGSIb3DQEB
# AQUABIIBgFUea0HrDIf2LAez9cnYovlL1hAsYqN/EnriCD/BFUDaeFrivUhO1jxX
# 3lynMgO6jBAlhm2ROdO2ZXlP6U8y4HK8zU7EotDqqq/ghwt910WjMGvRSD866VIE
# RJRszvqUsNXtIiUPIrG0+RzhrumHjBxJSUu07R6mJ/2+89vZ5KPWwEoLsBkx9ZMO
# lxhyn4n/4q/WobeWaAGBFC2kS+SZaYC3s+oOrlizkiZRS9QLBJ2lAW/CYlMl+Q8Z
# 9hCDsdWqXOewPr69R5pSV1R3HgQtBDUvMGCehzGG8+jYn9gn5C2R1bc7DN/Zviij
# AI6yktUiWjhqXXOCEowyIJi0DYzlLSCjWiGQ4tHN9K7p8gnP33pwrh5blkgZYic1
# sitf8EXzZrY6gGMR6LR5H5P9+wkHdk4cuUOqFuGnW+wGAB9Pnufzr2mngXQuRsKE
# EwjJIJXS1fF45lssWtHVgwEWh0rzC4Z25gR5T854uo3sDa+mn3cTyvpOMO7l9w3a
# zEWX4H//tQ==
# SIG # End signature block
