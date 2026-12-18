# Feedback.ps1 - sends feedback about the tool by e-mail.
# The tool does not send anything itself. It opens the mail app of the user with a finished mail, and the user clicks Send there.
# So no mail password is needed, and the user sees every word before it leaves the computer.

$script:FeedbackTo = 'jaishree-singh@hcl.com'
$script:ToolVersion = '2.2'

function Get-FeedbackMail {
    # Subject and text of the mail. Only facts about the tool and Windows, no app names, logs, computer or user names.
    param([string]$Kind, [string]$Text)
    $t = $Text.Trim(); if ($t.Length -gt 1200) { $t = $t.Substring(0, 1200) + '...' }
    $os = [Environment]::OSVersion.Version
    [pscustomobject]@{ To = $script:FeedbackTo; Subject = "$script:ToolName feedback: $Kind"
        Body = "$t`r`n`r`n--`r`n$script:ToolName $script:ToolVersion, Windows build $($os.Build), PowerShell $($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor), administrator: $(if (Test-Admin) { 'yes' } else { 'no' })" }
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

