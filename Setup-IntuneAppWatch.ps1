#Requires -Version 5.1
<#
.SYNOPSIS
    Prepares a computer for Intune App Watch. Run it once per user, with Setup-IntuneAppWatch.cmd.
.DESCRIPTION
    1. Checks that all scripts are signed and unchanged.
    2. Trusts the certificate of the tool, only for the current user.
    3. Sets the PowerShell execution policy to RemoteSigned, only for the current user.
    No administrator rights needed. -Remove takes the certificate and the policy back.
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive console tool.')]
param([switch]$Remove)

$script:Stores = 'TrustedPublisher', 'Root'
function Write-Step { param([string]$Text, [string]$Color = 'Gray') Write-Host "  $Text" -ForegroundColor $Color }

function Get-ToolCertificate {
    # Accepts only a certificate that can sign code and nothing else.
    param([string]$Path)
    $c = New-Object Security.Cryptography.X509Certificates.X509Certificate2 $Path
    $use = @($c.Extensions | Where-Object { $_ -is [Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] } | ForEach-Object { $_.EnhancedKeyUsages } | ForEach-Object { $_.Value })
    $ca = @($c.Extensions | Where-Object { $_ -is [Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] -and $_.CertificateAuthority }).Count
    if ($use.Count -ne 1 -or $use[0] -ne '1.3.6.1.5.5.7.3.3' -or $ca) { throw 'This certificate can do more than sign scripts, so it is not used.' }
    return $c
}

function Test-ToolFile {
    # Returns the scripts that are not signed with this certificate or were changed afterwards.
    param([string]$Folder, [string]$Thumbprint)
    foreach ($f in (Get-ChildItem -LiteralPath $Folder -Filter *.ps1 -Recurse -File)) {
        $s = Get-AuthenticodeSignature -LiteralPath $f.FullName -ErrorAction Stop
        if ($s.Status -in 'NotSigned', 'HashMismatch', 'NotSupportedFileFormat', 'Incompatible' -or -not $s.SignerCertificate -or $s.SignerCertificate.Thumbprint -ne $Thumbprint) { [pscustomobject]@{ Name = $f.Name; Status = "$($s.Status)" } }
    }
}

function Set-ToolTrust {
    param($Certificate, [bool]$Trust)
    foreach ($n in $script:Stores) {
        $st = New-Object Security.Cryptography.X509Certificates.X509Store $n, 'CurrentUser'; $st.Open('ReadWrite')
        try {
            $has = @($st.Certificates | Where-Object { $_.Thumbprint -eq $Certificate.Thumbprint }).Count
            if ($Trust -and -not $has) { $st.Add($Certificate) } elseif (-not $Trust -and $has) { $st.Remove($Certificate) }
        } finally { $st.Close() }
    }
}

function Set-ToolPolicy {
    # Returns the text for the user. Keeps a policy that already lets the tool run.
    $now = "$(Get-ExecutionPolicy -Scope CurrentUser)"
    if ($now -in 'Undefined', 'Restricted', 'Default') {
        # Windows reports an error when a policy with higher priority exists, although the value was saved. So the value is read back.
        try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction Stop } catch { Write-Verbose $_.Exception.Message }
        $now = "$(Get-ExecutionPolicy -Scope CurrentUser)"
        if ($now -ne 'RemoteSigned') { return [pscustomobject]@{ Ok = $false; Text = 'The execution policy could not be saved.' } }
    }
    foreach ($s in 'MachinePolicy', 'UserPolicy') {
        $g = "$(Get-ExecutionPolicy -Scope $s)"
        if ($g -eq 'Restricted') { return [pscustomobject]@{ Ok = $false; Text = 'Your company blocks all PowerShell scripts with a Group Policy. Only your IT can change this.' } }
        if ($g -ne 'Undefined') { return [pscustomobject]@{ Ok = $true; Text = "Execution policy of this user: $now. A Group Policy of your company has priority: $g." } }
    }
    return [pscustomobject]@{ Ok = $true; Text = "Execution policy of this user: $now." }
}

# Dot-sourcing loads the functions only (used by the tests).
if ($MyInvocation.InvocationName -eq '.') { return }

Write-Host ''; Write-Host '  Intune App Watch by Jaishree - setup' -ForegroundColor White; Write-Host ''
$cerFile = Join-Path $PSScriptRoot 'IntuneAppWatch.cer'
try { $cert = Get-ToolCertificate $cerFile } catch { Write-Step "The certificate IntuneAppWatch.cer cannot be used: $($_.Exception.GetBaseException().Message)" 'Red'; exit 1 }

if ($Remove) {
    Set-ToolTrust $cert $false; Write-Step 'The certificate is removed.' 'Green'
    if ((Read-Host '  Also remove the execution policy of this user? (Y = yes, Enter = no)') -eq 'y') {
        try { Set-ExecutionPolicy -ExecutionPolicy Undefined -Scope CurrentUser -Force -ErrorAction Stop } catch { Write-Verbose $_.Exception.Message }
        Write-Step "Execution policy of this user: $(Get-ExecutionPolicy -Scope CurrentUser)."
    }
    exit 0
}

$bad = @(Test-ToolFile $PSScriptRoot $cert.Thumbprint)
if ($bad.Count) {
    Write-Step 'These scripts are not signed or were changed. Copy the tool folder again:' 'Red'
    foreach ($b in $bad) { Write-Step "- $($b.Name)  ($($b.Status))" 'Red' }
    exit 1
}
Write-Step '1. All scripts are signed and unchanged.' 'Green'
Get-ChildItem -LiteralPath $PSScriptRoot -Recurse -File -Include *.ps1, *.cmd, *.cer | Unblock-File

$me = Join-Path $PSScriptRoot 'Watch-IntuneApp.ps1'
if ((Get-AuthenticodeSignature -LiteralPath $me).Status -ne 'Valid') {
    Write-Step 'Windows asks now if you trust the certificate of this tool. Compare the thumbprint and click Yes:' 'Cyan'
    Write-Step "$($cert.Subject)   $($cert.Thumbprint)" 'White'
    Write-Step 'It can only sign scripts. Its private key was deleted after signing, so nobody can sign anything else with it.'
    try { Set-ToolTrust $cert $true } catch { Write-Verbose $_.Exception.Message }
}
$valid = (Get-AuthenticodeSignature -LiteralPath $me).Status -eq 'Valid'
if ($valid) { Write-Step '2. The signature is trusted for this user.' 'Green' }
else { Write-Step '2. The certificate is not trusted. The tool still works, unless your company allows only trusted scripts (AllSigned).' 'Yellow' }

$p = Set-ToolPolicy
Write-Step "3. $($p.Text)" $(if ($p.Ok) { 'Green' } else { 'Red' })
if (-not $p.Ok) { exit 1 }
Write-Host ''; Write-Step 'Ready. Start the tool with Start-IntuneAppWatch.cmd, or without administrator rights with Start-IntuneAppWatch-NoAdmin.cmd.' 'White'

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCAtExx/OTWwFb2n
# QVvVdLUVpsDXJLmmc9Wcglk2+uAxlqCCBBEwggQNMIICdaADAgECAgkAzciEtX5Q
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
# MSIEIOgUmletX3tClx0SuRLaQ6iuSESynbaJkwiBP2ch+tmMMA0GCSqGSIb3DQEB
# AQUABIIBgA2Dw7ah3J8t+EE1D/AGWvo0mpBmM5HiUK8Ja0yzmUhVhUcJrlXFSF0A
# rhkPiKdK5P/HeHa203m4GSyeLZ2mQfr4zyHfi65EPAgn6NA5JYX9stNRYiIHAlnQ
# LJu0Ej6FgqVa+h+hekZNS1PPEhUtBNupwlqWBJ4VyDQ2x1gLC0joYoFnYyj/+JZ5
# x221yfO1EExgRyCqiLeM2tetOyxCRR1lyl05V8VnU4E/AvReg0KVfzsrTzkw1/Tb
# GLInNvhtfOeGOT0GFSK9Kkix0/zzzTvOB3AHzga3W/XsHYzipCnTiBH9ITyhWOPQ
# WYirfajYBWaezumDu1YhdvfBFwwdJ4h4mr88rtM5SqjjF2+ymsSdV9ZcwTknwRux
# IvdF/bS1KpcGfHUgXHm+aIlD/2BeEaNHRkMQ5xvQppDXzonZTB+01vdpRRvBsT4x
# 2vPkN/vfLRRWznSLVjfEeS4Z2ufH5DmD3zJvfUj8tGcPiCwRzB+CnDJ8k8y3bTPP
# UH/Skw5ngw==
# SIG # End signature block
