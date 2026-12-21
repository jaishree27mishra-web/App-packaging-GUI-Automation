#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Intune App Log Analyzer+AI for all users. Made for Intune (Win32 app, install behavior System).
.DESCRIPTION
    Copies the tool to C:\Program Files\IntuneAppWatch, adds two Start menu entries and an entry in "Installed apps".
    An older version is replaced. Test results of the engineers (Database, Reports, Changes, Logs) are kept.
    A scheduled task records installations in the background as SYSTEM. Engineers in the group of -ReadGroup read its records without administrator rights.
.PARAMETER ReadGroup
    Who may read what the recorder has noted: name or SID of a group. Without it only administrators. Use "BUILTIN\Users" for every user who can sign in, as before version 2.3.
.PARAMETER PauseGroup
    Who may pause the recorder for some hours: name or SID of a group. Without it the group of -ReadGroup, or only administrators when that is missing too.
.PARAMETER NoPause
    Nobody can pause the recorder.
.PARAMETER NoRecorder
    Installs the tool without the background recorder.
.NOTES
    The other parameters are only for tests.
#>
[CmdletBinding()]
param([string]$ReadGroup, [string]$PauseGroup, [switch]$NoPause, [switch]$NoRecorder, [switch]$AsUser, [string]$TaskName = 'Intune App Watch recorder', [string]$Root, [string]$StartMenu, [string]$LogFile, [ValidateSet('LocalMachine', 'CurrentUser')][string]$Hive = 'LocalMachine', [string]$Key = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\IntuneAppWatch')

# The Intune agent is a 32-bit process. There, "Program Files" and the registry point to the 32-bit places, so the script starts itself again in 64-bit.
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $more = @(foreach ($k in $PSBoundParameters.Keys) { if ($PSBoundParameters[$k] -is [switch]) { if ($PSBoundParameters[$k]) { "-$k" } } else { "-$k"; "$($PSBoundParameters[$k])" } })
    & "$env:windir\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath @more
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$version = '2.3.0'
if (-not $Root) { $Root = Join-Path $env:ProgramFiles 'IntuneAppWatch' }
if (-not $StartMenu) { $StartMenu = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Intune App Log Analyzer+AI' }
if (-not $LogFile) { $LogFile = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs\IntuneAppWatch-Install.log' }

function Write-Log { param([string]$Text) $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Text"; Write-Output $line; try { [IO.File]::AppendAllText($LogFile, "$line`r`n") } catch { Write-Verbose $_.Exception.Message } }

function Stop-Recorder {
    # The recorder must not run while its files are replaced.
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue; if (-not $t) { return }
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 20 -and (Get-ScheduledTask -TaskName $TaskName).State -eq 'Running'; $i++) { Start-Sleep -Milliseconds 500 }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

function Protect-Folder {
    # Full access for SYSTEM and administrators, read access for one group, nothing for anybody else.
    param([string]$Path, [Security.Principal.SecurityIdentifier]$Reader)
    if (-not (Test-Path -LiteralPath $Path)) { [void](New-Item -ItemType Directory -Path $Path -Force) }
    $acl = New-Object Security.AccessControl.DirectorySecurity; $acl.SetAccessRuleProtection($true, $false)
    $full = @('S-1-5-18', 'S-1-5-32-544'); if ($AsUser) { $full += [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }
    foreach ($sid in $full) { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')) }
    if ($Reader) { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $Reader, 'ReadAndExecute', 'ContainerInherit, ObjectInherit', 'None', 'Allow')) }
    (Get-Item -LiteralPath $Path).SetAccessControl($acl)
}

function Register-Recorder {
    $ps = "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe"
    $action = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$(Join-Path $Root 'app\Record-IntuneApp.ps1')`"$(if ($NoPause) { ' -NoPause' } elseif ($pauser) { " -PauseSid $($pauser.Value)" })"
    # The second trigger starts the recorder again within 15 minutes if it ever stops. While it runs, Windows ignores the trigger.
    $trigger = @(if (-not $AsUser) { New-ScheduledTaskTrigger -AtStartup }; New-ScheduledTaskTrigger -Once -At ([datetime]::Today) -RepetitionInterval (New-TimeSpan -Minutes 15))
    $who = if ($AsUser) { New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited } else { New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest }
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([timespan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    [void](Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $who -Settings $set -Description 'Notes what Intune installations change, for Intune App Log Analyzer+AI. It only reads the device.' -Force)
    Start-ScheduledTask -TaskName $TaskName
}

$new = Join-Path $Root '_new'; $old = Join-Path $Root '_old'; $hadTask = $false
$moved = [System.Collections.Generic.List[string]]::new(); $placed = [System.Collections.Generic.List[string]]::new()
try {
    Write-Log "Install Intune App Log Analyzer+AI $version to $Root"
    $source = Join-Path $PSScriptRoot 'IntuneAppWatch'
    if (-not (Test-Path -LiteralPath (Join-Path $source 'app\Watch-IntuneApp.ps1'))) { throw "The package is not complete: $source" }

    # A wrong group name must stop the installation before anything is changed.
    $group = { param([string]$Name) if ($Name -match '^S-1-') { New-Object Security.Principal.SecurityIdentifier $Name } else { try { (New-Object Security.Principal.NTAccount $Name).Translate([Security.Principal.SecurityIdentifier]) } catch { throw "The group '$Name' was not found." } } }
    # Without a group only administrators read the records: they can hold file names and changes of other users of the device.
    $reader = if ($ReadGroup) { & $group $ReadGroup } else { $null }
    # The pause is never open for all users just because all users may read.
    $pauser = if ($PauseGroup) { & $group $PauseGroup } elseif ($ReadGroup) { $reader } else { $null }

    # First copy everything, then replace the old version. A failed copy does not break the installed version.
    if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new -Recurse -Force }
    [void](New-Item -ItemType Directory -Path $new -Force)
    Copy-Item -Path (Join-Path $source '*') -Destination $new -Recurse -Force
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Uninstall-IntuneAppWatch.ps1') -Destination $new -Force
    $hadTask = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
    Stop-Recorder
    # The old version is renamed, never deleted first: a rename of a file or folder in use fails as a whole, so it can be put back.
    if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }
    [void](New-Item -ItemType Directory -Path $old -Force)
    foreach ($item in Get-ChildItem -LiteralPath $new -Force) {
        $target = Join-Path $Root $item.Name
        if (Test-Path -LiteralPath $target) { Move-Item -LiteralPath $target -Destination (Join-Path $old $item.Name) -Force; $moved.Add($item.Name) }
        Move-Item -LiteralPath $item.FullName -Destination $target -Force; $placed.Add($item.Name)
    }
    Remove-Item -LiteralPath $new -Recurse -Force
    Get-ChildItem -LiteralPath $Root -Recurse -File -Include *.ps1, *.cmd | Unblock-File
    Write-Log 'Files copied.'

    if (-not (Test-Path -LiteralPath $StartMenu)) { [void](New-Item -ItemType Directory -Path $StartMenu -Force) }
    $shell = New-Object -ComObject WScript.Shell
    # Up to version 2.1 the tool was called Intune App Watch. An update removes its old entries.
    $before = Join-Path (Split-Path $StartMenu) 'Intune App Watch'
    foreach ($n in 'Intune App Watch', 'Intune App Watch (administrator)', 'Intune App Watch (no administrator)') { $p = Join-Path $before "$n.lnk"; if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force } }
    if ((Test-Path -LiteralPath $before) -and -not (Get-ChildItem -LiteralPath $before -Force)) { Remove-Item -LiteralPath $before -Force }
    foreach ($s in @('Intune App Log Analyzer+AI', 'Start-IntuneAppWatch-NoAdmin.cmd', 'Shows why Intune apps fail. No administrator rights needed.'), @('Intune App Log Analyzer+AI (administrator)', 'Start-IntuneAppWatch.cmd', 'Shows why Intune apps fail. Asks for administrator rights.')) {
        $l = $shell.CreateShortcut((Join-Path $StartMenu "$($s[0]).lnk"))
        $l.TargetPath = Join-Path $Root $s[1]; $l.WorkingDirectory = $Root; $l.Description = $s[2]; $l.IconLocation = "$env:windir\System32\imageres.dll,-5323"; $l.WindowStyle = 1; $l.Save()
    }
    Write-Log 'Start menu entries created.'

    if (-not $NoRecorder) {
        Protect-Folder (Join-Path $Root 'Changes') $reader
        Register-Recorder
        Write-Log "Background recorder started. Its results can be read by: $(if (-not $reader) { 'administrators only' } else { try { $reader.Translate([Security.Principal.NTAccount]).Value } catch { $reader.Value } })"
        Write-Log "The recorder can be paused by: $(if ($NoPause) { 'nobody' } elseif ($pauser) { try { $pauser.Translate([Security.Principal.NTAccount]).Value } catch { $pauser.Value } } else { 'administrators only' })"
        Start-Sleep -Seconds 3; $t = Get-ScheduledTask -TaskName $TaskName; if ($t.State -ne 'Running') { Write-Log "WARNING: the recorder does not run (state $($t.State), last result $((Get-ScheduledTaskInfo -TaskName $TaskName).LastTaskResult)). The tool itself works." }
    }

    # The entry is written last. Intune detects the app by it, so a half installation is never detected.
    $un = "`"$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Root 'Uninstall-IntuneAppWatch.ps1')`""
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$Hive, [Microsoft.Win32.RegistryView]::Registry64); $r = $base.CreateSubKey($Key)
    try {
        foreach ($v in @('DisplayName', 'Intune App Log Analyzer+AI'), @('DisplayVersion', $version), @('InstallLocation', $Root), @('InstallDate', (Get-Date -Format 'yyyyMMdd')), @('UninstallString', $un), @('QuietUninstallString', $un), @('DisplayIcon', "$env:windir\System32\imageres.dll,-5323")) { $r.SetValue($v[0], $v[1]) }
        $r.DeleteValue('Publisher', $false)
        $size = [int]((Get-ChildItem -LiteralPath (Join-Path $Root 'app') -Recurse -File | Measure-Object Length -Sum).Sum / 1KB)
        foreach ($v in @('EstimatedSize', $size), @('NoModify', 1), @('NoRepair', 1)) { $r.SetValue($v[0], $v[1], [Microsoft.Win32.RegistryValueKind]::DWord) }
    }
    finally { $r.Close(); $base.Close() }
    # Only now is the old version no longer needed.
    Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue
    Write-Log 'Installation finished. Exit code 0.'
    exit 0
}
catch {
    Write-Log "FAILED: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber)). Exit code 1."
    # Put the old version back, so a failed update leaves the tool and its recorder as they were.
    try {
        foreach ($n in $placed) { $p = Join-Path $Root $n; if ($moved -contains $n -and (Test-Path -LiteralPath $p)) { Remove-Item -LiteralPath $p -Recurse -Force } }
        foreach ($n in $moved) { $from = Join-Path $old $n; if (Test-Path -LiteralPath $from) { Move-Item -LiteralPath $from -Destination (Join-Path $Root $n) -Force } }
        if ($moved.Count) { Write-Log "The old version was put back: $($moved -join ', ')." }
        if ($hadTask -and -not $NoRecorder -and -not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) -and (Test-Path -LiteralPath (Join-Path $Root 'app\Record-IntuneApp.ps1'))) { Register-Recorder; Write-Log 'The background recorder was started again.' }
    } catch { Write-Log "The old version could not be put back completely: $($_.Exception.Message)" }
    exit 1
}
