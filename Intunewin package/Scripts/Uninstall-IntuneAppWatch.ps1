#Requires -Version 5.1
<#
.SYNOPSIS
    Removes Intune App Log Analyzer+AI. Made for Intune (Win32 app, install behavior System).
.DESCRIPTION
    Removes the tool, its background recorder, its Start menu entries and the entry in "Installed apps".
    Test results of the engineers (Database, Reports, Changes, Logs) stay in the tool folder. -RemoveData deletes them too, and this cannot be undone.
    The other parameters are only for tests.
#>
[CmdletBinding()]
param([switch]$RemoveData, [string]$TaskName = 'Intune App Watch recorder', [string]$Root, [string]$StartMenu, [string]$LogFile, [ValidateSet('LocalMachine', 'CurrentUser')][string]$Hive = 'LocalMachine', [string]$Key = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\IntuneAppWatch')

# The Intune agent is a 32-bit process. There, "Program Files" and the registry point to the 32-bit places, so the script starts itself again in 64-bit.
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $more = @(foreach ($k in $PSBoundParameters.Keys) { if ($k -eq 'RemoveData') { if ($RemoveData) { '-RemoveData' } } else { "-$k"; "$($PSBoundParameters[$k])" } })
    & "$env:windir\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath @more
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
if (-not $Root) { $Root = Join-Path $env:ProgramFiles 'IntuneAppWatch' }
if (-not $StartMenu) { $StartMenu = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Intune App Log Analyzer+AI' }
if (-not $LogFile) { $LogFile = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs\IntuneAppWatch-Install.log' }

function Write-Log { param([string]$Text) $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Text"; Write-Output $line; try { [IO.File]::AppendAllText($LogFile, "$line`r`n") } catch { Write-Verbose $_.Exception.Message } }

try {
    Write-Log "Uninstall Intune App Log Analyzer+AI from $Root"
    Set-Location -LiteralPath $env:windir
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        for ($i = 0; $i -lt 20 -and (Get-ScheduledTask -TaskName $TaskName).State -eq 'Running'; $i++) { Start-Sleep -Milliseconds 500 }
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Write-Log 'Background recorder removed.'
    }
    # One-time tasks of a test run as SYSTEM that was cut off, and their copies of a package folder.
    Get-ScheduledTask -TaskName 'IntuneAppWatch-Run-*' -ErrorAction SilentlyContinue | ForEach-Object { Stop-ScheduledTask -InputObject $_ -ErrorAction SilentlyContinue; Unregister-ScheduledTask -InputObject $_ -Confirm:$false -ErrorAction SilentlyContinue }
    # Only the files that the package brought. Nothing else in the folder is touched.
    $items = @('app', 'docs', '_new', '_old', 'Run', 'Recorder', 'README.md', 'LICENSE', 'Setup-IntuneAppWatch.cmd', 'Start-IntuneAppWatch.cmd', 'Start-IntuneAppWatch-NoAdmin.cmd', 'Start-IntuneAppWatch-Console.cmd', 'Uninstall-IntuneAppWatch.ps1')
    if ($RemoveData) { $items += 'Database', 'Reports', 'Changes', 'Logs', 'Downloaded logs' }
    foreach ($i in $items) { $p = Join-Path $Root $i; if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force } }
    if (Test-Path -LiteralPath $Root) {
        $rest = @(Get-ChildItem -LiteralPath $Root -Force | ForEach-Object { $_.Name })
        if ($rest.Count) { Write-Log "Test results are kept: $($rest -join ', ')" } else { Remove-Item -LiteralPath $Root -Force }
    }
    foreach ($n in 'Intune App Log Analyzer+AI', 'Intune App Log Analyzer+AI (administrator)') { $p = Join-Path $StartMenu "$n.lnk"; if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force } }
    if ((Test-Path -LiteralPath $StartMenu) -and -not @(Get-ChildItem -LiteralPath $StartMenu -Force).Count) { Remove-Item -LiteralPath $StartMenu -Force }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$Hive, [Microsoft.Win32.RegistryView]::Registry64)
    try { $base.DeleteSubKeyTree($Key, $false) } finally { $base.Close() }
    Write-Log 'Uninstallation finished. Exit code 0.'
    exit 0
}
catch {
    Write-Log "FAILED: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber)). Exit code 1."
    exit 1
}
