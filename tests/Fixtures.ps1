# Fixtures.ps1 - builds made-up Intune logs. No real app, device or user is used.
$script:AppA = '11111111-aaaa-4aaa-8aaa-111111111111'
$script:AppB = '22222222-bbbb-4bbb-8bbb-222222222222'
$script:Codes = '[{"ReturnCode":0,"Type":1},{"ReturnCode":1707,"Type":1},{"ReturnCode":3010,"Type":2},{"ReturnCode":1641,"Type":3},{"ReturnCode":1618,"Type":4}]'

function New-FakePolicy {
    param([string]$Id = $script:AppA, [string]$Name = 'Contoso Reader 1.0', [int]$Intent = 3, [string]$Detection, [string]$Setup = 'ContosoReader.msi')
    if (-not $Detection) { $Detection = ConvertTo-Json -Compress -InputObject @(@{ DetectionType = 2; DetectionText = (ConvertTo-Json -Compress -InputObject @{ Path = '%ProgramFiles%\ContosoDoesNotExist'; FileOrFolderName = 'reader.exe'; Check32BitOn64System = $false; DetectionType = 1; Operator = 0; DetectionValue = $null }) }) }
    [ordered]@{ Id = $Id; Name = $Name; Version = 1; Intent = $Intent; DetectionRule = $Detection; InstallCommandLine = "msiexec /i `"$Setup`" /qn"; UninstallCommandLine = 'msiexec /x {0} /qn'; SetUpFilePath = $Setup
        InstallEx = '{"RunAs":1,"RequiresLogon":true,"MaxRetries":3,"RetryIntervalInMinutes":5,"MaxRunTimeInMinutes":60,"DeviceRestartBehavior":2}'; ReturnCodes = $script:Codes; FlatDependencies = $null }
}

function New-FakeLog {
    # $Steps: strings. "+30" moves the clock by 30 seconds. {A} is the app ID, {B} the ID of another app.
    param([string]$Folder, [string[]]$Steps, [object[]]$Policies = @((New-FakePolicy), (New-FakePolicy -Id $script:AppB -Name 'Fabrikam Tool 2.0')), [datetime]$Start = '2026-12-10 10:00:00', [string]$File = 'AppWorkload.log', [switch]$NoPolicy)
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder) }
    $now = $Start; $sb = New-Object Text.StringBuilder
    $all = @(); if (-not $NoPolicy) { $all += 'Get policies = ' + (ConvertTo-Json -InputObject @($Policies) -Depth 6 -Compress) }; $all += $Steps
    foreach ($s in $all) {
        if ($s -match '^\+(\d+)$') { $now = $now.AddSeconds([int]$Matches[1]); continue }
        $now = $now.AddSeconds(1); $type = 1; if ($s -like '!*') { $type = 3; $s = $s.Substring(1) }
        $msg = $s.Replace('{A}', $script:AppA).Replace('{B}', $script:AppB)
        $c = [Globalization.CultureInfo]::InvariantCulture
        [void]$sb.Append("<![LOG[$msg]LOG]!><time=`"$($now.ToString('HH:mm:ss.fffffff', $c))`" date=`"$($now.ToString('M-d-yyyy', $c))`" component=`"AppWorkload`" context=`"`" type=`"$type`" thread=`"12`" file=`"`">`r`n")
    }
    [IO.File]::AppendAllText((Join-Path $Folder $File), $sb.ToString(), (New-Object Text.UTF8Encoding $false))
    return $now
}

$script:Begin = @(
    '[Win32App][V3Processor] Processing subgraph with app ids: {A}'
    '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Success and detection state: NotDetected.'
    '[Win32App][ApplicabilityActionHandler] Applicability check for policy with id: {A} resulted in action status: Success and applicability state: Applicable.'
)
$script:Run = @('[Win32App][GRSManager] Reset GRS value for app: {A} and user: 00000000-0000-0000-0000-000000000000.', '+20', '[Win32App] ===Step=== Execute retry 0', '[Win32App] Installer process timeout milliseconds: 3600000.', '+60')
$script:NotFound = '[Win32App] Exitcode is defined as success but it actually failed according to detection result'
$script:Found = '[Win32App][DetectionActionHandler] Detection for policy with id: {A} resulted in action status: Success and detection state: Detected.'
$script:Failed = '[Win32App][ExecutionActionHandler] Handler completed with action status: Failed.'
# Download with Delivery Optimization, wording of a real IntuneManagementExtension.log. The app ID is only in the file ID.
$script:Job = '33333333-cccc-4ccc-8ccc-333333333333'
$script:DoStart = @("DO Job Id = $Job ", "Add File to the Job, File Id: 501FCB7D-A970-4E34-A753-4B48FE5D8BEF_x-intunewin-bin_{A}_1", "Starting job $Job...", "...job $Job started", 'Waiting 1800000 ms for 1 jobs to complete')
$script:DoEnd = @("JobTransferred callback for job = $Job", "Completing job $Job", 'Notified DO Service the job is complete.', '[Win32App][Win32AppDownloadExecutor] Execution completed with action status: Success, enforcement state: InProgressDownloadCompleted, error code: , and download running in background: False.')

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDPeHL9gUuxyx2v
# UlzJYluSVZ8alhAVgDhXndnIazcGe6CCBBEwggQNMIICdaADAgECAgkA86de/ZMB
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
# MSIEIA/KjtPEmQGRhjgwYuahtSLiQDk2g68BKlW7CkFdMOBlMA0GCSqGSIb3DQEB
# AQUABIIBgDnveCqJKyKHVaos5/8yW4OXw5MSMxa/f+BomTszkqs/E4Qlbda5aMRM
# i7eAOklC2yzrbE3sPVsSGxxrVmnbix6NelENJLbtY3FonGY0GaQiJfhYZ4MH8qFV
# 6SwpiPamQodSyGYPlPZRqn3q+fQIyRjcS8xNtyfNAP66FRU8wwJv3CuTyB1QyCpm
# LJOOGAlE2LimGGsGF2EmnOSHMG/PuH68PUAV2f2vho+jfsjsznAQrvKE8rKeS9kD
# OgZ9yAxaKzu6T+Kzf8Ukql6JHh1lZLcxBGb64UlSjK6MbxiA3/fwCoTRBldWqtju
# L4u/vgONJ7fGQ4H2iTqrNafC9E/h3DbKnd3jkbjUJkwn2ETjHRPO7saH/MbkkvLQ
# 58IAV4UCv3PNJHavZC72Z8AOW6dMrRVUu53U9mqKvueOCjF52stR/cyQqej+7mKG
# 6Qi7jDPs5IVq4ioffHOq8yYi5EayNky9JzZ5Ku3EEUh2zvLZm6/mY9XHbG/Pkxn+
# aGXqKP18Pg==
# SIG # End signature block
