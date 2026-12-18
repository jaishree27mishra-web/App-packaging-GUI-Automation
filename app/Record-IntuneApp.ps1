#Requires -Version 5.1
<#
.SYNOPSIS
    The background recorder of Intune App Log Analyzer+AI. Started by the scheduled task of the Intune package, as SYSTEM.
.DESCRIPTION
    Notes what every Intune installation changes, also when no window is open. Engineers then see everything without administrator rights.
    It has no window and changes nothing on the device. It writes only into the folders Changes, Recorder and Logs of the tool.
    The pause group may pause it for a fixed time. The other parameters are only for tests.
.PARAMETER PauseSid
    SID of the group that may pause the recorder. Without it only administrators may.
.PARAMETER NoPause
    Nobody can pause the recorder.
#>
[CmdletBinding()]
param([string]$Logs = (Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'), [string]$Output, [string]$Status, [int]$Seconds = 5, [int]$Rounds = 0, [string]$PauseSid, [switch]$NoPause)

# PowerShell builds a small program in the folder for temporary files. The one of SYSTEM is open for other users, this one is not. So it is set first.
$temp = Join-Path $(if ($Status) { Split-Path $Status } else { Join-Path (Split-Path $PSScriptRoot -Parent) 'Recorder' }) 'Temp'
if (-not (Test-Path -LiteralPath $temp)) { [void](New-Item -ItemType Directory -Path $temp -Force) }
$env:TEMP = $temp; $env:TMP = $temp

# Loads the functions only. The names of the parameters above are different on purpose: the tool sets its own.
. (Join-Path $PSScriptRoot 'Watch-IntuneApp.ps1') -NoWeb -NoDatabase -NoNotice -Ai Off
if (-not $Output) { $Output = Get-SharedChangeFolder }
if (-not $Status) { $Status = Get-BackgroundFile }

try { Start-BackgroundRecorder -LogPath $Logs -Folder $Output -StatusFile $Status -PollSeconds $Seconds -MaxRounds $Rounds -PauseSid $PauseSid -NoPause:$NoPause; exit 0 }
catch { Write-ToolError 'Background recorder' $_; exit 1 }
