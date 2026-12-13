# Device.ps1 - read-only checks on the device: registry, event logs, detection rules and installer logs.

$script:ImeLogNames = 'AgentExecutor', 'AppActionProcessor', 'AppWorkload', 'ClientCertCheck', 'ClientHealth', 'DeviceHealthMonitoring', 'HealthScripts', 'IntuneManagementExtension', 'NotificationInfraLogs', 'Sensor', 'SensorFramework', 'SignatureValidation', 'Win32AppInventory'

function Test-Admin { (New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }

function Get-SignedInSid {
    # SID of the user signed in at the console, for per-user detection rules (HKU\<SID>). Read-only.
    try { $who = "$((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName)"; if ($who) { ([Security.Principal.NTAccount]$who).Translate([Security.Principal.SecurityIdentifier]).Value } } catch { $null }
}

function Get-BootTime { try { (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime } catch { $null } }

function Test-UserAdmin {
    # Is the signed-in user a local admin? Read-only. The token of the user knows also the Entra groups (S-1-12-1-...) in Administrators.
    $who = try { "$((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName)" } catch { '' }
    $me = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $who) { return [pscustomobject]@{ Admin = $null; User = ''; How = 'Nobody is signed in at the console.' } }
    if ($me.Name -ieq $who) { $a = [bool]($me.Groups | Where-Object { $_.Value -eq 'S-1-5-32-544' }); return [pscustomobject]@{ Admin = $a; User = $who; How = 'Groups in the sign-in token of the user, Entra groups included.' } }
    try {
        $sid = ([Security.Principal.NTAccount]$who).Translate([Security.Principal.SecurityIdentifier]).Value
        $m = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { "$($_.SID)" })
        if ($m -contains $sid) { return [pscustomobject]@{ Admin = $true; User = $who; How = 'Direct member of the local Administrators group.' } }
        if (@($m | Where-Object { $_ -like 'S-1-12-1-*' }).Count) { return [pscustomobject]@{ Admin = $null; User = $who; How = 'Not a direct member, but Entra groups are in Administrators. Their members cannot be read here.' } }
        return [pscustomobject]@{ Admin = $false; User = $who; How = 'Not a member of the local Administrators group.' }
    } catch { return [pscustomobject]@{ Admin = $null; User = $who; How = "Could not be read: $($_.Exception.Message)" } }
}

function Get-PendingRestart {
    # Read-only: the Windows markers that say a restart is pending.
    $r = [System.Collections.Generic.List[string]]::new()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $r.Add('Component Based Servicing') }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $r.Add('Windows Update') }
    try { if ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Stop).PendingFileRenameOperations) { $r.Add('files to replace at the next start') } } catch { $null = $_ }
    return $r.ToArray()
}

$script:ArchFlags = @(@(1, 'x86'), @(2, 'x64'), @(4, 'ARM'), @(16, 'ARM64'))

function Get-DeviceFacts {
    # Read-only values of this device for the requirement rules.
    $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue; $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $nt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $c = try { [IO.DriveInfo]::new("$($env:SystemDrive)\") } catch { $null }
    [pscustomobject]@{ Arch = $(switch ($arch) { 'AMD64' { 'x64' } 'ARM64' { 'ARM64' } default { 'x86' } }); Build = "10.0.$($nt.CurrentBuild)"
        FreeMB = $(if ($c) { [math]::Floor($c.AvailableFreeSpace / 1MB) }); MemoryMB = $(if ($cs) { [math]::Floor($cs.TotalPhysicalMemory / 1MB) }); Cpus = $(if ($cs) { $cs.NumberOfLogicalProcessors }); SpeedMHz = $(if ($cpu) { $cpu.MaxClockSpeed }) }
}

function Get-RequirementCheck {
    # The requirement rules of the app, decoded, and compared with this device. Facts = $null: copied logs, nothing compared.
    param($Policy, $Facts)
    $out = [System.Collections.Generic.List[object]]::new()
    $row = { param([string]$Rule, $Device, $Ok) $out.Add([pscustomobject]@{ Rule = $Rule; Device = "$Device"; Result = $(if ($null -eq $Facts -or $null -eq $Ok) { 'Not checked' } elseif ($Ok) { 'Met' } else { 'Not met' }) }) }
    $ver = { param($s) $p = @("$s" -split '[^\d]+' | Where-Object { $_ }); while ($p.Count -lt 3) { $p = @('10', '0') + $p }; try { [version]($p[0..([math]::Min(3, $p.Count - 1))] -join '.') } catch { $null } }
    $r = ConvertFrom-JsonList "$($Policy.RequirementRules)" | Select-Object -First 1
    if ($r) {
        foreach ($p in $r.PSObject.Properties) {
            $n = $p.Name; $x = $p.Value; if ($null -eq $x -or "$x" -in '', '0', 'False') { continue }
            switch -Regex ($n) {
                'Architecture' { $names = @($script:ArchFlags | Where-Object { [int]$x -band $_[0] } | ForEach-Object { $_[1] }); & $row "Architecture: $($names -join ', ')" $Facts.Arch $(if ($Facts) { $names -contains $Facts.Arch }) }
                'Build|OSVersion|Windows' { $min = & $ver $x; & $row "Windows $x or newer" $Facts.Build $(if ($Facts -and $min -and $Facts.Build) { (& $ver $Facts.Build) -ge $min }) }
                'DiskSpace' { & $row "Free disk space: $x MB" $(if ($Facts) { "$($Facts.FreeMB) MB" }) $(if ($Facts -and $null -ne $Facts.FreeMB) { $Facts.FreeMB -ge [double]$x }) }
                'Memory' { & $row "Memory: $x MB" $(if ($Facts) { "$($Facts.MemoryMB) MB" }) $(if ($Facts -and $null -ne $Facts.MemoryMB) { $Facts.MemoryMB -ge [double]$x }) }
                'Processors' { & $row "Logical processors: $x" $Facts.Cpus $(if ($Facts -and $null -ne $Facts.Cpus) { $Facts.Cpus -ge [int]$x }) }
                'CpuSpeed' { & $row "CPU speed: $x MHz" $(if ($Facts) { "$($Facts.SpeedMHz) MHz" }) $(if ($Facts -and $null -ne $Facts.SpeedMHz) { $Facts.SpeedMHz -ge [double]$x }) }
            }
        }
    }
    # Additional rules (file, registry, script) are stored like detection rules. Scripts are never run.
    foreach ($e in @(ConvertFrom-JsonList "$($Policy.ExtendedRequirementRules)")) {
        $fake = [pscustomobject]@{ InstallEx = $Policy.InstallEx; DetectionRule = (ConvertTo-Json -Compress -Depth 6 -InputObject @($e)) }
        foreach ($t in @(Test-DetectionRule $fake ($null -ne $Facts))) { & $row "$($t.Type) rule: $($t.Rule)" $t.Actual $(if ($t.Result -in 'Match', 'No match') { $t.Result -eq 'Match' }) }
    }
    return $out.ToArray()
}

function Open-RegKey {
    param([string]$Hive = 'LocalMachine', [string]$Path, [string]$View = 'Registry64')
    try { return [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$Hive, [Microsoft.Win32.RegistryView]$View).OpenSubKey($Path) } catch { return $null }
}

# ---------------------------------------------------------------- registry: IME
function Get-ImeRegistryState {
    # Stored result of the app per user. 00000000-... is the device itself.
    param([string]$AppId, [string]$Hive = 'LocalMachine', [string]$Root = 'SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps')
    $out = [System.Collections.Generic.List[object]]::new()
    $base = Open-RegKey $Hive $Root
    if (-not $base) { return }
    foreach ($user in $base.GetSubKeyNames()) {
        if ($user -notmatch '^[0-9a-fA-F-]{36}$') { continue }
        $uk = $base.OpenSubKey($user); if (-not $uk) { continue }
        $grs = $null
        $gk = $uk.OpenSubKey('GRS')
        if ($gk) { foreach ($h in $gk.GetSubKeyNames()) { $hk = $gk.OpenSubKey($h); $val = $hk.GetValue($AppId); if ($val) { $grs = ConvertTo-LooseDate "$val" } } }
        foreach ($name in $uk.GetSubKeyNames()) {
            if (-not $name.StartsWith($AppId, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $ak = $uk.OpenSubKey($name); $item = [ordered]@{ Scope = $(if ($user -match '^[0-]+$') { 'Device' } else { "User $user" }); Key = $name; Compliance = $null; Enforcement = $null; ErrorCode = $null; Applicability = $null; LastStart = $grs }
            foreach ($part in 'ComplianceStateMessage', 'EnforcementStateMessage') {
                $pk = $ak.OpenSubKey($part); if (-not $pk) { continue }
                $j = ConvertFrom-JsonList "$($pk.GetValue($part))" | Select-Object -First 1; if (-not $j) { continue }
                if ($part -like 'Comp*') {
                    $item.Compliance = switch ([int]$j.ComplianceState) { 1 { 'Installed' } 2 { 'Not installed' } 4 { 'Error' } 5 { 'Unknown' } default { "$($j.ComplianceState)" } }
                    if ($null -ne $j.Applicability) { $item.Applicability = $script:ApplicabilityStates[[int]$j.Applicability] }
                } else { if ($null -ne $j.EnforcementState) { $item.Enforcement = $script:EnforcementStates[[int]$j.EnforcementState] } }
                if ($j.ErrorCode) { $item.ErrorCode = $j.ErrorCode }
            }
            $out.Add([pscustomobject]$item)
        }
    }
    return $out.ToArray()
}

function Get-UninstallEntry {
    # Installed programs of the machine (64 and 32 bit) and of all signed-in users.
    $sub = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $places = @(@('LocalMachine', $sub, 'Registry64', 'Machine 64-bit'), @('LocalMachine', $sub, 'Registry32', 'Machine 32-bit'))
    try { foreach ($sid in [Microsoft.Win32.Registry]::Users.GetSubKeyNames()) { if ($sid -match '^S-1-(5-21|12-1)-[\d-]+$') { $places += , @('Users', "$sid\$sub", 'Registry64', 'User') } } } catch { Write-Verbose 'User hives are not readable.' }
    foreach ($p in $places) {
        $k = Open-RegKey $p[0] $p[1] $p[2]; if (-not $k) { continue }
        foreach ($n in $k.GetSubKeyNames()) {
            $s = $null; try { $s = $k.OpenSubKey($n) } catch { continue }
            if (-not $s) { continue }
            $dn = "$($s.GetValue('DisplayName'))"; if (-not $dn -and $n -notmatch '^\{') { continue }
            [pscustomobject]@{ Key = $n; Name = $dn; Version = "$($s.GetValue('DisplayVersion'))"; Publisher = "$($s.GetValue('Publisher'))"; InstallDate = "$($s.GetValue('InstallDate'))"; Scope = $p[3] }
        }
    }
}

function Get-LobMsi {
    # MSI line-of-business apps are installed by the Windows MDM client, not by the IME.
    $k = Open-RegKey 'LocalMachine' 'SOFTWARE\Microsoft\EnterpriseDesktopAppManagement'; if (-not $k) { return }
    foreach ($sid in $k.GetSubKeyNames()) {
        $mk = $k.OpenSubKey("$sid\MSI"); if (-not $mk) { continue }
        foreach ($pc in $mk.GetSubKeyNames()) {
            $a = $mk.OpenSubKey($pc); $st = [int]$a.GetValue('Status', 0); $u = "$($a.GetValue('CurrentDownloadUrl'))"; $c = $a.GetValue('CreationTime')
            [pscustomobject]@{ ProductCode = $pc; Version = "$($a.GetValue('ProductVersion'))"; Status = $st; StatusText = $script:MsiStatus[$st]; LastError = $a.GetValue('LastError', 0); File = $(if ($u) { ($u -split '\?')[0].TrimEnd('/') -replace '^.*/', '' } else { '' })
                Created = $(if ($c) { try { [datetime]::FromFileTime([int64]$c) } catch { $null } } else { $null }) }
        }
    }
}

# ---------------------------------------------------------------- detection rules
$script:Ops = @{ 0 = 'exists'; 1 = 'equals'; 2 = 'is not equal to'; 4 = 'is greater than'; 5 = 'is greater than or equal to'; 8 = 'is less than'; 9 = 'is less than or equal to' }

function Compare-RuleValue {
    param($Actual, $Expected, [int]$Operator, [string]$Kind)
    $c = $null
    if ($Kind -eq 'version') {
        $va = $null; $ve = $null
        $fix = { param($s) $p = @(("$s" -replace '[^\d\.].*$', '').Trim('.') -split '\.' | Where-Object { $_ -ne '' }); while ($p.Count -lt 4) { $p += '0' }; ($p[0..3] -join '.') }
        if ([version]::TryParse((& $fix $Actual), [ref]$va) -and [version]::TryParse((& $fix $Expected), [ref]$ve)) { $c = $va.CompareTo($ve) }
    }
    elseif ($Kind -eq 'number') { $na = 0.0; $ne = 0.0; if ([double]::TryParse("$Actual", [ref]$na) -and [double]::TryParse("$Expected", [ref]$ne)) { $c = $na.CompareTo($ne) } }
    elseif ($Kind -eq 'date') { $da = [datetime]::MinValue; $de = [datetime]::MinValue; if ([datetime]::TryParse("$Actual", [ref]$da) -and [datetime]::TryParse("$Expected", [ref]$de)) { $c = $da.CompareTo($de) } }
    if ($null -eq $c) { $c = [string]::Compare("$Actual", "$Expected", $true) }
    switch ($Operator) { 1 { $c -eq 0 } 2 { $c -ne 0 } 4 { $c -gt 0 } 5 { $c -ge 0 } 8 { $c -lt 0 } 9 { $c -le 0 } default { $true } }
}

function Expand-RulePath {
    param([string]$Path, [bool]$Use32)
    $p = $Path
    if ($Use32 -and ${env:ProgramFiles(x86)}) { $p = $p -replace '(?i)%ProgramFiles%', ${env:ProgramFiles(x86)}.Replace('$', '$$') }
    elseif ($env:ProgramW6432) { $p = $p -replace '(?i)%ProgramFiles%', $env:ProgramW6432.Replace('$', '$$') }
    [Environment]::ExpandEnvironmentVariables($p)
}

function Test-DetectionRule {
    # Tests file, registry and MSI rules on this device. Scripts are shown but never executed.
    param($Policy, [bool]$Live = $true)
    $ex = ConvertFrom-JsonList "$($Policy.InstallEx)" | Select-Object -First 1
    $asUser = $ex -and [int]$ex.RunAs -eq 0
    foreach ($rule in (ConvertFrom-JsonList "$($Policy.DetectionRule)")) {
        $d = ConvertFrom-JsonList "$($rule.DetectionText)" | Select-Object -First 1; if (-not $d) { continue }
        $o = [pscustomobject]@{ Type = ''; Rule = ''; Actual = ''; Result = 'Not tested'; Hint = ''; Script = $null }
        $userPath = "$($d.Path)" -match '(?i)%(localappdata|appdata|userprofile|temp|tmp)%|^HK(CU|EY_CURRENT_USER)'
        if ($userPath -and -not $asUser) { $o.Hint = 'This app runs as SYSTEM, so this path points to the SYSTEM profile and not to the signed-in user. Use a machine-wide path.' }
        switch ([int]$rule.DetectionType) {
            0 {
                $o.Type = 'Registry'; $use32 = [bool]$d.Check32BitOn64System
                $what = "$($d.Path)$(if ($d.KeyName) { ", value '$($d.KeyName)'" })"
                $kind = switch ([int]$d.DetectionType) { 4 { 'number' } 5 { 'version' } default { 'text' } }
                $o.Rule = switch ([int]$d.DetectionType) { 1 { "$what exists" } 2 { "$what does not exist" } default { "$what $($script:Ops[[int]$d.Operator]) $($d.DetectionValue)" } }
                if (-not $Live) { break }
                $hive = 'LocalMachine'; $sub = "$($d.Path)" -replace '(?i)^(HKEY_LOCAL_MACHINE|HKLM)(:)?\\', ''
                if ($userPath) {
                    # A per-user rule is tested in the hive of the signed-in user, never in the hive of the tool.
                    $sid = if ($asUser) { Get-SignedInSid } else { $null }
                    if (-not $sid) { $o.Result = 'Not tested'; $o.Actual = $(if ($asUser) { 'Per-user registry path, and nobody is signed in' } else { 'Per-user registry path' }); break }
                    $hive = 'Users'; $sub = "$sid\" + ("$($d.Path)" -replace '(?i)^(HKEY_CURRENT_USER|HKCU)(:)?\\', ''); $o.Rule += " (tested in HKU\$sid)"
                }
                $read = { param($view) $k = Open-RegKey $hive $sub $view; if (-not $k) { return [pscustomobject]@{ Key = $false; Has = $false; Val = $null } }
                    if (-not $d.KeyName) { return [pscustomobject]@{ Key = $true; Has = $true; Val = $k.GetValue('') } }
                    $has = @($k.GetValueNames()) -contains $d.KeyName; [pscustomobject]@{ Key = $true; Has = $has; Val = $(if ($has) { $k.GetValue($d.KeyName) } else { $null }) } }
                $mine = & $read $(if ($use32) { 'Registry32' } else { 'Registry64' }); $other = & $read $(if ($use32) { 'Registry64' } else { 'Registry32' })
                $o.Actual = if (-not $mine.Key) { 'Key not found' } elseif (-not $mine.Has) { 'Key found, value not found' } else { "Found: $($mine.Val)" }
                $pass = switch ([int]$d.DetectionType) { 1 { $mine.Has } 2 { -not $mine.Has } default { $mine.Has -and (Compare-RuleValue $mine.Val $d.DetectionValue ([int]$d.Operator) $kind) } }
                $o.Result = if ($pass) { 'Match' } else { 'No match' }
                if (-not $pass -and -not $mine.Has -and $other.Has) { $o.Hint = "The value exists in the $(if ($use32) { '64-bit' } else { '32-bit' }) registry. Change 'Associated with a 32-bit app on 64-bit clients' to $(if ($use32) { 'No' } else { 'Yes' })." }
                elseif (-not $pass -and $mine.Has -and [int]$d.Operator -eq 1 -and $kind -eq 'version') { $o.Hint = 'The rule needs exactly this version. Use "greater than or equal" for apps that update themselves.' }
            }
            1 {
                $o.Type = 'MSI'; $o.Rule = "Product code $($d.ProductCode)$(if ($d.ProductVersion) { ", version $($script:Ops[[int]$d.ProductVersionOperator]) $($d.ProductVersion)" })"
                if (-not $Live) { break }
                $hit = Get-UninstallEntry | Where-Object { $_.Key -eq $d.ProductCode } | Select-Object -First 1
                $pass = [bool]$hit; if ($hit -and $d.ProductVersion) { $pass = Compare-RuleValue $hit.Version $d.ProductVersion ([int]$d.ProductVersionOperator) 'version' }
                $o.Actual = if ($hit) { "Installed: $($hit.Name) $($hit.Version)" } else { 'Product code is not installed' }
                $o.Result = if ($pass) { 'Match' } else { 'No match' }
                if (-not $hit) { $o.Hint = 'The product code changes with most new MSI versions. Compare it with the product code of the MSI in the package.' }
            }
            2 {
                $o.Type = 'File'; $use32 = "$($d.Check32BitOn64System)" -eq 'True'; $raw = (Join-Path "$($d.Path)" "$($d.FileOrFolderName)")
                $dt = [int]$d.DetectionType
                $o.Rule = switch ($dt) { 1 { "$raw exists" } 6 { "$raw does not exist" } default { "$raw $(switch ($dt) { 2 { 'modified date' } 3 { 'created date' } 4 { 'version' } 5 { 'size in MB' } }) $($script:Ops[[int]$d.Operator]) $($d.DetectionValue)" } }
                if (-not $Live) { break }
                if ($userPath) { $o.Actual = 'Per-user path'; break }
                $full = Expand-RulePath $raw $use32; $alt = Expand-RulePath $raw (-not $use32)
                $item = Get-Item -LiteralPath $full -Force -ErrorAction SilentlyContinue; $val = $null; $kind = 'text'
                if ($item) {
                    switch ($dt) { 2 { $val = $item.LastWriteTime; $kind = 'date' } 3 { $val = $item.CreationTime; $kind = 'date' } 5 { $val = [math]::Floor($item.Length / 1MB); $kind = 'number' }
                        4 { $vi = $item.VersionInfo; $val = "$($vi.FileMajorPart).$($vi.FileMinorPart).$($vi.FileBuildPart).$($vi.FilePrivatePart)"; $kind = 'version' } }
                }
                $o.Actual = if (-not $item) { "Not found: $full" } elseif ($null -ne $val) { "Found with: $val" } else { 'Found' }
                $pass = switch ($dt) { 1 { [bool]$item } 6 { -not $item } default { $item -and (Compare-RuleValue $val $d.DetectionValue ([int]$d.Operator) $kind) } }
                $o.Result = if ($pass) { 'Match' } else { 'No match' }
                if (-not $item -and $alt -ne $full -and (Test-Path -LiteralPath $alt)) { $o.Hint = "The file exists here: $alt. Change 'Associated with a 32-bit app on 64-bit clients' to $(if ($use32) { 'No' } else { 'Yes' })." }
                elseif ($item -and -not $pass -and $dt -eq 4 -and [int]$d.Operator -eq 1) { $o.Hint = 'The rule needs exactly this version. Use "greater than or equal" for apps that update themselves.' }
            }
            3 {
                $o.Type = 'Script'; $o.Rule = 'PowerShell script: must end with exit code 0 AND write text to the output'
                try { $o.Script = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("$($d.ScriptBody)")).TrimStart([char]0xFEFF) } catch { $o.Script = $null }
                $o.Actual = 'Not executed by this tool, see the detection lines from the logs'
            }
        }
        $o
    }
}

# ---------------------------------------------------------------- AgentExecutor (detection and requirement scripts)
function Get-StoreId { param($Policy) $j = ConvertFrom-JsonList "$($Policy.InstallerData)" | Select-Object -First 1; if ($j -and "$($j.PackageIdentifier)" -match '^[\w\.\-\+]+$') { "$($j.PackageIdentifier)" } }

function Get-StoreSearch {
    # The last search for a Store package in AgentExecutor.log: how many packages were found, and the result.
    param([string]$LogPath, [string]$PackageId)
    $last = $null
    foreach ($f in (Get-ChildItem -LiteralPath $LogPath -Filter 'AgentExecutor*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)) {
        $text = Read-SharedText $f.FullName; $run = $null
        $i = $text.LastIndexOf("package id: $PackageId.`n", [StringComparison]::OrdinalIgnoreCase); if ($i -lt 0) { $i = $text.LastIndexOf("package id: $PackageId.`r`n", [StringComparison]::OrdinalIgnoreCase) }; if ($i -lt 0) { continue }
        $s = $text.LastIndexOf('AgentExecutor gets invoked', $i, [StringComparison]::Ordinal); if ($s -lt 0) { $s = 0 }
        $part = $text.Substring($s, [math]::Min($text.Length, $i + 300) - $s)
        $run = [pscustomobject]@{ Result = ''; Found = $null; Search = '' }
        if ($part.Substring($i - $s) -match '(?m)^Result: (\w+)') { $run.Result = $Matches[1] }
        if ($part -match 'Found (\d+) app packages') { $run.Found = [int]$Matches[1] }
        if ($part -match 'Search result status: (\w+)') { $run.Search = $Matches[1] }
        $last = $run
    }
    return $last
}

function Get-ScriptRun {
    param([string]$LogPath, [string]$AppId, $Since)
    $files = Get-ChildItem -LiteralPath $LogPath -Filter 'AgentExecutor*.log' -ErrorAction SilentlyContinue | Where-Object { -not $Since -or $_.LastWriteTime -ge $Since } | Sort-Object LastWriteTime
    $last = $null
    foreach ($f in $files) {
        $text = Read-SharedText $f.FullName
        $i = $text.LastIndexOf($AppId, [StringComparison]::OrdinalIgnoreCase); if ($i -lt 0) { continue }
        $s = $text.LastIndexOf('AgentExecutor gets invoked', $i, [StringComparison]::Ordinal); if ($s -lt 0) { $s = $i }
        $e = $text.IndexOf('AgentExecutor gets invoked', $i, [StringComparison]::Ordinal); if ($e -lt 0) { $e = $text.Length }
        $part = $text.Substring($s, $e - $s); $run = [pscustomobject]@{ Time = $null; ExitCode = $null; Output = ''; Error = '' }
        foreach ($m in $script:EntryRx.Matches($part)) {
            $msg = $m.Groups['m'].Value; $run.Time = ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value
            if ($msg -match '(?i)Powershell exit code is (-?\d+)') { $run.ExitCode = [int64]$Matches[1] }
            elseif ($msg -match '(?is)^error from script\s*=\s*(.+)$') { $run.Error = $Matches[1].Trim() }
            elseif ($msg -match '(?is)output\s*=\s*(.*?),\s*error\s*=\s*(.*)$') { $run.Output = $Matches[1].Trim(); if (-not $run.Error) { $run.Error = $Matches[2].Trim() } }
        }
        $last = $run
    }
    return $last
}

# ---------------------------------------------------------------- installer logs
function Get-MsiFinding {
    param([string]$Text)
    $lines = $Text -split "`r?`n"; $out = [pscustomobject]@{ Kind = 'MSI log'; Code = $null; ExitCode = $null; Lines = New-Object System.Collections.Generic.List[string] }
    if ($Text -match 'MainEngineThread is returning (\d+)') { $out.ExitCode = [int]$Matches[1] }
    $at = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '(?i)(return value|R.ckgabewert|valeur renvoy.e) 3\b') { $at = $i; break } }
    if ($at -ge 0) {
        # Look back from the first "Return value 3". Rollback lines come after the error and only undo it.
        for ($i = [math]::Max(0, $at - 40); $i -le $at; $i++) {
            $l = $lines[$i].Trim()
            if ($l -match '(?i)\brollback\b|Executing op: Rollback') { continue }
            if ($l -match '(?i)\bError (\d{4,5})\b|actual error code (-?\d+)|Return value 3|R.ckgabewert 3|Note: 1: (1[3-9]\d\d|2\d\d\d) |exception|access is denied|cannot|could not|failed') {
                if ($l -match '(?i)(?<!actual )\bError (\d{4,5})\b' -and -not $out.Code) { $out.Code = [int]$Matches[1] }
                $out.Lines.Add($l)
            }
        }
        while ($out.Lines.Count -gt 12) { $out.Lines.RemoveAt(0) }
    }
    foreach ($l in $lines) { if ($l -match '(?i)Product: .* -- (Error \d+|.*fail|.*not)' -and $out.Lines.Count -lt 15) { $x = $l.Trim(); if (-not $out.Lines.Contains($x)) { $out.Lines.Add($x) }; if (-not $out.Code -and $l -match '-- Error (\d{4,5})') { $out.Code = [int]$Matches[1] } } }
    # The action that failed, the custom action and its message say more than the error number.
    $act = ''; $ca = ''; $msg = ''
    if ($at -ge 0 -and $lines[$at] -match '(?i)Action ended [\d:]+: (\S+?)\.\s') { $act = $Matches[1] }
    for ($i = [math]::Max(0, $at - 60); $at -ge 0 -and $i -le $at; $i++) {
        if ($lines[$i] -match '(?i)CustomAction (\S+) returned actual error code (-?\d+)') { $ca = "$($Matches[1]) returned $($Matches[2])" }
        if ($lines[$i] -match '(?i)\b(Error \d{4,5}\.\s.{10,})$' -and -not $msg) { $msg = $Matches[1].Trim() }
    }
    $out | Add-Member -NotePropertyName Action -NotePropertyValue $act; $out | Add-Member -NotePropertyName CustomAction -NotePropertyValue $ca
    $out | Add-Member -NotePropertyName Detail -NotePropertyValue ((@($(if ($act) { "Failed action: $act." } else { '' }), $(if ($ca) { "Custom action $ca." } else { '' }), $(if ($msg) { "Message: $($msg.Substring(0, [math]::Min(300, $msg.Length)))" } else { '' })) | Where-Object { $_ }) -join ' ')
    $out | Add-Member -NotePropertyName Installer -NotePropertyValue 'Windows Installer (MSI)'; $out | Add-Member -NotePropertyName Phase -NotePropertyValue $act; $out | Add-Member -NotePropertyName Command -NotePropertyValue ''
    return $out
}

function Get-CmLogFinding {
    param([string]$Text)
    $out = [pscustomobject]@{ Kind = 'Deployment log'; Code = $null; ExitCode = $null; Lines = New-Object System.Collections.Generic.List[string] }
    foreach ($m in $script:EntryRx.Matches($Text)) {
        $msg = $m.Groups['m'].Value
        if ($msg -match '(?i)exit ?code:? \[?(-?\d+)\]?') { $c = [int64]$Matches[1]; $out.ExitCode = $c; if ($c -notin 0, 3010, 1641) { $out.Code = $c; $out.Lines.Add((($msg -split "`n")[0]).Trim()) } }
        elseif ($m.Groups['y'].Value -eq '3') { $out.Lines.Add((($msg -split "`n") | Select-Object -First 3 | ForEach-Object { $_.Trim() }) -join ' ') }
    }
    while ($out.Lines.Count -gt 12) { $out.Lines.RemoveAt(0) }
    return $out
}

function Get-LogFileTree {
    # Log files of a folder and its subfolders up to a depth. Links to other folders are not followed.
    param([string]$Folder, [int]$Depth = 3, [int]$Max = 3000)
    $list = [System.Collections.Generic.List[object]]::new(); $todo = New-Object System.Collections.Generic.Queue[object]; $todo.Enqueue(@($Folder, 0))
    while ($todo.Count -and $list.Count -lt $Max) {
        $x = $todo.Dequeue(); $d = [IO.DirectoryInfo]$x[0]
        try {
            foreach ($f in $d.EnumerateFiles()) { if ($f.Extension -in '.log', '.txt') { $list.Add($f) }; if ($list.Count -ge $Max) { break } }
            if ($x[1] -lt $Depth) { foreach ($s in $d.EnumerateDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $todo.Enqueue(@($s.FullName, $x[1] + 1)) } } }
        } catch { Write-Verbose "Folder not readable: $($d.FullName)" }
    }
    return $list.ToArray()
}
function Get-PackageLog {
    # Installer logs (MSI, PSADT, Inno Setup, WiX Burn, own logs) that belong to this app: same time window, app ID, setup file or name.
    # The installer log folders are searched with their subfolders, because PSAppDeployToolkit and others can write there.
    # TempPath: folders like C:\Windows\Temp, where only the top level is read and only files from the time of the attempt count.
    param($State, [string]$LogPath, [string[]]$ExtraPath, $From, $To, [string[]]$TempPath = @())
    $tokens = Get-NameToken $State.Name; $setup = [IO.Path]::GetFileName("$($State.Policy.SetUpFilePath)")
    $generic = $setup -match '(?i)^(setup|install|deploy-application|invoke-appdeploytoolkit)\.\w+$'
    $files = foreach ($dir in (@($LogPath) + @($ExtraPath) + @($TempPath))) {
        if ($dir -and (Test-Path -LiteralPath $dir)) {
            $deep = if ($dir -eq $LogPath -or $TempPath -contains $dir) { 0 } else { 3 }
            Get-LogFileTree $dir $deep | Where-Object { $script:ImeLogNames -notcontains ($_.BaseName -replace '-\d{8}-\d{6}$', '') -and ($TempPath -notcontains $dir -or ($From -and $_.LastWriteTime -ge $From.AddMinutes(-2))) }
        }
    }
    $seen = @{}
    foreach ($f in ($files | Sort-Object LastWriteTime -Descending)) {
        if ($seen[$f.FullName]) { continue }; $seen[$f.FullName] = $true
        $inTime = $From -and $f.LastWriteTime -ge $From.AddMinutes(-2) -and (-not $To -or $f.LastWriteTime -le $To.AddMinutes(10))
        $score = Get-TokenScore $tokens $f.BaseName
        if (-not $inTime -and ($From -or $score -lt 0.6)) { continue }
        $text = Read-SharedText $f.FullName 8MB
        $linked = $score -ge 0.6 -or $text.IndexOf($State.Id, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or ($setup -and -not $generic -and $text.IndexOf($setup, [StringComparison]::OrdinalIgnoreCase) -ge 0)
        if (-not $linked) { continue }
        $ses = Select-InstallerSession $text $From $To; $text = $ses.Text
        $find = Get-InstallerFinding $text $f.Name
        $lines = [regex]::Matches($text, "`n").Count + 1
        $errs = @($text -split "`r?`n" | Where-Object { $_ -match '(?i)\b(error|failed|failure|exception|denied|fatal)\b|return value 3|type="3"' -and $_ -notmatch '(?i)\b(0 errors?|no errors?|error(s)?\s*[:=]\s*0)\b' }).Count
        [pscustomobject]@{ File = $f.FullName; Name = $f.Name; Time = $f.LastWriteTime; InWindow = [bool]$inTime; Kind = $find.Kind; Code = $find.Code; ExitCode = $find.ExitCode; Lines = $find.Lines.ToArray(); Files = @($(if ($inTime) { Get-LogSuspect $text $find.Kind $f.Name }))
            LineCount = $lines; ErrorCount = $errs; Installer = $find.Installer; Detail = ("$($find.Detail) $($ses.Note)").Trim(); Session = $ses.Note; Phase = $find.Phase; Command = $find.Command
            Prompt = $(if ($find.PSObject.Properties['Prompt']) { $find.Prompt } else { '' }); Action = $(if ($find.PSObject.Properties['Action']) { $find.Action } else { '' }); CustomAction = $(if ($find.PSObject.Properties['CustomAction']) { $find.CustomAction } else { '' }) }
    }
}

# ---------------------------------------------------------------- event logs
$script:EventSources = @(
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; Label = 'Device Management (Admin)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'; Label = 'Device Management (Admin)'; Id = 1901, 1905, 1906, 1920, 1922, 1924 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Operational'; Label = 'Device Management (Operational)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Sync'; Label = 'Device Management (Sync)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Enrollment'; Label = 'Device Management (Enrollment)'; Level = 1, 2, 3 }
    @{ Log = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Autopilot'; Label = 'Device Management (Autopilot)'; Level = 1, 2, 3 }
    # 1035 (product reconfigured) is written for every installed MSI when a script queries Win32_Product. Thousands of lines, no information.
    @{ Log = 'Application'; Label = 'Application'; Provider = 'MsiInstaller'; Skip = 1035 }
    @{ Log = 'Application'; Label = 'Application'; Provider = 'Application Error', 'Application Hang', '.NET Runtime', 'SideBySide' }
    # "The code execution cannot proceed because X.dll was not found". Windows uses the same event for other messages, so only the ones with a file or an NT error count.
    @{ Log = 'System'; Label = 'System'; Provider = 'Application Popup'; Id = 26; Match = '(?i)\.(?:dll|exe|ocx|sys|cpl|ax|drv)\b|0xc0000' }
    @{ Log = 'Microsoft-Windows-AppLocker/EXE and DLL'; Label = 'AppLocker'; Id = 8004; Block = $true }
    @{ Log = 'Microsoft-Windows-AppLocker/MSI and Script'; Label = 'AppLocker'; Id = 8007; Block = $true }
    @{ Log = 'Microsoft-Windows-AppLocker/MSI and Script'; Label = 'AppLocker'; Id = 8029; Block = $true }
    @{ Log = 'Microsoft-Windows-AppLocker/Packaged app-Execution'; Label = 'AppLocker'; Id = 8022; Block = $true }
    @{ Log = 'Microsoft-Windows-AppLocker/Packaged app-Deployment'; Label = 'AppLocker'; Id = 8025; Block = $true }
    @{ Log = 'Microsoft-Windows-CodeIntegrity/Operational'; Label = 'App Control (WDAC)'; Id = 3077, 3033; Block = $true }
    # Audit mode: nothing was stopped, but the file would be blocked when the policy is enforced.
    @{ Log = 'Microsoft-Windows-AppLocker/EXE and DLL'; Label = 'AppLocker'; Id = 8003; Audit = $true }
    @{ Log = 'Microsoft-Windows-AppLocker/MSI and Script'; Label = 'AppLocker'; Id = 8006, 8028; Audit = $true }
    @{ Log = 'Microsoft-Windows-AppLocker/Packaged app-Execution'; Label = 'AppLocker'; Id = 8021; Audit = $true }
    @{ Log = 'Microsoft-Windows-CodeIntegrity/Operational'; Label = 'App Control (WDAC)'; Id = 3076; Audit = $true }
    @{ Log = 'Microsoft-Windows-Windows Defender/Operational'; Label = 'Microsoft Defender'; Id = 1116, 1117, 1121; Block = $true }
    @{ Log = 'Microsoft-Windows-AppXDeploymentServer/Operational'; Label = 'AppX deployment'; Level = 1, 2 }
    @{ Log = 'System'; Label = 'System'; Provider = 'User32'; Id = 1074 }
)

function Get-RelatedEvent {
    # Related = names the app, its product code, setup file or IME cache folder. The rest only happened at the same time.
    param($State, [datetime]$From, [datetime]$To)
    $tokens = Get-NameToken $State.Name; $keys = New-Object System.Collections.Generic.List[string]; $keys.Add($State.Id)
    $setup = [IO.Path]::GetFileName("$($State.Policy.SetUpFilePath)"); if ($setup) { $keys.Add($setup) }
    foreach ($m in [regex]::Matches("$($State.Policy.DetectionRule) $($State.Policy.InstallCommandLine)", '\{[0-9A-Fa-f-]{36}\}')) { $keys.Add($m.Value) }
    $seen = @{}; $missing = New-Object System.Collections.Generic.List[string]; $none = New-Object System.Collections.Generic.List[string]; $list = [System.Collections.Generic.List[object]]::new()
    foreach ($src in $script:EventSources) {
        $f = @{ LogName = $src.Log; StartTime = $From; EndTime = $To }
        if ($src.Level) { $f.Level = $src.Level }; if ($src.Id) { $f.Id = $src.Id }; if ($src.Provider) { $f.ProviderName = $src.Provider }
        $ev = @()
        try {
            if ($src.Skip) {
                $utc = { param($d) $d.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture) }
                $ev = @(Get-WinEvent -LogName $src.Log -FilterXPath "*[System[Provider[@Name='$($src.Provider)'] and EventID!=$($src.Skip) and TimeCreated[@SystemTime>='$(& $utc $From)' and @SystemTime<='$(& $utc $To)']]]" -MaxEvents 150 -ErrorAction Stop)
            }
            else { $ev = @(Get-WinEvent -FilterHashtable $f -MaxEvents 150 -ErrorAction Stop) }
        }
        catch {
            # "No events" is fine. A log that does not exist on this Windows is not the same as one that cannot be read.
            $kind = Get-EventProblemKind $_
            if ($kind -eq 'Missing') { if (-not $none.Contains($src.Label)) { $none.Add($src.Label) } }
            elseif ($kind -eq 'Unreadable') { if (-not $missing.Contains($src.Label)) { $missing.Add($src.Label) } }
        }
        foreach ($e in $ev) {
            $id = "$($e.LogName)|$($e.RecordId)"; if ($seen[$id]) { continue }; $seen[$id] = $true
            $msg = "$($e.Message)" -replace '\s+', ' '; if ($src.Match -and $msg -notmatch $src.Match) { continue }
            # The single fields do not depend on the language of Windows.
            $data = if ($e.ProviderName -in 'Application Popup', 'Application Error' -or $src.Log -like '*CodeIntegrity*') { @($e.Properties | ForEach-Object { "$($_.Value)" }) } else { @() }
            $rel = $false; foreach ($k in $keys) { if ($msg.IndexOf($k, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $rel = $true; break } }
            if (-not $rel) { $rel = (Get-TokenScore $tokens $msg) -ge 0.5 }
            # A block in the IMECache folder of another app is not about this app: only the own <AppId>_ folder counts.
            if ($rel -and ($src.Block -or $src.Audit) -and $msg -match '(?i)IMECache\\' -and $State.Id -and $msg.IndexOf("$($State.Id)", [StringComparison]::OrdinalIgnoreCase) -lt 0) { $rel = $false }
            $list.Add([pscustomobject]@{ Time = $e.TimeCreated; Log = $src.Label; Id = $e.Id; Level = "$($e.LevelDisplayName)"; Provider = "$($e.ProviderName)"; Data = $data; Message = $msg; Related = $rel; Block = [bool]$src.Block; Audit = [bool]$src.Audit })
        }
    }
    [pscustomobject]@{ Events = @($list | Sort-Object Time); NotReadable = $missing.ToArray(); NotThere = $none.ToArray() }
}

# ---------------------------------------------------------------- overview of every log in the IME folder
function Get-LogCoverage {
    param($State, [string]$LogPath, $From, $To)
    foreach ($f in (Get-ChildItem -LiteralPath $LogPath -File -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $base = $f.BaseName -replace '-\d{8}-\d{6}$', ''
        if ($script:ImeLogNames -notcontains $base) { continue }
        if ($From -and $f.LastWriteTime -lt $From) { continue }
        $n = 0; $app = 0; $bad = 0; $err = New-Object System.Collections.Generic.List[string]
        foreach ($m in $script:EntryRx.Matches((Read-SharedText $f.FullName 4MB))) {
            $t = ConvertTo-LogTime $m.Groups['d'].Value $m.Groups['t'].Value
            if (-not $t -or ($From -and $t -lt $From) -or ($To -and $t -gt $To)) { continue }
            $n++; $msg = $m.Groups['m'].Value
            if ($msg.IndexOf($State.Id, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $app++ }
            if ($m.Groups['y'].Value -eq '3') { $bad++ }
            if ($m.Groups['y'].Value -eq '3' -and $err.Count -lt 5) { $line = (($msg -split "`n")[0]).Trim(); $line = $line.Substring(0, [math]::Min(220, $line.Length)); if (-not $err.Contains($line)) { $err.Add($line) } }
        }
        [pscustomobject]@{ File = $f.Name; Entries = $n; ForApp = $app; Errors = $err.ToArray(); ErrorCount = $bad }
    }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCC0m/rkoRjzgbeX
# jxUFjgYskhi17tnQ1ZHy+5EVIoYbTqCCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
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
# MSIEIN9toW8nPcEclULRTOOEtI/5Ta/mgNCVW7kiAjfroizgMA0GCSqGSIb3DQEB
# AQUABIIBgHmL3QilJz0aKsZSOBIltf27QHV9fODmQakHntRCcm16KCrivhR80d8W
# QtdOtxS0HGQ25sVXCViZ9YTM/3+OY3DP8JUwUw5/ntioJv4zC8uHScIrdYsWguoO
# 7JgHjmf0WsJ99hzMuuAf08hSuhgr/IhcGitCgXHQrd72dr0+WFva/nWZZe6Se5nt
# 2BOJKG11ylpQltf8rcnCl0DM6pe+cMc2Fn+T1cXwXYQhAb9t+VXuwBLHBYQtlHWc
# kuF3JNYefcu9bXZ3XexS756kvRvCWWGM8OmjcFZIPZmGgEzsDN4Bf2PbxWsByNm6
# fpR35IXuGSqP6LonQwgn89e49Ocd7BIaH7OH2vLdvGbYswhJbInm8OqqbxiqjkVG
# 7mYVUGQqrpsPJuDYEBMAYDvZ4yFnb1jBJnx1Bq0CXhP4XdrI8+KUG+JBzulKDKFx
# +/oVd/BHMh6O96M0HJEt8lo9rYEKL930//cnqVg9YzZQokfRN3w1v56xhnt3J0ba
# FO0mTCKXmg==
# SIG # End signature block
