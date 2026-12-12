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
# 8Ka8W/ZMTrzZKz3Mnqp3WPD6bohqpKCCBBEwggQNMIICdaADAgECAgkAzciEtX5Q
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
# MSIEIK6jdWnz4qZdHF/j1G+JNCjCu1ZlxXCt3+Sm9BpdpWRnMA0GCSqGSIb3DQEB
# AQUABIIBgI1voVQlsJAFvWz09rxXf0QIf30xVOD+DnkXFxXGx6RCOMGN7d/uDrjj
# Lm73yGDZNOcVNhOWfBz+h1tNFJFd9rbdnYR8eArB2AHT37xDy7sU08Oq3xHzjRXU
# oOc1LEHfYkcKV5lrv7kXZrKViYBPZqbI/qCq+mcTqHyap+swadScpaNlGCRtDk0Z
# 9Xt5C1ngw/tPL1yuR1FMAMrKndx8Z3BGpGSDP6MfHV4r/G09YXJpTmCazL8HuaEX
# Dj8PAUeVGQShvsx2bmJkgLJI46dH9em+bZXzA56PycVYRqr8b4NmqCHYXkq8nxvc
# ytoVBVAenqERez3ZFIp5yHleB4qTgAy1yZXzxhAFEwwtxuYanr6UYRs0yCfBh7uQ
# LA9f2QPrDDgKsdpviBQg11UFqiTQlp69YRD/SxJ/1Da7m9dBT2sYGl+/g8Hd4jXs
# fxA9xLUHU2PKKDm18IaxZ/3HKwuXYX3MCVs6bWOR5ZWFpTxGYUqrRBq/nPoeI0MQ
# Ih5nUudQhg==
# SIG # End signature block
