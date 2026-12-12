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
# p5s19umfZ8Hn1WC3OegsCzI7/SQkZaCCBBEwggQNMIICdaADAgECAgkA8Mdw4GBD
# rBQwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMTE0NDI1NVoXDTMxMTIxMjE0NDI1NVowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAx7vRFW3SVmpb6MMMnEbR5qwnjDOu0nRo
# F5Z6xmpUE8586OPhSVUorzpZMGhIj22RW79oqfrIhXjmKCQ5XkKc9U5SUE3SSjcC
# 8ZmBuLBeSK4N5ZOqaVrqwJbq5X8McbpMXx7fs44se0wiQGDYQ1yCLOY+E/O/gNdV
# QFmLs91iQRBrxLnlxjfSRYEfqNHDyy4FtYIi8kW8uclIjI0vn9idJ4KhlSzYSCt8
# LHfwRVOfkYV0cHIrqxnixgBIHHhFrkIZkJomoLXgS1PrIvKlFh9YZWMuYgE2gYAG
# xv60PhL88+1bJj8SGLh9ONsZtgLncuX+bI5aUyAVFNxlhU2EtoOqj65n/qE5yXYk
# x9XH/Es2tvxsnOJ/fZGCXj+54XX153CWWPbjt/3THaKiAYpEleT8TsI7RI8rX0Ll
# ymW+8F0N79Rw6bHu+Skp+YaCQBH1ZdmO38HAm5ZauERYpgh3gZSSNE/EN7/Tgno0
# KN0izH6tQt8VIv6l593AhuaQL+4PRfaRAgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQBVMf0rjXmuHPZAs8FASCPOBBg5sit3PvwJxlXBwORVZ2LyRAPT
# ao97YJX7lW3LGtlPB9GXMdvvXWZYW+1LxfbW9gWcNkVNOTBzs7vVmCE1B4s1WnpP
# 15i4rPG6E0bpMZFGm3P1zkkTZKOZrREc4HESKqM+kEF75Ug1Nkh6QPNfIf6lr+DY
# QQmHt+jXJaP7PPLqRrus/TDqh7h8i33JH2EFD40+tcWHiaLFKKURaBp89+r5rNFO
# Bs+AxAGIA+SCDNNORL8jA2w3KsWfwdiV8EFGKYsyxwk3PNHoAv90WmAlMucX1op7
# X2kGgA8uLgs92iJturiceL/MVnjiEUM96+E/IIn4h3AfwqyeWiq0EoqSQGL86YV+
# 41UVDPaWxxLeIGVPmbfmqnpDZCSFNpTgHGJ1Sbs01i3opFPtn08jZ52jMfeAn2ks
# LtscJ1zxkrfJ/oNBILvVvqUeVwqDFhsSKGMVf9o/SsVX+95ZA5aiB/t07xxqWMsP
# cN2+rWuhQ8ZnLgExggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAPDHcOBgQ6wUMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIDs/Enr0MJWALPOoiydDKaAmMCuURRbKNQgfmiBmnhTrMA0GCSqGSIb3DQEB
# AQUABIIBgJNS0ebf5R4lALpNNtKGiBMcd1uehzrquprEgOj3rCqXyPSqESltJHW9
# macMITIuVK9nT3ipd40N4TJFyHtJ0YjCF8XREEWuMsJDMcvNJK51DrRvR+BcC3VF
# JAm/8gmsJLrEGvuHdsrGnNEUpgJUD7h2MLnYjkRjUMvuAUaoM/PjTzoux3U0BXeV
# spW2Edphi3A/NWDnOVLirrSYquPOprqA+0pbEafCql93+Yf8lhl48XMNBjabkPur
# 77pHbd079ej5n2N77H14DBToGdUa/0Xmg12JUVXVAw01mNYCoh+Y5vqZwDG33ZRM
# U3jdNVQniGHt/r2DXN5CgOT62OlISQc5uRV5kED+3Jjqk3OnQQGVjTYixojMcEKy
# MajNgMdbt2AbLpLcMg3BgguFsGUqkzA9UUp9pv9/IJXGsb716KNzopezR5XDZN9K
# rIVxJ4stC8d/tZhgWkgqCqX5bOXfzyttEFu/Kg3QIngUcIcZ7GDu/AEklMcm8rIF
# 1W5Vd5bohw==
# SIG # End signature block
