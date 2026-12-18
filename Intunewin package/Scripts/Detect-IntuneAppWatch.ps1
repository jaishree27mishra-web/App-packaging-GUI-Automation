# Detection script for Intune: is Intune App Log Analyzer+AI 2.2.0 or newer installed?
# Exit code 0 and a line of text = installed. Exit code 1 = not installed.
$want = [version]'2.2.0'
$base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
$key = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\IntuneAppWatch')
if (-not $key) { exit 1 }
$have = "$($key.GetValue('DisplayVersion'))" -as [version]
$root = "$($key.GetValue('InstallLocation'))"
if ($have -and $have -ge $want -and $root -and (Test-Path -LiteralPath (Join-Path $root 'app\Watch-IntuneApp.ps1'))) {
    Write-Output "Intune App Log Analyzer+AI $have is installed."
    exit 0
}
exit 1
