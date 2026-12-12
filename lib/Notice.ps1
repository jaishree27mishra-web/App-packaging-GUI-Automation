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
# 1JDMJ6odRzEn8fazC47krRe/hZhju6CCBBEwggQNMIICdaADAgECAgkA86de/ZMB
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
# MSIEID33kJafVQaZJMcqc13UGkCuDEaY5yCkEej/ppla4NFkMA0GCSqGSIb3DQEB
# AQUABIIBgJ1nH6ziPGWfncnPsIzIiMt9u2rmQqK+VcwxDXI7FhSrYtCIem35HS4R
# 9qfKqMDBa5s/mzdcgGmktX7VREaF1z2m5K+Z8ViyzlZQmcmeVZdQr2GNHTq+Z82D
# EBfj80YdDUcOacM311FlWVFphXmWfo9dVQnY0h+UKHmz2FCfig3RNX1w5MwAXBdV
# 2nByOmj+QYvmtb6vcOwpJfYPJDP/pglah0SCWm2STpmIS/KhA9QOA3PMbbpg/PP/
# 02hnkFJEUHZvOeTGbSn9W9UBpWNVPK0sUV+m9+Grs7n3ukGf/w/H5IhaCndmXKEK
# AzI2k+ANydpHPZPFcZO9lLuVr6tTwRFO6B1vBiEORFHX9X6B8rbfdmvZrFDcVUUj
# 5VQHCsd8sBTK5DTbmADZ/iCvUISgQkDftMrHLPUeGogGjlXb0Eeny/4ytj386h2M
# HxgdjM/4qfq3rKccSvykgJZCFPAMGQZqA4VIs1Dnh+Qhyn2IrbYDxhmz9Z+CiOym
# /Pp/yODlng==
# SIG # End signature block
