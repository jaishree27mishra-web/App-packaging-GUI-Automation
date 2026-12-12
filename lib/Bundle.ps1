# Bundle.ps1 - "Download logs": one folder on the desktop with every log and all information about one app.

function Get-DesktopFolder {
    # The desktop of the user who sits at the computer. With another administrator account this is not the desktop of the tool.
    $own = [Environment]::GetFolderPath('Desktop')
    if (Test-Admin) {
        try {
            $shell = Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$((Get-Process -Id $PID).SessionId)" -ErrorAction Stop | Select-Object -First 1
            $sid = if ($shell) { (Invoke-CimMethod -InputObject $shell -MethodName GetOwnerSid -ErrorAction Stop).Sid }
            if ($sid -and $sid -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) {
                $d = (Get-ItemProperty "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders" -ErrorAction Stop).Desktop
                if ($d -and (Test-Path -LiteralPath $d)) { return $d }
            }
        } catch { Write-Verbose 'The signed-in user is not known.' }
    }
    return $own
}

function New-LogFolder {
    # Creates the empty folder. Without access to the desktop it goes next to the reports.
    param([string]$Name, [string]$Base)
    $safe = Get-SafeName $Name; if (-not $safe) { $safe = 'App' }; $safe = $safe.Substring(0, [math]::Min(60, $safe.Length)).TrimEnd('_', '.')
    foreach ($b in $(if ($Base) { $Base } else { Get-DesktopFolder }), (Get-WritableFolder 'Reports')) {
        if (-not $b) { continue }
        $dir = Join-Path $b "$safe`_logs_$((Get-Date).ToString('yyyyMMdd-HHmmss'))"
        try { return [IO.Directory]::CreateDirectory($dir).FullName } catch { Write-Verbose "No write access: $b" }
    }
    throw 'The folder cannot be created on the desktop.'
}

function Copy-LogFile {
    # Copies a log, also when Intune is writing to it. Returns a text when this did not work.
    param([string]$Path, [string]$Folder)
    $in = $null; $out = $null
    try {
        $in = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete')
        if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder -Force -ErrorAction Stop) }
        $name = [IO.Path]::GetFileNameWithoutExtension($Path); $ext = [IO.Path]::GetExtension($Path)
        # Windows Explorer cannot open paths with more than 259 characters.
        $room = [math]::Max(12, 250 - $Folder.Length - $ext.Length); if ($name.Length -gt $room) { $name = $name.Substring(0, $room) }
        $to = Join-Path $Folder "$name$ext"; $n = 1; while (Test-Path -LiteralPath $to) { $n++; $to = Join-Path $Folder "$name ($n)$ext" }
        $out = [IO.File]::Create($to); $in.CopyTo($out); $out.Dispose(); $out = $null
        [IO.File]::SetLastWriteTime($to, [IO.File]::GetLastWriteTime($Path))
    } catch { return "$([IO.Path]::GetFileName($Path)): $($_.Exception.GetBaseException().Message)" }
    finally { if ($in) { $in.Dispose() }; if ($out) { $out.Dispose() } }
}

function Export-EventFile {
    # The event logs of the last days as .evtx files for the Event Viewer. Returns what could not be read.
    param([string]$Folder, [int]$Days)
    [void](New-Item -ItemType Directory -Path $Folder -Force)
    $query = "*[System[TimeCreated[timediff(@SystemTime) <= $([long]$Days * 86400000)]]]"; $session = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession
    foreach ($log in ($script:EventSources | ForEach-Object { $_.Log } | Select-Object -Unique)) {
        $name = ($log -replace '^Microsoft-Windows-', '' -replace '-Enterprise-Diagnostics-Provider', '') -replace '[^\w\-]+', ' '
        try { $session.ExportLog($log, [Diagnostics.Eventing.Reader.PathType]::LogName, $query, (Join-Path $Folder "$name.evtx")) }
        catch { if ($_.Exception.GetBaseException() -isnot [Diagnostics.Eventing.Reader.EventLogNotFoundException]) { "Event log $log" } }
    }
}

function Export-TextList {
    # A list for Excel. Text that Excel would run as a formula gets a leading apostrophe.
    param($Rows, [string]$Path)
    $Rows | ForEach-Object { $o = [ordered]@{}; foreach ($p in $_.PSObject.Properties) { $x = "$($p.Value)"; if ($p.Value -is [string] -and $x -match '^[=+\-@]') { $x = "'$x" }; $o[$p.Name] = $x }; [pscustomobject]$o } | Export-Csv -LiteralPath $Path -UseCulture -NoTypeInformation -Encoding UTF8
}

function Save-LogFolder {
    # Win32 app: with the analysis. MSI line-of-business app: with the text of the result and its installer logs. Returns the path and what is missing.
    param($Session, [string]$Name, $Analysis, [string]$Text, [string[]]$InstallerLog, [string]$Base)
    $dir = New-LogFolder $Name $Base; $miss = New-Object Collections.Generic.List[string]; $add = { param($x) foreach ($i in @($x)) { if ($i) { $miss.Add("$i") } } }
    $days = if ($LookbackDays) { $LookbackDays } else { 7 }; $InstallerLog = @($InstallerLog)
    if ($Analysis) {
        try {
            if ($Analysis.Changes) { $Analysis.ChangeLink = Split-Path (Save-ChangeReport $Analysis.Changes $dir) -Leaf }
            [void](New-HtmlReport $Analysis (Join-Path $dir 'Report.html'))
        } catch { & $add "Report: $($_.Exception.GetBaseException().Message)" }
        # The tab "Logs & solution" and the package check as plain text.
        try {
            $txt = (Get-SolutionText (Get-Solution $Analysis))
            if ($Analysis.PSObject.Properties['Check'] -and $Analysis.Check) { $txt += "`r`n`r`n" + (Get-CheckText $Analysis.Check) }
            [IO.File]::WriteAllText((Join-Path $dir 'Logs and solution.txt'), $txt + "`r`n", (New-Object Text.UTF8Encoding $true))
        } catch { & $add "Logs and solution: $($_.Exception.GetBaseException().Message)" }
        $InstallerLog += @($Analysis.PackageLogs | ForEach-Object { $_.File }) + @(Get-PackageLog $Analysis.State $Session.Path $(if ($Session.Live) { $PackageLogPath } else { @() }) $null $null | ForEach-Object { $_.File })
    }
    $cm = $Analysis -and $Analysis.State.Policy.Source
    if ($cm) { try { & $add (Export-CmLog $Session $Analysis.State (Join-Path $dir 'Configuration Manager logs') $days) } catch { & $add "Configuration Manager logs: $($_.Exception.GetBaseException().Message)" } }
    # Intune logs: the current ones and the older parts of the last days.
    foreach ($f in (Get-ChildItem -LiteralPath $Session.Path -File -Filter '*.log' -ErrorAction SilentlyContinue)) {
        $n = $f.BaseName -replace '-\d{8}-\d{6}$', ''; if ($script:ImeLogNames -notcontains $n) { continue }
        if ($Session.Live -and $n -ne $f.BaseName -and $f.LastWriteTime -lt (Get-Date).AddDays(-$days)) { continue }
        & $add (Copy-LogFile $f.FullName (Join-Path $dir 'Intune logs'))
    }
    foreach ($f in ($InstallerLog | Where-Object { $_ } | Select-Object -Unique)) { & $add (Copy-LogFile $f (Join-Path $dir 'Installer logs')) }
    if ($Session.Live) {
        try {
            & $add (Export-EventFile (Join-Path $dir 'Event logs') $days)
            if ($Analysis -and $Analysis.Events.Count) { Export-TextList ($Analysis.Events | ForEach-Object { [pscustomobject][ordered]@{ Time = $_.Time.ToString('yyyy-MM-dd HH:mm:ss'); AboutThisApp = $(if ($_.Related) { 'yes' } else { '' }); Log = $_.Log; Id = $_.Id; Level = $_.Level; Message = $_.Message } }) (Join-Path $dir 'Event logs\Events around the installation.csv') }
        } catch { & $add "Event logs: $($_.Exception.GetBaseException().Message)" }
        try { Export-TextList (Get-UninstallEntry | Where-Object { $_.Name } | Sort-Object Name) (Join-Path $dir 'Installed programs.csv') } catch { & $add "Installed programs: $($_.Exception.GetBaseException().Message)" }
        if (-not $cm -and -not (Test-Admin)) { & $add 'Intune status of the app in the registry' }
    }
    # The error log of the tool itself. Secrets and names are masked in it already.
    $tl = Get-ToolLogFile; if ($tl -and (Test-Path -LiteralPath $tl)) { try { Copy-Item -LiteralPath $tl -Destination (Join-Path $dir 'Tool errors.log') -ErrorAction Stop } catch { & $add 'Error log of the tool' } }
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $ime = Get-UninstallEntry | Where-Object { $_.Name -eq 'Microsoft Intune Management Extension' } | Select-Object -First 1
    $v = if ($Analysis) { $Analysis.Verdict }
    $info = @("Intune App Watch $script:ToolVersion by $script:Author", '', "App:            $Name"
        "Installed by:   $(if ($Analysis) { Get-AppSource $Analysis.State.Policy } else { 'Intune (MSI line-of-business app)' })"
        if ($v) { "Result:         $($v.Status) - $($v.Headline)"; if ($v.Code) { "Code:           $($v.Code.Display)" }; "App ID:         $($Analysis.State.Id)" }
        "Saved:          $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))"
        if ($Session.Live) { "Computer:       $env:COMPUTERNAME"; "Windows:        $($os.DisplayVersion), build $($os.CurrentBuild).$($os.UBR)"; "Intune agent:   $(if ($ime) { $ime.Version } else { 'not found' })"; "Administrator:  $(if (Test-Admin) { 'yes' } else { 'no' })"; "Logs of:        the last $days days" }
        else { "Logs from:      $($Session.Path)" }
        if ($Text) { ''; $Text }
        if ($Analysis) { ''; 'What was checked:'; foreach ($x in (Get-CheckedList $Analysis $Analysis.Changes)) { "- $($x.Area): $($x.Text)$(if ($x.Detail) { " ($($x.Detail))" })" } }
        if ($miss.Count) { ''; "Not included$(if ($Session.Live -and -not (Test-Admin)) { ' (start the tool as administrator to get everything)' }):"; $miss | ForEach-Object { "- $_" } }
        ''; 'These files contain names of computers, users and apps, and install commands. Read them before you give them to others.')
    [IO.File]::WriteAllText((Join-Path $dir 'Information.txt'), (($info -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding $true))
    return [pscustomobject]@{ Path = $dir; Missing = $miss.ToArray() }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDJ43ZWWsLPHJx2
# sbWL+Sv7mqzMG+CXnsfTbUYqWoCbdaCCBBEwggQNMIICdaADAgECAgkAzciEtX5Q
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
# MSIEIOi3D9n0BlwGTCG2HKPWh4zIOkb2uyiTDxLy5b2SZQD/MA0GCSqGSIb3DQEB
# AQUABIIBgJGcAqd70btTnE17gepFgj7JH1fIoV28CK016SlPBt/JHWoUKywznW0Z
# 1MAdReHu/mj7Wbt9gVugzEwl49LOvE+yZnjnvFkDTUc469f/z1cgf137eKdT4u7m
# ZU7W6RsjtUAFMkuhTYqoTBZsIP+C2TQSAQXcLbgSqK7l+5z1Msqs71lyWM4/M1Dt
# 5WmHj6EvoLBzc4jL5F+Vx8PJFfxZ3S8az8rYqWi5jev0dEQYzZU67S/kpU+LQr4v
# 8fjVMHIGJS446xX6AnF6fVyuEgMd9tC6x2E7gTKPxQMffXNl+LnF8GQRJ3Jye5vU
# pnpCcru0G2v54hwLhZx46xn8kWj19mjwG9NFJB1gmCOxBDRWFuhC5hBSQi7QHohh
# XbTl5xo0J6ax4K35BsQbtCflBLGb3zQZ2sk0NDcmXFPj8Bv4yoV0LFXoF3ZYomEI
# oMQn0PlN/pUDXzSP/CFJTUUE64Gton0FjExG0jWQvslCn/QFyvLtlYQfugFJ36wM
# PjI4RdVc1Q==
# SIG # End signature block
