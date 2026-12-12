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
# p5s19umfZ8Hn1WC3OegsCzI7/SQkZaCCBBEwggQNMIICdaADAgECAgkA86de/ZMB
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
# MSIEIDs/Enr0MJWALPOoiydDKaAmMCuURRbKNQgfmiBmnhTrMA0GCSqGSIb3DQEB
# AQUABIIBgHRL/iMT/zXvNbvXBSz1Cimba2sM0NReCd9gXSqY6AisYbQOA/3ypHqA
# uWNiysoIBlqbOSX1qcxQzvB3zXvape1HXIjgC9TQ786JDuRJs0mA9+5/9q0Fdy2U
# K2VTsdMqikMkd24N+E0nNVnzigfFszomgSXAbulOw2ILdcYvGCw1i0QuSSnpUmF+
# WjVsxeRVKKc0QW4zq//B4RwonD0kSIgn1ruWV/+lydEtCCLb4r3SsglJGBl4ca1V
# sQXQ+8RrGo/iCxAE3k0CrQjdWmYC624GTvj8Iou41oih5Gf+BBjG816BajdZ3AmC
# imQJZAb2iRyNg3XD01gbkLR8fD0IdSFks0g8NYEcQT7kseax2+wlHhnD/itlGkZ7
# 7rjWZuLVMiHm37hb4GQxYZsG5wTRlbaEPdnC25qzXXCE2BwHPYgoRXaGB4DUvKu6
# sbNnkNtaSK1Smdeyc5IiMRFwql6Dm7WH1nNAqpHN12MhyNyBFeMmq+KN7DN7ob0n
# CZ5HBI1+RA==
# SIG # End signature block
