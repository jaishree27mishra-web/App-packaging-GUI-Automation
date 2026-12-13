# Notice.ps1 - Windows notifications: an app was installed or removed, or it failed.
# Only for results that happen while the tool runs. Results from before the start and the regular checks of Intune are not reported.

$script:Notice = $null

function Get-SettingFile { Join-Path $env:LOCALAPPDATA 'IntuneAppWatch\window.json' }

function Test-NoticeOn {
    # On by default. Off with -NoNotice, or switched off in the menu of the window.
    if ($NoNotice) { return $false }
    $f = Get-SettingFile
    if (Test-Path -LiteralPath $f) { try { return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($f))).Notice -ne $false } catch { Write-Verbose 'The setting is not readable.' } }
    return $true
}

function Set-NoticeOn {
    param([bool]$On)
    $f = Get-SettingFile; $d = Split-Path $f; if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
    [IO.File]::WriteAllText($f, (@{ Notice = $On } | ConvertTo-Json -Compress))
}

function Get-ResultTime {
    # When did this result happen? Nothing when it is not a result of an installation (for example a regular check).
    param($Live, $Row)
    if ($Row.Status -notin 'SUCCESS', 'FAILED') { return }
    if ($Row.Kind -eq 'MSI') { $e = $Row.Events | Sort-Object Time | Select-Object -Last 1; if ($e -and $e.Status -eq $Row.Status) { return $e.Time }; return }
    $st = $Live.Session.States[$Row.Key]; if (-not $st) { return }
    if ($Row.Status -eq 'FAILED' -and $st.Download -and $st.Download.Error) { return $st.Download.Time }
    if (-not $st.Attempts.Count) { if ($Row.Status -eq 'FAILED') { return $st.CheckFailed }; return }
    $a = $st.Attempts[$st.Attempts.Count - 1]
    if ($a.End) { return $a.End }
    if ($a.Runs.Count -and $a.Runs[$a.Runs.Count - 1].ExitTime) { return $a.Runs[$a.Runs.Count - 1].ExitTime }
    return $a.Start
}

function Get-Notice {
    # Called once per round. A result must be the same in two rounds, because the detection result can follow the exit code.
    param($Live, [datetime]$Since)
    if (-not $Live.PSObject.Properties['Told']) { $Live | Add-Member -NotePropertyName Told -NotePropertyValue @{} }
    foreach ($row in @($Live.Rows.Values)) {
        $t = Get-ResultTime $Live $row; if (-not $t -or $t -lt $Since) { continue }
        $st = $Live.Session.States[$row.Key]; $sig = "$($row.Status)|$(if ($st) { $st.Attempts.Count })|$(if ($row.Kind -eq 'MSI' -or -not $st.Attempts.Count) { $t.Ticks })"
        $old = $Live.Told[$row.Key]
        if (-not $old -or $old.Sig -ne $sig) { $Live.Told[$row.Key] = [pscustomobject]@{ Sig = $sig; Sent = $false }; continue }
        if ($old.Sent) { continue }
        $old.Sent = $true
        $word = if ($row.Status -eq 'FAILED') { 'Failed' } elseif ($row.Text -match 'removed|is gone') { 'Removed' } elseif ($row.Text -match 'was repaired') { 'Repaired' } else { 'Installed' }
        $title = "${word}: $($row.Name)"; if ($title.Length -gt 60) { $title = $title.Substring(0, 58) + '..' }
        $text = "$($row.Text)"; if ($text.Length -gt 200) { $text = $text.Substring(0, 198) + '..' }
        [pscustomobject]@{ Key = $row.Key; Status = $row.Status; Title = $title; Text = $text }
    }
}

function New-ToolIcon {
    # Draws the icon of the tool, so no picture file is needed.
    param([int]$Size = 64)
    Add-Type -AssemblyName System.Drawing
    $b = New-Object Drawing.Bitmap $Size, $Size; $g = [Drawing.Graphics]::FromImage($b); $g.SmoothingMode = 'AntiAlias'
    $r = [int]($Size * 0.28); $d = 2 * $r; $e = $Size - $d - 1
    $p = New-Object Drawing.Drawing2D.GraphicsPath; $p.AddArc(0, 0, $d, $d, 180, 90); $p.AddArc($e, 0, $d, $d, 270, 90); $p.AddArc($e, $e, $d, $d, 0, 90); $p.AddArc(0, $e, $d, $d, 90, 90); $p.CloseFigure()
    $fill = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(91, 91, 214)); $g.FillPath($fill, $p)
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([single]($Size * 0.085)); $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    # A pulse line: the tool watches.
    $pts = foreach ($q in @(0.2, 0.54), @(0.36, 0.54), @(0.46, 0.28), @(0.58, 0.74), @(0.67, 0.54), @(0.8, 0.54)) { New-Object Drawing.PointF ([single]($q[0] * $Size)), ([single]($q[1] * $Size)) }
    $g.DrawLines($pen, [Drawing.PointF[]]$pts); $g.Dispose()
    return [Drawing.Icon]::FromHandle($b.GetHicon())
}

function Show-Notice {
    # Shows a Windows notification. The small icon next to the clock disappears again after a while.
    param([string]$Title, [string]$Text, [scriptblock]$OnClick)
    try {
        if (-not $script:Notice) {
            Add-Type -AssemblyName System.Windows.Forms, System.Drawing
            $n = New-Object Windows.Forms.NotifyIcon; $n.Icon = New-ToolIcon 32; $n.Text = "$script:Author - Intune App Watch"
            if ($OnClick) { $n.add_BalloonTipClicked($OnClick) }
            $script:Notice = [pscustomobject]@{ Icon = $n; Until = [datetime]::MinValue }
        }
        $script:Notice.Icon.Visible = $true; $script:Notice.Until = (Get-Date).AddSeconds(30)
        $script:Notice.Icon.ShowBalloonTip(8000, $Title, $(if ($Text) { $Text } else { ' ' }), [Windows.Forms.ToolTipIcon]::None)
        return $true
    } catch { Write-Verbose $_.Exception.Message; return $false }
}

function Hide-Notice {
    # Takes the small icon away when its time is over, or now.
    param([switch]$Now)
    if (-not $script:Notice) { return }
    if ($Now) { $script:Notice.Icon.Visible = $false; $script:Notice.Icon.Dispose(); $script:Notice = $null }
    elseif ($script:Notice.Icon.Visible -and (Get-Date) -ge $script:Notice.Until) { $script:Notice.Icon.Visible = $false }
}

function Send-Notice {
    # One round for the console version.
    param($Live)
    Hide-Notice; if (-not $script:NoticeFrom) { return }
    $new = @(Get-Notice $Live $script:NoticeFrom); if (-not $new.Count -or -not (Test-NoticeOn)) { return }
    foreach ($x in $new) { [void](Show-Notice $x.Title $x.Text) }
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDiIMcfgazw91cZ
# 1JDMJ6odRzEn8fazC47krRe/hZhju6CCBBEwggQNMIICdaADAgECAgkA/cDR8bL0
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
# MSIEID33kJafVQaZJMcqc13UGkCuDEaY5yCkEej/ppla4NFkMA0GCSqGSIb3DQEB
# AQUABIIBgMLUM9P4bd2896mBIONypbABDjN78cUrMHRu2rZhQxmP0ywOtWdlZt+b
# W5fb2cC7U4bihCx6Fd8RJMndJuNlOO+I3fsvJ7cb3oXUhODvyNsCRjpWsFHU7X9Y
# U8DlEvn4I6XKxjiXtzyRN1u7QSHFuTARbpgsZEMzlcZa7W5UfZujWLe4sdbAybHu
# q9TFG0GwPk4MDN79OIfQAVDtGZGpIjwx8lVh33Xakd5vJbuKgMgl209DhhoiuSPT
# jc1Xs+w5ZswWbHU1kdlWk8DEKtbWz8YSXe+Av9DZUktoy6A5FkDWgxNkbj/vH1TI
# hN7InKRJyS7Kem7tiWZdWbW+Rsi7C1e9xAvxOzjdIv7gQEDx//e2JfTmftdv5px5
# mek1wls3mqoJiLoDLaXcAV2rQRDpMJy1Di1OiJV/eIeZNM7noVvWPCz7oRO699Am
# vXxLsJ2xjkSOgLa/x5YC3b3XY94iF2p/JBguEHGPgLGAYXHB32Ggmq4Up0uDlnZR
# DyZXzBbLNw==
# SIG # End signature block
