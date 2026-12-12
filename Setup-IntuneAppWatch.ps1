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
# QVvVdLUVpsDXJLmmc9Wcglk2+uAxlqCCBBEwggQNMIICdaADAgECAgkA86de/ZMB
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
# MSIEIOgUmletX3tClx0SuRLaQ6iuSESynbaJkwiBP2ch+tmMMA0GCSqGSIb3DQEB
# AQUABIIBgIid3BVXSxCb3OetIm3PEDIeewL/LhsieNbl5RiBDijs+HpPI709cffA
# N40jj1vu30WBeMcWK7suU1pCNesFUeQuKWjNnAorYp/wgj/s3HkyXxvg1xHNrawS
# LVblRciyyynKVxbD5VihkQqN6PreRdWtOxAI3FKkWzfs1/rVLMHRN+2RqckyXRjw
# eb8aY3VQBUssynP/Ng1hgmzo7+4+AmjCSZ4nib19EK4MMUVqaJsWTWRXClW8ltMG
# ynWq7Imzkvjo5dubDEoafWFT40ggNIqCq8igrMW7NQ8ZhT4iVmehDVWWGVfbJfzu
# j6ks/VpttSIvW2doOxayS0qJMDHUUWrVQ0LzT9s4j0MLR/J7UY0832RsfuPpNmWe
# 0R5lgmb7IxFuZijkUKDWGFfInsbq0RL9jU100+J4iuchX6EibeEAfUSJjcIMhFnm
# SBT00DDeIg/K/JQvWzaycd4nEimzCavmYPEojeUCQtffLri8W/5kvrc8tgzRTA1Q
# rvy9F+s/Pg==
# SIG # End signature block
