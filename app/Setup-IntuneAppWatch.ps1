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

$bad = @(Test-ToolFile (Split-Path $PSScriptRoot -Parent) $cert.Thumbprint)
if ($bad.Count) {
    Write-Step 'These scripts are not signed or were changed. Copy the tool folder again:' 'Red'
    foreach ($b in $bad) { Write-Step "- $($b.Name)  ($($b.Status))" 'Red' }
    exit 1
}
Write-Step '1. All scripts are signed and unchanged.' 'Green'
Get-ChildItem -LiteralPath (Split-Path $PSScriptRoot -Parent) -Recurse -File -Include *.ps1, *.cmd, *.cer | Unblock-File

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
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDJD7WqP25/gROf
# yVrb5FWQMxQH3WTwDiEdl0UnFsBjF6CCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
# FtEwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMjE1MTQxNFoXDTMxMTIxMzE1MTQxNFowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAugW5Y3s6W80hkG7Zwmcsmr2mhUzqP8b1
# 0u4M1kS6JMVj7Tc/8pz0ydU5T+v5dxBtMgNb9jNGyeV3Gcs1/mCz0rFV+h7KsWgS
# gUwRr9/NwdO4qdTn7RD5aRY4DilS57y3TzlErAyueGalSpnzATC/NcGbTcM7WYJB
# q/QjwxE6pxd1RqInnq1R0ArdxMkBQUXsl4Ljqn8fwZBSroDA1w5//47k9nEVvYor
# QVQUG0fOAHJURt8RGKIAOIIn+tAj5CUZ7OBb9ohV2mdjQEjnlSozLlVI8zdVJup7
# p5kDx9Mz641CmYCE4KaXYA7ISu1BElkp1i0Rk1FIzBB5OKQoqhlYL/lSxreIk849
# qIRvDg/vH3DftUNU3Owu62Nw2RnjV0BT9fFxnKJiPnke92qehox7O0uM6D6Auv6T
# qq1gc/IhfZGSxJ4K9c4ji8FP0O8toWTKnFMdH12d61k50TCzfZWwOIOcAqsgsNCU
# CQtpX5MDU/fq+OfDIblzG6Q/HEsNJZ0NAgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQAclGEJN3F7keLeT7USip7qMGXAby7ZqPqIRLyJHUYKdtqPMvIv
# ijfCO1sGQhKRLRuAm6Exs0z/ZXcvVG9YKlitj344lFsw1Rj8ShizpVlCvZqmJTyy
# 0nhr0WdugNSaabydWLMnXLdg6Bc43UYBq+JR+lIC1EZk1AG9lA4KHKrk38nu1kao
# SN+8pzC/yrGcCSGNb5zVuCSV5jb/epdD9A+8XKiKkAua+DHbT7hKW7JnRTyiK9Tg
# kZfx6KlWkzJI+9IRv0FAGbSax+y8Zsi3/Y20W4G5vlnCmtromsfdnYQAz3VkgrAq
# bFX8vJp44XcRMvMInwIFNgl0c/x6tPXoYC48l9KDPWbAixNhEHVjchpHvJViODeq
# y5du54JmHHoZN6r5sd2/n4tCO0TpKRgZ4p39ZwMHlSgfeNyCo+PCa1hLQApwg7jS
# YT3yqk8OcDaGJblcBEAYhyYw0Kma9shCV6fHt2miaZGMx8pEENXzsPO5Ztp5cPCY
# X0RSoH5+dde7LZcxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAJsyax3AmRbRMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIG7BZA9aKKXkdhr4D1cwyd5AxgDSP3bFP3XHJ0xKVYTHMA0GCSqGSIb3DQEB
# AQUABIIBgF8zLQ0POpMKL5GDpiQc/iOKnlcWQAvcFuVh0y50D9HVzsjDDWOsF4K/
# uOKLYXQd2k0KYPPF8Ji0ncQP4sV40+ey7aH0M5jxlbmfyrKG0Mtp02BnSMC6SkKe
# aOZ3BXKV5SircoCj7eAmzeJEmrEOL1aFO+Jup5ukDSAN/FmqgmM38EBN0sa/pNyK
# 927bXeZ9eUg4iqIZZY47sipKsF7bIdQXu4pAy7fK3ELMsi9NlKg2cIUPmcmuL9om
# FVd1KS42oEmm6dNHP9meKHv5eyOzeAPUM9KHdArAfINv5UlySrZoVbmA+uyOLtoc
# OwXUL8YCzG+iR5Z1oy15sOzzdiAN7CFXcx7Zh2TFKPZAgAAbQnvEOJRELZ+vcznn
# mQNQPI+aeK9hQXqZWEimoSX76c58qTOBWbZS0l0Wyjvx902jICv3+r5YsL1c2/La
# iRVhnbhojdrA1f4PTrABGPz9Qf3m63lx+xfs4vir/57ID+UK1Zf5QHfV5QxWTABS
# nrSw2J72Pg==
# SIG # End signature block
