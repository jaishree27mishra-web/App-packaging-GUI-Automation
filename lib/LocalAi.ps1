# LocalAi.ps1 - optional: sets up an AI model that runs on this device (Microsoft Foundry Local). No sign-in, nothing is sent out.
# Nothing is installed or downloaded without a yes. winget installs the program, the program downloads the model from Microsoft.
# The tool saves only the name of the chosen model in the profile of the user, never in the tool folder.

# Models the tool offers, best answers first. Only those that the list of Foundry Local really contains are shown.
$script:LocalModels = 'phi-4-mini', 'qwen2.5-1.5b', 'qwen2.5-0.5b'
# Models that passed the short test in this window, and why no model could be used.
$script:LocalAiChecked = @{}; $script:LocalAiProblem = ''

function Get-LocalAiFile { return (Join-Path $env:LOCALAPPDATA 'IntuneAppWatch\localai.json') }

function Get-LocalAiModel {
    # Name of the model that was set up in the tool, or an empty text.
    $f = Get-LocalAiFile
    if (Test-Path -LiteralPath $f) { try { $m = "$((ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($f))).Model)"; if ($m -match '^[A-Za-z0-9][\w.-]{1,60}$') { return $m } } catch { Write-Verbose 'The saved model name is not readable.' } }
    return ''
}

function Get-LocalAiAvoid {
    # Versions of a model that wrote unreadable text on this computer. A new setup clears the list.
    $f = Get-LocalAiFile
    if (Test-Path -LiteralPath $f) { try { return @((ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($f))).Avoid | Where-Object { $_ } | ForEach-Object { "$_" }) } catch { Write-Verbose 'The saved list is not readable.' } }
    return @()
}

function Set-LocalAiModel {
    param([string]$Model, [string[]]$Avoid)
    $f = Get-LocalAiFile; $d = Split-Path $f; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
    $o = [ordered]@{ Model = $Model }; if ($Avoid) { $o.Avoid = @($Avoid) }
    [IO.File]::WriteAllText($f, ($o | ConvertTo-Json -Compress))
}

function Get-ProgramFolder {
    # The saved PATH is read too, because a new installation is not in the PATH of this window yet.
    return @("$env:Path;$([Environment]::GetEnvironmentVariable('Path', 'Machine'));$([Environment]::GetEnvironmentVariable('Path', 'User'))" -split ';' | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ -and [IO.Path]::IsPathRooted($_) } | Select-Object -Unique)
}

function Find-Foundry {
    # Path of foundry.exe, or an empty text. Accepts the link that Windows makes for an installed package, or a file signed by Microsoft.
    $apps = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    foreach ($d in @(Get-ProgramFolder) + $apps) {
        $f = Join-Path $d 'foundry.exe'
        try { $i = New-Object IO.FileInfo $f; if (-not $i.Exists) { continue } } catch { continue }
        if ($d.TrimEnd('\') -eq $apps -and $i.Length -eq 0 -and ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $f }
        $s = Get-AuthenticodeSignature -LiteralPath $f -ErrorAction SilentlyContinue
        if ($s -and $s.Status -eq 'Valid' -and $s.SignerCertificate.Subject -match 'O="?Microsoft Corporation"?') { return $f }
    }
    return ''
}

function Test-LocalPort {
    param([string]$Url)
    $u = [Uri]$Url; $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync($(if ($u.Host -eq 'localhost') { '127.0.0.1' } else { $u.Host }), $u.Port).Wait(2000) -and $c.Connected) } catch { return $false } finally { $c.Dispose() }
}

function Get-FoundryUrl {
    # Address of the local server on this device. Starts the server if it is not running.
    param([string]$Exe, [int]$WaitSec = 45)
    $ask = { if ((Invoke-Tool $Exe 'server status') -match 'https?://(localhost|127\.0\.0\.1):[1-9]\d*') { $a = $Matches[0]; if (Test-LocalPort $a) { $a } } }
    $url = & $ask; if ($url) { return $url }
    try { Start-Process -FilePath $Exe -ArgumentList 'server', 'start' -WindowStyle Hidden -ErrorAction Stop } catch { return '' }
    $end = (Get-Date).AddSeconds($WaitSec)
    while ((Get-Date) -lt $end) { Start-Sleep -Seconds 2; $url = & $ask; if ($url) { return $url } }
    return ''
}

function Get-FoundryName {
    # Names of the models behind one address of the local server.
    param([string]$Url)
    try { $j = ConvertFrom-Json -InputObject (Invoke-LocalApi $Url) } catch { return @() }
    if ($j -isnot [array] -and $j.data) { $j = $j.data }
    return @(foreach ($x in $j) { if ($x -is [string]) { $x } elseif ($x.id) { "$($x.id)" } elseif ($x.name) { "$($x.name)" } })
}

function Get-FoundryList {
    # Models as Foundry Local 0.14 and newer list them on the command line. Nothing for an older version, which cannot write JSON.
    param([string]$Exe, [string]$What)
    $t = Invoke-Tool $Exe "$What --variants -o json" 60; $a = $t.IndexOf('{'); $b = $t.LastIndexOf('}'); if ($a -lt 0 -or $b -le $a) { return }
    try { $j = ConvertFrom-Json -InputObject $t.Substring($a, $b - $a + 1) } catch { return }
    if (-not $j.PSObject.Properties['variants']) { return }
    return [pscustomobject]@{ List = @($j.variants | Where-Object { $_ -and $_.variantId }) }
}

function Test-LocalModel {
    # One short question before a model is trusted. On some graphics chips a model writes unreadable text and does not stop.
    # Good, Bad (unreadable) or None (no answer). A good model is tested only once in a window.
    param([string]$Url, [string]$Model)
    if ($script:LocalAiChecked[$Model]) { return 'Good' }
    foreach ($n in 8, 40) {
        $body = @{ model = $Model; temperature = 0; max_tokens = $n; stream = $false; messages = @(@{ role = 'user'; content = 'Answer only with the word READY.' }) } | ConvertTo-Json -Depth 6
        try { $a = "$((ConvertFrom-Json -InputObject (Invoke-LocalApi "$Url/v1/chat/completions" $body 120)).choices[0].message.content)" } catch { return 'None' }
        if ($a -match '(?i)\bready\b|^\s*<think') { $script:LocalAiChecked[$Model] = $true; return 'Good' }
    }
    return 'Bad'
}

function Find-FoundryVariant {
    # Foundry Local 0.14 and newer: takes only a downloaded model, loads it and tests it. Returns Url and Model, or nothing and the reason in LocalAiProblem.
    param([string]$Exe, [string]$Base, [object[]]$List, [string]$Wanted)
    $saved = Get-LocalAiModel; $avoid = @(Get-LocalAiAvoid); $bad = ''
    $chat = @($List | Where-Object { ($_.type -eq 'Chat' -or -not $_.type) -and $_.variantId -notmatch '(?i)embed|whisper|cloud' -and (-not $Wanted -or $_.alias -eq $Wanted -or $_.variantId -like "*$Wanted*") })
    # The chosen model first, then the ones the tool knows, best answers first. The version for the processor goes before the one for the graphics chip.
    $chat = @($chat | Sort-Object { -not ($saved -and $_.alias -eq $saved) }, { $i = [array]::IndexOf($script:LocalModels, "$($_.alias)"); if ($i -lt 0) { 99 } else { $i } }, { $_.device -ne 'Cpu' }, { -not $_.loaded })
    foreach ($v in $chat) {
        if ($avoid -contains $v.variantId) { if (-not $bad) { $bad = $v.alias }; continue }
        if (-not $v.loaded) { [void](Invoke-Tool $Exe "model load $(ConvertTo-NativeArgument $v.variantId)" 180) }
        switch (Test-LocalModel $Base $v.variantId) {
            'Good' { return [pscustomobject]@{ Url = $Base; Model = $v.variantId } }
            'None' { $script:LocalAiProblem = "The local AI ($($v.variantId)) did not answer the short test. It may still be busy with an earlier question, or the memory is full. Close other programs and try again in some minutes."; return }
            'Bad' {
                if (-not $bad) { $bad = $v.alias }; $avoid += $v.variantId; Set-LocalAiModel $saved $avoid
                [void](Invoke-Tool $Exe "model unload $(ConvertTo-NativeArgument $v.variantId)" 60)
            }
        }
    }
    if ($bad) { $script:LocalAiProblem = "The local AI model $bad writes unreadable text on the graphics chip of this computer. Open menu ... > AI help and choose the local AI again: the tool then downloads the version for the processor." }
}

function Find-FoundryModel {
    # A model that is in memory, otherwise a downloaded one, which is loaded first. Returns Url and Model, or nothing.
    param([string]$Exe, [string]$Wanted)
    $base = Get-FoundryUrl $Exe; if (-not $base) { $script:LocalAiProblem = 'Foundry Local is installed, but it did not start. Run "foundry server restart" in a new window and try again.'; return }
    $new = Get-FoundryList $Exe 'cache list'; if ($new) { return Find-FoundryVariant $Exe $base $new.List $Wanted }
    # Older versions of Foundry Local.
    $saved = Get-LocalAiModel
    $choose = { param($names) if ($Wanted) { Select-ChatModel $names $Wanted } else { $m = if ($saved) { Select-ChatModel $names $saved }; if ($m) { $m } else { Select-ChatModel $names '' } } }
    $m = & $choose (Get-FoundryName "$base/openai/loadedmodels")
    if (-not $m) {
        $m = & $choose (Get-FoundryName "$base/openai/models")
        # The model that was set up here is tried also when the server does not list it.
        if (-not $m -and (-not $Wanted -or $Wanted -eq $saved)) { $m = $saved }
        if (-not $m) { return }
        [void](Invoke-Tool $Exe "model load $(ConvertTo-NativeArgument $m)" 180)
        foreach ($p in 'openai/loadedmodels', 'v1/models') { $now = & $choose (Get-FoundryName "$base/$p"); if ($now) { $m = $now; break } }
    }
    return [pscustomobject]@{ Url = $base; Model = $m }
}

function Get-LocalAiState {
    # Quick look for the menu. Starts nothing. Ready is true when a question can be asked without a setup.
    $exe = Find-Foundry; $m = Get-LocalAiModel
    if ($exe -and $m) { return [pscustomobject]@{ Ready = $true; Text = "set up, model $m" } }
    if (Get-Process -Name 'ollama' -ErrorAction SilentlyContinue) { return [pscustomobject]@{ Ready = $true; Text = 'Ollama is running on this computer' } }
    if ($exe) { return [pscustomobject]@{ Ready = $false; Text = 'installed, but no model was chosen yet' } }
    return [pscustomobject]@{ Ready = $false; Text = 'not installed' }
}

function Get-Hardware {
    # Memory and free space on the drive of the user profile, in GB. 0 = not known.
    $o = [pscustomobject]@{ Memory = 0; Free = 0; Drive = [IO.Path]::GetPathRoot($env:USERPROFILE) }
    try { $o.Memory = [math]::Round((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory / 1GB) } catch { Write-Verbose 'The memory size is not readable.' }
    try { $o.Free = [math]::Floor((New-Object IO.DriveInfo $o.Drive).AvailableFreeSpace / 1GB) } catch { Write-Verbose 'The free space is not readable.' }
    return $o
}

function Get-ModelOffer {
    # The offered models with size and license from the list of Foundry Local. Without the list only the names are known.
    param([string]$Base, $Hardware, [string]$Exe)
    $new = if ($Exe) { Get-FoundryList $Exe 'model list' }
    # Only the versions for the processor: on some graphics chips a model writes unreadable text.
    $list = @(); if ($new) { $list = @($new.List | Where-Object { $_.device -eq 'Cpu' }) } else { try { $j = ConvertFrom-Json -InputObject (Invoke-LocalApi "$Base/foundry/list" '' 60); $list = @(if ($j -isnot [array] -and $j.models) { $j.models } else { $j }) } catch { Write-Verbose 'The list of models is not readable.' } }
    $list = @($list | Where-Object { $_ -and $_.alias })
    $out = @(foreach ($n in $script:LocalModels) {
            $v = @($list | Where-Object { $_.alias -eq $n }); if ($list.Count -and -not $v.Count) { continue }
            # One model has several files, one for each kind of hardware. Foundry Local picks the right one, so a range is shown.
            $mb = @($v | ForEach-Object { [double]$_.fileSizeMb } | Where-Object { $_ -gt 0 } | Sort-Object)
            [pscustomobject]@{ Name = $n; Id = $(if ($new -and $v.Count) { $v[0].variantId } else { $n }); Min = $(if ($mb.Count) { $mb[0] / 1024 } else { 0 }); Max = $(if ($mb.Count) { $mb[-1] / 1024 } else { 0 }); License = "$(@($v | ForEach-Object { "$($_.license)" } | Where-Object { $_ } | Select-Object -Unique) -join ', ')"; Advice = $false }
        })
    # Windows and the tested app need memory too, so a model may use about half of it.
    $fit = @($out | Where-Object { -not $Hardware.Memory -or $(if ($_.Max) { $_.Max * 2 -le $Hardware.Memory } else { $_.Name -ne 'phi-4-mini' -or $Hardware.Memory -ge 12 }) })
    $best = if ($fit.Count) { $fit[0] } elseif ($out.Count) { $out[-1] }
    if ($best) { $best.Advice = $true }
    return $out
}

function Get-SizeText {
    param($Offer)
    if (-not $Offer.Max) { return 'size not known' }
    $c = [Globalization.CultureInfo]::InvariantCulture; $a = $Offer.Min.ToString('0.0', $c); $b = $Offer.Max.ToString('0.0', $c)
    return $(if ($a -eq $b) { "$b GB" } else { "$a to $b GB, depends on the hardware" })
}

function Invoke-Console {
    # Runs a program in this window, so its own progress and questions are visible. Returns the exit code.
    param([string]$Exe, [string[]]$Arguments)
    $i = New-Object System.Diagnostics.ProcessStartInfo $Exe, (@($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' '); $i.UseShellExecute = $false
    $p = [Diagnostics.Process]::Start($i)
    try { $p.WaitForExit(); return $p.ExitCode } finally { $p.Dispose() }
}

function Install-Foundry {
    # Only after the user said yes. winget shows the license and the progress itself. Returns the path or an empty text.
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $winget) { Write-Wrapped 'winget is not available here. Install "Microsoft Foundry Local" in another way, for example with Intune, then press C again.' '  ' '' 'Yellow'; return '' }
    if ((Read-Host '  Install Microsoft Foundry Local now? (Y = yes, Enter = no)') -ne 'y') { return '' }
    $x = Invoke-Console $winget.Source @('install', '--id', 'Microsoft.FoundryLocal', '--exact', '--source', 'winget')
    $exe = Find-Foundry
    if (-not $exe) { Write-Wrapped "Foundry Local was not installed (winget exit code $x). Your company may block this source or package." '  ' '' 'Yellow' }
    return "$exe"
}

function Connect-LocalAi {
    # Installs the local AI, downloads a model and tests it. Returns true when the model answers.
    Write-Host ''; Write-ToolName; Write-Host '  SET UP THE LOCAL AI' -ForegroundColor Cyan
    Write-Wrapped 'Microsoft Foundry Local (preview) runs an AI model on this computer. It is free, needs no sign-in, and your logs stay on this computer. The internet is needed only for the download.'
    $hw = Get-Hardware
    if ($hw.Memory) { Write-Host "  This computer: $($hw.Memory) GB memory, $($hw.Free) GB free on $($hw.Drive)" -ForegroundColor DarkGray }
    $exe = Find-Foundry; if (-not $exe) { $exe = Install-Foundry; if (-not $exe) { return $false } }
    Write-Host '  Starting the local AI and reading the list of models...' -ForegroundColor DarkGray
    $base = Get-FoundryUrl $exe
    if (-not $base) { Write-Wrapped 'The local AI did not start. Run "foundry server restart" in a new window, then press C again.' '  ' '' 'Yellow'; return $false }
    $offer = @(Get-ModelOffer $base $hw $exe)
    if (-not $offer.Count) { Write-Wrapped 'Foundry Local does not offer the models that the tool knows. Run "foundry model list" in a new window, download one, and start the tool with -AiModel and its name.' '  ' '' 'Yellow'; return $false }
    Write-Host ''; Write-Host '  Which model? A larger one explains errors better, but needs more memory and time.' -ForegroundColor Cyan
    for ($n = 0; $n -lt $offer.Count; $n++) {
        $o = $offer[$n]; $lic = if ($o.License) { ", license $($o.License)" }
        Write-Host "  $($n + 1) = $($o.Name) ($(Get-SizeText $o)$lic)$(if ($o.Advice) { '  <- fits this computer best' })" -ForegroundColor $(if ($o.Advice) { 'White' } else { 'Gray' })
    }
    $a = "$(Read-Host '  Number (Enter = cancel)')".Trim(); $n = 0
    if (-not [int]::TryParse($a, [ref]$n) -or $n -lt 1 -or $n -gt $offer.Count) { return $false }
    $o = $offer[$n - 1]
    if ($o.Max -and $hw.Free -and $o.Max + 2 -gt $hw.Free) { Write-Wrapped "There may not be enough free space on $($hw.Drive): $($hw.Free) GB free, the model needs up to $($o.Max.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)) GB." '  ' '' 'Yellow'; if ((Read-Host '  Continue? (Y = yes, Enter = no)') -ne 'y') { return $false } }
    Write-Host "  Downloading $($o.Name). This can take some minutes..." -ForegroundColor DarkGray
    $x = Invoke-Console $exe @('model', 'download', $o.Id)
    if ($x -ne 0) { Write-Wrapped "The model was not downloaded (exit code $x). Check the internet connection or the proxy, then press C again." '  ' '' 'Yellow'; return $false }
    Write-Host '  Testing the model with one short question. The first start is slow...' -ForegroundColor DarkGray
    $old = Get-LocalAiModel; $script:LocalAiChecked = @{}; Set-LocalAiModel $o.Name
    $ai = Find-LocalAi '' $o.Name
    $r = Invoke-LocalQuestion $ai 'Answer only with the word READY.' 240
    if ($r.Answer) { Write-Host "  The local AI is ready ($($r.Model)). It is asked when no article explains an error, and when you press C." -ForegroundColor Green; return $true }
    Set-LocalAiModel $old
    Write-Wrapped "The local AI does not answer yet. $($r.Problem)" '  ' '' 'Yellow'
    return $false
}

function Show-AiMenu {
    # Opened with C in the list. Local AI and Copilot, both optional.
    param([string]$CopilotPath)
    $s = Get-LocalAiState; $on = (Get-CopilotSetting).On
    Write-Host ''; Write-ToolName; Write-Host '  AI HELP' -ForegroundColor Cyan
    Write-Wrapped 'Asked when no article explains an error, and when you press C in the analysis of an app. Both are optional.'
    Write-Host "  1 = Local AI: $($s.Text). Free, no sign-in, your logs stay on this computer."
    Write-Host "  2 = Copilot: $(if ($on) { 'signed in. It is asked before the local AI.' } else { 'not signed in. Needs a GitHub Copilot license from your company.' })"
    switch ("$(Read-Host '  Number (Enter = back)')".Trim()) { '1' { [void](Connect-LocalAi) } '2' { Show-CopilotMenu $CopilotPath } }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCBxhmZyDoqgqSLG
# RK+k4tEllj8NrUfW+7KaHPF7tyYEhqCCBBEwggQNMIICdaADAgECAgkAzciEtX5Q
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
# MSIEIKh3zwqhAi4No6sfrKtEb5hQfFrzGUaA7xVdWaVEa6WpMA0GCSqGSIb3DQEB
# AQUABIIBgD1xJdkl1UfZILl0EMT9NaMPtBXPJ19IMgMAtKMnDNu4tEe53nj6olz1
# aek4E4l9CdvxWKN+cceOeNOXJZtcAwOlC0wgGi37yNWZEy0D5W8Zjrbs8ldyaWqs
# cpmLDeLJCg/KjR9Yu9atMBOC9z3gThAOm44rEoV4skBNBkp8iO9DLHe2HXXysRF1
# PfzaSxUgWbNf79ssXorfwePCJg6zuUFqhKWUlwHeCY/qOaqxS8+YJGZ49ZdWvkb7
# GXIhn9iilR1bj9w+YN/Meemt/QyOsLx4L910Bue/7aEeMacOVxVmxa/0a56B1ybf
# ZONaZJkrHaTfRtL9+GXR/CDk29cewb8PIZlgJ/Bvc3egm66tpCsf0vw4WMaVMThy
# aWuRuy9MmozApLY1RNwNKipVIZv1juoxqtRzAwWEbLXcd59eodSvFpbGohytbQF7
# mbSqe5mGwgyeys50lbBcmYR+kNcVzH0Tq0JotWBUzU7a6Cgn4thfskefkt2EpmF0
# 9blIEuOsOQ==
# SIG # End signature block
