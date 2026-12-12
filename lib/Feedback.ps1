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
# p5s19umfZ8Hn1WC3OegsCzI7/SQkZaCCBBEwggQNMIICdaADAgECAgkAzciEtX5Q
# eekwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMTE4MTU1MFoXDTMxMTIxMjE4MTU1MFowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAqkgfRIbOam2IkDj3V8ZdS0dt8fFoJH88
# 30ahNvgMrce0VeqyOnEXdZwo/yoQ27kF7xSeLhazevFXqGPHuFDs7nm4gw7IHwkP
# tZQ/osBE8L6MKOpslqyE51+IZ98PIGQa9tXplS7foy1vrt1k3KBRPneWevpSOElK
# ywHbMxFRKGnmbq9PkozAmDknBxREhuJlIsnBvUlNNZM0ne+ITL9jvgCkFWcygs2F
# edate1QgIS2UICXyYdXmftZC1kB58ceSIEf2YbEMNDOUQcU6y2kDawPZUxJHDjfx
# pUKw/5lIn5GDpOewMtL20BmDtJB1CTqfPUWQGpyg5p9sGIlE/44lQTTbyJZj81wy
# QljqsNLBydtpAjonKSBd3u6yWuJx/kYJLgXiehSWs48wAtNKwZCzX4+ch0Q8XRR9
# 79sxuqa7dYFtxDM8FqLg2Mm9y3a2+blhLTMG6vCRngkl1ncCT9JaVXc7x6j85D8n
# Z3fHDqnpTM+GAhXL0+s+YdKc0jTaxZj1AgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQCiFOtE9+phlaEivnsVfOilFnW8lN5Dgx+50jRCrNW77s4+7qFZ
# XEIYrvKgblkLstHMOttRLT1pTXY4pvPP8XEOwBnX5pQqrxXLD8S4hIVMDCKgq/1W
# 67EUHiRrATyLn8kXq5lzeUYKqN5HIAa/12McxqccNbMY5DpoT0FSOV9bOL1RnXDx
# 9GuGgNzeJAL//uRjVZxUFPoasBMYHNLX8ucaGekiAegKM9CUnfln3KiLz64p3vjG
# 4CKbpjvLtMV9lPebQE42IcVXDcQaKnIoN3S9eiEkHdbqLMRYT16Y3dywF32DkwJP
# tHyoUJ5LfJ6TXVdNZT4wvgttFQ9dhZTewithr8QqLNbjWTjxRB97W+zBJpAzY/Zz
# O6MwfIOCmq1K3WnBg65/sj6zdt614vU0ur/Pom67w5tPFzgYJvEYNxVx91u0jzHH
# HCWfw/nRJaSm9a6VSs70x5O6amih7zQ4nXO5Iojb0M+pfJGrGHfkWG6IDTl9e4P/
# RZNJms3tr5A1bMYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAM3IhLV+UHnpMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIDs/Enr0MJWALPOoiydDKaAmMCuURRbKNQgfmiBmnhTrMA0GCSqGSIb3DQEB
# AQUABIIBgIewE6Sglv/tlZavWirMnr4Qoat83b/g+icky7NIC1pvjegcJ3zdNV1r
# ySg9RECS7GSx9XD2oAnQR8tnqFQ0HgGZLTpz27VBDLtib7DgJCoqDa7aL20Iveju
# qmdJd81pA2CvRAAIMK0uMnrEV0chevwhL8HHlXxpxQFniZpOnLEVNO0i6wl9D/P3
# VKLCGjLkpT8Ca2f3M9Aj1YgntKYtUfvMe9iropdwEEwm0DptsbWXkwo8uefq587z
# 9yUYExqntz5m95EGgDHIGknWN+Pr3cOVh1qtwT5mHJ5Y3UMbyIKQuLr/HbIkHgZB
# t/YwziYMLg+Y6lCIOaUl8DVD7me4elVr7U+fR6+MYJqWWqym46SIlivox15t8hGJ
# 1T0aDOV6y67Utv1JQ+7g4J8dDmNpQJRZ9uXBaHKrzZ8bMYHywjuNjnfVJpMhKkDe
# x6U0/paqGH6o/t0TzBTlfELfqZytwJ4E4E6L+ioUQjElrfAWM6QodeqtH3GfYpij
# x9BP75cqYg==
# SIG # End signature block
