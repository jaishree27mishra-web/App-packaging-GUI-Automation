# Package.ps1 - what the recorded changes mean for the Intune package, and the change report.
# Detection rule, uninstall command, points to check before production, files and registry keys, what an uninstallation left behind.

$script:BinaryKinds = 'DLL', 'Program', 'Driver'

function Format-Count { param([int]$Number, [string]$Word) "$Number $Word$(if ($Number -ne 1) { 's' })" }

function Get-ActionWord { param($Record) if ($Record.Action -eq 'Uninstall') { 'uninstallation' } elseif ($Record.Repair) { 'repair' } else { 'installation' } }

function Get-ChangeSummary {
    # Numbers and groups for screen, report and advice. Leaves out temporary files, logs and changes of Windows itself.
    param($Record)
    $file = @($Record.Items | Where-Object { $_.Group -eq 'File' }); $real = @($file | Where-Object { -not $_.Noise -and $_.Kind -ne 'Log' -and $_.State -ne 'Temporary' -and -not [IntuneAppWatch.Files]::IsTemp($_.Path) })
    $now = @($real | Where-Object { $_.State -in 'New', 'Changed' }); $reg = @($Record.Items | Where-Object { $_.Group -eq 'Registry' -and -not $_.Noise -and $_.State -ne 'Temporary' })
    $folders = foreach ($g in ($now | Group-Object Folder)) { [pscustomobject]@{ Folder = $g.Name; Files = $g.Count; Binaries = @($g.Group | Where-Object { $_.Kind -in $script:BinaryKinds }).Count; Size = ($g.Group | Measure-Object Size -Sum).Sum } }
    [pscustomobject]@{
        New = @($now | Where-Object { $_.State -eq 'New' }); Changed = @($now | Where-Object { $_.State -eq 'Changed' }); Removed = @($real | Where-Object { $_.State -eq 'Removed' })
        Size = [double]($now | Measure-Object Size -Sum).Sum; Folders = @($folders | Sort-Object Binaries, Files -Descending)
        Kinds = @($now | Group-Object Kind | Sort-Object Count -Descending | ForEach-Object { [pscustomobject]@{ Kind = $_.Name; Count = $_.Count } })
        Binaries = @($now | Where-Object { $_.Kind -in $script:BinaryKinds }); Outside = @($now | Where-Object { $_.Kind -in $script:BinaryKinds -and $_.Path -notmatch '^[A-Za-z]:\\Program Files' } | Sort-Object Path)
        TempLeft = @($file | Where-Object { $_.State -eq 'New' -and -not $_.Noise -and [IntuneAppWatch.Files]::IsTemp($_.Path) })
        Registry = $reg; Areas = @($reg | Group-Object Kind | Sort-Object Count -Descending | ForEach-Object { [pscustomobject]@{ Area = $_.Name; New = @($_.Group | Where-Object { $_.State -in 'New', 'Written' }).Count; Changed = @($_.Group | Where-Object { $_.State -eq 'Changed' }).Count; Removed = @($_.Group | Where-Object { $_.State -eq 'Removed' }).Count } })
        System = @($Record.Items | Where-Object { $_.Group -eq 'System' } | Sort-Object Kind, State, Path); Left = @($Record.Items | Where-Object { $_.Group -eq 'Left' }); Hidden = @($Record.Items | Where-Object { $_.Noise }).Count
        Logs = @($file | Where-Object { -not $_.Noise -and $_.Kind -eq 'Log' }).Count; Temp = @($file | Where-Object { -not $_.Noise -and $_.Kind -ne 'Log' -and ($_.State -eq 'Temporary' -or [IntuneAppWatch.Files]::IsTemp($_.Path)) }).Count
    }
}

function Get-ChangeCount {
    param($Record)
    $s = Get-ChangeSummary $Record
    return "$($s.New.Count) new, $($s.Changed.Count) changed and $(Format-Count $s.Removed.Count 'removed file'), $(Format-Count $s.Registry.Count 'registry key'), $(Format-Count $s.System.Count 'system setting')$(if ($s.Left.Count) { ", $($s.Left.Count) left behind" })"
}

function Select-MainProgram {
    # The program entry that belongs to the app, not a runtime that was installed with it.
    param($Record)
    $t = Get-NameToken $Record.Name
    # An empty list comes back from the file as one object without a name.
    return $Record.Programs | Where-Object { $_ -and $_.Name } | Sort-Object @{ e = { $_.Hidden } }, @{ e = { Get-TokenScore $t $_.Name }; Descending = $true }, @{ e = { [double]"0$($_.SizeKB)" }; Descending = $true } | Select-Object -First 1
}

function Select-MainFile {
    # The EXE that is best for a detection rule: the one Windows shows as icon, or the one named like the app, or the largest.
    param($Record, $Summary, $Program)
    $exe = @($Summary.Binaries | Where-Object { $_.Kind -eq 'Program' -and $_.Version -and $_.Path -match '^[A-Za-z]:\\(Program Files|Users\\[^\\]+\\AppData\\(Local|Roaming)\\)' -and (Split-Path $_.Path -Leaf) -notmatch '(?i)unins|setup|install|updat|crash|report|helper|service|redist|elevat|notif' })
    if (-not $exe.Count) { return }
    $icon = if ($Program -and $Program.Icon) { ($Program.Icon -replace ',-?\d+$', '').Trim('"', ' ') } else { '' }; $t = Get-NameToken $Record.Name
    return $exe | Sort-Object @{ e = { $_.Path -eq $icon }; Descending = $true }, @{ e = { Get-TokenScore $t ([IO.Path]::GetFileNameWithoutExtension($_.Path)) }; Descending = $true }, @{ e = { $_.Size }; Descending = $true } | Select-Object -First 1
}

function Get-PackageAdvice {
    # Facts and suggestions for the Intune app, and points to check before production. Only from what was measured.
    param($Record)
    $s = Get-ChangeSummary $Record; $fact = [System.Collections.Generic.List[object]]::new(); $check = [System.Collections.Generic.List[object]]::new()
    $add = { param($n, $v) if ("$v") { $fact.Add([pscustomobject]@{ Name = $n; Value = "$v" }) } }
    $say = { param($level, $text) $check.Add([pscustomobject]@{ Level = $level; Text = $text }) }
    $few = { param($list, $max = 4) (@($list | Select-Object -First $max) -join ', ') + $(if (@($list).Count -gt $max) { " and $(@($list).Count - $max) more" }) }
    $sys = { param($kind, $state = 'New') @($s.System | Where-Object { $_.Kind -eq $kind -and $_.State -eq $state }) }
    $main = Select-MainProgram $Record; $exe = Select-MainFile $Record $s $main; $minutes = ($Record.End - $Record.Start).TotalMinutes

    if ($Record.Action -eq 'Uninstall') {
        $files = @($s.Left | Where-Object { $_.State -eq 'File' }); $keys = @($s.Left | Where-Object { $_.State -eq 'Registry' }); $set = @($s.Left | Where-Object { $_.State -eq 'System' })
        if ($s.Left.Count) {
            & $say 'Warn' "Left behind: $(Format-Count $files.Count 'file'), $(Format-Count $keys.Count 'registry key') and $(Format-Count $set.Count 'system setting') that the installation had brought. Remove them in the uninstall script if users must not keep them."
            if ($set.Count) { & $say 'Warn' "Still active after the uninstallation: $(& $few ($set | ForEach-Object { "$($_.Kind) $($_.Path)" }))" }
        }
        elseif ($Record.Compared) { & $say 'Good' 'Clean uninstallation: nothing that the recorded installation had brought is left.' }
        else { & $say 'Info' 'What was left behind is not known, because the tool has not recorded the installation of this app. Install it once while the tool is open.' }
    }
    else {
        if ($main) {
            & $add 'Installed program' "$($main.Name) $($main.Version)$(if ($main.Publisher) { ", $($main.Publisher)" })"
            & $add 'Installed for' $(if ($main.User) { 'One user only' } else { "All users, $(if ($main.Is32) { '32-bit' } else { '64-bit' })" })
            if ($main.Msi) { & $add 'Detection rule (recommended)' "Type MSI. Product code $($main.Key). Product version check: Yes, operator 'Greater than or equal to', value $($main.Version)" }
            elseif ($main.Version -and -not $main.User) { & $add 'Detection rule (recommended)' "Type Registry. Key path HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($main.Key), value name DisplayVersion. Version comparison, 'Greater than or equal to', value $($main.Version). Associated with a 32-bit app on 64-bit clients: $(if ($main.Is32) { 'Yes' } else { 'No' })" }
        }
        if ($exe) {
            $dir = Split-Path $exe.Path; $one = $dir -match '\\Users\\[^\\]+\\AppData\\'
            if ($one) { $dir = $dir -replace '^.*?\\AppData\\Local', '%LOCALAPPDATA%' -replace '^.*?\\AppData\\Roaming', '%APPDATA%' }
            & $add $(if ($main -and -not $one) { 'Detection rule (alternative)' } else { 'Detection rule (recommended)' }) "Type File. Path $dir, file $(Split-Path $exe.Path -Leaf). String (version), 'Greater than or equal to', value $($exe.Version)$(if ($one) { ". The app installs into the profile of one user, so the install behavior in Intune must be User" })"
        }
        if ($main) {
            $u = if ($main.Msi) { "msiexec /x `"$($main.Key)`" /qn /norestart" } elseif ($main.Quiet) { $main.Quiet } elseif ($main.Uninstall -match '(?i)unins\d{3}\.exe') { "$($main.Uninstall) /VERYSILENT /SUPPRESSMSGBOXES /NORESTART   (Inno Setup, test it)" } elseif ($main.Uninstall) { "$($main.Uninstall)   (not silent yet: add the silent switch of the manufacturer, often /S, and test it)" }
            & $add 'Uninstall command' $u
        }
        & $add 'Needed disk space' $(if ($s.Size) { "$(Format-Size $s.Size) for $($s.New.Count + $s.Changed.Count) files" })
        $x64 = @($s.Binaries | Where-Object { $_.Bits -eq 'x64' }).Count; $x86 = @($s.Binaries | Where-Object { $_.Bits -eq 'x86' }).Count
        & $add 'Programs and DLLs' $(if ($s.Binaries.Count) { "$($s.Binaries.Count) ($x64 64-bit, $x86 32-bit)" })

        if (-not $s.New.Count -and -not $s.Changed.Count -and -not $Record.Programs.Count) { & $say 'Warn' 'The installer ran, but no new file or program was found. Was the app already installed, or did the installer only start another process?' }
        $late = @($s.New | Where-Object { $_.Late -and $_.Kind -in $script:BinaryKinds })
        if ($late.Count) { & $say 'Warn' "Written after the installer had already returned: $(($late | Select-Object -First 3 | ForEach-Object { Split-Path $_.Path -Leaf }) -join ', ')$(if ($late.Count -gt 3) { " and $($late.Count - 3) more" }), the last one at $(($late | Sort-Object Time | Select-Object -Last 1).Time.ToString('HH:mm:ss')). Intune checks the detection rule right after the installer, so this can fail. Let the install command wait for the real setup process." }
        $others = @($Record.Programs | Where-Object { $_ -ne $main -and -not $_.Hidden }); if ($main -and $others.Count) { & $say 'Info' "The setup also installed: $(& $few ($others | ForEach-Object { "$($_.Name) $($_.Version)".Trim() })). If other apps need this too, make it an own app and use it as a dependency." }
        $sysProfile = @($s.New | Where-Object { $_.Path -match '\\System32\\config\\systemprofile\\|\\SysWOW64\\config\\systemprofile\\' }); if ($sysProfile.Count) { & $say 'Warn' "In the profile of SYSTEM: $(Format-Count $sysProfile.Count 'file'). The signed-in user never sees them: $(& $few ($sysProfile | ForEach-Object { $_.Path }) 2)" }
        $user = @($s.New | Where-Object { $_.Path -match '^[A-Za-z]:\\Users\\(?!Public\\|Default\\)' }); if ($user.Count) { & $say 'Info' "In the profile of a single user: $(Format-Count $user.Count 'file'). Other users of the device do not get them: $(& $few ($user | ForEach-Object { $_.Path }) 2)" }
        $desk = @($s.New | Where-Object { $_.Kind -eq 'Shortcut' -and $_.Path -match '\\Desktop\\' }); if ($desk.Count) { & $say 'Info' "Desktop shortcut: $(& $few ($desk | ForEach-Object { $_.Path })). Remove it in the install script if it is not wanted." }
        $start = @($s.New | Where-Object { $_.Path -match '\\Start Menu\\Programs\\Startup\\' } | ForEach-Object { $_.Path }) + @((& $sys 'Autostart') | ForEach-Object { $_.Path }); if ($start.Count) { & $say 'Info' "Starts by itself when a user signs in: $(& $few $start)" }
        $svc = @(& $sys 'Service') + @(& $sys 'Scheduled task'); $upd = @($svc | Where-Object { "$($_.Path) $($_.Detail)" -match '(?i)updat|upgrad' })
        if ($upd.Count) { & $say 'Warn' "The app brings its own updater: $(& $few ($upd | ForEach-Object { "$($_.Kind) $($_.Path)" })). Switch it off if only Intune may update the app, otherwise use 'Greater than or equal to' in the detection rule." }
        $svc = @($svc | Where-Object { $_ -notin $upd }); if ($svc.Count) { & $say 'Info' "New services and tasks: $(& $few ($svc | ForEach-Object { "$($_.Kind) $($_.Path)" }))" }
        $drv = @(& $sys 'Driver'); if ($drv.Count) { & $say 'Warn' "New drivers: $(& $few ($drv | ForEach-Object { $_.Path })). Test a restart and the uninstallation carefully." }
        $sysNew = @($s.Outside | Where-Object { $_.State -eq 'New' -and $_.Path -match '\\Windows\\(System32|SysWOW64)\\' }); if ($sysNew.Count) { & $say 'Info' "Programs or DLLs in the Windows folder: $(& $few ($sysNew | ForEach-Object { $_.Path }))" }
        $sysOld = @($s.Outside | Where-Object { $_.State -eq 'Changed' -and $_.Path -match '\\Windows\\|\\Common Files\\' }); if ($sysOld.Count) { & $say 'Warn' "Shared files were replaced: $(& $few ($sysOld | ForEach-Object { "$($_.Path) ($($_.Version))" })). Other apps can depend on them." }
        $fw = @((& $sys 'Firewall rule') | Where-Object { $_.Path -match 'incoming' }); if ($fw.Count) { & $say 'Warn' "Opens the firewall for incoming connections: $(& $few ($fw | ForEach-Object { $_.Path }))" }
        $cert = @(& $sys 'Certificate'); if ($cert.Count) { & $say 'Warn' "Installs certificates that Windows then trusts: $(& $few ($cert | ForEach-Object { if ($_.Detail) { $_.Detail } else { $_.Path } })). Ask the security team." }
        $path = @(& $sys 'PATH'); if ($path.Count) { & $say 'Info' "Adds to PATH: $(& $few ($path | ForEach-Object { $_.Path }))" }
        $pathGone = @(& $sys 'PATH' 'Removed'); if ($pathGone.Count) { & $say 'Warn' "Removed from PATH: $(& $few ($pathGone | ForEach-Object { $_.Path })). Other apps can need this." }
        $ns = @($s.Binaries | Where-Object { $_.State -eq 'New' -and $_.Detail -eq 'not signed' -and $_.Kind -ne 'Driver' }); if ($ns.Count) { & $say 'Info' "Without a signature of their own: $($ns.Count) of $($s.Binaries.Count) programs and DLLs. App Control for Business or AppLocker can block them: $(& $few ($ns | ForEach-Object { Split-Path $_.Path -Leaf }))" }
        if ($s.TempLeft.Count) { & $say 'Info' "Not deleted: $(Format-Count $s.TempLeft.Count 'temporary file') ($(Format-Size ([double]($s.TempLeft | Measure-Object Size -Sum).Sum)))." }
        if ($Record.Limit -and $minutes -gt 0.6 * $Record.Limit) { & $say 'Warn' "The installation took $([math]::Round($minutes)) of $($Record.Limit) allowed minutes. Raise 'Installation time required' in Intune for slower devices." }
    }
    $wait = @($s.System | Where-Object { $_.Kind -eq 'Waits for a restart' -and $_.State -eq 'New' }); if ($wait.Count -or $Record.ExitCode -in '3010', '1641') { & $say 'Warn' "A restart is needed$(if ($wait.Count) { ", $($wait.Count) files wait for it: $(& $few ($wait | ForEach-Object { $_.Path }) 2)" })." }
    if ($Record.Kind -eq 'Own' -and "$($Record.Context)" -like 'SYSTEM*') { & $add 'Started as' "$($Record.Context), from a protected copy of the package folder, without a window" }
    # The recommended rule, tested live right after the tracked setup (Test-RecordedRule). After an uninstallation it must not match.
    foreach ($t in @(if ($Record.PSObject.Properties['RuleCheck']) { $Record.RuleCheck | Where-Object { $_ } })) {
        & $add "Detection rule tested ($($t.Type))" "$($t.Result) on this device: $($t.Actual)"
        if ($t.Good -or $t.Result -eq 'Not tested') { continue }
        if ($Record.Action -eq 'Uninstall') { & $say 'Warn' "The $("$($t.Type)".ToLowerInvariant()) rule of the installation still finds the app after the uninstallation ($($t.Actual)). Intune would report the uninstallation as failed." }
        else { & $say 'Warn' "The recommended $("$($t.Type)".ToLowerInvariant()) rule does not find the app right after the setup ($($t.Actual)). Intune would report the installation as failed.$(if ($t.Hint) { " $($t.Hint)" })" }
    }
    & $add 'Duration' $(if ($minutes -ge 2) { "$([math]::Round($minutes, 1)) minutes" } else { "$([math]::Round($minutes * 60)) seconds" })
    if ($Record.ExitCode) { & $add 'Exit code' $Record.ExitCode }
    return [pscustomobject]@{ Facts = $fact.ToArray(); Checks = $check.ToArray(); Summary = $s }
}

function Get-RecommendedRule {
    # The recommended detection rules of a recorded installation, in the form Intune stores them, so that Test-DetectionRule can test them on this device.
    # The same rules that Get-PackageAdvice recommends: MSI product code or uninstall entry, and the version of the main program.
    param($Record)
    $s = Get-ChangeSummary $Record; $main = Select-MainProgram $Record; $exe = Select-MainFile $Record $s $main
    $rule = { param([int]$Type, $Text) [pscustomobject]@{ InstallEx = '{"RunAs":1}'; DetectionRule = (ConvertTo-Json -Compress -Depth 4 -InputObject @([ordered]@{ DetectionType = $Type; DetectionText = (ConvertTo-Json -Compress -InputObject $Text) })) } }
    if ($main -and $main.Msi -and $main.Key) { & $rule 1 ([ordered]@{ ProductCode = "$($main.Key)"; ProductVersion = "$($main.Version)"; ProductVersionOperator = $(if ($main.Version) { 5 } else { 0 }) }) }
    elseif ($main -and $main.Key -and $main.Version -and -not $main.User) { & $rule 0 ([ordered]@{ Path = "HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($main.Key)"; KeyName = 'DisplayVersion'; DetectionType = 5; Operator = 5; DetectionValue = "$($main.Version)"; Check32BitOn64System = [bool]$main.Is32 }) }
    # A program in one user profile is not tested: an app for SYSTEM must not be detected there, and the rule would point to the profile of SYSTEM.
    if ($exe -and $exe.Version -and $exe.Path -notmatch '\\Users\\[^\\]+\\AppData\\') { & $rule 2 ([ordered]@{ Path = (Split-Path $exe.Path); FileOrFolderName = (Split-Path $exe.Path -Leaf); DetectionType = 4; Operator = 5; DetectionValue = "$($exe.Version)"; Check32BitOn64System = $false }) }
}

function Test-RecordedRule {
    # Tests the recommended detection rules live, right after a tracked setup, the way Intune tests them right after the installer.
    # After an installation they must match. After an uninstallation the rules of the newest saved installation of the same app must not match.
    param($Record, [string]$Folder)
    $from = $Record; $want = $Record.Action -ne 'Uninstall'
    if (-not $want) {
        $h = @(Get-ChangeHead $Folder $Record.Id | Where-Object { $_.Action -ne 'Uninstall' -and $_.Start -lt $Record.Start } | Select-Object -First 1); if (-not $h.Count) { return }
        $from = Read-ChangeRecord $h[0].File
    }
    foreach ($p in @(Get-RecommendedRule $from)) {
        foreach ($t in @(Test-DetectionRule $p $true)) { [pscustomobject]@{ Type = $t.Type; Rule = $t.Rule; Actual = $t.Actual; Result = $t.Result; Good = (($t.Result -eq 'Match') -eq $want) -and $t.Result -ne 'Not tested'; Hint = $t.Hint } }
    }
}

function Get-ChangeNote {
    # Where the list comes from and what can be missing, in plain words.
    param($Record)
    $word = Get-ActionWord $Record
    $cut = if ($Record.PSObject.Properties['Paused'] -and $Record.Paused) { "$($Record.Paused)" } else { '' }
    $n = @(if ($cut) { "Not complete: the recorder was paused at $cut while this $word was running. Changes after that time are missing." }
        elseif ($Record.Live) { "Noted live while the $word was running, until one minute after its end." }
        else { "The tool was not recording when this $word started. The list contains what was created or written on drive $env:SystemDrive in that time. Deleted files and keys and the values from before are missing.$(if (-not $Record.Complete) { ' The search was stopped because it took too long, so files can be missing.' })" })
    if ($Record.Live -and -not $Record.Before) { $n += 'It started before the copy of the registry was ready. So new and changed keys are shown together as Written, and removed keys are missing.' }
    if (-not $Record.Admin) { $n += 'The tool ran without administrator rights. Some protected registry keys and the registry of other users are missing.' }
    $n += 'Windows does not say which program made a change. Changes of other programs at the same time can be in the list.'
    return , $n
}

function Write-ChangeSummary {
    # Short version for the console. Everything else is in the report.
    param($Record)
    $a = Get-PackageAdvice $Record; $s = $a.Summary; $verb = (Get-ActionWord $Record).ToUpperInvariant()
    Write-Host ''; Write-Host "  WHAT THIS $verb CHANGED" -ForegroundColor Cyan
    Write-Wrapped "Files: $($s.New.Count) new, $($s.Changed.Count) changed, $($s.Removed.Count) removed$(if ($s.Size) { ", $(Format-Size $s.Size)" })$(if ($s.Kinds.Count) { " ($((($s.Kinds | Select-Object -First 5) | ForEach-Object { "$($_.Count) $($_.Kind)" }) -join ', '))" })" '  ' '' 'White'
    foreach ($f in ($s.Folders | Select-Object -First 6)) { Write-Host ("  {0,7} files {1,6} DLL/EXE {2,10}  {3}" -f $f.Files, $f.Binaries, (Format-Size $f.Size), $f.Folder) }
    if ($s.Folders.Count -gt 6) { Write-Host "          ... and $($s.Folders.Count - 6) more folders" -ForegroundColor DarkGray }
    if ($s.Registry.Count) { Write-Wrapped "Registry: $((($s.Areas | Select-Object -First 7) | ForEach-Object { "$($_.New + $_.Changed + $_.Removed) $($_.Area)" }) -join ', ')" '  ' '' 'White' }
    if ($s.System.Count) {
        Write-Host '  System:' -ForegroundColor White
        foreach ($x in ($s.System | Where-Object { $_.Kind -ne 'App path' } | Select-Object -First 10)) { $d = if ($x.Detail.Length -gt 110) { $x.Detail.Substring(0, 110) + '..' } else { $x.Detail }; Write-Wrapped "$($x.State) $($x.Kind.ToLowerInvariant()): $($x.Path)$(if ($d) { "  $d" })" '  ' '- ' }
        if ($s.System.Count -gt 10) { Write-Host "    ... all $($s.System.Count) in the report" -ForegroundColor DarkGray }
    }
    if ($a.Facts.Count) { Write-Host ''; Write-Host '  FOR YOUR PACKAGE' -ForegroundColor Cyan; foreach ($f in $a.Facts) { Write-Wrapped "$($f.Name): $($f.Value)" '  ' '- ' } }
    if ($a.Checks.Count) { Write-Host ''; Write-Host '  CHECK BEFORE PRODUCTION' -ForegroundColor Cyan; foreach ($c in $a.Checks) { Write-Wrapped $c.Text '  ' '- ' $(if ($c.Level -eq 'Info') { 'Gray' } else { $script:LevelColor[$c.Level] }) } }
}

function Export-ChangeList {
    # All changes for Excel, also the ones that are hidden in the report. Text that Excel would run as a formula gets a leading apostrophe.
    param($Record, [string]$Path)
    $safe = { param($x) Protect-CsvCell $x }
    $Record.Items | Sort-Object @{ e = { $_.Noise } }, Group, Folder, Path | ForEach-Object {
        $note = @($(if ($_.Late) { 'after the installer had returned' } else { '' }), $(if ($_.Noise) { 'probably Windows or another program' } else { '' }), $(if ($_.Group -eq 'File' -and [IntuneAppWatch.Files]::IsTemp($_.Path)) { 'temporary' } else { '' })) | Where-Object { $_ }
        [pscustomobject][ordered]@{ Area = $(if ($_.Group -eq 'Left') { 'Left behind' } else { $_.Group }); State = $(if ($_.Group -eq 'Left') { "Still there ($($_.State))" } else { $_.State }); Type = $_.Kind; Path = (& $safe $_.Path); Detail = (& $safe $_.Detail); Version = (& $safe $_.Version); Company = (& $safe $_.Company); Bits = $_.Bits; Size = $_.Size; Time = $_.Time.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture); Note = $note -join ', ' }
    } | Export-Csv -LiteralPath $Path -UseCulture -NoTypeInformation -Encoding UTF8
}

function Add-ChangeSection {
    # The short version inside the normal report of an app.
    param($Html, $Record, [string]$Link)
    $ap = { param($x) [void]$Html.AppendLine($x) }; $a = Get-PackageAdvice $Record; $s = $a.Summary
    $word = Get-ActionWord $Record; $size = if ($s.Size) { ", $(Format-Size $s.Size)" }
    $more = if ($Link) { ' <a href="' + (Protect-Html ([uri]::EscapeDataString($Link))) + '">Report with all changes</a>' }
    & $ap "<section><h2>What this $word changed</h2><p>$(Protect-Html (Get-ChangeCount $Record))$size.$more</p>"
    Add-AdviceHtml $Html $a
    if ($s.Folders.Count) { & $ap '<h3>Files by folder</h3>'; Add-FolderHtml $Html $s 12 }
    & $ap '</section>'
}

function Add-AdviceHtml {
    param($Html, $Advice)
    $ap = { param($x) [void]$Html.AppendLine($x) }
    if ($Advice.Facts.Count) { & $ap '<h3>For your package</h3><div class="scroll"><table>'; foreach ($f in $Advice.Facts) { & $ap "<tr><th>$(Protect-Html $f.Name)</th><td>$(Protect-Html $f.Value)</td></tr>" }; & $ap '</table></div>' }
    if ($Advice.Checks.Count) { & $ap '<h3>Check before production</h3><ul>'; foreach ($c in $Advice.Checks) { $cls = if ($c.Level -ne 'Info') { ' class="t-' + $c.Level + '"' }; & $ap "<li$cls>$(Protect-Html $c.Text)</li>" }; & $ap '</ul>' }
}

function Add-FolderHtml {
    param($Html, $Summary, [int]$Max = 200)
    [void]$Html.AppendLine('<div class="scroll"><table><tr><th>Folder</th><th>Files</th><th>Programs and DLLs</th><th>Size</th></tr>')
    foreach ($f in ($Summary.Folders | Select-Object -First $Max)) { [void]$Html.AppendLine("<tr><td>$(Protect-Html $f.Folder)</td><td class=`"n`">$($f.Files)</td><td class=`"n`">$($f.Binaries)</td><td class=`"n`">$(Format-Size $f.Size)</td></tr>") }
    [void]$Html.AppendLine('</table></div>'); if ($Summary.Folders.Count -gt $Max) { [void]$Html.AppendLine("<p class=`"dim`">And $($Summary.Folders.Count - $Max) more folders.</p>") }
}

function New-ChangeReport {
    # Own page with all changes of one installation and a filter. The CSV next to it contains really everything.
    param($Record, [string]$Path)
    $h = New-Object System.Text.StringBuilder; $ap = { param($x) [void]$h.AppendLine($x) }; $a = Get-PackageAdvice $Record; $s = $a.Summary; $max = 6000
    $what = if ($Record.Action -eq 'Uninstall') { 'Uninstallation' } else { 'Installation' }; $csv = [IO.Path]::ChangeExtension($Path, '.csv'); Export-ChangeList $Record $csv
    $cls = if ($a.Checks | Where-Object { $_.Level -eq 'Warn' }) { 'warn' } else { 'good' }
    & $ap (Get-ReportHead "Changes - $($Record.Name)")
    & $ap "<header class=`"$cls`"><div class=`"status`">$what`: all changes</div><h1>$(Protect-Html $Record.Name)</h1><p>$(Protect-Html (Get-ChangeCount $Record))</p><p class=`"dim`">$(Protect-Html $env:COMPUTERNAME) &middot; $($Record.Start.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)) to $($Record.End.ToString('HH:mm:ss')) &middot; $(Protect-Html $(switch ($Record.Kind) { 'Own' { 'setup started by hand' } 'MSI' { 'MSI app from Intune' } default { 'Win32 app from Intune' } })) &middot; <a href=`"$(Protect-Html ([uri]::EscapeDataString((Split-Path $csv -Leaf))))`">Excel list (CSV)</a></p></header>"
    & $ap '<section>'; Add-AdviceHtml $h $a; & $ap '</section>'
    $table = {
        param($rows, $title, $columns, $text)
        $all = @($rows); if (-not $all.Count) { return }
        $note = if ($text) { '<p class="dim">' + (Protect-Html $text) + '</p>' }; $heads = ($columns | ForEach-Object { "<th>$($_[0])</th>" }) -join ''
        & $ap "<section><h2>$title ($($all.Count))</h2>$note<p><input type=`"search`" class=`"find`" placeholder=`"Filter, for example .dll or a folder`" aria-label=`"Filter $title`"> <span class=`"dim count`"></span></p><div class=`"scroll tall`"><table class=`"list`"><thead><tr>$heads</tr></thead><tbody>"
        foreach ($r in ($all | Select-Object -First $max)) { [void]$h.Append('<tr>'); foreach ($c in $columns) { $n = if ($c[2]) { ' class="n"' }; [void]$h.Append("<td$n>$(Protect-Html (& $c[1] $r))</td>") }; [void]$h.AppendLine('</tr>') }
        $rest = if ($all.Count -gt $max) { '<p class="dim">Only the first ' + $max + ' lines. The Excel list has all.</p>' }
        & $ap "</tbody></table></div>$rest</section>"
    }
    $colState = @('State', { param($r) "$($r.State)$(if ($r.Late) { ' (late)' })" }, $true); $colKind = @('Type', { param($r) $r.Kind }, $true); $colPath = @('Path', { param($r) $r.Path }); $colDetail = @('Detail', { param($r) $r.Detail }); $colTime = @('Time', { param($r) $r.Time.ToString('HH:mm:ss') }, $true)
    $colVersion = @('Version', { param($r) (@($r.Version, $r.Bits) | Where-Object { $_ }) -join ', ' }); $colCompany = @('Company', { param($r) (@($r.Company, $r.Detail) | Where-Object { $_ }) -join ', ' }); $colSize = @('Size', { param($r) if ($r.Size) { Format-Size $r.Size } }, $true)
    & $table $s.Left 'Left behind after the uninstallation' @(@('Where', { param($r) $r.State }, $true), $colKind, $colPath, $colDetail) 'The recorded installation brought these, and they are still on the device.'
    & $table $s.System 'System' @($colState, $colKind, @('Name', { param($r) $r.Path }), $colDetail) 'Programs, services, drivers, tasks, autostart, PATH, firewall, certificates, printers and files that wait for a restart.'
    if ($s.Folders.Count) { & $ap '<section><h2>Files by folder</h2>'; Add-FolderHtml $h $s; & $ap '</section>' }
    & $table $s.Outside 'DLLs and programs outside Program Files' @($colState, $colPath, $colVersion, $colCompany, $colSize)
    & $table (@($s.New) + @($s.Changed) + @($s.Removed) | Sort-Object Path) 'All files' @($colState, $colKind, $colPath, $colVersion, $colCompany, $colSize, $colTime)
    & $table ($s.Registry | Sort-Object Kind, Path) 'Registry keys' @($colState, $colKind, $colPath, @('Values now', { param($r) $r.Detail }), $colTime) 'Values that look like a password or license key are not shown. Keys that Windows itself writes are only in the Excel list.'
    & $ap '<section><h2>About this list</h2><ul>'; foreach ($n in (Get-ChangeNote $Record)) { & $ap "<li>$(Protect-Html $n)</li>" }
    if ($s.Hidden) { & $ap "<li>$($s.Hidden) changes look like Windows or another program. They are not shown here, only in the Excel list.</li>" }
    & $ap '</ul></section></main><script>
document.querySelectorAll("input.find").forEach(function(i){var s=i.closest("section"),r=s.querySelectorAll("tbody tr"),c=s.querySelector(".count");i.addEventListener("input",function(){var q=i.value.toLowerCase().split(/\s+/).filter(Boolean),n=0;r.forEach(function(x){var t=x.textContent.toLowerCase(),y=q.every(function(w){return t.indexOf(w)>=0});x.hidden=!y;if(y)n++});c.textContent=q.length?n+" of "+r.length:""})});
</script></body></html>'
    [IO.File]::WriteAllText($Path, $h.ToString(), (New-Object Text.UTF8Encoding $true))
    return $Path
}

function Save-ChangeReport {
    # Report and CSV in the report folder. Returns the path of the report.
    param($Record, [string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder -Force) }
    $word = if ($Record.Action -eq 'Uninstall') { 'uninstall' } else { 'install' }
    return New-ChangeReport $Record (Join-Path $Folder "$(Get-SafeName $Record.Name)_$($Record.Start.ToString('yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture))_$word-changes.html")
}

function Compare-ChangeRecord {
    # Two installations of an app (two runs or two versions): what is new, what is gone, which DLL versions changed.
    param($Old, $New)
    $areas = [ordered]@{ 'Service' = 'Services'; 'Scheduled task' = 'Scheduled tasks'; 'Installed program' = 'Uninstall entries'; 'Firewall rule' = 'Firewall rules'; 'Driver' = 'Drivers' }
    $pick = { param($r) @($r.Items | Where-Object { $_ -and -not $_.Noise -and $_.State -in 'New', 'Changed', 'Written' -and ($_.Group -eq 'System' -or ($_.Group -eq 'File' -and $_.Kind -ne 'Log')) }) }
    $a = & $pick $Old; $b = & $pick $New
    $few = { param($list) (@($list | Select-Object -First 6) -join ', ') + $(if (@($list).Count -gt 6) { " and $(@($list).Count - 6) more" }) }
    $line = { param($area, $text) [pscustomobject]@{ Area = $area; Text = $text } }
    # Files: by path. A version folder in the path makes a file new, so DLLs are also compared by name.
    $fa = @{}; foreach ($x in @($a | Where-Object { $_.Group -eq 'File' })) { $fa[$x.Path.ToLowerInvariant()] = $x }
    $fb = @{}; foreach ($x in @($b | Where-Object { $_.Group -eq 'File' })) { $fb[$x.Path.ToLowerInvariant()] = $x }
    $added = @($fb.Keys | Where-Object { -not $fa.ContainsKey($_) } | ForEach-Object { $fb[$_].Path }); $gone = @($fa.Keys | Where-Object { -not $fb.ContainsKey($_) } | ForEach-Object { $fa[$_].Path })
    if ($added.Count) { & $line 'Files' "new: $(& $few ($added | Sort-Object))" }
    if ($gone.Count) { & $line 'Files' "no longer installed: $(& $few ($gone | Sort-Object))" }
    $na = @{}; foreach ($x in @($a | Where-Object { $_.Group -eq 'File' -and $_.Version })) { $na[(Split-Path $x.Path -Leaf).ToLowerInvariant()] = $x.Version }
    $dll = foreach ($x in @($b | Where-Object { $_.Group -eq 'File' -and $_.Version })) { $n = (Split-Path $x.Path -Leaf); $o = $na[$n.ToLowerInvariant()]; if ($o -and $o -ne $x.Version) { "$n $o -> $($x.Version)" } }
    if (@($dll).Count) { & $line 'DLL versions' (& $few ($dll | Sort-Object -Unique)) }
    foreach ($k in $areas.Keys) {
        $sa = @($a | Where-Object { $_.Group -eq 'System' -and $_.Kind -eq $k } | ForEach-Object { $_.Path }); $sb = @($b | Where-Object { $_.Group -eq 'System' -and $_.Kind -eq $k } | ForEach-Object { $_.Path })
        $plus = @($sb | Where-Object { $sa -notcontains $_ }); $minus = @($sa | Where-Object { $sb -notcontains $_ })
        if ($plus.Count) { & $line $areas[$k] "new: $(& $few $plus)" }
        if ($minus.Count) { & $line $areas[$k] "no longer installed: $(& $few $minus)" }
    }
    # The recommended detection rule of both, when the tool can work it out.
    $ra = try { @((Get-PackageAdvice $Old).Facts | Where-Object { $_.Name -eq 'Detection rule (recommended)' })[0].Value } catch { '' }
    $rb = try { @((Get-PackageAdvice $New).Facts | Where-Object { $_.Name -eq 'Detection rule (recommended)' })[0].Value } catch { '' }
    if ($rb -and $ra -ne $rb) { & $line 'Detection rule' "recommended for the newer one: $rb" }
}

function Find-ChangePair {
    # The two newest recorded installations of an app. Matched by name when the app ID changed between versions.
    param([string]$Folder, [string]$Name)
    $key = Get-AppKey $Name
    $h = @(Get-ChangeHead $Folder '' | Where-Object { (Get-AppKey "$($_.Name)") -eq $key } | Sort-Object Start -Descending | Select-Object -First 2)
    if ($h.Count -lt 2) { return $null }
    [pscustomobject]@{ New = (Read-ChangeRecord $h[0].File); Old = (Read-ChangeRecord $h[1].File) }
}

function Find-AppChange {
    # The saved list of changes of the last installation. Without one it searches the drive and the registry, except with -NoSearch.
    param($Live, [string]$Id, [string]$Folder, [switch]$NoSearch)
    $out = [pscustomobject]@{ Record = $null; Note = ''; CanSearch = $false }
    if ($Live -and -not $Live.Session.Live) { $out.Note = 'These logs were copied from another device. The changes are only known on the device itself.'; return $out }
    $last = Get-Installation $Live $Id | Select-Object -Last 1
    if (-not $last) { $out.Record = Find-ChangeRecord $Folder $Id }
    else {
        $out.Record = Find-ChangeRecord $Folder $Id $last.Start; $now = Get-Date
        # Since when the changes are noted, and how long after the end the list can take.
        $since = if ($script:Recorder) { $script:Recorder.Started } elseif ($script:Background) { $script:Background.Started } else { $null }; $wait = if ($script:Recorder) { 30 } else { 120 }
        # Installed while the recorder was paused: there will be no list, also not later.
        $off = if (-not $out.Record -and $script:Background) { $b = Get-BackgroundStatus; if ($b) { $b.Pauses | Where-Object { $last.Start -ge $_.From -and $last.Start -le $_.To } | Select-Object -First 1 } }
        if ($off -and ($NoSearch -or -not $last.End)) { $out.CanSearch = [bool]$last.End; $out.Note = "Not recorded: the recorder was paused from $(Get-PauseClock $off.From) to $(Get-PauseClock $off.To).$(if ($last.End) { ' The tool can search the drive and the registry for what was written in that time.' })"; return $out }
        if (-not $out.Record -and (-not $last.End -or ($since -and $last.Start -ge $since -and $now -lt $last.To.AddSeconds($wait)))) { $out.Note = "$($last.Name) is still being installed, or has just finished. The list is ready about one minute after the end."; return $out }
        if (-not $out.Record -and $NoSearch) { $out.CanSearch = $true; $out.Note = "The tool was not recording when this $(if ($last.Action -eq 'Uninstall') { 'uninstallation' } elseif ($last.Repair) { 'repair' } else { 'installation' }) ran. It can search the drive and the registry for what was written in that time."; return $out }
        if (-not $out.Record) {
            Write-Wrapped 'The tool was not recording when this installation ran. Searching the drive and the registry for what was written in that time (one to two minutes)...' '  ' '' 'DarkGray'
            Import-ChangeSource; $out.Record = Search-ChangeRecord $last $Folder
        }
    }
    if (-not $out.Record) {
        $st = if ($Live -and $Id -notmatch '^\{' -and $Live.Session.Policies["$Id".ToLowerInvariant()]) { Get-AppState $Live.Session $Id }
        $out.Note = if ($st) { Get-NoChangeText $Live.Session $st (Get-Verdict $st (Get-Date)) } else { 'The event log does not contain the start of an installation of this app, so the tool cannot say what it changed.' }
    }
    return $out
}

function Show-ChangeReport {
    # Finds or creates the list of changes for one app, writes the summary and the report, and opens the report. Used by L and T.
    param($Live, [string]$Id, [string]$Folder, [string]$ReportFolder, $Record, [switch]$NoOpen)
    if (-not $Record) { $r = Find-AppChange $Live $Id $Folder; $Record = $r.Record; if (-not $Record) { Write-Wrapped $r.Note '  ' '' 'Yellow'; return } }
    Write-Host ''; Write-Host "  $($Record.Name)" -ForegroundColor White; Write-ChangeSummary $Record
    try { $f = Save-ChangeReport $Record $ReportFolder } catch { Write-Wrapped "The report could not be saved: $($_.Exception.GetBaseException().Message)" '  ' '' 'Yellow'; return }
    Write-Host ''; Write-Host "  Report with all changes: $f" -ForegroundColor Green; Write-Host '  The Excel list (CSV) is next to it.' -ForegroundColor DarkGray
    if (-not $NoOpen) { Start-Process explorer.exe "`"$f`"" }
    return $f
}

