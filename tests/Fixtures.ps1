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
# UlzJYluSVZ8alhAVgDhXndnIazcGe6CCBBEwggQNMIICdaADAgECAgkAzciEtX5Q
# eekwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMTE4MTU1MFoXDTMxMTIxMjE4MTU1MFowKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAqkgfRIbOam2IkDj3V8ZdS0dt8fFoJH88
# 30ahNvgMrce0VeqyOnEXdZwo/yoQ27kF7xSeLhazevFXqGPHuFDs7nm4gw7IHwkP
# tZQ/osBE8L6MKOpslqyE51+IZ98PIGQa9tXplS7foy1vrt1k3KBRPneWevpSOElK
# ywHbMxFRKGnmbq9PkozAmDknBxREhuJlIsnBvUlNNZM0ne+ITL9jvgCkFWcygs2F
# edate1QgIS2UICXyYdXmftZC1kB58ceSIEf2YbEMNDOUQcU6y2kDawPZUxJHDjfx
# pUKw/5lIn5GDpOewMtL20BmDtJB1CTqfPUWQGpyg5p9sGIlE/44lQTTbyJZj81wy
# QljqsNLBydtpAjonKSBd3u6yWuJx/kYJLgXiehSWs48wAtNKwZCzX4+ch0Q8XRR9
# 79sxuqa7dYFtxDM8FqLg2Mm9y3a2+blhLTMG6vCRngkl1ncCT9JaVXc7x6j85D8n
# Z3fHDqnpTM+GAhXL0+s+YdKc0jTaxZj1AgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQCiFOtE9+phlaEivnsVfOilFnW8lN5Dgx+50jRCrNW77s4+7qFZ
# XEIYrvKgblkLstHMOttRLT1pTXY4pvPP8XEOwBnX5pQqrxXLD8S4hIVMDCKgq/1W
# 67EUHiRrATyLn8kXq5lzeUYKqN5HIAa/12McxqccNbMY5DpoT0FSOV9bOL1RnXDx
# 9GuGgNzeJAL//uRjVZxUFPoasBMYHNLX8ucaGekiAegKM9CUnfln3KiLz64p3vjG
# 4CKbpjvLtMV9lPebQE42IcVXDcQaKnIoN3S9eiEkHdbqLMRYT16Y3dywF32DkwJP
# tHyoUJ5LfJ6TXVdNZT4wvgttFQ9dhZTewithr8QqLNbjWTjxRB97W+zBJpAzY/Zz
# O6MwfIOCmq1K3WnBg65/sj6zdt614vU0ur/Pom67w5tPFzgYJvEYNxVx91u0jzHH
# HCWfw/nRJaSm9a6VSs70x5O6amih7zQ4nXO5Iojb0M+pfJGrGHfkWG6IDTl9e4P/
# RZNJms3tr5A1bMYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAM3IhLV+UHnpMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIA/KjtPEmQGRhjgwYuahtSLiQDk2g68BKlW7CkFdMOBlMA0GCSqGSIb3DQEB
# AQUABIIBgI9FH+NrjNj24xmhwyZF5k5ftnOYflZdNkMly0J5sXmEv4FkRDp2mQaJ
# +2rTuEUKzNCLJLVpq0scBU0jWpNlTu19mvAFdBeQH4SAaLyTvEB0R2UVe6XdZFLk
# bJnVzzerYbZCjurZtIk2t2V9KyMNni5ilcMMbTlpoMhTX0dZC8FO8nt4mHzFBJRn
# It/465T1vgRxx8nX3ui7X4FZ6K48l57dQi/4KUeiIBPC51QVjm0dU2uuuF3K5VHS
# PXgAIny9DCHiwieb0UrrJoYf6pi7zyNVRDTYKQQk/Xd1XW3GCki156JgKDaCvaHq
# zRYNf+2g1GBJqkjLObLPnBvAYSYIgYCqhlvELaZEfkRXI+X93L9LNufXqDcphmO1
# Mo5jthyRCwmw9l+qYHfDszrIQ9JljNu/P7K501Y+jdtP1bFSKTVHrISl24aU34/R
# HV7tJ5kzjLfxOn+1AQPC3AQMlxiTIyB5QIvOLbA9cHQCrwqF5Z6le5GQlrMjKQSM
# /ctHuGWelg==
# SIG # End signature block
