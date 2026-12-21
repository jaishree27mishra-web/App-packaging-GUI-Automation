# Bundle.ps1 - "Download logs": one folder on the desktop with every log and all information about one app.

function Get-DesktopFolder {
    # The desktop of the user who sits at the computer. With another administrator account this is not the desktop of the tool.
    $own = [Environment]::GetFolderPath('Desktop')
    if (Test-Admin) {
        try {
            $shell = Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$((Get-Process -Id $PID).SessionId)" -ErrorAction Stop | Select-Object -First 1
            $sid = if ($shell) { (Invoke-CimMethod -InputObject $shell -MethodName GetOwnerSid -ErrorAction Stop).Sid }
            if ($sid -and $sid -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) {
                # The desktop of another user is that user's folder: they could swap the new folder for a link while the tool writes there as administrator.
                # So the files go to a folder under Program Files that only administrators can change. Besides them, only the users it was made for can read it.
                $d = Join-Path $env:ProgramFiles 'IntuneAppWatch\Downloaded logs'
                if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force -ErrorAction Stop) }
                $acl = Get-Acl -LiteralPath $d
                if (-not $acl.AreAccessRulesProtected) { $acl = New-Object Security.AccessControl.DirectorySecurity; $acl.SetAccessRuleProtection($true, $false); foreach ($s in 'S-1-5-18', 'S-1-5-32-544') { $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $s), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')) } }
                $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier $sid), 'ReadAndExecute', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
                Set-Acl -LiteralPath $d -AclObject $acl
                return $d
            }
        } catch { Write-Verbose 'The signed-in user is not known.' }
    }
    return $own
}

function New-LogFolder {
    # Creates the empty folder. Without access to the desktop it goes next to the reports.
    param([string]$Name, [string]$Base, [string]$Kind = 'logs')
    $safe = Get-SafeName $Name; if (-not $safe) { $safe = 'App' }; $safe = $safe.Substring(0, [math]::Min(60, $safe.Length)).TrimEnd('_', '.')
    foreach ($b in $(if ($Base) { $Base } else { Get-DesktopFolder }), (Get-WritableFolder 'Reports')) {
        if (-not $b) { continue }
        $dir = Join-Path $b "$safe`_$Kind`_$((Get-Date).ToString('yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture))"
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
    $Rows | ForEach-Object { $o = [ordered]@{}; foreach ($p in $_.PSObject.Properties) { $x = if ($p.Value -is [string]) { Protect-CsvCell $p.Value } else { "$($p.Value)" }; $o[$p.Name] = $x }; [pscustomobject]$o } | Export-Csv -LiteralPath $Path -UseCulture -NoTypeInformation -Encoding UTF8
}

#region collected package (Intune "Collect diagnostics" ZIP or a folder of Download logs)

function Get-ZipRoot { Join-Path $env:TEMP 'IntuneAppWatch\Collected' }

function Get-ZipTarget {
    # Where a file of the ZIP goes, or nothing when the tool does not read it. CCM logs and traces are often more than 500 MB.
    param([string]$Name)
    $n = $Name -replace '/', '\'; $leaf = Split-Path $n -Leaf
    # The Intune folder of a diagnostics ZIP has a long name. A short one keeps the paths below 260 characters for Windows PowerShell 5.1.
    if ($n -match '(?i)^(?:.*\\)?[^\\]*IntuneManagementExtension_Logs\\(.+)$') { return "Intune logs\$($Matches[1])" }
    if ($n -match 'IntuneManagementExtension_Logs\\' -or $n -match '(^|\\)(Intune logs|Installer logs|Configuration Manager logs|Event logs)\\') { return $n }
    if ($leaf -match '\.(evtx|reg)$' -or $leaf -in 'Installed programs.csv', 'Information.txt') { return $n }
    if ($n -match 'ccm_logs' -and $leaf -match '^(AppEnforce|AppDiscovery|AppIntentEval)') { return "Configuration Manager logs\$leaf" }
    return ''
}

function Expand-LogZip {
    # Unpacks only the files that the analysis reads. The file times stay, because the tool matches logs by time.
    param([string]$Zip, [string]$Dest, [scriptblock]$Report)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $root = [IO.Path]::GetFullPath($Dest).TrimEnd('\') + '\'; $z = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        $todo = @(foreach ($e in $z.Entries) { if (-not $e.Name) { continue }; $t = Get-ZipTarget $e.FullName; if ($t) { [pscustomobject]@{ Entry = $e; Target = $t } } })
        $n = 0; $skip = 0
        foreach ($x in $todo) {
            $n++; try { $f = [IO.Path]::GetFullPath((Join-Path $root $x.Target)) } catch { $skip++; continue }
            # A name like ..\x would land outside the folder: such a file is skipped.
            # One file that cannot be unpacked (for example a path over 260 characters) does not stop the others.
            try { if ($f.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { [void][IO.Directory]::CreateDirectory((Split-Path $f)); [IO.Compression.ZipFileExtensions]::ExtractToFile($x.Entry, $f, $true) } }
            catch { $skip++; Write-Verbose "Not unpacked: $($x.Target): $($_.Exception.Message)" }
            if ($Report -and ($n % 10 -eq 0 -or $n -eq $todo.Count)) { & $Report "Unpacking the ZIP: $n of $($todo.Count) files (the other $($z.Entries.Count - $todo.Count) are not needed)" }
        }
        if ($skip -and $Report) { & $Report "$skip files of the ZIP could not be unpacked, because their path is too long. Unpack the ZIP to a short folder, such as C:\Logs, if a log is missing." }
        [IO.File]::WriteAllText((Join-Path $root '.unpacked'), "$n of $($z.Entries.Count)")
    } finally { $z.Dispose() }
}

function Test-CopiedLogFolder {
    param([string]$Path)
    [bool]($Path -and (Test-Path -LiteralPath $Path -PathType Container) -and @(Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(AppWorkload|IntuneManagementExtension)(-\d{8}-\d{6})?\.log$' }).Count)
}

function Resolve-LogPath {
    # A ZIP is unpacked to the TEMP folder of the tool (the ZIP itself is never changed). Returns the folder with the Intune logs.
    param([string]$Path, [scriptblock]$Report)
    if (-not $Path) { return $Path }
    $long = 'The path of the logs is longer than 260 characters. Windows PowerShell 5.1 cannot read it. Copy the logs to a short folder, such as C:\Logs, or start the tool in PowerShell 7.'
    if ($PSVersionTable.PSVersion.Major -lt 6 -and $Path -notlike '\\?\*' -and $Path.Length -ge 248) { throw $long }
    try { if (-not (Test-Path -LiteralPath $Path)) { return $Path }; $item = Get-Item -LiteralPath $Path -ErrorAction Stop }
    catch [IO.PathTooLongException] { throw $long }
    if (-not $item.PSIsContainer -and $item.Extension -ieq '.zip') {
        # Size and time name the ZIP. A hash of the whole file takes long for a large ZIP.
        $dest = Join-Path (Get-ZipRoot) ('{0}-{1:x}-{2:x}' -f ($item.BaseName -replace '[^\w\-]', '_'), $item.Length, $item.LastWriteTimeUtc.Ticks)
        if (-not (Test-Path -LiteralPath (Join-Path $dest '.unpacked'))) { Expand-LogZip $item.FullName $dest $Report }
        $Path = $dest
    } elseif (-not $item.PSIsContainer) { $Path = $item.DirectoryName }
    if (Test-Path -LiteralPath (Join-Path $Path 'Intune logs\AppWorkload.log')) { return (Join-Path $Path 'Intune logs') }
    $hit = Get-ChildItem -LiteralPath $Path -Recurse -File -Depth 6 -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(AppWorkload|IntuneManagementExtension)(-\d{8}-\d{6})?\.log$' } | Sort-Object { $_.Name -notlike 'AppWorkload*' } | Select-Object -First 1
    if ($hit) { return $hit.DirectoryName } else { return $Path }
}

function Get-CollectedRoot {
    # The top folder of a collected package: the unpacked ZIP, or the folder of Download logs with Information.txt.
    param([string]$Path)
    $z = Get-ZipRoot
    if ($Path.StartsWith($z, [StringComparison]::OrdinalIgnoreCase)) { return (Join-Path $z (($Path.Substring($z.Length).TrimStart('\') -split '\\')[0])) }
    $up = Split-Path $Path -Parent; if ($up -and (Test-Path -LiteralPath (Join-Path $up 'Information.txt'))) { return $up }
    return $Path
}

function Get-PackageEvent {
    # Events from .evtx files of a collected package, in the time of the attempt. Labelled "from the collected package".
    param($State, [string]$Root, [datetime]$From, [datetime]$To)
    $keys = @($State.Id, [IO.Path]::GetFileName("$($State.Policy.SetUpFilePath)")) | Where-Object { $_ }; $tokens = Get-NameToken $State.Name
    # Windows filters time and level in the file. Reading all events and filtering them here took about a minute for a diagnostics ZIP.
    $sel = '(Level=1 or Level=2 or Level=3 or ' + ((8004, 8007, 8029, 8022, 8025, 3077, 3033, 8003, 8006, 8028, 8021, 3076 | ForEach-Object { "EventID=$_" }) -join ' or ') + ')'
    $tc = @(if ($From -gt [datetime]::MinValue) { "@SystemTime>='$($From.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ'))'" }; if ($To -lt [datetime]::MaxValue) { "@SystemTime<='$($To.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ'))'" })
    $xp = "*[System[$sel$(if ($tc.Count) { " and TimeCreated[$($tc -join ' and ')]" })]]"
    foreach ($f in @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter '*.evtx' -Depth 6 -ErrorAction SilentlyContinue | Select-Object -First 60)) {
        $ev = try { @(Get-WinEvent -Path $f.FullName -FilterXPath $xp -MaxEvents 3000 -ErrorAction Stop | Where-Object { $_.TimeCreated -ge $From -and $_.TimeCreated -le $To }) } catch { @() }
        foreach ($e in $ev) {
            $msg = "$($e.Message)" -replace '\s+', ' '; $block = $e.Id -in 8004, 8007, 8029, 8022, 8025, 3077, 3033; $audit = $e.Id -in 8003, 8006, 8028, 8021, 3076
            if (-not $block -and -not $audit -and [int]$e.Level -notin 1, 2, 3) { continue }
            $rel = [bool]($keys | Where-Object { $msg.IndexOf($_, [StringComparison]::OrdinalIgnoreCase) -ge 0 }) -or (Get-TokenScore $tokens $msg) -ge 0.5
            if ($block -or $audit) { $rel = Test-OwnBlock $msg $State }
            [pscustomobject]@{ Time = $e.TimeCreated; Log = "$($f.BaseName) (from the collected package)"; Id = $e.Id; Level = "$($e.LevelDisplayName)"; LevelValue = [int]$e.Level; Provider = "$($e.ProviderName)"; Data = @(); Message = $msg; Related = $rel; Block = $block; Audit = $audit }
        }
    }
}

function Get-PackageRegistry {
    # Intune status of the app from .reg exports of a collected package.
    param([string]$AppId, [string]$Root)
    foreach ($f in @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter '*.reg' -Depth 6 -ErrorAction SilentlyContinue | Select-Object -First 40)) {
        $t = try { [IO.File]::ReadAllText($f.FullName) } catch { '' }; if ($t.IndexOf($AppId, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        foreach ($m in [regex]::Matches($t, '(?im)^\[[^\]]*Win32Apps\\([0-9a-f-]{36})\\(' + [regex]::Escape($AppId) + '[^\\\]]*)\\(Compliance|Enforcement)StateMessage\]\s*\r?\n"\w+"="(.*)"\s*$')) {
            $j = ConvertFrom-JsonList ($m.Groups[4].Value -replace '\\"', '"' -replace '\\\\', '\') | Select-Object -First 1; if (-not $j) { continue }
            [pscustomobject]@{ Scope = "$(if ($m.Groups[1].Value -match '^[0-]+$') { 'Device' } else { "User $($m.Groups[1].Value)" }) (from the collected package)"; Key = $m.Groups[2].Value
                Compliance = $(if ($m.Groups[3].Value -eq 'Compliance') { switch ([int]$j.ComplianceState) { 1 { 'Installed' } 2 { 'Not installed' } 4 { 'Error' } default { "$($j.ComplianceState)" } } }); Enforcement = $(if ($null -ne $j.EnforcementState) { $script:EnforcementStates[[int]$j.EnforcementState] }); ErrorCode = $j.ErrorCode; Applicability = $null; LastStart = $null }
        }
    }
}

function Get-PackageProgram {
    # "Installed programs.csv" of a Download logs folder, filtered by the name of the app.
    param([string]$Name, [string]$Root)
    $f = Get-ChildItem -LiteralPath $Root -Recurse -File -Filter 'Installed programs.csv' -Depth 3 -ErrorAction SilentlyContinue | Select-Object -First 1; if (-not $f) { return }
    $tokens = Get-NameToken $Name
    # The list was written with the list separator of the source device, which can differ from this one.
    $head = (Get-Content -LiteralPath $f.FullName -TotalCount 1); $sep = if ($head -match ';' -and $head -notmatch ',') { ';' } elseif ($head -match "`t") { "`t" } else { ',' }
    @(Import-Csv -LiteralPath $f.FullName -Delimiter $sep | Where-Object { $_.Name -and (Get-TokenScore $tokens $_.Name) -ge 0.5 } | Select-Object -First 8 | ForEach-Object { $_ | Add-Member -NotePropertyName Source -NotePropertyValue 'from the collected package' -PassThru })
}

#endregion

function Get-SourceInfo {
    # Which device copied logs come from: Information.txt of "Download logs" names the computer and the time zone,
    # the name of an Intune diagnostics ZIP (DiagLogs-<device>-<time>Z) names the computer and the day, else the newest event of an event log names the computer.
    param([string]$Path)
    $o = [pscustomobject]@{ TimeZone = ''; Computer = ''; Collected = $null }
    foreach ($d in @($Path, (Split-Path $Path -Parent)) | Where-Object { $_ }) {
        $f = Join-Path $d 'Information.txt'; if (-not (Test-Path -LiteralPath $f)) { continue }
        $t = [IO.File]::ReadAllText($f)
        if ($t -match '(?m)^Time zone:\s*(.+?)\s*$') { $o.TimeZone = $Matches[1] }; if ($t -match '(?m)^Computer:\s*(.+?)\s*$') { $o.Computer = $Matches[1] }
        if ($t -match '(?m)^Saved:\s*(\d{4}-\d\d-\d\d)') { $o.Collected = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
        break
    }
    if (-not $o.Computer -and $Path -match '(?i)(?:^|\\)DiagLogs-([^\\]+)-(\d{8})T\d{6}Z') {
        $o.Computer = $Matches[1]; $day = [datetime]::MinValue
        if ([datetime]::TryParseExact($Matches[2], 'yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$day)) { $o.Collected = $day }
    }
    if (-not $o.Computer) {
        foreach ($f in @(Get-ChildItem -LiteralPath (Get-CollectedRoot $Path) -Recurse -File -Filter '*.evtx' -Depth 3 -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 3)) {
            try { $o.Computer = "$((Get-WinEvent -Path $f.FullName -MaxEvents 1 -ErrorAction Stop).MachineName)".Split('.')[0] } catch { continue }
            if ($o.Computer) { break }
        }
    }
    return $o
}

function Get-DeviceLabel {
    # Name of the device that the logs on the screen come from. $Live is true for the logs of this computer.
    param([bool]$Live = (-not $script:SourceInfo))
    if ($Live) { return $env:COMPUTERNAME }
    if ($script:SourceInfo -and $script:SourceInfo.Computer) { return $script:SourceInfo.Computer }
    return 'unknown device'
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
            if ($Analysis -and $Analysis.Events.Count) { Export-TextList ($Analysis.Events | ForEach-Object { [pscustomobject][ordered]@{ Time = $_.Time.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture); AboutThisApp = $(if ($_.Related) { 'yes' } else { '' }); Log = $_.Log; Id = $_.Id; Level = $_.Level; Message = $_.Message } }) (Join-Path $dir 'Event logs\Events around the installation.csv') }
        } catch { & $add "Event logs: $($_.Exception.GetBaseException().Message)" }
        try { Export-TextList (Get-UninstallEntry | Where-Object { $_.Name } | Sort-Object Name) (Join-Path $dir 'Installed programs.csv') } catch { & $add "Installed programs: $($_.Exception.GetBaseException().Message)" }
        if (-not $cm -and -not (Test-Admin)) { & $add 'Intune status of the app in the registry' }
    }
    # The error log of the tool itself. Secrets and names are masked in it already.
    $tl = Get-ToolLogFile; if ($tl -and (Test-Path -LiteralPath $tl)) { try { Copy-Item -LiteralPath $tl -Destination (Join-Path $dir 'Tool errors.log') -ErrorAction Stop } catch { & $add 'Error log of the tool' } }
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $ime = Get-UninstallEntry | Where-Object { $_.Name -eq 'Microsoft Intune Management Extension' } | Select-Object -First 1
    $v = if ($Analysis) { $Analysis.Verdict }
    $info = @("$script:ToolName $script:ToolVersion", '', "App:            $Name"
        "Installed by:   $(if ($Analysis) { Get-AppSource $Analysis.State.Policy } else { 'Intune (MSI line-of-business app)' })"
        if ($v) { "Result:         $($v.Status) - $($v.Headline)"; if ($v.Code) { "Code:           $($v.Code.Display)" }; "App ID:         $($Analysis.State.Id)" }
        "Saved:          $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture))"
        if ($Session.Live) { "Time zone:      $((Get-TimeZone).Id), UTC$((Get-Date).ToString('zzz'))"; "Computer:       $env:COMPUTERNAME"; "Windows:        $($os.DisplayVersion), build $($os.CurrentBuild).$($os.UBR)"; "Intune agent:   $(if ($ime) { $ime.Version } else { 'not found' })"; "Administrator:  $(if (Test-Admin) { 'yes' } else { 'no' })"; "Logs of:        the last $days days" }
        else { if ((Get-DeviceLabel $false) -ne 'unknown device') { "Computer:       $(Get-DeviceLabel $false)" }; "Logs from:      $($Session.Path)" }
        if ($Text) { ''; $Text }
        if ($Analysis) { ''; 'What was checked:'; foreach ($x in (Get-CheckedList $Analysis $Analysis.Changes)) { "- $($x.Area): $($x.Text)$(if ($x.Detail) { " ($($x.Detail))" })" } }
        if ($miss.Count) { ''; "Not included$(if ($Session.Live -and -not (Test-Admin)) { ' (start the tool as administrator to get everything)' }):"; $miss | ForEach-Object { "- $_" } }
        ''; 'These files contain names of computers, users and apps, and install commands. Read them before you give them to others.')
    [IO.File]::WriteAllText((Join-Path $dir 'Information.txt'), (($info -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding $true))
    return [pscustomobject]@{ Path = $dir; Missing = $miss.ToArray() }
}

