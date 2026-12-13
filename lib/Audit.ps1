# Audit.ps1 - package check of one app, overview of all apps of this device, and the test record for an approval.
# Only reads. A check that could not run is "not checked", never "passed".

$script:CheckRank = @{ High = 0; Medium = 1; Low = 2; Info = 3; Good = 4 }

#region package check

function New-CheckItem {
    param([string]$Area, [ValidateSet('Finding', 'Passed', 'Not checked')][string]$Status, [string]$Severity = 'Info', [string]$Text, [string]$Evidence = '', [string]$Fix = '')
    [pscustomobject]@{ Area = $Area; Status = $Status; Severity = $(if ($Status -eq 'Passed') { 'Good' } elseif ($Status -eq 'Not checked') { 'Info' } else { $Severity }); Text = $Text; Evidence = $Evidence; Fix = $Fix }
}

function Test-SilentCommand {
    # Does an install or uninstall command run without questions? Returns Yes, No or Unknown, and why.
    param([string]$Command, $Type)
    $c = "$Command"
    if (-not $c.Trim()) { return [pscustomobject]@{ Silent = 'No'; Why = 'There is no command.' } }
    if ($c -match '(?i)\bmsiexec(\.exe)?\b') { if ($c -match '(?i)\s/q(n|b-?!?|uiet|r)?\b|\s/passive\b') { return [pscustomobject]@{ Silent = 'Yes'; Why = 'msiexec with /qn or /quiet.' } } else { return [pscustomobject]@{ Silent = 'No'; Why = 'msiexec without /qn: Windows Installer shows its window and waits.' } } }
    if ($c -match '(?i)deploy-application|invoke-appdeploytoolkit') { if ($c -match '(?i)-DeployMode\s+[''"]?Interactive') { return [pscustomobject]@{ Silent = 'No'; Why = 'PSAppDeployToolkit in interactive mode. As SYSTEM nobody sees its dialogs, unless ServiceUI is used.' } } else { return [pscustomobject]@{ Silent = 'Yes'; Why = "PSAppDeployToolkit$(if ($c -match '(?i)-DeployMode\s+[''"]?Silent') { ' with -DeployMode Silent' } else { ', which hides dialogs when no user is signed in' })." } } }
    if ($c -match '(?i)\.(ps1|cmd|bat|vbs)\b|powershell(\.exe)?\s|pwsh(\.exe)?\s') { return [pscustomobject]@{ Silent = 'Unknown'; Why = 'A script runs. Whether it asks questions depends on the script.' } }
    if ($c -match '(?i)(\s|^)(/S|/s|/silent|/verysilent|/quiet|/q|/qn|-s|-silent|--silent|-q|--quiet|/passive|-DeployMode Silent)(\s|$|")') { return [pscustomobject]@{ Silent = 'Yes'; Why = 'The command has a silent switch.' } }
    if ($c -match '(?i)winget\s') { if ($c -match '(?i)--silent|-h\b') { return [pscustomobject]@{ Silent = 'Yes'; Why = 'winget with --silent.' } } else { return [pscustomobject]@{ Silent = 'No'; Why = 'winget without --silent.' } } }
    return [pscustomobject]@{ Silent = 'No'; Why = "No silent switch found.$(if ($Type -and $Type.Silent) { " $($Type.Name): $($Type.Silent)" })" }
}

function Get-PackageCheck {
    # Checks the Intune settings of one app: detection rule, commands, return codes, run context, relations, and what the installation brought.
    param($Analysis)
    $an = $Analysis; $p = $an.State.Policy; $who = Get-AppSource $p
    if (-not $p -or $who -ne 'Intune') { return $null }
    $list = [System.Collections.Generic.List[object]]::new(); $add = { param($x) $list.Add($x) }
    $ex = ConvertFrom-JsonList "$($p.InstallEx)" | Select-Object -First 1
    $type = if ($an.Installer) { $an.Installer } else { Get-InstallerType $p @() $null }
    $rec = $an.Changes; $adv = if ($rec) { try { Get-PackageAdvice $rec } catch { $null } } else { $null }
    $main = if ($rec) { try { Select-MainProgram $rec } catch { $null } } else { $null }
    $c = [Globalization.CultureInfo]::InvariantCulture

    # Last test
    $v = $an.Verdict
    # An uninstall test (intent 4) is judged as an uninstall: no match of the rule is the expected result.
    $un = [int]$an.State.Intent -eq 4
    if ($un -and $v.Status -eq 'SUCCESS') { & $add (New-CheckItem 'Last test' 'Passed' -Text 'The last uninstall on this device worked.' -Evidence $v.Headline) }
    elseif ($un -and $v.Status -eq 'FAILED') { & $add (New-CheckItem 'Last test' 'Finding' 'High' "The last uninstall failed: $($v.Headline)" -Evidence $(if ($v.Code) { "Code $($v.Code.Display)" }) -Fix 'Fix the uninstall command first. The tab Logs & solution shows the steps.') }
    elseif ($v.Status -eq 'SUCCESS' -and $v.Tested) { & $add (New-CheckItem 'Last test' 'Passed' -Text 'The last installation on this device worked.' -Evidence $v.Headline) }
    elseif ($v.Status -eq 'FAILED') { & $add (New-CheckItem 'Last test' 'Finding' 'High' "The last installation failed: $($v.Headline)" -Evidence $(if ($v.Code) { "Code $($v.Code.Display)" }) -Fix 'Fix the error first. The tab Logs & solution shows the steps.') }
    else { & $add (New-CheckItem 'Last test' 'Not checked' -Text "No final result of a test installation on this device yet ($($v.Status.ToLowerInvariant()))." -Fix 'Install the app once on a test device while the tool runs.') }

    # A Store app has no detection rule, no commands and no return codes in the package: WinGet and the Store handle them.
    $store = $type.Key -eq 'Store'
    if ($store) { & $add (New-CheckItem 'Store app' 'Passed' -Text 'Microsoft Store app: Intune installs and removes it with WinGet. Detection rule, commands, return codes and run context come from the Store, so they are not part of this check.' -Evidence $type.Evidence) }

    # Detection rule
    $rules = @(ConvertFrom-JsonList "$($p.DetectionRule)")
    if ($store) { }
    elseif (-not $rules.Count) { & $add (New-CheckItem 'Detection rule' 'Not checked' -Text 'The detection rule is not in the Intune logs of this device.') }
    else {
        $before = $list.Count
        foreach ($r in $rules) {
            $d = ConvertFrom-JsonList "$($r.DetectionText)" | Select-Object -First 1; if (-not $d) { continue }
            $t = [int]$r.DetectionType; $dt = [int]$d.DetectionType
            $isVersion = ($t -eq 0 -and $dt -eq 5) -or ($t -eq 2 -and $dt -eq 4) -or ($t -eq 1 -and $d.ProductVersion)
            $op = if ($t -eq 1) { [int]$d.ProductVersionOperator } else { [int]$d.Operator }
            $val = if ($t -eq 1) { "$($d.ProductVersion)" } else { "$($d.DetectionValue)" }
            if ($isVersion -and $op -eq 1) { & $add (New-CheckItem 'Detection rule' 'Finding' 'Medium' "The rule needs exactly version $val." -Evidence "Operator 'equals' in the rule" -Fix 'Use "Greater than or equal to", so the rule still matches after the app updated itself.') }
            if ($isVersion -and $op -in 4, 5 -and $main -and $main.Version) {
                $a = $null; $b = $null
                if ([version]::TryParse(($val -replace '[^\d\.]', ''), [ref]$a) -and [version]::TryParse(("$($main.Version)" -replace '[^\d\.]', ''), [ref]$b) -and $a -lt $b -and ($a.Major -ne $b.Major -or $a.Minor -ne $b.Minor)) {
                    & $add (New-CheckItem 'Detection rule' 'Finding' 'Medium' "The rule also matches older versions: it needs $val or higher, but the package installs $($main.Version)." -Evidence "Recorded installation: $($main.Name) $($main.Version)" -Fix "Use $($main.Version) in the rule, or devices with an old version count as up to date and get no update.")
                }
            }
            if ($t -eq 3) {
                $sr = @($an.Rules | Where-Object { $_.Type -eq 'Script' } | Select-Object -First 1)
                $sum = if ($sr.Count -and $sr[0].Script) { Get-ScriptSummary $sr[0].Script } else { '' }
                if ($sum -match 'It writes no text') { & $add (New-CheckItem 'Detection rule' 'Finding' 'High' 'The detection script writes no output. Intune then never sees the app as installed.' -Evidence $sum -Fix 'Write text (Write-Output "Detected") and end with exit 0 when the app is found.') }
                if ($an.ScriptRun -and $an.ScriptRun.Error) { & $add (New-CheckItem 'Detection rule' 'Finding' 'High' 'The detection script ended with an error.' -Evidence "AgentExecutor.log: $(Hide-Secret $an.ScriptRun.Error)" -Fix 'Run the script as SYSTEM on a test device and fix the error.') }
            }
        }
        foreach ($r in @($an.Rules | Where-Object { $_.Hint })) {
            $sev = if ($r.Hint -match '32-bit|SYSTEM profile|exists here') { 'High' } else { 'Medium' }
            if ($r.Hint -match 'exactly this version') { continue }
            & $add (New-CheckItem 'Detection rule' 'Finding' $sev $r.Hint -Evidence "$($r.Rule). On the device: $($r.Actual)")
        }
        $installed = -not $un -and ($v.Status -eq 'SUCCESS' -or ($main -and $v.Status -ne 'FAILED'))
        if ($un) { foreach ($r in @($an.Rules | Where-Object { $_.Result -eq 'Match' })) { & $add (New-CheckItem 'Detection rule' 'Finding' 'High' 'The rule still finds the app after the uninstall.' -Evidence "$($r.Rule). On the device: $($r.Actual)" -Fix 'Check that the uninstall command removes what the rule looks for, or fix the rule.') } }
        foreach ($r in @($an.Rules | Where-Object { $_.Result -eq 'No match' -and $_.Type -ne 'Script' -and -not $_.Hint })) {
            if ($installed) { & $add (New-CheckItem 'Detection rule' 'Finding' 'High' 'The rule does not match what was installed.' -Evidence "$($r.Rule). On the device: $($r.Actual)" -Fix 'Open the Changes tab: it suggests a rule from what the installer really wrote.') }
        }
        if (-not $an.Live) { & $add (New-CheckItem 'Detection rule on the device' 'Not checked' -Text 'The logs come from another computer, so the rule was not compared with a device.') }
        elseif ($list.Count -eq $before) { & $add (New-CheckItem 'Detection rule' 'Passed' -Text 'No problem found in the detection rule.' -Evidence ((@($an.Rules | ForEach-Object { "$($_.Rule): $($_.Result)" }) | Select-Object -First 3) -join '; ')) }
    }

    # Install command
    $cmd = "$($p.InstallCommandLine)"
    if ($store) { }
    elseif (-not $cmd.Trim()) { & $add (New-CheckItem 'Install command' 'Not checked' -Text 'The install command is not in the Intune logs of this device.') }
    else {
        $before = $list.Count; $shown = Hide-Secret $cmd
        if ($shown -ne $cmd) { & $add (New-CheckItem 'Install command' 'Finding' 'High' 'The install command contains a password or key in readable form. Everybody who can read the app in Intune or the logs of a device can see it. It is masked here.' -Evidence $shown -Fix 'Move the secret into the package (encrypted file, or a script that reads it at run time), or use a license file.') }
        $sil = Test-SilentCommand $cmd $type
        if ($sil.Silent -eq 'No') { & $add (New-CheckItem 'Install command' 'Finding' 'High' 'The install command is not silent.' -Evidence "$shown. $($sil.Why)" -Fix $(if ($type.Silent) { "Silent switch for $($type.Name): $($type.Silent)" } else { 'Add the silent switch of the manufacturer and test it as SYSTEM.' })) }
        elseif ($sil.Silent -eq 'Unknown') { & $add (New-CheckItem 'Install command' 'Not checked' -Text "Silent or not: $($sil.Why)") }
        $setup = [IO.Path]::GetFileName("$($p.SetUpFilePath)")
        $named = @([regex]::Matches($cmd, '(?i)[\w\-\.\(\) ]+?\.(msi|exe|ps1|cmd|bat|msix|appx|msixbundle|vbs)\b') | ForEach-Object { [IO.Path]::GetFileName($_.Value.Trim().Trim('"')) } | Where-Object { $_ -notmatch '(?i)^(msiexec|powershell|pwsh|cmd|cscript|wscript|serviceui(_x64)?)\.exe$' })
        if ($setup -and $named.Count -and -not ($named | Where-Object { $_ -ieq $setup }) -and $setup -match '(?i)\.(msi|exe|ps1|cmd|bat)$') {
            & $add (New-CheckItem 'Install command' 'Finding' 'Medium' "The command starts $($named[0]), but the setup file of the package is $setup." -Evidence $shown -Fix 'Check that this file is in the package and that the name is spelled the same, also upper and lower case in scripts.')
        }
        if ($type.Key -eq 'MSI' -and $cmd -notmatch '(?i)/l\*?v?x?\*?\s') { & $add (New-CheckItem 'Install command' 'Finding' 'Low' 'msiexec writes no log, so a failure cannot be analysed later.' -Evidence $shown -Fix "Add /l*v `"C:\Windows\Logs\Software\<name>.log`".") }
        if ($type.Key -eq 'Inno' -and $cmd -notmatch '(?i)/LOG') { & $add (New-CheckItem 'Install command' 'Finding' 'Low' 'Inno Setup writes no log without /LOG.' -Evidence $shown -Fix $type.LogSwitch) }
        if ($list.Count -eq $before) { & $add (New-CheckItem 'Install command' 'Passed' -Text "Silent: $($sil.Why)" -Evidence $shown) }
    }

    # Uninstall command
    $un = "$($p.UninstallCommandLine)"
    if ($store) { }
    elseif (-not $un.Trim()) { & $add (New-CheckItem 'Uninstall command' 'Finding' 'High' 'The app has no uninstall command.' -Fix $(if ($type.Uninstall) { "Typical for $($type.Name): $($type.Uninstall)" } else { 'Add the silent uninstall command of the manufacturer.' })) }
    else {
        $us = Test-SilentCommand $un $type; $ushow = Hide-Secret $un
        if ($us.Silent -eq 'No') { & $add (New-CheckItem 'Uninstall command' 'Finding' 'High' 'The uninstall command is not silent.' -Evidence "$ushow. $($us.Why)" -Fix $(if ($type.Uninstall) { "Typical for $($type.Name): $($type.Uninstall)" } else { 'Add the silent switch of the manufacturer.' })) }
        elseif ($un -match '(?i)msiexec' -and $un -notmatch '(?i)/x\b|/uninstall\b') { & $add (New-CheckItem 'Uninstall command' 'Finding' 'High' 'The uninstall command runs msiexec without /x.' -Evidence $ushow -Fix 'msiexec /x "{product code}" /qn /norestart') }
        else { & $add (New-CheckItem 'Uninstall command' 'Passed' -Text "Silent: $($us.Why)" -Evidence $ushow) }
    }
    $left = if ($rec -and $rec.Action -eq 'Uninstall' -and $adv) { @($adv.Checks | Where-Object { $_.Text -match '^Left behind|Still active' }) } else { $null }
    if ($null -eq $left) { & $add (New-CheckItem 'Left behind after uninstall' 'Not checked' -Text 'No recorded uninstallation. Uninstall the app once while the tool runs.') }
    elseif ($left.Count) { foreach ($x in $left) { & $add (New-CheckItem 'Left behind after uninstall' 'Finding' 'Medium' $x.Text -Evidence 'Recorded uninstallation') } }
    else { & $add (New-CheckItem 'Left behind after uninstall' 'Passed' -Text 'Nothing that the installation had brought was left.' -Evidence 'Recorded uninstallation') }

    # Return codes and restart
    $codes = @(ConvertFrom-JsonList "$($p.ReturnCodes)")
    if ($store) { }
    elseif (-not "$($p.ReturnCodes)".Trim()) { & $add (New-CheckItem 'Return codes' 'Not checked' -Text 'The return codes are not in the Intune logs of this device.') }
    elseif (-not $codes.Count) { & $add (New-CheckItem 'Return codes' 'Finding' 'High' 'The app has no return codes. Every exit code then counts as a failure.' -Fix 'Add the default codes: 0 and 1707 success, 3010 soft reboot, 1641 hard reboot, 1618 retry.') }
    else {
        $map = @{}; foreach ($x in $codes) { $map["$($x.ReturnCode)"] = [int]$x.Type }
        $want = [ordered]@{ '0' = 1; '1707' = 1; '3010' = 2; '1641' = 3; '1618' = 4 }; $miss = @($want.Keys | Where-Object { -not $map.ContainsKey($_) })
        $typeName = @{ 0 = 'failed'; 1 = 'success'; 2 = 'soft reboot'; 3 = 'hard reboot'; 4 = 'retry' }
        $wrong = @($want.Keys | Where-Object { $map.ContainsKey($_) -and $map[$_] -eq 0 })
        if ($wrong.Count) { & $add (New-CheckItem 'Return codes' 'Finding' 'High' "These codes count as failure: $($wrong -join ', ')." -Evidence (($codes | ForEach-Object { "$($_.ReturnCode)=$($typeName[[int]$_.Type])" }) -join ', ') -Fix 'Set them back to the default meaning.') }
        if ($miss.Count) { & $add (New-CheckItem 'Return codes' 'Finding' 'Low' "Default return codes missing: $($miss -join ', ')." -Evidence (($codes | ForEach-Object { "$($_.ReturnCode)=$($typeName[[int]$_.Type])" }) -join ', ') -Fix 'Add them, unless the installer uses these numbers in another meaning.') }
        $a = if ($an.State.Attempts.Count) { $an.State.Attempts[$an.State.Attempts.Count - 1] } else { $null }; $run = if ($a -and $a.Runs.Count) { $a.Runs[$a.Runs.Count - 1] } else { $null }
        if ($run -and $null -ne $run.ExitCode -and -not $map.ContainsKey("$($run.ExitCode)") -and "$($run.ExitCode)" -ne '0') { & $add (New-CheckItem 'Return codes' 'Finding' 'Info' "The last exit code $($run.ExitCode) is not in the list, so Intune counted it as a failure." -Evidence 'Last run in the Intune log' -Fix 'Add it only if the manufacturer documents it as success.') }
        $rb = if ($ex) { [int]$ex.DeviceRestartBehavior } else { -1 }
        if ($rb -eq 3) { & $add (New-CheckItem 'Restart' 'Finding' 'Medium' 'Intune restarts the device after every installation of this app.' -Evidence 'Device restart behavior: Intune will force a mandatory device restart' -Fix 'Use "Determine behavior based on return codes", unless the app always needs a restart.') }
        if ($rb -eq 1 -and $type.Key -eq 'MSI' -and $cmd -notmatch '(?i)/norestart|REBOOT=ReallySuppress') { & $add (New-CheckItem 'Restart' 'Finding' 'Medium' 'The MSI can restart the device by itself during working time.' -Evidence 'Device restart behavior: App install may force a device restart, and no /norestart in the command' -Fix 'Add /norestart and let Intune handle the restart with return code 3010.') }
        if (-not ($list | Where-Object { $_.Area -in 'Return codes', 'Restart' })) { & $add (New-CheckItem 'Return codes' 'Passed' -Text 'The default return codes are set, and the restart behavior fits.' -Evidence (($codes | ForEach-Object { "$($_.ReturnCode)=$($typeName[[int]$_.Type])" }) -join ', ')) }
    }

    # SYSTEM or user
    if ($store) { }
    elseif ($ex) {
        $asUser = [int]$ex.RunAs -eq 0; $before = $list.Count
        $machine = @($an.Rules | Where-Object { $_.Rule -match '(?i)HKEY_LOCAL_MACHINE|HKLM|%ProgramFiles|Program Files|%windir%|Product code' })
        if ($asUser -and $machine.Count) { & $add (New-CheckItem 'Run as' 'Finding' 'Medium' 'The app installs as the signed-in user, but the detection rule looks in a place for all users. A standard user cannot write there.' -Evidence "Install behavior: User. Rule: $($machine[0].Rule)" -Fix 'Use install behavior System, or a detection rule in the profile of the user.') }
        if ($adv) { foreach ($x in @($adv.Checks | Where-Object { $_.Text -match '^In the profile of SYSTEM' })) { & $add (New-CheckItem 'Run as' 'Finding' 'Medium' $x.Text -Evidence 'Recorded installation' -Fix 'Install user parts with Active Setup or a user script, or let the app install as User.') } }
        if ($list.Count -eq $before) { & $add (New-CheckItem 'Run as' 'Passed' -Text "Install behavior $(if ($asUser) { 'User' } else { 'System' }) fits the detection rule$(if ($adv) { ' and the recorded files' })." -Evidence "RunAs=$([int]$ex.RunAs)") }
    } else { & $add (New-CheckItem 'Run as' 'Not checked' -Text 'The install behavior is not in the Intune logs of this device.') }

    # Requirements, dependencies and supersedence
    $rel = @($p.FlatDependencies | Where-Object { $_ -and $_.ChildId -and $_.AppId -eq $an.State.Id })
    $both = @($rel | Group-Object ChildId | Where-Object { @($_.Group | ForEach-Object { [int]$_.Type } | Select-Object -Unique).Count -gt 1 })
    $unknown = @($an.Related | Where-Object { $_.Name -eq 'Unknown app' -and $_.Kind -eq 'Depends on' })
    if ($both.Count) { & $add (New-CheckItem 'Relations' 'Finding' 'High' 'The app depends on an app and also replaces it. Intune installs it and removes it again.' -Evidence "App ID $($both[0].Name)" -Fix 'Remove one of the two relations.') }
    if ($unknown.Count) { & $add (New-CheckItem 'Relations' 'Finding' 'Medium' "This device has no details of $(Format-Count $unknown.Count 'dependency'). The dependency may be missing or not assigned." -Evidence (($unknown | ForEach-Object { $_.Id }) -join ', ') -Fix 'Check in Intune that the dependency exists and is set to install automatically.') }
    if ($an.State.Applicability -and $an.State.Applicability -ne 'Applicable' -and $v.Stage -eq 'Requirements') { & $add (New-CheckItem 'Requirements' 'Finding' 'High' "The device does not meet the requirements: $($an.State.Applicability)." -Evidence $v.Headline -Fix 'Compare the requirement rules with the test device.') }
    if (-not ($list | Where-Object { $_.Area -in 'Relations', 'Requirements' })) { & $add (New-CheckItem 'Requirements and relations' 'Passed' -Text "$(if ($rel.Count) { "$(Format-Count $rel.Count 'relation') found, none blocks another." } else { 'No dependency or supersedence.' })$(if ($an.State.Applicability -eq 'Applicable') { ' The device meets the requirements.' })") }

    # What the installation brought: signatures, runtimes, time
    if ($un) { & $add (New-CheckItem 'Signatures and files' 'Not checked' -Text 'Not checked in an uninstall run. The install run checks the files and signatures.') }
    elseif ($adv) {
        foreach ($x in @($adv.Checks | Where-Object { $_.Text -match '^Without a signature' })) { & $add (New-CheckItem 'Signatures' 'Finding' 'Low' $x.Text -Evidence 'Recorded installation' -Fix 'Ask the security team if App Control or AppLocker allows these files.') }
        if (-not ($list | Where-Object { $_.Area -eq 'Signatures' })) { & $add (New-CheckItem 'Signatures' 'Passed' -Text 'All new programs and DLLs are signed.' -Evidence 'Recorded installation') }
        foreach ($x in @($adv.Checks | Where-Object { $_.Level -eq 'Warn' -and $_.Text -match '^(Written after|The installer ran, but no new|The installation took|The app brings its own updater|Shared files were replaced|Installs certificates|Opens the firewall)' })) { & $add (New-CheckItem 'Installation' 'Finding' 'Medium' $x.Text -Evidence 'Recorded installation') }
    } else { & $add (New-CheckItem 'Signatures and files' 'Not checked' -Text 'No recorded installation of this app. Install it once while the tool runs, then the files, signatures and services are checked.') }
    if ($an.Suspect -and $an.Suspect.Named -and $an.Suspect.Kind -in 'Missing', 'Component', 'Version', 'RegisterNeeds') { & $add (New-CheckItem 'Runtimes' 'Finding' 'High' $an.Suspect.Line -Evidence $an.Suspect.Source -Fix (@($an.Suspect.Fix) | Select-Object -First 1)) }
    $a = if ($an.State.Attempts.Count) { $an.State.Attempts[$an.State.Attempts.Count - 1] } else { $null }; $run = if ($a -and $a.Runs.Count) { $a.Runs[$a.Runs.Count - 1] } else { $null }
    $limit = if ($ex) { [int]$ex.MaxRunTimeInMinutes } else { 0 }
    if (-not $un -and $run -and $run.ExitTime -and $a.Start -and $limit) {
        $min = ($run.ExitTime - $a.Start).TotalMinutes
        if ($min -gt 0.6 * $limit) { & $add (New-CheckItem 'Install time' 'Finding' 'Medium' "The installation took $([math]::Round($min)) of $limit allowed minutes." -Evidence "Started $($a.Start.ToString('HH:mm', $c)), exit code at $($run.ExitTime.ToString('HH:mm', $c))" -Fix "Raise 'Installation time required' in Intune for slower devices.") }
        else { & $add (New-CheckItem 'Install time' 'Passed' -Text "The installation took $(if ($min -lt 1) { 'less than a minute' } else { (Format-Count ([int][math]::Round($min)) 'minute') }) of $limit allowed." ) }
    }

    # Lifecycle: one install is not enough. A package is ready only when install and uninstall were both tested.
    if (-not $store) {
        $runs = @(try { Get-TestRecord -App $an.State.Name } catch { @() })
        $okIn = @($runs | Where-Object { $_.Result -eq 'SUCCESS' -and "$($_.Headline)" -notmatch '(?i)removed|uninstall' }).Count -or ($v.Status -eq 'SUCCESS' -and $v.Tested -and -not $un)
        $okUn = @($runs | Where-Object { $_.Result -eq 'SUCCESS' -and "$($_.Headline)" -match '(?i)removed|uninstall' }).Count -or ($un -and $v.Status -eq 'SUCCESS')
        $miss = @($(if (-not $okIn) { 'a successful install' }), $(if (-not $okUn) { 'a successful uninstall' }), $(if (-not $rec) { 'a recorded installation' }) | Where-Object { $_ })
        if ($miss.Count) { & $add (New-CheckItem 'Lifecycle' 'Not checked' -Text "Still missing: $($miss -join ', '). Test install, uninstall and reinstall while the tool runs.") }
        else { & $add (New-CheckItem 'Lifecycle' 'Passed' -Text 'Install and uninstall were both tested successfully.' -Evidence 'Saved test runs') }
    }

    $items = @($list | Sort-Object @{ e = { if ($_.Status -eq 'Finding') { 0 } elseif ($_.Status -eq 'Not checked') { 1 } else { 2 } } }, @{ e = { $script:CheckRank[$_.Severity] } })
    $high = @($items | Where-Object { $_.Status -eq 'Finding' -and $_.Severity -eq 'High' }).Count
    $mid = @($items | Where-Object { $_.Status -eq 'Finding' -and $_.Severity -eq 'Medium' }).Count
    $open = @($items | Where-Object { $_.Status -eq 'Not checked' -and $_.Area -in 'Last test', 'Detection rule', 'Install command', 'Return codes', 'Run as', 'Lifecycle', 'Left behind after uninstall', 'Signatures and files' }).Count
    $answer = if ($high) { 'Not ready' } elseif ($mid -or $open) { 'Ready with remarks' } else { 'Ready for production' }
    $why = if ($high) { "$(Format-Count $high 'serious finding') must be fixed first." } elseif ($mid) { "$(Format-Count $mid 'finding') should be fixed or accepted." } elseif ($open) { "$(Format-Count $open 'important check') could not run." } else { 'No serious finding, and the important checks ran.' }
    [pscustomobject]@{ Answer = $answer; Why = $why; Items = $items; High = $high; Medium = $mid; NotChecked = @($items | Where-Object { $_.Status -eq 'Not checked' }).Count; App = $an.State.Name }
}

function Get-CheckBlock {
    # The package check for the window.
    param($Check)
    if (-not $Check) { return }
    $tone = switch ($Check.Answer) { 'Not ready' { 'Bad' } 'Ready with remarks' { 'Warn' } default { 'Good' } }
    New-Block 'Package check' @(
        New-Line "$($Check.Answer). $($Check.Why)" -Tone $tone -Sub 'Checked from the Intune settings in the logs, the test on this device and the recorded changes.'
        foreach ($i in $Check.Items) {
            $t = switch ($i.Status) { 'Finding' { switch ($i.Severity) { 'High' { 'Bad' } 'Medium' { 'Warn' } default { '' } } } 'Passed' { 'Good' } default { 'Dim' } }
            $mark = switch ($i.Status) { 'Finding' { $i.Severity } 'Passed' { 'OK' } default { 'Not checked' } }
            New-Line "$($i.Area): $($i.Text)" -Tone $t -Mark $mark -Sub ((@($(if ($i.Evidence) { "Evidence: $($i.Evidence)" }), $(if ($i.Fix) { "Fix: $($i.Fix)" })) | Where-Object { $_ }) -join '   ')
        })
}

function Add-CheckSection {
    param($Html, $Check)
    if (-not $Check) { return }
    $e = { param($x) Protect-Html "$x" }
    $cls = switch ($Check.Answer) { 'Not ready' { 't-Bad' } 'Ready with remarks' { 't-Warn' } default { 't-Good' } }
    [void]$Html.AppendLine("<section><h2>Package check</h2><p class=`"$cls`"><b>$(& $e $Check.Answer).</b> $(& $e $Check.Why)</p><div class=`"scroll`"><table><tr><th>Area</th><th>Result</th><th>Finding</th><th>Evidence</th><th>Fix</th></tr>")
    foreach ($i in $Check.Items) {
        $c = switch ($i.Status) { 'Finding' { switch ($i.Severity) { 'High' { 't-Bad' } 'Medium' { 't-Warn' } default { '' } } } 'Passed' { 't-Good' } default { 'dim' } }
        [void]$Html.AppendLine("<tr><td>$(& $e $i.Area)</td><td class=`"n $c`">$(& $e $(if ($i.Status -eq 'Finding') { $i.Severity } else { $i.Status }))</td><td>$(& $e $i.Text)</td><td>$(& $e $i.Evidence)</td><td>$(& $e $i.Fix)</td></tr>")
    }
    [void]$Html.AppendLine('</table></div></section>')
}

function Get-CheckText {
    param($Check)
    if (-not $Check) { return '' }
    $o = New-Object System.Collections.Generic.List[string]; $o.Add("PACKAGE CHECK: $($Check.Answer). $($Check.Why)")
    foreach ($i in $Check.Items) { $o.Add("- [$(if ($i.Status -eq 'Finding') { $i.Severity } else { $i.Status })] $($i.Area): $($i.Text)$(if ($i.Evidence) { " Evidence: $($i.Evidence)" })$(if ($i.Fix) { " Fix: $($i.Fix)" })") }
    return ($o -join "`r`n")
}

#endregion
#region device overview

function Get-OverviewBucket {
    param([string]$Status)
    switch ($Status) { 'SUCCESS' { 'Works' } 'FAILED' { 'Failed' } { $_ -in 'IN PROGRESS', 'NEW', 'WAITING' } { 'Waiting' } { $_ -in 'NOT APPLICABLE', 'NOT ASSIGNED', 'REPLACED' } { 'Not for this device' } default { 'Unclear' } }
}

function Get-DeviceOverview {
    # All apps of the live list: how many work, failed, wait or are unclear, grouped by reason, and which to look at first.
    param([object[]]$Rows, [datetime]$Now = (Get-Date))
    $c = [Globalization.CultureInfo]::InvariantCulture
    $items = @(foreach ($r in $Rows) {
            if (-not $r) { continue }
            $b = Get-OverviewBucket "$($r.Status)"
            $reason = ("$($r.Text)" -replace '\{?[0-9a-fA-F]{8}-[0-9a-fA-F-]{27,}\}?', '' -replace '\s+', ' ').Trim(); if (-not $reason) { $reason = "$($r.Status)".ToLowerInvariant() }
            $group = ($reason -replace '\d{1,2}:\d\d(:\d\d)?', '' -replace '\b\d+ ?(min|minutes|%|s)\b', '' -replace '\s+', ' ').Trim()
            [pscustomobject]@{ Key = $r.Key; Name = $r.Name; Kind = $r.Kind; Status = "$($r.Status)"; Bucket = $b; Reason = $reason; Group = $group; Time = $r.Time
                Old = ($b -eq 'Waiting' -and $r.Time -and $r.Time -lt $Now.AddHours(-1)) }
        })
    $order = 'Failed', 'Waiting', 'Unclear', 'Works', 'Not for this device'
    $counts = [ordered]@{}; foreach ($o in $order) { $counts[$o] = @($items | Where-Object { $_.Bucket -eq $o }).Count }
    $groups = @($items | Group-Object Bucket, Group | ForEach-Object { [pscustomobject]@{ Bucket = $_.Group[0].Bucket; Reason = $_.Group[0].Group; Count = $_.Count; Apps = @($_.Group | ForEach-Object { $_.Name }) } } | Sort-Object @{ e = { [array]::IndexOf($order, $_.Bucket) } }, @{ e = { $_.Count }; Descending = $true })
    $first = @(@($items | Where-Object { $_.Bucket -eq 'Failed' } | Sort-Object Time -Descending) + @($items | Where-Object { $_.Old } | Sort-Object Time) + @($items | Where-Object { $_.Bucket -eq 'Unclear' }) | Select-Object -First 8)
    [pscustomobject]@{ Counts = $counts; Groups = $groups; First = $first; Items = $items; When = $Now.ToString('yyyy-MM-dd HH:mm', $c); Total = $items.Count }
}

function Get-OverviewBlock {
    param($Overview)
    $o = $Overview; $c = [Globalization.CultureInfo]::InvariantCulture
    New-Block 'This device' @(New-Line ((@($o.Counts.Keys | ForEach-Object { "$($o.Counts[$_]) $($_.ToLowerInvariant())" })) -join ', ') -Sub "$(Format-Count $o.Total 'app') in the live list, $($o.When)")
    New-Block 'Look at these first' @(foreach ($x in $o.First) { New-Line $x.Name -Tone $(if ($x.Bucket -eq 'Failed') { 'Bad' } else { 'Warn' }) -Sub "$($x.Bucket)$(if ($x.Old) { ', for more than an hour' }): $($x.Reason)" -Mark $(if ($x.Time) { $x.Time.ToString('d MMM HH:mm', $c) } else { '' }) })
    New-Block 'By reason' @(foreach ($g in $o.Groups) { New-Line "$($g.Bucket): $($g.Reason)" -Mark "$($g.Count)" -Tone $(switch ($g.Bucket) { 'Failed' { 'Bad' } 'Works' { 'Good' } 'Waiting' { '' } default { 'Dim' } }) -Sub ((@($g.Apps | Select-Object -First 5) -join ', ') + $(if ($g.Apps.Count -gt 5) { " and $($g.Apps.Count - 5) more" })) })
}

function Export-DeviceOverview {
    # HTML and CSV of the overview. Returns the HTML file.
    param($Overview, [string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder -Force) }
    $o = $Overview; $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss'); $base = Join-Path $Folder "Device overview $stamp"
    $o.Items | Sort-Object @{ e = { [array]::IndexOf(@('Failed', 'Waiting', 'Unclear', 'Works', 'Not for this device'), $_.Bucket) } }, Name | Select-Object Name, Kind, Bucket, Status, Reason, @{ n = 'Time'; e = { if ($_.Time) { $_.Time.ToString('yyyy-MM-dd HH:mm:ss') } } } | Export-Csv -LiteralPath "$base.csv" -NoTypeInformation -Encoding UTF8
    $h = New-Object System.Text.StringBuilder; $e = { param($x) Protect-Html "$x" }
    [void]$h.AppendLine((Get-ReportHead 'Device overview'))
    [void]$h.AppendLine("<h1>Device overview</h1><p class=`"dim`">$(& $e $o.When). $(Format-Count $o.Total 'app').</p><section><h2>Counts</h2><table><tr>$(($o.Counts.Keys | ForEach-Object { "<th>$(& $e $_)</th>" }) -join '')</tr><tr>$(($o.Counts.Keys | ForEach-Object { '<td class="n">' + $o.Counts[$_] + '</td>' }) -join '')</tr></table></section>")
    [void]$h.AppendLine('<section><h2>Look at these first</h2><ul>'); foreach ($x in $o.First) { [void]$h.AppendLine("<li><b>$(& $e $x.Name)</b>: $(& $e $x.Bucket), $(& $e $x.Reason)</li>") }; [void]$h.AppendLine('</ul></section>')
    [void]$h.AppendLine('<section><h2>By reason</h2><div class="scroll"><table><tr><th>Group</th><th>Reason</th><th>Apps</th></tr>')
    foreach ($g in $o.Groups) { [void]$h.AppendLine("<tr><td>$(& $e $g.Bucket)</td><td>$(& $e $g.Reason)</td><td>$(& $e ($g.Apps -join ', '))</td></tr>") }
    [void]$h.AppendLine('</table></div></section></main></body></html>')
    [IO.File]::WriteAllText("$base.html", $h.ToString(), (New-Object Text.UTF8Encoding $false))
    return "$base.html"
}

#endregion
#region test record

function Get-TestRecord {
    # Saved test runs, newest first: app, version, date, computer, result, exit code, time, findings, note.
    param([string]$App = '', [int]$Max = 200)
    if (-not $script:DbPath) { return @() }
    try {
        $rows = @(Invoke-Db { param($sql) if ($App) { & $sql 'SELECT * FROM TestRun WHERE AppKey = ? ORDER BY Started DESC LIMIT ?' (Get-AppKey $App) $Max } else { & $sql 'SELECT * FROM TestRun ORDER BY Started DESC LIMIT ?' $Max } })
        return $rows
    } catch { Write-ToolError 'Test record' $_; return @() }
}

function Set-TestNote {
    param([string]$AttemptKey, [string]$Note)
    if (-not $script:DbPath -or -not $AttemptKey) { return $false }
    $t = Protect-Text ("$Note".Trim()) $script:DbWords -KeepId; if ($t.Length -gt 500) { $t = $t.Substring(0, 500) }
    try { Invoke-Db { param($sql) & $sql 'UPDATE TestRun SET Note = ? WHERE AttemptKey = ?' $t $AttemptKey } | Out-Null; return $true } catch { Write-ToolError 'Test note' $_; return $false }
}

function Get-TestRecordBlock {
    param([object[]]$Rows)
    if (-not @($Rows).Count) { New-Block 'Test record' @(New-Line 'No test run saved yet. Tested results are saved when an app finished on this device.' -Tone 'Dim'); return }
    New-Block 'Test record' @(foreach ($r in $Rows) {
            New-Line "$($r.Name)$(if ($r.Version) { " $($r.Version)" }): $($r.Result)" -Tone $(if ($r.Result -eq 'SUCCESS') { 'Good' } else { 'Bad' }) -Mark ("$($r.Started)".Substring(0, [math]::Min(16, "$($r.Started)".Length))) -Sub ((@("computer $($r.Computer)", $(if ("$($r.ExitCode)") { "exit code $($r.ExitCode)" }), $(if ("$($r.Minutes)") { "$($r.Minutes) min" }), $(if ($r.Findings) { $r.Findings }), $(if ($r.Note) { "note: $($r.Note)" })) | Where-Object { $_ }) -join ', ')
        })
}

function Export-TestRecord {
    # A page for the approval: every test run, and lines for the names and signatures.
    param([object[]]$Rows, [string]$Folder, [string]$App = '')
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder -Force) }
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss'); $file = Join-Path $Folder "Test record $(if ($App) { "$(Get-SafeName $App) " })$stamp.html"
    $h = New-Object System.Text.StringBuilder; $e = { param($x) Protect-Html "$x" }
    [void]$h.AppendLine((Get-ReportHead 'Test record'))
    [void]$h.AppendLine("<h1>Test record$(if ($App) { ": $(& $e $App)" })</h1><p class=`"dim`">Created $(& $e (Get-Date).ToString('yyyy-MM-dd HH:mm')). Results as Intune logged them on the test devices.</p>")
    [void]$h.AppendLine('<section><div class="scroll"><table><tr><th>App</th><th>Version</th><th>Date</th><th>Computer</th><th>Result</th><th>Exit code</th><th>Minutes</th><th>Findings</th><th>Note</th></tr>')
    foreach ($r in $Rows) { [void]$h.AppendLine("<tr><td>$(& $e $r.Name)</td><td>$(& $e $r.Version)</td><td class=`"n`">$(& $e $r.Started)</td><td>$(& $e $r.Computer)</td><td class=`"n $(if ($r.Result -eq 'SUCCESS') { 't-Good' } else { 't-Bad' })`">$(& $e $r.Result)</td><td class=`"n`">$(& $e $r.ExitCode)</td><td class=`"n`">$(& $e $r.Minutes)</td><td>$(& $e $r.Findings)$(if ($r.Headline -and $r.Result -ne 'SUCCESS') { '<br>' + (& $e $r.Headline) })</td><td>$(& $e $r.Note)</td></tr>") }
    if (-not @($Rows).Count) { [void]$h.AppendLine('<tr><td colspan="9" class="dim">No test run saved yet.</td></tr>') }
    [void]$h.AppendLine('</table></div></section>')
    [void]$h.AppendLine('<section><h2>Approval</h2><table class="sign"><tr><td>Tested by</td><td class="line"></td><td>Date</td><td class="line"></td></tr><tr><td>Approved by</td><td class="line"></td><td>Date</td><td class="line"></td></tr><tr><td>Decision</td><td colspan="3">[ ] Ready for production &nbsp; [ ] Ready with remarks &nbsp; [ ] Not ready</td></tr></table></section>')
    [void]$h.AppendLine('<style>.sign td{padding:14px 8px}.sign td.line{border-bottom:1px solid currentColor;min-width:220px}</style></main></body></html>')
    [IO.File]::WriteAllText($file, $h.ToString(), (New-Object Text.UTF8Encoding $false))
    return $file
}

function Get-TestVersion {
    # The version of a test: from the name of the app, else from the installed program.
    param($Analysis)
    if ("$($Analysis.State.Name)" -match '(?<![\w.])v?(\d+(?:\.\d+){1,3})(?![\w.])') { return $Matches[1] }
    $i = @($Analysis.Installed | Where-Object { $_.Version } | Select-Object -First 1); if ($i.Count) { return "$($i[0].Version)" }
    return ''
}

#endregion

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBqSlXI3zsPI37v
# 98MSoc/YcsLs9bH2fRWUc4Xl02fxCKCCBBEwggQNMIICdaADAgECAgkA/cDR8bL0
# YiAwDQYJKoZIhvcNAQELBQAwKTEnMCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAo
# c2VsZi1zaWduZWQpMB4XDTI2MTIxMjA4Mjk1M1oXDTMxMTIxMzA4Mjk1M1owKTEn
# MCUGA1UEAxMeSW50dW5lIEFwcCBXYXRjaCAoc2VsZi1zaWduZWQpMIIBojANBgkq
# hkiG9w0BAQEFAAOCAY8AMIIBigKCAYEA27CJxI4me+XvaIJqj5+aFGaUipNFzkS2
# cWe4TsjC8tCpDhZU49zFwjHspUSIJ3Qi78dhqzK45KLGCPh+5xOlVJbgBNFYIb6i
# TInpCAJeCQm69aTVJnR8wuU898xETfqGYJQfCOf85fqJaGFn2OQYYhrviVEHMgh7
# DcX+eKQDAsML7EfTAy/n3KdFWt6Tbes9n0UdWoahACpxjWuRi2voYbAx24MjBKV0
# iG3pejQuD5pKeFsVfQ8Bx81NjNqftXv92a9Ru4iIwPfZ7QvXp9TdNwQQZBCIyp+8
# Nvll47f9QcyNRWx18ixBEOVnnlM4P/cS+/BjhOKtNl/1NUC2M6jxCq7pLJRFpKRO
# 85gCi0+UsqoCO7cN1tWPS69wcBrI/cBqQxq6WM/Jo1WF8DzmNpQtuELhavLLParC
# bl2RFqFxbSY2D1ehieIdD02ak/t1uGsQz0yZigCM+uwHyM5TfLisVO4Z4BS4l+f2
# 9bI+8FiJ/5cqV/UMuhykYbL0wN22CXqRAgMBAAGjODA2MAwGA1UdEwEB/wQCMAAw
# DgYDVR0PAQH/BAQDAgeAMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMDMA0GCSqGSIb3
# DQEBCwUAA4IBgQDBSkVyY4XMKfWQ5aLfJv7iVI00nYunayfPeQ3nK5Dvwiv2Mpaq
# XNAWNSZBLqknfl6hTs1FMu23XP6Nhi4QO2x0RchVNMlPIwyYYLDZGiikl5IPmBIo
# e4s9/pNLeLP0X/Id3R8CsPCG9/Md6Q9L8tvwWX5OHeLsLWOwviMmXdU6NyRENxQy
# pNrncBUeWaZxC+h2s7CGLUfl/otwx5ZpJv+0S96wDwDmIJ9Ck7CrfBvG/zw1Jjp/
# eiDa7fAZfgUywi6lyo/30ZSpp5jitbnx6Vkq+fKdmbHif1JVCv8TFd1nzF/5vTso
# Gtdd6N6GXzghAZFiUzM8Mqk4pQOQNQN1MEzSdAHOK/igNE411ILzyr1Bh4f51oNg
# KIjYtIm5fm6Q5gNPBQJzu0wjcF5qaw26iHk3RqT1wVowwxD6rSnGcgTQxotEUerF
# JQ5JQJIweHDjf0rfHJH87+09nLmGQFAnOnHAZJJ6XN8IwyheQiq8jGNFrc0SRm1T
# xkDVdY2JzIV8gUYxggJoMIICZAIBATA2MCkxJzAlBgNVBAMTHkludHVuZSBBcHAg
# V2F0Y2ggKHNlbGYtc2lnbmVkKQIJAP3A0fGy9GIgMA0GCWCGSAFlAwQCAQUAoIGE
# MBgGCisGAQQBgjcCAQwxCjAIoAKAAKECgAAwGQYJKoZIhvcNAQkDMQwGCisGAQQB
# gjcCAQQwHAYKKwYBBAGCNwIBCzEOMAwGCisGAQQBgjcCARUwLwYJKoZIhvcNAQkE
# MSIEIC7EYkw5N07FObnCAh7G8fUGYxx6wgKCmxIZsLLPkCVCMA0GCSqGSIb3DQEB
# AQUABIIBgLz6d6RA5ZsGaJqm93PmScne+Eu2EXW/7c7wJJz2VYpY37U30iAwg+Ap
# N8KiwYmQwmLIQACFLr2OHjbSUzqYHbkIge/ViyuJlTs+qQ2n7gyiHWuRTNkOYXl/
# 1U6gnVMXd93evdVURFnWgGRlUAcVnEZlq+dknGEcoXAjYR5e3DCk3dSdhWWyxbgi
# X8FY4lv4HLCFgv0qi7y8SbR6mo/zajM+N4BzSvtsJweUMapVG91WEdaJHWQjP3cp
# 69GzBcukVRZkwgQ2CG97v2pvTUKDL2ko9c0UJHiNgWzf7xz6JBivbbYr9qTrStce
# Y5LfftojSaWIuIaj8NPRbdUqxfSER5dpui42o8+HdTyrG1WCzkpdGUFAv9nffJ6p
# W+2akKYMbGfLsfxQhqAC50zFQlSgELLDaZ57D29ipHw4ky/75e4nvSgRS6YK2iUM
# FHmN7DbdS6DVwgavei1qhcfcy96ALX8S7m7HDrj6wjeqVIUJ9olo5M+KVGUyOTDN
# 5VwmkujlOg==
# SIG # End signature block
