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
# QVvVdLUVpsDXJLmmc9Wcglk2+uAxlqCCBBEwggQNMIICdaADAgECAgkA8Mdw4GBD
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
# MSIEIOgUmletX3tClx0SuRLaQ6iuSESynbaJkwiBP2ch+tmMMA0GCSqGSIb3DQEB
# AQUABIIBgAFAJwT8LEHT5v3Kw5eSC3lRWw5VWrIl1TUknRSeKTFQzK4K7eIePjKF
# 964phXS2ZSIOhAKpLHYimfhoAb4axqi1cobJlM0w2vK14cdjw0cOJwaL9+MoNuEE
# n65gOJm7AUJcmTjJMS3ZsNUfAfx0vKez2XUhvzTkMERlW3cDEKnwlyyyk0x1dnaF
# dMD/pDH3C4H/DeXVJs4yUzzl+Nlyl95X8Kv05roINlzcRrKml1hTGkB9pcQnOOTI
# lD6CBgKpoHRijlxyUMXlwP8jdNRlJZkQ65fR6VpH1NSSFpryaipvzz2//hWkuqZi
# opcYMeWMCwKch46JrBXoCSxqJllzUHx5s/zllReCQdupmzWD65/rT1dL2MC6sn17
# vA3wzV0+4/+ClK6NZ2Zl+0Vjxul2ybrS0+9J3wGbcoFZeAd1AKoNR+IVXUiHf5SR
# 4Nd3I4WfLPyPcIDDQcJHbpmeHWwuvmsoFadtafTRthEt85zuNWV4WeItarjZlKZg
# vBeoKVORpA==
# SIG # End signature block
