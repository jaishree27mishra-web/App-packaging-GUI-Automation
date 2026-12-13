# Web.ps1 - article search. Only the error code and general words are sent, never log text, device or user names.
# Results are kept only when the article really contains the error code.

$script:Blogs = @(
    @{ Name = 'Call4Cloud'; Base = 'https://call4cloud.nl'; Tier = 'MVP blog' }
    @{ Name = 'Patch My PC'; Base = 'https://patchmypc.com'; Tier = 'MVP blog'; TitlesOnly = $true }
    @{ Name = 'Peter van der Woude'; Base = 'https://petervanderwoude.nl'; Tier = 'MVP blog' }
    @{ Name = 'MSEndpointMgr'; Base = 'https://msendpointmgr.com'; Tier = 'MVP blog' }
    @{ Name = 'Andrew Taylor'; Base = 'https://andrewstaylor.com'; Tier = 'MVP blog' }
    @{ Name = 'Anoop C Nair (HTMD)'; Base = 'https://www.anoopcnair.com'; Tier = 'MVP blog' }
    @{ Name = 'Prajwal Desai'; Base = 'https://www.prajwaldesai.com'; Tier = 'Community' }
    @{ Name = 'System Center Dudes'; Base = 'https://www.systemcenterdudes.com'; Tier = 'Community' }
    @{ Name = 'CloudInfra'; Base = 'https://cloudinfra.net'; Tier = 'Community' }
    @{ Name = 'TechUisitive'; Base = 'https://techuisitive.com'; Tier = 'Community' }
    @{ Name = 'Silent Install HQ'; Base = 'https://silentinstallhq.com'; Tier = 'Community' }
)
$script:WebCache = @{}
$script:FirstWaitSec = 9
$script:SecondWaitSec = 15

function Get-HttpClient {
    param([int]$TimeoutSec = 15)
    Add-Type -AssemblyName System.Net.Http
    if ($PSVersionTable.PSVersion.Major -lt 6) { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; [Net.ServicePointManager]::DefaultConnectionLimit = [math]::Max(8, [Net.ServicePointManager]::DefaultConnectionLimit) }
    $h = New-Object System.Net.Http.HttpClientHandler
    try { $h.DefaultProxyCredentials = [Net.CredentialCache]::DefaultCredentials } catch { Write-Verbose 'Proxy credentials not supported.' }
    $c = New-Object System.Net.Http.HttpClient $h
    $c.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
    [void]$c.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) IntuneAppWatch/1.0')
    return $c
}

function Set-IPv4Only {
    # A network can have an IPv6 route that leads nowhere. Windows PowerShell then waits 20 seconds per address.
    # For the second try the connection is limited to IPv4. PowerShell 7 does not need this.
    param([string]$Url)
    if ($PSVersionTable.PSVersion.Major -ge 6) { return }
    try {
        if (-not ('IntuneAppWatch.V4' -as [type])) {
            Add-Type -TypeDefinition 'namespace IntuneAppWatch { using System; using System.Net; using System.Net.Sockets; public static class V4 { public static void Use(string url) { ServicePointManager.FindServicePoint(new Uri(url)).BindIPEndPointDelegate = (sp, remote, n) => { if (remote.AddressFamily == AddressFamily.InterNetwork) return new IPEndPoint(IPAddress.Any, 0); throw new InvalidOperationException("IPv4 only"); }; } } }' -ErrorAction Stop
        }
        [IntuneAppWatch.V4]::Use($Url)
    } catch { Write-Verbose 'IPv4 limit not available.' }
}

function Invoke-Request {
    # Sends all requests at the same time. Sources that do not answer get one second try.
    param([object[]]$Jobs)
    for ($try = 1; $try -le 2; $try++) {
        $open = @($Jobs | Where-Object { -not $_.Done }); if (-not $open.Count) { break }
        $wait = if ($try -eq 1) { $script:FirstWaitSec } else { $script:SecondWaitSec }
        $client = Get-HttpClient $wait
        foreach ($j in $open) {
            $j.Task = $null
            if ($try -eq 2) { Set-IPv4Only $j.Url }
            try {
                if ($j.Body) {
                    $req = New-Object System.Net.Http.HttpRequestMessage ([System.Net.Http.HttpMethod]::Post), $j.Url
                    $req.Content = New-Object System.Net.Http.StringContent $j.Body, ([Text.Encoding]::UTF8), 'application/json'
                    [void]$req.Headers.TryAddWithoutValidation('Accept', 'application/json, text/event-stream')
                    $j.Task = $client.SendAsync($req)
                } else { $j.Task = $client.GetAsync($j.Url) }
            } catch { Write-Verbose "Request failed: $($j.Name)" }
        }
        $tasks = @($open | Where-Object { $_.Task } | ForEach-Object { $_.Task })
        if ($tasks.Count) { try { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$tasks, ($wait + 1) * 1000) } catch { Write-Verbose 'Some sources did not answer.' } }
        foreach ($j in $open) {
            if (-not $j.Task -or $j.Task.Status -ne 'RanToCompletion') { continue }
            $j.Done = $true
            try { if ($j.Task.Result.IsSuccessStatusCode) { $j.Raw = [Text.Encoding]::UTF8.GetString($j.Task.Result.Content.ReadAsByteArrayAsync().Result) } } catch { $j.Raw = $null }
        }
        $client.CancelPendingRequests(); $client.Dispose()
    }
}

function ConvertFrom-Post {
    # A blog post becomes one item. Links to other posts are separate items, so a "related posts" list is not a hit.
    param($Post, [string]$Base)
    $title = (ConvertTo-PlainText "$($Post.title.rendered)").Trim(); $html = "$($Post.content.rendered)" -replace '(?is)<pre\b.*?</pre>', ' '
    $hostName = ([uri]$Base).Host -replace '^www\.', ''
    foreach ($m in [regex]::Matches($html, '(?is)<a\b[^>]*?href="(https://[^"#]+)[^"]*"[^>]*>(.*?)</a>')) {
        $lt = (ConvertTo-PlainText $m.Groups[2].Value).Trim(); $u = $m.Groups[1].Value
        if ($lt.Length -ge 20 -and ([uri]$u).Host -like "*$hostName" -and $u -ne $Post.link) { [pscustomobject]@{ Title = $lt; Url = $u; Text = $lt; Date = $null } }
    }
    [pscustomobject]@{ Title = $title; Url = $Post.link; Text = "$title`n$(ConvertTo-PlainText ($html -replace '(?is)<a\b[^>]*>.*?</a>', ' '))"; Date = $Post.date }
}
function ConvertTo-PlainText {
    param([string]$Html)
    $t = $Html -replace '(?is)<(script|style)\b.*?</\1>', ' ' -replace '(?i)</(p|li|tr|h\d|div|pre)>|<br[^>]*>', "`n" -replace '<[^>]+>', ' '
    [Net.WebUtility]::HtmlDecode($t) -replace '[ \t\xA0]+', ' ' -replace '(\s*\n\s*)+', "`n"
}

function Test-ArticleUrl {
    param([string]$Url)
    $u = $null
    return ([Uri]::TryCreate($Url, 'Absolute', [ref]$u) -and $u.Scheme -eq 'https')
}

# Words that show an article is about installing apps on Windows, and topics that are something else.
$script:OnTopicRx = '(?i)\b(intune|win32|msi|msiexec|windows installer|installer|installation|install|setup|package|packaging|deploy\w*|configuration manager|configmgr|sccm|mecm|psadt|psappdeploytoolkit|winget|microsoft store|company portal|detection rule|appx|msix|exit code|return code)\b'
$script:OffTopicRx = '(?i)\b(exchange online|exchange server|sharepoint|teams meeting|azure ad connect|entra connect|sql server|xbox|outlook profile|office activation|windows update error|feature update|bitlocker|hyper-v|azure devops|power bi|dynamics 365|management point|distribution point|site server|(?:configmgr|sccm|configuration manager)(?: \d{4})? client|client push|upgrade guide|autopatch|autopilot pre-provisioning|wsus)\b'
# A recommendation starts with what to do, or says that it fixes the problem. A sentence that only explains something is not one.
$script:AdviceRx = '(?i)^(?:(?:to fix this|to resolve this|to solve this|then|first|next|finally|instead|alternatively|if so|in this case)[ ,]+)?(?:make sure|ensure|check|verify|install|update|upgrade|run|use|add|change|set|remove|delete|close|stop|restart|reboot|reinstall|repair|try|configure|increase|grant|allow|exclude|wait|create|open|copy|rename|uninstall|disable|enable|contact|deploy|assign|move)\b|^(?:fix|solution|resolution|workaround|cause and fix)\s*:|\b(?:to (?:fix|resolve|solve|work around) (?:this|the|it)|the (?:fix|solution|workaround) (?:is|was)|you (?:can|need to|should|must|have to) (?:install|run|add|remove|change|set|use|update|grant|close|restart|repair|check|create|exclude|allow|uninstall|delete|copy|rename|deploy|configure)|(?:fixed|resolved|solved) (?:it|this|the (?:issue|problem|error)))\b'
$script:UnsafeAdviceRx = '(?i)\b(disable|turn off|switch off|uninstall|remove|bypass)\b.{0,40}\b(antivirus|defender|firewall|uac|user account control|applocker|app control|wdac|smartscreen|tamper protection|security)\b|set-executionpolicy\s+(unrestricted|bypass)'

function Get-ArticleAdvice {
    # The sentence of an article that recommends what to do, near the place that names the error. Nothing that weakens security.
    param([string]$Text, [string]$Near = '')
    if (-not $Text) { return '' }
    # Headings and list numbers are not sentences.
    $t = ((($Text -split "`r?`n") | Where-Object { $_ -notmatch '^\s*#' }) -join ' ') -replace '\s+', ' '; $t = $t.Trim(); $at = 0
    if ($Near) { $i = $t.IndexOf($Near.Trim('.', ' ').Substring(0, [math]::Min(40, $Near.Trim('.', ' ').Length)), [StringComparison]::OrdinalIgnoreCase); if ($i -ge 0) { $at = $i } }
    $part = $t.Substring($at, [math]::Min($t.Length - $at, 2500))
    foreach ($s in [regex]::Split($part, '(?<=[.!?])\s+')) {
        $s = $s.Trim(); if ($s.Length -lt 25 -or $s.Length -gt 320 -or $s -match '(:|\b\d{1,2}\.)$' -or $s -match '(?i)\bone of the following\b' -or $s.Contains('|')) { continue }
        if ($s -match $script:AdviceRx -and $s -notmatch $script:UnsafeAdviceRx -and $s -notmatch '(?i)\b(subscribe|newsletter|cookie|comment|share this|read more|click here|sponsor|webinar)\b') { return $s }
    }
    return ''
}

function Test-ArticleFit {
    # Does the article fit this case? The number alone is not enough: it must be about installing apps, and not about another product.
    param([string]$Title, [string]$Text, [string]$Code, [string]$Installer = '', [bool]$InBody = $true)
    $all = "$Title $Text"
    if ($Title -match $script:OffTopicRx) { return [pscustomobject]@{ Fits = $false; Why = "It is about $($Matches[1]), not about installing an app." } }
    if ($all -match $script:OffTopicRx -and $Title -notmatch $script:OnTopicRx) { return [pscustomobject]@{ Fits = $false; Why = "It is about $($Matches[1]), not about installing an app." } }
    if ($all -notmatch $script:OnTopicRx) { return [pscustomobject]@{ Fits = $false; Why = $(if ($Code) { "It names $Code, but not in connection with installing an app." } else { 'It does not talk about installing an app.' }) } }
    $about = $Matches[1]
    if ($Installer -and $all -match [regex]::Escape(($Installer -split '[ /(]')[0])) { $about = $Installer }
    if (-not $InBody -and $Code) { return [pscustomobject]@{ Fits = $true; Why = "The title names $Code. Only the title was read." } }
    return [pscustomobject]@{ Fits = $true; Why = $(if ($Code) { "It names $Code in connection with $about." } else { "It describes the same error text in connection with $about." }) }
}

function Get-QueryWord {
    # The words of a text query that must appear in an article.
    param([string]$Text)
    $stop = 'the', 'and', 'for', 'with', 'from', 'this', 'that', 'was', 'were', 'not', 'are', 'has', 'have', 'had', 'but', 'error', 'failed', 'install', 'installation', 'intune', 'app', 'win32', 'windows', 'could', 'cannot', 'when', 'while'
    @(([regex]::Matches($Text.ToLowerInvariant(), '[a-z][a-z0-9\-]{2,}') | ForEach-Object { $_.Value }) | Where-Object { $stop -notcontains $_ } | Select-Object -Unique -First 8)
}

function Get-ErrorQuery {
    # A search query without an error code: words of the first error line, the installer type and the product.
    # Device, user and company names, paths, GUIDs and numbers are removed. The app name is only sent with -IncludeAppName.
    param($Analysis)
    $an = $Analysis; $first = $null
    try { $first = @(Get-DecisiveLine $an 14) | Where-Object { $_.First } | Select-Object -First 1 } catch { $first = $null }
    if (-not $first) { return '' }
    $t = Protect-Text $first.Text (Get-RedactionList @(Get-Variable -Name RedactWord -ValueOnly -ErrorAction SilentlyContinue) $an.State.Name)
    $t = $t -replace '[A-Za-z]:\\[^\s"'']*', ' ' -replace '\\\\\S+', ' ' -replace '<[A-Z]+>', ' ' -replace '\{?[0-9a-fA-F]{8}-[0-9a-fA-F-]{27,}\}?', ' ' -replace '\[[^\]]*\]', ' ' -replace '\b\d[\d:.\-/]*\b', ' ' -replace '[^\w\s\-\.]', ' '
    foreach ($w in (Get-NameToken $an.State.Name)) { if ($w.Length -ge 3) { $t = [regex]::Replace($t, "(?i)\b$([regex]::Escape($w))\b", ' ') } }
    $words = @(($t -split '\s+') | Where-Object { $_.Length -ge 3 -and $_ -notmatch '^(Win32App|AppWorkload|IntuneManagementExtension|ActionProcessor|Process|App|Info|for|the|and|with|from|was|were|are|has|have|had|but|this|that|into|onto)$' } | Select-Object -First 9)
    return ($words -join ' ').Trim()
}

function Get-CodeExcerpt {
    # Returns the sentence that contains the code, or null when the code is only an unrelated number (build, date, price).
    param([string]$Text, [string[]]$Tokens)
    foreach ($tok in $Tokens) {
        $e = [regex]::Escape($tok); $long = $tok -match '^0x' -or $tok -match '^-' -or $tok.Length -ge 7
        foreach ($m in [regex]::Matches($Text, "(?i)(?<![\w\.])$e(?![\w]|\.\d)")) {
            $s = [math]::Max(0, $m.Index - 130); $near = $Text.Substring($s, [math]::Min($Text.Length - $s, 360))
            if (-not $long) {
                $cs = [math]::Max(0, $m.Index - 45); $close = $Text.Substring($cs, [math]::Min($Text.Length - $cs, 95))
                if ($close -notmatch '(?i)\b(exit|return|error|code|fail\w*|msi\w*|fehler)\b') { continue }
            }
            $x = ($near -replace '\s+', ' ').Trim()
            return $(if ($s -gt 0) { "...$x..." } else { "$x..." })
        }
    }
    return $null
}

function Find-Article {
    # $Infos: results of Get-ErrorInfo, most important first. $Topic: general words such as "detection rule".
    # $Text: words of the error line, used when there is no error code. $Installer: the installer type, when a log proves it.
    param([object[]]$Infos, [string]$Topic = '', [string]$AppTerm = '', [int]$Max = 8, [string]$Product = 'Intune Win32 app', [string]$Text = '', [string]$Installer = '')
    $infoList = @($Infos | Where-Object { $_ } | Select-Object -First 2)
    $key = (($infoList | ForEach-Object { $_.Hex }) -join '|') + "|$Topic|$AppTerm|$Product|$Text|$Installer"
    if ($script:WebCache.ContainsKey($key)) { return $script:WebCache[$key] }
    $jobs = [System.Collections.Generic.List[object]]::new()
    $add = { param($Name, $Tier, $Kind, $Url, $Body, $Info) $jobs.Add([pscustomobject]@{ Name = $Name; Tier = $Tier; Kind = $Kind; Url = $Url; Body = $Body; Info = $Info; Task = $null; Done = $false; Raw = $null }) }
    $learn = { param($q) @{ jsonrpc = '2.0'; id = 1; method = 'tools/call'; params = @{ name = 'microsoft_docs_search'; arguments = @{ query = ($q -replace '\s+', ' ').Trim() } } } | ConvertTo-Json -Depth 6 -Compress }

    $queries = New-Object System.Collections.Generic.List[string]
    if (-not $infoList.Count -and $Topic) { & $add 'Microsoft Learn' 'Microsoft' 'mcp-topic' 'https://learn.microsoft.com/api/mcp' (& $learn "$Product $Topic $AppTerm") $null; $queries.Add($Topic) }
    $need = @(if (-not $infoList.Count -and $Text) { Get-QueryWord $Text })
    if ($need.Count -ge 2) {
        # No code: search with the words of the error line. Results must contain enough of these words.
        $q = "$Installer $Text $AppTerm".Trim(); $queries.Insert(0, $q); $qe = [uri]::EscapeDataString($q)
        & $add 'Microsoft Learn' 'Microsoft' 'mcp-text' 'https://learn.microsoft.com/api/mcp' (& $learn "$Product $q") $null
        & $add 'Microsoft Q&A' 'Microsoft' 'learn-text' "https://learn.microsoft.com/api/search?search=$qe&locale=en-us&`$top=5&scope=Q%26A" $null $null
        $qw = [uri]::EscapeDataString((($need | Select-Object -First 4) -join ' '))
        foreach ($b in ($script:Blogs | Where-Object { -not $_.TitlesOnly } | Select-Object -First 5)) { & $add $b.Name $b.Tier 'wp-text' "$($b.Base)/wp-json/wp/v2/posts?search=$qw&per_page=4&_fields=title,link,date,content" $null $null }
        if ($Installer -like 'PSAppDeploy*') { & $add 'PSADT forum' 'Community' 'discourse-text' "https://discourse.psappdeploytoolkit.com/search.json?q=$qw" $null $null }
    }
    foreach ($i in $infoList) {
        $queries.Add("$($i.Phrase) $Topic".Trim())
        if ($null -ne $i.Win32 -and $i.Win32 -ge 60000) { & $add 'PSADT forum' 'Community' 'discourse' "https://discourse.psappdeploytoolkit.com/search.json?q=$($i.Search)" $null $i }
        else {
            & $add 'Microsoft Learn' 'Microsoft' 'mcp' 'https://learn.microsoft.com/api/mcp' (& $learn "$Product installation error $($i.Phrase) $(@($i.Tokens) -join ' ') $Topic $AppTerm") $i
            $qa = [uri]::EscapeDataString($(if ($i.Phrase -match '^0x') { $i.Phrase } else { "$Product $($i.Phrase)" }))
            & $add 'Microsoft Q&A' 'Microsoft' 'learn' "https://learn.microsoft.com/api/search?search=$qa&locale=en-us&`$top=5&scope=Q%26A" $null $i
        }
        $qb = [uri]::EscapeDataString($i.Search)
        foreach ($b in $script:Blogs) {
            if ($b.TitlesOnly) { & $add $b.Name $b.Tier 'wpsearch' "$($b.Base)/wp-json/wp/v2/search?search=$qb&per_page=5&subtype=post" $null $i }
            else { & $add $b.Name $b.Tier 'wp' "$($b.Base)/wp-json/wp/v2/posts?search=$qb&per_page=4&_fields=title,link,date,content" $null $i }
        }
    }
    Invoke-Request $jobs.ToArray()

    $hits = [System.Collections.Generic.List[object]]::new(); $answered = 0; $failed = New-Object System.Collections.Generic.List[string]
    foreach ($j in $jobs) {
        $raw = $j.Raw
        if (-not $raw) { if (-not $failed.Contains($j.Name)) { $failed.Add($j.Name) }; continue }
        $answered++
        $items = @()
        try {
            switch -Wildcard ($j.Kind) {
                'mcp*' {
                    # Microsoft Learn MCP: one JSON-RPC answer, plain or as an event stream.
                    $line = ($raw -split "`n" | Where-Object { $_ -like 'data:*' } | Select-Object -First 1); $json = if ($line) { $line.Substring(5) } else { $raw }
                    $inner = (ConvertFrom-Json -InputObject $json).result.content[0].text
                    $items = @((ConvertFrom-Json -InputObject $inner).results | ForEach-Object { [pscustomobject]@{ Title = $_.title; Url = $_.contentUrl; Text = $_.content; Date = $null } })
                }
                'learn*' { $items = @((ConvertFrom-Json -InputObject $raw).results | ForEach-Object { [pscustomobject]@{ Title = ("$($_.title)" -replace ' - Microsoft Q&A$', ''); Url = $_.url; Text = "$($_.title). $(ConvertTo-PlainText "$($_.description)")"; Date = $_.lastUpdatedDate } }) }
                'wp-text' { $base = $j.Url -replace '/wp-json/.*$', ''; $items = @(ConvertFrom-JsonList $raw | ForEach-Object { ConvertFrom-Post $_ $base }) }
                'wp' { $base = $j.Url -replace '/wp-json/.*$', ''; $items = @(ConvertFrom-JsonList $raw | ForEach-Object { ConvertFrom-Post $_ $base }) }
                'wpsearch' { $items = @(ConvertFrom-JsonList $raw | ForEach-Object { $tt = (ConvertTo-PlainText $_.title).Trim(); [pscustomobject]@{ Title = $tt; Url = $_.url; Text = $tt; Date = $null } }) }
                'discourse*' {
                    $d = ConvertFrom-Json -InputObject $raw
                    $items = @($d.topics | Select-Object -First 5 | ForEach-Object { $tp = $_; $blurb = ($d.posts | Where-Object { $_.topic_id -eq $tp.id } | Select-Object -First 1).blurb; [pscustomobject]@{ Title = $tp.title; Url = "https://discourse.psappdeploytoolkit.com/t/$($tp.slug)/$($tp.id)"; Text = "$($tp.title). $blurb"; Date = $tp.created_at } })
                }
            }
        } catch { Write-Verbose "Answer of $($j.Name) not understood." }
        foreach ($it in $items) {
            if (-not (Test-ArticleUrl "$($it.Url)")) { continue }
            if ("$($it.Title)" -match '(?i)\b(android|ios|ipados|macos|linux|ubuntu|wsl)\b') { continue }
            $ex = $null; $score = 0; $tok = @(); $inBody = $true; if ($j.Info) { $tok = @($j.Info.Tokens); if ("$($it.Title) $($it.Text)" -notmatch $j.Info.Need) { continue } }
            if ($j.Kind -eq 'mcp-topic') { $ex = (($it.Text -replace '\s+', ' ').Trim()); $ex = $ex.Substring(0, [math]::Min(300, $ex.Length)) + '...'; $score = 10 }
            elseif ($j.Kind -like '*-text') {
                # Text search: at least two words of the error line (or half of them) must be in the article.
                $low = "$($it.Title) $($it.Text)".ToLowerInvariant(); $have = @($need | Where-Object { $low.Contains($_) })
                if ($have.Count -lt [math]::Max(2, [math]::Ceiling($need.Count / 2))) { continue }
                $plain = ("$($it.Text)" -replace '\s+', ' ').Trim(); $best = ''; $bn = 0
                foreach ($s in [regex]::Split($plain, '(?<=[.!?])\s+')) { $n = @($have | Where-Object { $s.ToLowerInvariant().Contains($_) }).Count; if ($n -gt $bn -and $s.Length -le 400) { $bn = $n; $best = $s } }
                $ex = if ($best) { $best } else { $plain.Substring(0, [math]::Min(300, $plain.Length)) + '...' }; $score = 8 + 3 * $have.Count
            }
            else {
                # A sentence from the article says more than the title again.
                $body = "$($it.Text)"; if ($it.Title -and $body.StartsWith("$($it.Title)")) { $body = $body.Substring("$($it.Title)".Length) }
                $ex = Get-CodeExcerpt $body $tok; $inBody = [bool]$ex; if (-not $ex) { $ex = Get-CodeExcerpt "$($it.Text)" $tok }
                if (-not $ex -or ($j.Info.Hex -like 'MSI*' -and $ex -notmatch $j.Info.Need)) { continue }; $score = 20; if ($inBody) { $score += 2 }; if ((Get-CodeExcerpt "$($it.Title)" $tok) -and ($j.Info.Hex -notlike 'MSI*' -or "$($it.Title)" -match $j.Info.Need)) { $score += 40 }
                if (-not $inBody) { $ex = '' }
            }
            if ("$($it.Title)" -match '(?i)intune|win32') { $score += 20 } elseif ("$($it.Text)" -match '(?i)intune') { $score += 8 }
            if ([regex]::Matches("$($it.Title)", '[^\x00-\u024F\u2010-\u2030]').Count -gt 5) { $score -= 30 }
            $score += switch ($j.Tier) { 'Microsoft' { 12 } 'MVP blog' { 8 } default { 4 } }
            if ($infoList.Count -gt 1 -and $j.Info -eq $infoList[0]) { $score += 5 }
            $when = [datetime]::MinValue; $dateText = ''; if ($it.Date -and [datetime]::TryParse("$($it.Date)", [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$when)) { $dateText = $when.ToString('yyyy-MM-dd'); if ($when -gt (Get-Date).AddYears(-3)) { $score += 4 } }
            $codeText = if ($j.Info) { $j.Info.Display } else { '' }
            $fit = Test-ArticleFit "$($it.Title)" "$($it.Text)" $codeText $Installer ($inBody -or $j.Kind -like 'mcp*' -or $j.Kind -like '*-text')
            if ($j.Kind -eq 'mcp-topic') { $fit = [pscustomobject]@{ Fits = ("$($it.Title) $($it.Text)" -match $script:OnTopicRx); Why = "General Microsoft article about '$Topic'. It names no error code." } }
            if (-not $fit.Fits) { $score -= 25 }
            $hits.Add([pscustomobject]@{ Title = "$($it.Title)"; Url = "$($it.Url)"; Source = $j.Name; Tier = $j.Tier; Excerpt = $ex; Date = $dateText; Score = $score
                    Opened = ($j.Kind -ne 'wpsearch'); Fits = [bool]$fit.Fits; FitWhy = $fit.Why; Advice = $(if ($fit.Fits -and $j.Kind -ne 'wpsearch') { Get-ArticleAdvice "$($it.Text)" "$ex" } else { '' }) })
        }
    }
    $seen = @{}; $per = @{}; $best = [System.Collections.Generic.List[object]]::new()
    foreach ($h in ($hits | Sort-Object Score -Descending)) {
        $u = ($h.Url -replace '#.*$', '' -replace '[?&]wt\.mc_id=[^&]*', '').TrimEnd('/').ToLowerInvariant(); $t = ($h.Title -replace '\W', '').ToLowerInvariant()
        if ($seen[$u] -or $seen[$t] -or [int]$per[$h.Source] -ge 3) { continue }
        $seen[$u] = $true; $seen[$t] = $true; $per[$h.Source] = [int]$per[$h.Source] + 1; $best.Add($h)
        if ($best.Count -ge $Max) { break }
    }
    $result = [pscustomobject]@{ Articles = $best.ToArray(); Online = ($answered -gt 0); Asked = $jobs.Count; NoAnswer = $failed.ToArray(); Query = ($queries | Select-Object -First 1) }
    if ($result.Online) { $script:WebCache[$key] = $result }
    return $result
}

# SIG # Begin signature block
# MIIHIwYJKoZIhvcNAQcCoIIHFDCCBxACAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCB3hqjFujH8GDlO
# OQ0fhCqNiDNTq3zyfXceLbs8Qm9GXqCCBBEwggQNMIICdaADAgECAgkAmzJrHcCZ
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
# MSIEIBkiAh2itOXAXaggDuyF0NjHQ851Z0RwecEyJXj/d6g3MA0GCSqGSIb3DQEB
# AQUABIIBgHTLCTE6Z0NHwrOJ5GBA4yCWADnWVHaiPSIECkTL79BV03mYOs+YYHVH
# kPYAdsfM9U4NUColTt4K9KFOWBxRBk72T+gtzBVn5UC2L/fafp8qj1ZCUeEnOq+D
# 0sjFZfr0xim7Wb5yJYsEoNMDog55A9TNOhcZkI2pv8/c2S8a1xb3kJnD9rePgDAb
# sCd75+TRzlQ5bcmKoMKshLmmuU8PWFyFBnRXHSlFBvzmSzs5rHxsz5H/SHVQ5Bzv
# dhhOTbZ/ASm/qGN4c469Mv6R+KrJHUkpnpKAz5vKJO23mQOX1iWM0dHPOw1kCs+Z
# 8a3JyiaBL9q8ci1W4ATQz3ZG7bDql7ssfKAWZx8en+reoHmh/+P1eyFwykcYJ2SF
# j7gHAvb+bds9Wsv0J1PVT8BCeMPqSkCZGFGqwAo0aTP1k3dFnoNXvssRyrgXQdbL
# o1GNfDd1dD9iUHW6MGgfxjwDwN4O74LtTQ//e0/+kC7T3FwfT8J6oT/Pm8GqZnPs
# qldaRMxodA==
# SIG # End signature block
