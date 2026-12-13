# Installer.ps1 - knows the installer types: how to recognise them, where they log, their exit codes and silent switches.
# The type comes from evidence (the log text first, then the install command), never from a guess. Every fact has a source.

$script:InstallerInfo = [ordered]@{
    PSADT = [pscustomobject]@{
        # Log name <InstallName>_PSAppDeployToolkit_<DeploymentType>.log. Version 4 writes to subfolders only with LogToSubfolder or LogToHierarchy.
        Name = 'PSAppDeployToolkit'; Log = 'C:\Windows\Logs\Software (subfolders in version 4 with LogToSubfolder), <name>_PSAppDeployToolkit_<type>.log, and the MSI logs of the toolkit'; Places = @('%windir%\Logs\Software')
        LogSwitch = 'Logging is always on.'; Silent = 'Deploy-Application.exe -DeployMode Silent (v3) or Invoke-AppDeployToolkit.exe -DeployMode Silent (v4)'; Uninstall = '-DeploymentType Uninstall -DeployMode Silent'
        NoLog = 'PSAppDeployToolkit writes its log in C:\Windows\Logs\Software when the script starts. No log means that the script did not start, or the log folder was changed in the configuration of the toolkit.'
        Source = 'https://psappdeploytoolkit.com/docs/reference/exit-codes'; SourceKind = 'manufacturer'
    }
    MSI = [pscustomobject]@{
        Name = 'Windows Installer (MSI)'; Log = 'Only where /l*v points to'; Places = @('%windir%\Logs\Software', '%windir%\Temp')
        LogSwitch = '/l*v "C:\Windows\Logs\Software\<name>.log"'; Silent = 'msiexec /i "<file>.msi" /qn /norestart'; Uninstall = 'msiexec /x "<product code>" /qn /norestart'
        NoLog = 'msiexec writes a log only with /l*v. The install command has no /l*v, so there is no MSI log of this attempt.'
        Source = 'https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/msiexec'; SourceKind = 'Microsoft'
    }
    Inno = [pscustomobject]@{
        Name = 'Inno Setup'; Log = 'Only with /LOG or /LOG="file"; without a file name in %TEMP% of the account (C:\Windows\Temp for SYSTEM)'; Places = @('%windir%\Temp')
        LogSwitch = '/LOG="C:\Windows\Logs\Software\<name>.log"'; Silent = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'; Uninstall = 'unins000.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        NoLog = 'Inno Setup writes a log only with /LOG. Add /LOG="C:\Windows\Logs\Software\<name>.log" to the install command.'
        Source = 'https://jrsoftware.org/ishelp/topic_setupcmdline.htm'; SourceKind = 'manufacturer'
    }
    NSIS = [pscustomobject]@{
        Name = 'NSIS'; Log = 'None by default'; Places = @()
        LogSwitch = 'None. NSIS setups have no standard logging switch.'; Silent = '/S (capital S)'; Uninstall = 'uninstall.exe /S _?=<install folder>  (_?= makes the caller wait)'
        NoLog = 'NSIS setups write no log by default. Use Process Monitor, or ask the vendor for a logging option.'
        Source = 'https://nsis.sourceforge.io/Docs/Chapter3.html'; SourceKind = 'manufacturer'
    }
    InstallShield = [pscustomobject]@{
        Name = 'InstallShield'; Log = 'Basic MSI: where /v"/l*v" points to. InstallScript: setup.log next to setup.iss, or where /f2 points to'; Places = @('%windir%\Temp')
        LogSwitch = 'Basic MSI: /v"/l*v \"C:\Windows\Logs\Software\<name>.log\"". InstallScript: /f2"C:\Windows\Logs\Software\<name>.log"'; Silent = 'Basic MSI: setup.exe /s /v"/qn". InstallScript: setup.exe /s /f1"setup.iss"'; Uninstall = 'See the uninstall string of the app'
        NoLog = 'InstallShield writes a log only with /v"/l*v ..." (Basic MSI) or /f2 (InstallScript).'
        Source = 'https://docs.revenera.com/installshield/helplibrary/IHelpSetup_EXECmdLine.htm'; SourceKind = 'manufacturer (page not readable by tools, checked from the search index)'
    }
    Burn = [pscustomobject]@{
        Name = 'WiX Burn bundle'; Log = '%TEMP% of the account (C:\Windows\Temp for SYSTEM), or where /log points to'; Places = @('%windir%\Temp')
        LogSwitch = '/log "C:\Windows\Logs\Software\<name>.log"'; Silent = '/quiet /norestart'; Uninstall = '/uninstall /quiet /norestart'
        NoLog = 'A WiX bundle writes its log to C:\Windows\Temp when it runs as SYSTEM. No such log was found in the time of the attempt.'
        Source = 'https://docs.firegiant.com/wix/tools/burn/'; SourceKind = 'manufacturer'
    }
    MSIX = [pscustomobject]@{
        Name = 'MSIX / AppX'; Log = 'Event log Microsoft-Windows-AppXDeploymentServer/Operational'; Places = @()
        LogSwitch = 'No switch. Windows logs every package installation in the event log.'; Silent = 'Add-AppxProvisionedPackage -Online -PackagePath "<file>.msix" -SkipLicense'; Uninstall = 'Remove-AppxProvisionedPackage and Remove-AppxPackage'
        NoLog = 'MSIX packages write no own log. Windows writes the reason to the event log Microsoft-Windows-AppXDeploymentServer/Operational.'
        Source = 'https://learn.microsoft.com/en-us/windows/win32/appxpkg/troubleshooting'; SourceKind = 'Microsoft'
    }
    Store = [pscustomobject]@{
        Name = 'Microsoft Store / WinGet'; Log = 'AppWorkload.log (WinGet lines) and AgentExecutor.log of Intune'; Places = @()
        LogSwitch = 'No switch. Intune logs the WinGet result.'; Silent = 'Intune installs Store apps silently.'; Uninstall = 'Intune uninstall assignment'
        NoLog = 'Store apps write no installer log. The WinGet result is in AppWorkload.log.'
        Source = 'https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md'; SourceKind = 'Microsoft'
    }
    Exe = [pscustomobject]@{
        Name = 'Setup program of the vendor'; Log = 'Depends on the vendor'; Places = @('%windir%\Temp')
        LogSwitch = 'See the documentation of the vendor.'; Silent = 'See the documentation of the vendor. Common: /S, /silent, /quiet, /qn'; Uninstall = 'See the uninstall string of the app'
        NoLog = 'The setup program writes no log at a known place. Ask the vendor for a logging switch, or record the installation with Process Monitor.'
        Source = 'https://learn.microsoft.com/en-us/intune/intune-service/apps/apps-win32-add'; SourceKind = 'Microsoft: how Intune runs a Win32 app and counts its return codes. The switches themselves are only in the documentation of the vendor.'
    }
}

# Exit codes of installers that Windows does not know. Every entry has its source.
$script:InstallerCodes = @{
    Inno = @{ 1 = 'Setup failed to initialize.'; 2 = 'The user clicked Cancel in the wizard before the actual installation started, or chose No at the opening question.'; 3 = 'A fatal error occurred while preparing to move to the next installation phase.'; 4 = 'A fatal error occurred during the actual installation process.'; 5 = 'The user clicked Cancel during the actual installation process, or chose Abort at an Abort-Retry-Ignore box.'; 6 = 'The Setup process was forcefully terminated by the debugger.'; 7 = 'The Preparing to Install stage determined that Setup cannot proceed with installation.'; 8 = 'The Preparing to Install stage determined that Setup cannot proceed with installation, and that the system needs to be restarted in order to correct the problem.' }
    NSIS = @{ 1 = 'Installation aborted by the user (cancel button).'; 2 = 'Installation aborted by the script.' }
    InstallShield = @{ '-1' = 'General error.'; '-2' = 'Invalid mode.'; '-3' = 'Required data not found in the Setup.iss file.'; '-4' = 'Not enough memory available.'; '-5' = 'File does not exist.'; '-6' = 'Cannot write to the response file.'; '-7' = 'Unable to write to the log file.'; '-8' = 'Invalid path to the InstallShield Silent response (.iss) file.'; '-9' = 'Not a valid list type (string or number).'; '-10' = 'Data type is invalid.'; '-11' = 'Unknown error during setup.'; '-12' = 'Dialog boxes are out of order.'; '-51' = 'Cannot create the specified folder.'; '-52' = 'Cannot access the specified file or folder.'; '-53' = 'Invalid option selected.' }
}
$script:InstallerCodeSource = @{ Inno = 'https://jrsoftware.org/ishelp/topic_setupexitcodes.htm'; NSIS = 'https://nsis.sourceforge.io/Docs/AppendixD.html'; InstallShield = 'https://docs.revenera.com/installshield/helplibrary/IHelpSetup_EXECmdLine.htm' }

#region type

function Get-InstallerType {
    # The installer type from evidence: the text of an installer log first, then the install command and the setup file.
    param($Policy, [object[]]$PackageLogs, $Attempt)
    $cmd = "$($Policy.InstallCommandLine)"; $setup = "$($Policy.SetUpFilePath)"
    $pick = { param($key, $why, [bool]$sure) $i = $script:InstallerInfo[$key]; $o = $i.PSObject.Copy(); $o | Add-Member -NotePropertyName Key -NotePropertyValue $key; $o | Add-Member -NotePropertyName Evidence -NotePropertyValue $why; $o | Add-Member -NotePropertyName Sure -NotePropertyValue $sure; $o }
    if ($Attempt -and $Attempt.WinGet) { return (& $pick 'Store' 'Intune ran WinGet for this app.' $true) }
    if ((Get-StoreId $Policy)) { return (& $pick 'Store' 'The app has a Microsoft Store package ID.' $true) }
    foreach ($p in @($PackageLogs | Where-Object { $_ -and $_.PSObject.Properties['Installer'] -and $_.Installer })) {
        $k = switch -Wildcard ($p.Installer) { 'PSAppDeploy*' { 'PSADT' } 'Windows Installer*' { 'MSI' } 'Inno*' { 'Inno' } 'InstallShield*' { 'InstallShield' } 'WiX*' { 'Burn' } default { '' } }
        if ($k) { return (& $pick $k "The log $($p.Name) was written by $($p.Installer)." $true) }
    }
    if ($cmd -match '(?i)deploy-application|invoke-appdeploytoolkit') { return (& $pick 'PSADT' "The install command starts $(if ($cmd -match '(?i)invoke-appdeploytoolkit') { 'Invoke-AppDeployToolkit (version 4)' } else { 'Deploy-Application (version 3)' })." $true) }
    if ($cmd -match '(?i)\bmsiexec(\.exe)?\b' -or $setup -match '(?i)\.msi$') { return (& $pick 'MSI' 'The install command runs msiexec.' $true) }
    if ($cmd -match '(?i)add-appx(provisioned)?package|\.(msix|appx)(bundle)?\b' -or $setup -match '(?i)\.(msix|appx)(bundle)?$') { return (& $pick 'MSIX' 'The install command installs an MSIX or AppX package.' $true) }
    if ($cmd -match '(?i)/VERYSILENT|/SUPPRESSMSGBOXES|\bunins\d{3}\.exe' -or $cmd -cmatch '/SILENT\b') { return (& $pick 'Inno' 'The install command uses switches of Inno Setup (/VERYSILENT or /SILENT).' $false) }
    if ($cmd -match '(?i)\bsetup\.iss\b|\s/f1|\s/s\s+/v') { return (& $pick 'InstallShield' 'The install command uses switches of InstallShield (/s /v or /f1).' $false) }
    if ($cmd -match '(?i)\s/S(\s|$)' -and $cmd -notmatch '(?i)msiexec') { return (& $pick 'NSIS' 'The install command uses /S, the silent switch of NSIS.' $false) }
    if ($cmd -match '(?i)\.exe\b.*\s/quiet\b' -and $cmd -notmatch '(?i)msiexec') { return (& $pick 'Burn' 'The install command runs an .exe with /quiet, as WiX bundles do.' $false) }
    return (& $pick 'Exe' 'The type of the setup program is not known from the logs or the command.' $false)
}

function Get-InstallerCodeInfo {
    # Meaning of an exit code of Inno Setup, NSIS or InstallShield, with the source. Nothing when it is not documented.
    param([string]$Key, $Code)
    $map = $script:InstallerCodes[$Key]; if (-not $map -or $null -eq $Code) { return $null }
    $t = $map[[int]$Code]; if (-not $t) { $t = $map["$Code"] }
    if ($t) { [pscustomobject]@{ Text = $t; Url = $script:InstallerCodeSource[$Key] } }
}

function Expand-Place { param([string]$Path) [Environment]::ExpandEnvironmentVariables($Path) }

function Get-CommandLogPath {
    # Log files named in the install command: msiexec /l*v, /log, Inno /LOG=, -log, InstallShield /f2 and /v"/l*v ...".
    param([string]$Command)
    $c = "$Command" -replace '\\"', '"'
    $rx = '(?i)(?:[/-]l\*?[a-z+!*]*|[/-]log(?:file)?[=:]?|/f2)\s*"?([^"\s]+\.(?:log|txt))"?|/LOG="([^"]+)"'
    @([regex]::Matches($c, $rx) | ForEach-Object { "$($_.Groups[1].Value)$($_.Groups[2].Value)" } | Where-Object { $_ } | ForEach-Object { Expand-Place $_ } | Select-Object -Unique)
}

function Get-UserTempPath {
    # %TEMP% of the signed-in user, for apps that install as User. Read from the profile list, nothing is changed.
    $who = try { "$((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName)" } catch { '' }
    if (-not $who) { return $null }
    try { $sid = ([Security.Principal.NTAccount]$who).Translate([Security.Principal.SecurityIdentifier]).Value; $p = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ErrorAction Stop).ProfileImagePath; Join-Path $p 'AppData\Local\Temp' } catch { $null }
}

function Get-InstallerLogPlace {
    # More folders to search for installer logs of this type.
    param($Type)
    if (-not $Type) { return @() }
    @($Type.Places | ForEach-Object { Expand-Place $_ } | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
}

#endregion
#region log findings

function New-Finding {
    param([string]$Kind, [string]$Installer)
    [pscustomobject]@{ Kind = $Kind; Installer = $Installer; Code = $null; ExitCode = $null; Lines = (New-Object System.Collections.Generic.List[string]); Detail = ''; Phase = ''; Command = '' }
}

function Get-SessionTime {
    # Start time of one log session: CMTrace entry, MSI banner, or the legacy PSADT line "[MM-dd-yyyy HH:mm:ss.fff]".
    param([string]$Text)
    $head = $Text.Substring(0, [math]::Min(2000, $Text.Length)); $out = [datetime]::MinValue
    $m = $script:EntryRx.Match($head); if ($m.Success) { return (ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value) }
    if ($head -match '(?i)logging started:\s*(\S+)\s+(\d{1,2}:\d{2}:\d{2})') {
        foreach ($f in 'M/d/yyyy', 'd.M.yyyy', 'dd/MM/yyyy', 'yyyy-MM-dd') { if ([datetime]::TryParseExact("$($Matches[1]) $($Matches[2])", "$f H:mm:ss", $script:Inv, 'None', [ref]$out)) { return $out } }
    }
    if ($head -match '(?m)^\[(\d{2}-\d{2}-\d{4} \d{2}:\d{2}:\d{2})' -and [datetime]::TryParseExact($Matches[1], 'MM-dd-yyyy HH:mm:ss', $script:Inv, 'None', [ref]$out)) { return $out }
    return $null
}

function Select-InstallerSession {
    # Appended MSI and PSADT logs hold many runs. Split at "=== Logging started" or the toolkit start line and keep the run inside the attempt time.
    param([string]$Text, $From, $To)
    $rx = '(?im)^[^\r\n]*?(=== (Verbose )?logging started|\]\s*(setup|install|uninstall|repair|installation|uninstallation) started\b)'
    $at = @([regex]::Matches($Text, $rx) | ForEach-Object { $_.Index })
    if ($at.Count -lt 2) { return [pscustomobject]@{ Text = $Text; Note = '' } }
    if ($at[0] -gt 0 -and $Text.Substring(0, $at[0]).Trim().Length -lt 40) { $at[0] = 0 } elseif ($at[0] -gt 0) { $at = @(0) + $at }
    $ses = for ($i = 0; $i -lt $at.Count; $i++) { $end = if ($i + 1 -lt $at.Count) { $at[$i + 1] } else { $Text.Length }; $t = $Text.Substring($at[$i], $end - $at[$i]); [pscustomobject]@{ N = $i + 1; Text = $t; Start = (Get-SessionTime $t) } }
    $pick = $null; $why = ''
    if ($From) { $pick = @($ses | Where-Object { $_.Start -and $_.Start -ge $From.AddMinutes(-2) -and (-not $To -or $_.Start -le $To.AddMinutes(10)) }) | Select-Object -Last 1 }
    if ($pick) { $why = 'is inside the time of the attempt' } else { $pick = $ses[$ses.Count - 1]; $why = $(if ($From) { 'is the last one. No run starts inside the time of the attempt, so this log may be older' } else { 'is the last one' }) }
    [pscustomobject]@{ Text = $pick.Text; Note = "The log holds $($ses.Count) runs. Run $($pick.N)$(if ($pick.Start) { " (started $($pick.Start.ToString('yyyy-MM-dd HH:mm:ss')))" }) $why and was used." }
}

function Get-InstallerFinding {
    # Picks the reader for an installer log by its text.
    param([string]$Text, [string]$Name = '')
    if ($Text -match '(?i)PSAppDeployToolkit|Deploy-Application\.ps1|Invoke-AppDeployToolkit|App Deploy Toolkit Main|\[Deploy-Application\]|component="\w+-ADT\w+"|\[\w+-ADT\w+\]|\[(Pre-|Post-)?(Install|Uninstall|Repair)(ation)?\]\s*::') { return (Get-PsadtFinding $Text) }
    if ($Text -match 'MSI \([cs]\)|MainEngineThread|=== (Verbose )?(L|l)ogging started') { return (Get-MsiFinding $Text) }
    if ($Text -match 'Setup version: Inno Setup|Inno Setup Setup Data') { return (Get-InnoFinding $Text) }
    if ($Text -match '(?m)\bBurn (v\d|x86 v|x64 v|arm64 v)') { return (Get-BurnFinding $Text) }
    if ($Text -match '(?i)\[ResponseResult\]|InstallShield') { return (Get-InstallShieldFinding $Text) }
    if ($Text.IndexOf('<![LOG[', [StringComparison]::Ordinal) -ge 0) { $f = Get-CmLogFinding $Text; $f | Add-Member -NotePropertyName Installer -NotePropertyValue '' -Force; $f | Add-Member -NotePropertyName Detail -NotePropertyValue '' -Force; $f | Add-Member -NotePropertyName Phase -NotePropertyValue '' -Force; $f | Add-Member -NotePropertyName Command -NotePropertyValue '' -Force; return $f }
    $out = New-Finding 'Installer log' ''
    foreach ($h in @($Text -split "`r?`n" | Where-Object { $_ -match '(?i)\b(error|failed|failure|exception|denied|fatal)\b' -and $_ -notmatch '(?i)\b(0 errors?|no errors?|error(s)?\s*[:=]\s*0)\b' } | Select-Object -Last 8)) { $out.Lines.Add($h.Trim()) }
    return $out
}

function Get-PsadtFinding {
    # PSAppDeployToolkit v3 and v4, CMTrace and legacy format: the phase, the command that ran, its exit code and the lines before the first error.
    param([string]$Text)
    $out = New-Finding 'PSADT log' 'PSAppDeployToolkit'; $e = [System.Collections.Generic.List[object]]::new()
    if ($Text.IndexOf('<![LOG[', [StringComparison]::Ordinal) -ge 0) {
        foreach ($m in $script:EntryRx.Matches($Text)) { $e.Add([pscustomobject]@{ Msg = (($m.Groups['m'].Value -split "`n")[0]).Trim(); Type = [int]("0" + $m.Groups['y'].Value) }) }
    } else {
        foreach ($l in ($Text -split "`r?`n")) {
            if ($l -match '^\[[^\]]+\]\s+\[(?<p>[^\]]+)\]\s+\[(?<c>[^\]]*)\]\s+\[(?<s>[^\]]+)\]\s+::\s+(?<m>.*)$') { $e.Add([pscustomobject]@{ Msg = "[$($Matches.p)] :: $($Matches.m.Trim())"; Type = $(if ($Matches.s -match '(?i)error') { 3 } elseif ($Matches.s -match '(?i)warn') { 2 } else { 1 }) }) }
            elseif ($l.Trim()) { $e.Add([pscustomobject]@{ Msg = $l.Trim(); Type = $(if ($l -match '(?i)\berror\b') { 3 } else { 1 }) }) }
        }
    }
    $phase = ''; $cmd = ''; $failAt = -1; $errAt = -1; $failCmd = ''; $failPhase = ''
    for ($i = 0; $i -lt $e.Count; $i++) {
        $msg = $e[$i].Msg; $body = $msg
        if ($msg -match '^\[(?<p>[^\]]+)\]\s*::\s*(?<b>.*)$') { $phase = $Matches.p; $body = $Matches.b }
        if ($body -match '(?i)\bExecut(ing|e) \[(?<c>.+?)\]') { $cmd = $Matches.c }
        elseif ($body -match '(?i)^\s*(?:Executing|Running)\s+(?:command\s+)?[''"]?(?<c>[^''"]{4,})') { $cmd = $Matches.c }
        # PSADT v3 and v4: "Execution completed successfully with exit code [0]", "Execution failed with exit code [1603]", v3 "Execution completed with exit code [1]. Function failed."
        if ($body -match '(?i)Execution (?<w>completed|failed)(?: successfully)? with exit code \[(?<x>-?\d+)\](?<f>.*Function failed)?') {
            $x = [int64]$Matches.x
            if ($failAt -lt 0 -and ($Matches.w -eq 'failed' -or $Matches.f -or $x -notin 0, 3010, 1641)) { $failAt = $i; $out.Code = $x; $failCmd = $cmd; $failPhase = $phase }
        }
        # Final line. v3: "<name> Installation completed with exit code [n]." v4: "[<name>] install completed in [s] seconds with exit code [n]."
        if ($body -match '(?i)\b(Installation|Uninstallation|Repair|install|uninstall|repair|Deployment)\s+(completed|failed)\b.{0,40}?with exit code \[(?<x>-?\d+)\]' -and $body -notmatch '(?i)^Execution ') { $out.ExitCode = [int64]$Matches.x }
        if ($errAt -lt 0 -and $e[$i].Type -eq 3) { $errAt = $i; if (-not $failPhase) { $failPhase = $phase } }
    }
    $at = if ($errAt -ge 0 -and ($failAt -lt 0 -or $errAt -lt $failAt)) { $errAt } else { $failAt }
    if ($at -ge 0) { for ($i = [math]::Max(0, $at - 5); $i -le [math]::Min($e.Count - 1, $at + 1); $i++) { $out.Lines.Add((Hide-Secret $e[$i].Msg)) } }
    elseif ($null -ne $out.ExitCode -and $out.ExitCode -notin 0, 3010, 1641) { foreach ($x in @($e | Select-Object -Last 6)) { $out.Lines.Add((Hide-Secret $x.Msg)) } }
    if ($null -eq $out.Code -and $null -ne $out.ExitCode -and $out.ExitCode -notin 0, 3010, 1641) { $out.Code = $out.ExitCode }
    # Prompts of the toolkit: deferral, time-out and the apps it asked to close. PSADT 4 returns 1618 when a prompt times out.
    $all = ($e | ForEach-Object { $_.Msg }) -join "`n"; $pr = [System.Collections.Generic.List[string]]::new()
    if ($all -match '(?i)deferred by the user|user (has )?deferred|deferral (was )?(chosen|selected)|\bDefer\b.{0,30}(clicked|selected)') { $pr.Add('The user deferred the installation.') }
    if ($all -match '(?i)(\d+) deferrals? remaining|deferrals? remaining:?\s*\[?(\d+)') { $pr.Add("Deferrals left: $($Matches[1])$($Matches[2]).") }
    if ($all -match '(?i)not actioned before the timeout|(prompt|dialog|window|welcome)[^\n]{0,60}timed? ?out|timed? ?out[^\n]{0,40}(prompt|dialog|user)') { $pr.Add('A prompt of the toolkit timed out without an answer.') }
    if ($all -match '(?i)(?:following processes are running|close application\(s\)|processes? to close)[^\[\n]*\[([^\]\n]{2,200})\]') { $pr.Add("Apps that had to be closed: $($Matches[1]).") }
    $out | Add-Member -NotePropertyName Prompt -NotePropertyValue ($pr -join ' ')
    $out.Phase = $failPhase; $out.Command = Hide-Secret $(if ($failCmd) { $failCmd } else { $cmd })
    $out.Detail = (@($(if ($out.Phase) { "Phase: $($out.Phase)." } else { '' }), $(if ($out.Command -and $at -ge 0) { "Command: $($out.Command)." } else { '' }), $(if ($null -ne $out.Code) { "Exit code of the command: $($out.Code)." } else { '' }), $(if ($null -ne $out.ExitCode) { "The toolkit ended with exit code $($out.ExitCode)." } else { '' })) | Where-Object { $_ }) -join ' '
    return $out
}

function Get-InnoFinding {
    # Inno Setup writes "Fatal exception during installation process (", "Exception message:", "Rolling back changes." and "InitializeSetup returned False; aborting." (source: issrc on GitHub).
    param([string]$Text)
    $out = New-Finding 'Inno Setup log' 'Inno Setup'
    $lines = $Text -split "`r?`n"; $msg = ''
    foreach ($l in $lines) {
        if ($l -match '(?i)Exception message:\s*(.+)$' -and -not $msg) { $msg = $Matches[1].Trim() }
        if ($l -match '(?i)InitializeSetup returned False; aborting' -and -not $msg) { $msg = 'The setup script stopped itself in InitializeSetup (a check of the vendor failed).' }
    }
    foreach ($l in @($lines | Where-Object { $_ -match '(?i)Fatal exception|Exception message:|Rolling back changes|returned False; aborting|\b(error|failed|denied|cannot)\b' } | Select-Object -First 8)) { $out.Lines.Add($l.Trim()) }
    if ($msg) { $out.Detail = "Inno Setup: $($msg.Substring(0, [math]::Min(260, $msg.Length)))" }
    elseif ($Text -match 'Installation process succeeded') { $out.Detail = 'Inno Setup wrote: Installation process succeeded.' }
    return $out
}

function Get-BurnFinding {
    param([string]$Text)
    $out = New-Finding 'WiX Burn log' 'WiX Burn bundle'
    $lines = $Text -split "`r?`n"; $first = $null
    foreach ($l in $lines) {
        if ($l -match '(?i)Apply complete, result: (0x[0-9a-f]{8})') { $out.ExitCode = $Matches[1] }
        if (-not $first -and $l -match '(?i)\bError (0x[0-9a-f]{8}):') { $first = $l.Trim(); $out.Code = $Matches[1] }
    }
    foreach ($l in @($lines | Where-Object { $_ -match '(?i)\bError 0x|failed|Apply complete, result: 0x(?!00000000)' } | Select-Object -First 8)) { $out.Lines.Add($l.Trim()) }
    if (-not $out.Code -and $out.ExitCode -and $out.ExitCode -ne '0x00000000') { $out.Code = $out.ExitCode }
    if ($first) { $out.Detail = "First error of the bundle: $($first.Substring(0, [math]::Min(260, $first.Length)))" }
    return $out
}

function Get-InstallShieldFinding {
    param([string]$Text)
    $out = New-Finding 'InstallShield log' 'InstallShield'
    if ($Text -match '(?im)^\s*ResultCode\s*=\s*(-?\d+)') { $out.ExitCode = [int64]$Matches[1]; if ($out.ExitCode -ne 0) { $out.Code = $out.ExitCode; $i = Get-InstallerCodeInfo 'InstallShield' $out.ExitCode; $out.Detail = "InstallShield result code $($out.ExitCode)$(if ($i) { ": $($i.Text)" })"; $out.Lines.Add("ResultCode=$($out.ExitCode)") } }
    foreach ($l in @($Text -split "`r?`n" | Where-Object { $_ -match '(?i)\b(error|failed|fatal)\b' } | Select-Object -Last 6)) { $out.Lines.Add($l.Trim()) }
    return $out
}

#endregion
#region detection scripts

function Get-BitnessCause {
    # The Intune agent is 32-bit: powershell.exe, cmd.exe or reg.exe without Sysnative write to WOW6432Node and SysWOW64.
    # This is the cause only when the detection rule finds the value or file in exactly that 32-bit place.
    param($Policy, [object[]]$Rules)
    $cmd = "$($Policy.InstallCommandLine)"
    if ($cmd -notmatch '(?i)(^|[\s"\\])(powershell|cmd|reg)(\.exe)?(\s|"|$)' -or $cmd -match '(?i)\\Sysnative\\') { return $null }
    $tool = $Matches[2].ToLowerInvariant()
    $hit = @($Rules | Where-Object { $_.Hint -match '(?i)exists in the 32-bit registry|exists here: .*(\(x86\)|SysWOW64)' } | Select-Object -First 1)
    if (-not $hit.Count) { return $null }
    [pscustomobject]@{ Headline = "The install command ran $tool.exe as a 32-bit process, so it wrote to the 32-bit place"
        Why = "The install command starts $tool.exe without %SystemRoot%\Sysnative. The Intune agent is a 32-bit process, so Windows sends the writes to WOW6432Node or SysWOW64. The detection rule finds it only there: $($hit[0].Hint)"
        Fix = "Start %SystemRoot%\Sysnative\$(if ($tool -eq 'powershell') { 'WindowsPowerShell\v1.0\powershell.exe' } else { "$tool.exe" }) in the install command, or change the detection rule to the 32-bit place on purpose." }
}

function Get-ScriptSummary {
    # What a detection script checks, in plain words. The script is only read, never run.
    param([string]$Script)
    if (-not "$Script".Trim()) { return 'The text of the script is not in the Intune logs.' }
    $s = $Script; $c = New-Object System.Collections.Generic.List[string]
    $q = '[''"]([^''"]{3,200})[''"]'
    foreach ($m in [regex]::Matches($s, "(?i)Test-Path\s+(?:-(?:Literal)?Path\s+)?$q")) { $c.Add("checks if $($m.Groups[1].Value) exists") }
    foreach ($m in [regex]::Matches($s, "(?i)Get-ItemProperty(?:Value)?\s+(?:-(?:Literal)?Path\s+)?$q(?:[^\r\n]*?-Name\s+$q)?")) { $c.Add("reads $(if ($m.Groups[2].Success) { "the value $($m.Groups[2].Value) in " })$($m.Groups[1].Value)") }
    foreach ($m in [regex]::Matches($s, "(?i)\[(?:System\.)?Diagnostics\.FileVersionInfo\]::GetVersionInfo\(\s*$q|Get-Item(?:Property)?\s+$q[^\r\n]*VersionInfo")) { $c.Add("reads the file version of $(if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value })") }
    foreach ($m in [regex]::Matches($s, "(?i)Get-AppxPackage\s+(?:-Name\s+)?$q")) { $c.Add("looks for the app package $($m.Groups[1].Value)") }
    if ($s -match '(?i)Win32_Product') { $c.Add('asks Windows Installer for all installed MSI products (Win32_Product is slow and can start repairs)') }
    if ($s -match '(?i)\\CurrentVersion\\Uninstall') { $c.Add('looks in the list of installed programs') }
    foreach ($m in [regex]::Matches($s, '(?i)(-ge|-gt|-eq|-le|-lt)\s*\[version\]\s*' + $q + '|\[version\]\s*' + $q + '\s*(-ge|-gt|-eq|-le|-lt)')) { $v = if ($m.Groups[2].Success) { $m.Groups[2].Value } else { $m.Groups[3].Value }; $c.Add("compares a version with $v") }
    if ($s -match '(?i)Get-Service') { $c.Add('checks a Windows service') }
    $out = [regex]::Matches($s, '(?i)\b(Write-Output|Write-Host|echo)\b'); $exit0 = $s -match '(?i)\bexit\s+0\b'
    $u = @($c | Select-Object -Unique)
    $txt = if ($u.Count) { "The script $(($u | Select-Object -First 5) -join '; ')." } else { 'The script uses no common check that the tool can read. Read it below.' }
    $txt += $(if ($out.Count) { ' It writes text when the app is found.' } else { ' It writes no text. Intune counts the app as installed only when the script writes text and ends with exit code 0.' })
    if ($s -match '(?i)\bWrite-Host\b' -and -not ($s -match '(?i)\bWrite-Output\b')) { $txt += ' It uses Write-Host. That works in Intune, but Write-Output is the documented way.' }
    if (-not $exit0 -and $s -match '(?i)\bexit\s+[1-9]') { $txt += ' It never ends with exit 0 on purpose.' }
    return $txt
}

function Set-ScriptRuleResult {
    # A detection script is never run by the tool. Its result is taken from what Intune logged.
    param($Analysis)
    $an = $Analysis; $c = [Globalization.CultureInfo]::InvariantCulture
    foreach ($r in @($an.Rules | Where-Object { $_.Type -eq 'Script' })) {
        $r.Rule = "PowerShell script. $(Get-ScriptSummary $r.Script)"
        $run = $an.ScriptRun; $st = $an.State
        if ($run -and $null -ne $run.ExitCode) {
            $ok = $run.ExitCode -eq 0 -and "$($run.Output)".Trim()
            $r.Result = if ($ok) { 'Match' } else { 'No match' }
            $r.Actual = "Intune ran the script$(if ($run.Time) { " at $($run.Time.ToString('d MMM HH:mm', $c))" }): exit code $($run.ExitCode), $(if ("$($run.Output)".Trim()) { "output '$(("$($run.Output)".Trim() -split "`n")[0])'" } else { 'no output' })$(if ($run.Error) { ", error: $($run.Error)" }). From AgentExecutor.log."
            if (-not $ok -and $run.ExitCode -eq 0) { $r.Hint = 'The script ended with 0 but wrote no text. Add Write-Output "Detected" before exit 0.' }
        }
        elseif ($st.Detection -in 'Detected', 'NotDetected') {
            $r.Result = if ($st.Detection -eq 'Detected') { 'Match' } else { 'No match' }
            $r.Actual = "Last detection result of Intune: $(if ($st.Detection -eq 'Detected') { 'found' } else { 'not found' })$(if ($st.DetectionTime) { " at $($st.DetectionTime.ToString('d MMM HH:mm', $c))" }). From AppWorkload.log. The script output is not in the logs any more."
        }
        elseif ($st.Detection -eq 'NotComputed') { $r.Result = 'Not known'; $r.Actual = 'Intune could not run the script or got no answer (NotComputed).' }
        else { $r.Result = 'Not known'; $r.Actual = 'The logs contain no result of this script.' }
    }
}

#endregion
#region general help

function Get-NextTest {
    # Never ends with "unknown": what is proven, what is excluded, and the next test.
    param($Analysis)
    $an = $Analysis; $v = $an.Verdict; $st = $an.State; $c = [Globalization.CultureInfo]::InvariantCulture
    $a = if ($st.Attempts.Count) { $st.Attempts[$st.Attempts.Count - 1] } else { $null }
    $run = if ($a -and $a.Runs.Count) { $a.Runs[$a.Runs.Count - 1] } else { $null }
    $type = if ($an.PSObject.Properties['Installer'] -and $an.Installer) { $an.Installer } else { Get-InstallerType $st.Policy $an.PackageLogs $a }
    $proven = New-Object System.Collections.Generic.List[string]; $excl = New-Object System.Collections.Generic.List[string]; $tests = [System.Collections.Generic.List[object]]::new()
    $test = { param($t, $cmd = '') $tests.Add([pscustomobject]@{ Text = $t; Command = $cmd }) }
    if ($run -and $null -ne $run.ExitCode) { $proven.Add("The installer ran and returned $($run.ExitCode)$(if ($run.ExitTime) { " at $($run.ExitTime.ToString('HH:mm:ss', $c))" }).") }
    if ($st.LastDownload) { $proven.Add("The content was downloaded at $($st.LastDownload.ToString('d MMM HH:mm', $c)).") }
    if ($st.Applicability -eq 'Applicable') { $proven.Add('The device meets the requirements.') }
    foreach ($r in @($an.Rules | Where-Object { $_.Result -in 'Match', 'No match' })) { $proven.Add("Detection rule $($r.Result.ToLowerInvariant()): $($r.Rule.Substring(0, [math]::Min(120, $r.Rule.Length)))") }
    if ($type.Sure) { $proven.Add("Installer type: $($type.Name). $($type.Evidence)") }
    if ($v.Stage -ne 'Download' -and ($st.LastDownload -or ($run -and $null -ne $run.ExitCode))) { $excl.Add('A download problem: the content arrived and the installer started.') }
    if ($st.Applicability -eq 'Applicable') { $excl.Add('The requirement rules: they are met.') }
    # Excluded only when every AppLocker and App Control log was read. A missing or unreadable log proves nothing.
    $gap = @(@($an.EventsNotReadable) + @($(if ($an.PSObject.Properties['EventsNotThere']) { $an.EventsNotThere })) | Where-Object { $_ -in 'AppLocker', 'App Control (WDAC)' })
    if ($an.Live -and $gap.Count) { $tests.Add([pscustomobject]@{ Text = "A block by App Control or AppLocker is not excluded: $(($gap | Select-Object -Unique) -join ', ') could not be read on this device."; Command = '' }) }
    if ($an.Live -and -not $gap.Count -and -not @($an.Events | Where-Object { $_.Block }).Count) { $excl.Add('A block by App Control for Business or AppLocker: no block event in the checked time.') }
    if ($an.Suspect -and -not $an.Suspect.Named) { $excl.Add('A missing file named in a log: no log or event names one.') }
    $name = (($st.Name -replace '[^\w\.\-]+', '_').Trim('_')); if (-not $name) { $name = 'app' }
    $setup = [IO.Path]::GetFileName("$($st.Policy.SetUpFilePath)")
    switch ($v.Stage) {
        'Download' { & $test 'Check Delivery Optimization and the proxy on this device.' 'Get-DeliveryOptimizationStatus'; & $test 'Check that the device can reach the Intune content service. Ask the network team about the proxy and firewall for *.manage.microsoft.com and the Delivery Optimization ports.' }
        'Detection' { & $test 'Compare the detection rule with what the installer really wrote: open the Changes tab and click Search now.'; & $test 'Check that the install command waits until the real setup has ended (Start-Process -Wait). Some setups start a second process and return at once.' }
        'Check' {
            if ($type.Key -eq 'Store') {
                # A Store app has no detection script: Intune asks WinGet and the Store.
                $sid = Get-StoreId $an.State.Policy
                & $test 'Ask the Store on this device for the package, the same way Intune does.' $(if ($sid) { "winget show --id $sid --source msstore --accept-source-agreements" } else { 'winget source list' })
                & $test 'Check that the Microsoft Store is allowed on this device and that its region fits the app.' 'Get-WinHomeLocation'
            } else { & $test 'Run the detection or requirement script as SYSTEM on this device and look at its output and exit code.' 'psexec.exe -s -i powershell.exe -ExecutionPolicy Bypass -File .\detect.ps1' }
            & $test 'Sync the device in the Company Portal, then analyse again.'
        }
        'Requirements' { & $test 'Compare each requirement rule of the app with this device: architecture, Windows version, disk space, and the output of a requirement script.' }
        default {
            switch ($type.Key) {
                'MSI' { & $test 'Run the MSI as SYSTEM with a verbose log, then search the log for "Return value 3". The lines before it name the cause.' "psexec.exe -s -i msiexec.exe /i `"$(if ($setup) { $setup } else { '<file>.msi' })`" /qn /l*v `"C:\Windows\Logs\Software\$name.log`"" }
                'PSADT' { & $test 'Open the toolkit log in C:\Windows\Logs\Software and read the lines before the first error. The tab shows them when the log is found.'; & $test 'Run the toolkit as SYSTEM in interactive mode to see what it shows.' "psexec.exe -s -i `"$(if ($st.Policy.InstallCommandLine -match '(?i)invoke-appdeploytoolkit') { 'Invoke-AppDeployToolkit.exe' } else { 'Deploy-Application.exe' })`" -DeploymentType Install -DeployMode Interactive" }
                'Store' { & $test 'Test the same package with WinGet on this device.' "winget install --id $(if (Get-StoreId $st.Policy) { Get-StoreId $st.Policy } else { '<package id>' }) --source msstore --accept-package-agreements" }
                'MSIX' { & $test 'Read the reason in the event log of Windows for app packages.' "Get-WinEvent -LogName 'Microsoft-Windows-AppXDeploymentServer/Operational' -MaxEvents 30 | Where-Object LevelDisplayName -eq 'Error' | Format-List TimeCreated, Id, Message" }
                default { & $test "Run the install command as SYSTEM and watch for a window or a question. $($type.Name): $($type.LogSwitch)" "psexec.exe -s -i cmd.exe   (then run: $(Hide-Secret "$($st.Policy.InstallCommandLine)"))" }
            }
            & $test 'Record the installation with Process Monitor (Sysinternals) and filter on Result "ACCESS DENIED" and "NAME NOT FOUND" near the end.'
        }
    }
    [pscustomobject]@{ Proven = $proven.ToArray(); Excluded = $excl.ToArray(); Tests = $tests.ToArray() }
}

#endregion

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCB4Cw5tIKnTgsev
# t2XWYaTll4JsRc/+iTtqMTSwlbnCAaCCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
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
# MSIEINvx2q6En04v7eDWanr6pTLiXO+u4GO3u/tak6FRXGWoMA0GCSqGSIb3DQEB
# AQUABIIBgGfGwtpgEzknvuGDneGVB7B5cmdWOfNqW+Q6eWN1kudLnXA2Qax58D1l
# wZv9a/uRPzXXNV3EZecZem8KSug/yRlJTwY4Joe5IQbMVX6gOvqGRrqL1yQ+7L99
# GFsWa6aqIbzqVh2ghOmhSUuATZGm7xHYTNjSHXex+ZN2Vt/wxQYNyqb+kWEBdbt8
# dabDG8GOelXZ3f4oHl6hCBIQTF3K6LRRZXhI/XKuXZR5B3zW/zg0rHp0+Uar6dLp
# G5YZpHEiJ13lb7qANGTCsIEfZIPu0b4oynbLA0V3/y/VRwQ6DtOUF3cs6/2wWvzG
# kYasDzQOgcgBVWjBviZbfesSLMyQc24k9kWlHs2MulkFKuGhC3LPjpXz7P58MgFw
# mFpr/nOJaiMgMfpmZdUBx9IEabjDi7y/fXPRLiKBEPtdhYyA4OyXdqfEuw8FqIko
# 27/l2vYIkUhmUWS62v8DM2XzqtqmeostySU5ThKbHundr0S2Lg/aptuW3mZH1SDM
# VUMSwmWmEg==
# SIG # End signature block
