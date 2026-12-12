#Requires -Version 5.1
<#
.SYNOPSIS
    Signs all scripts of the tool again. Needed only after you changed a script.
.DESCRIPTION
    Without a parameter it creates a certificate only for this one signing. The private key is deleted afterwards.
    Nothing is added to the certificate stores of this computer. Then run Setup-IntuneAppWatch.cmd again where you use the tool.
.EXAMPLE
    .\Sign-Tool.ps1 -Thumbprint 1234...
    Uses a code signing certificate of your company from your personal certificate store.
#>
[CmdletBinding()]
param([string]$Folder = (Split-Path $PSScriptRoot), [string]$Thumbprint)

$ErrorActionPreference = 'Stop'
$x = 'Security.Cryptography.X509Certificates'
$key = $null; $cert = $null
try {
    if ($Thumbprint) { $cert = Get-Item -LiteralPath "Cert:\CurrentUser\My\$($Thumbprint -replace '\s')" }
    else {
        $key = New-Object Security.Cryptography.RSACng 3072
        $req = New-Object "$x.CertificateRequest" 'CN=Intune App Watch (self-signed)', $key, ([Security.Cryptography.HashAlgorithmName]::SHA256), ([Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $oid = New-Object Security.Cryptography.OidCollection; [void]$oid.Add((New-Object Security.Cryptography.Oid '1.3.6.1.5.5.7.3.3'))
        $req.CertificateExtensions.Add((New-Object "$x.X509BasicConstraintsExtension" $false, $false, 0, $true))
        $req.CertificateExtensions.Add((New-Object "$x.X509KeyUsageExtension" ([Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature), $true))
        $req.CertificateExtensions.Add((New-Object "$x.X509EnhancedKeyUsageExtension" $oid, $true))
        $one = $req.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1), [DateTimeOffset]::Now.AddYears(5))
        # Windows signs only with a key that it can open by name. This temporary key is deleted by Dispose() below.
        $pw = [guid]::NewGuid().ToString(); $pfx = $one.Export('Pfx', $pw); $one.Dispose()
        $cert = New-Object "$x.X509Certificate2" $pfx, $pw, 'UserKeySet'; [Array]::Clear($pfx, 0, $pfx.Length)
    }
    foreach ($f in (Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -Recurse -File)) {
        $s = Set-AuthenticodeSignature -LiteralPath $f.FullName -Certificate $cert -HashAlgorithm SHA256
        if (-not $s.SignerCertificate -or $s.SignerCertificate.Thumbprint -ne $cert.Thumbprint -or $s.Status -in 'HashMismatch', 'NotSigned') { throw "$($f.Name) was not signed: $($s.StatusMessage)" }
    }
    [IO.File]::WriteAllBytes((Join-Path $Folder 'IntuneAppWatch.cer'), $cert.Export('Cert'))
    "Signed with $($cert.Subject), thumbprint $($cert.Thumbprint), valid until $($cert.NotAfter.ToString('yyyy-MM-dd'))"
}
finally { if ($cert -and -not $Thumbprint) { $cert.Dispose() }; if ($key) { $key.Dispose() } }

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCA0kyi4Pj6DMKwc
# 8Ka8W/ZMTrzZKz3Mnqp3WPD6bohqpKCCBBEwggQNMIICdaADAgECAgkA8Mdw4GBD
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
# MSIEIK6jdWnz4qZdHF/j1G+JNCjCu1ZlxXCt3+Sm9BpdpWRnMA0GCSqGSIb3DQEB
# AQUABIIBgCBxsy7DX5DSxrVYqvblebyju0UzJwUbXzuqWq5BzfchBYn7O9YitRok
# I5+fdsycMa2DU39Spk2kbmzxwhlHvBHufl70WAY5y3l9Fp6i9hd/m393d2Kk4QsV
# bpt1gWEPXNgQTE11CasHZLWKzfPYpY6yRPz6sjCs89qQvcLIqjLxYwr9k0W18wXH
# wy+rHBEUnXr+zcPaZMSa59og5tKpuM8hstQAciZ2f7Min4BJxnC+oDLhfmzR7zW9
# cPjFk2mZXAjoli6l5/d7jB/jIplBDdI4v4Yx4OpHK7JGg+DppsA0ST31J6wvlRPX
# f+fEcT2AQ6HW2FrwGlDL92MM38bL0lIi/MZf8enmlUjCPPDmLooT+JwCSdMbD2e4
# gHK7Be+zatKt3I28XflV5n8/tqP922f+Rdk7Vm0B+VVWfdRxzj/Gy+dpInJzNbXf
# j10hs11OZSVNimfGYno9pmYNwMUgOpIk7vv94pZvZKX6w4nT53o8yHZ6hRTaqgBt
# LJTKWB9RUg==
# SIG # End signature block
