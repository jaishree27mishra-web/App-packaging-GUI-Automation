#Requires -Version 5.1
<#
.SYNOPSIS
    Prepares a computer for Intune App Log Analyzer+AI. Run it once per user, with Setup-IntuneAppWatch.cmd.
.DESCRIPTION
    1. Unblocks the files of the tool. Windows blocks files that were downloaded from the internet.
    2. Sets the PowerShell execution policy to RemoteSigned, only for the current user.
    No administrator rights needed. -Remove takes the policy back, and the certificate of an older, signed version.
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive console tool.')]
param([switch]$Remove)

function Write-Step { param([string]$Text, [string]$Color = 'Gray') Write-Host "  $Text" -ForegroundColor $Color }

function Remove-OldCertificate {
    # Older versions were signed, and their setup trusted the certificate for the current user. Returns how many were removed.
    $n = 0
    foreach ($name in 'TrustedPublisher', 'Root') {
        $st = New-Object Security.Cryptography.X509Certificates.X509Store $name, 'CurrentUser'; $st.Open('ReadWrite')
        try { foreach ($c in @($st.Certificates | Where-Object { $_.Subject -like 'CN=Intune App Watch*' -and $_.Issuer -eq $_.Subject })) { try { $st.Remove($c); $n++ } catch { Write-Verbose $_.Exception.Message } } }
        finally { $st.Close() }
    }
    return $n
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
        if ($g -eq 'AllSigned') { return [pscustomobject]@{ Ok = $false; Text = 'Your company allows only signed scripts with a Group Policy (AllSigned). The tool is not signed. Only your IT can change this.' } }
        if ($g -ne 'Undefined') { return [pscustomobject]@{ Ok = $true; Text = "Execution policy of this user: $now. A Group Policy of your company has priority: $g." } }
    }
    return [pscustomobject]@{ Ok = $true; Text = "Execution policy of this user: $now." }
}

# Dot-sourcing loads the functions only (used by the tests).
if ($MyInvocation.InvocationName -eq '.') { return }

Write-Host ''; Write-Host '  Intune App Log Analyzer+AI - setup' -ForegroundColor White; Write-Host ''
if ($Remove) {
    $n = Remove-OldCertificate; Write-Step $(if ($n) { "The certificate of an older version is removed ($n)." } else { 'No certificate of an older version found.' }) 'Green'
    if ((Read-Host '  Also remove the execution policy of this user? (Y = yes, Enter = no)') -eq 'y') {
        try { Set-ExecutionPolicy -ExecutionPolicy Undefined -Scope CurrentUser -Force -ErrorAction Stop } catch { Write-Verbose $_.Exception.Message }
        Write-Step "Execution policy of this user: $(Get-ExecutionPolicy -Scope CurrentUser)."
    }
    exit 0
}

Get-ChildItem -LiteralPath (Split-Path $PSScriptRoot -Parent) -Recurse -File -Include *.ps1, *.cmd | Unblock-File
Write-Step '1. The files of the tool are unblocked.' 'Green'

$p = Set-ToolPolicy
Write-Step "2. $($p.Text)" $(if ($p.Ok) { 'Green' } else { 'Red' })
if (-not $p.Ok) { exit 1 }
Write-Host ''; Write-Step 'Ready. Start the tool with Start-IntuneAppWatch.cmd, or without administrator rights with Start-IntuneAppWatch-NoAdmin.cmd.' 'White'

