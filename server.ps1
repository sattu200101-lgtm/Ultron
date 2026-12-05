param(
    [int]$Port = 0
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RootDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $RootDir) { $RootDir = (Get-Location).Path }
$DataDir = Join-Path $RootDir "data"
$EnvPath = Join-Path $RootDir ".env"

if (-not (Test-Path $DataDir)) {
    New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
}

function Load-Config {
    $cfg = @{
        GEMINI_API_KEY      = ""
        ELEVENLABS_API_KEY  = ""
        GEMINI_MODEL        = "gemini-3-flash-preview"
        ELEVENLABS_VOICE_ID = "pNInz6obpgDQGcFmaJgB"
        GEMINI_TTS_MODEL    = "gemini-3.8-flash-tts"
        GEMINI_TTS_VOICE    = "Charon"
        PORT                = "8000"
    }
    if (Test-Path $EnvPath) {
        foreach ($line in Get-Content $EnvPath -Encoding UTF8) {
            $trimmed = $line.Trim()
            if (-not $trimmed -or $trimmed.StartsWith("#")) { continue }
            $idx = $trimmed.IndexOf("=")
            if ($idx -gt 0) {
                $k = $trimmed.Substring(0, $idx).Trim()
                $v = $trimmed.Substring($idx + 1).Trim()
                $cfg[$k] = $v
            }
        }
    }
    return $cfg
}

function Save-Config($cfg) {
    $lines = @(
        "GEMINI_API_KEY=$($cfg.GEMINI_API_KEY)",
        "ELEVENLABS_API_KEY=$($cfg.ELEVENLABS_API_KEY)",
        "GEMINI_MODEL=$($cfg.GEMINI_MODEL)",
        "ELEVENLABS_VOICE_ID=$($cfg.ELEVENLABS_VOICE_ID)",
        "GEMINI_TTS_MODEL=$($cfg.GEMINI_TTS_MODEL)",
        "GEMINI_TTS_VOICE=$($cfg.GEMINI_TTS_VOICE)",
        "PORT=$($cfg.PORT)"
    )
    [System.IO.File]::WriteAllLines($EnvPath, $lines, [System.Text.UTF8Encoding]::new($false))
}

$script:Config = Load-Config
if ($Port -gt 0) { $script:Config.PORT = "$Port" }
$ListenPort = [int]$script:Config.PORT
if ($ListenPort -le 0) { $ListenPort = 8000 }

function Mask-Secret([string]$val) {
    if (-not $val) { return "" }
    if ($val.Length -le 8) { return "****" }
    return $val.Substring(0, 5) + "..." + $val.Substring($val.Length - 4)
}

function To-JsonString($obj, [switch]$AsArray) {
    if ($AsArray) {
        $arr = @($obj)
        if ($arr.Count -eq 0) { return "[]" }
        if ($arr.Count -eq 1) {
            $single = ($arr[0] | ConvertTo-Json -Depth 15 -Compress)
            return "[$single]"
        }
        return ($arr | ConvertTo-Json -Depth 15 -Compress)
    }
    return ($obj | ConvertTo-Json -Depth 15 -Compress)
}

function Read-Store([string]$name) {
    $path = Join-Path $DataDir "$name.json"
    if (-not (Test-Path $path)) { return @() }
    $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8).Trim()
    if (-not $raw) { return @() }
    try {
        $parsed = $raw | ConvertFrom-Json
        if ($null -eq $parsed) { return @() }
        if ($parsed -is [System.Array]) { return @($parsed) }
        return @($parsed)
    } catch {
        return @()
    }
}

function Write-Store([string]$name, $items) {
    $path = Join-Path $DataDir "$name.json"
    $json = To-JsonString $items -AsArray
    [System.IO.File]::WriteAllText($path, $json, [System.Text.UTF8Encoding]::new($false))
}

function Read-RequestBody($request) {
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Send-Bytes($response, [byte[]]$bytes, [string]$contentType, [int]$statusCode = 200, $headers = $null) {
    $response.StatusCode = $statusCode
    $response.ContentType = $contentType
    $response.Headers["Access-Control-Allow-Origin"] = "*"
    $response.Headers["Access-Control-Allow-Methods"] = "GET, POST, DELETE, OPTIONS"
    $response.Headers["Access-Control-Allow-Headers"] = "Content-Type"
    $response.Headers["Access-Control-Expose-Headers"] = "X-Voice-Engine, X-Voice-Warning"
    if ($headers) {
        foreach ($k in $headers.Keys) { $response.Headers[$k] = [string]$headers[$k] }
    }
    $response.ContentLength64 = $bytes.Length
    $response.OutputStream.Write($bytes, 0, $bytes.Length)
}

function Send-Json($response, $obj, [int]$statusCode = 200, [switch]$AsArray) {
    $json = if ($obj -is [string]) { $obj } else { To-JsonString $obj -AsArray:$AsArray }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    Send-Bytes $response $bytes "application/json; charset=utf-8" $statusCode
}

function Invoke-HttpJsonPost([string]$url, [string]$jsonBody, $headers = $null, [int]$timeoutMs = 45000) {
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.Method = "POST"
    $req.ContentType = "application/json; charset=utf-8"
    $req.Timeout = $timeoutMs
    $req.ReadWriteTimeout = $timeoutMs
    if ($headers) {
        foreach ($k in $headers.Keys) { $req.Headers[$k] = [string]$headers[$k] }
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($jsonBody)
    $req.ContentLength = $bytes.Length
    $stream = $req.GetRequestStream()
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Close()
    try {
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $text = $sr.ReadToEnd()
        $sr.Close(); $resp.Close()
        return @{ ok = $true; status = 200; body = $text; data = ($text | ConvertFrom-Json) }
    } catch [System.Net.WebException] {
        $status = 500; $errBody = $_.Exception.Message
        if ($_.Exception.Response) {
            $status = [int]$_.Exception.Response.StatusCode
            $sr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $errBody = $sr.ReadToEnd(); $sr.Close()
        }
        return @{ ok = $false; status = $status; error = $errBody }
    }
}

function Invoke-HttpBinaryPost([string]$url, [string]$jsonBody, $headers = $null, [int]$timeoutMs = 30000) {
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.Method = "POST"
    $req.ContentType = "application/json; charset=utf-8"
    $req.Timeout = $timeoutMs
    if ($headers) {
        foreach ($k in $headers.Keys) {
            if ($k -ieq "Accept") { $req.Accept = [string]$headers[$k] }
            else { $req.Headers[$k] = [string]$headers[$k] }
        }
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($jsonBody)
    $req.ContentLength = $bytes.Length
    $stream = $req.GetRequestStream()
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Close()
    try {
        $resp = $req.GetResponse()
        $ms = New-Object System.IO.MemoryStream
        $resp.GetResponseStream().CopyTo($ms)
        $ct = $resp.ContentType
        $resp.Close()
        return @{ ok = $true; status = 200; contentType = $ct; bytes = $ms.ToArray() }
    } catch [System.Net.WebException] {
        $status = 500; $errBody = $_.Exception.Message
        if ($_.Exception.Response) {
            $status = [int]$_.Exception.Response.StatusCode
            $sr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $errBody = $sr.ReadToEnd(); $sr.Close()
        }
        return @{ ok = $false; status = $status; error = $errBody }
    }
}
function Invoke-YouTubeSearch([string]$query, [int]$maxResults = 6) {
    if (-not $query) { return @() }
    if ($maxResults -lt 1) { $maxResults = 6 }
    if ($maxResults -gt 12) { $maxResults = 12 }
    $encoded = [System.Uri]::EscapeDataString($query)
    $url = "https://www.youtube.com/results?search_query=$encoded"
    try {
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Method = "GET"
        $req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
        $req.Headers["Accept-Language"] = "en-US,en;q=0.9"
        $req.Timeout = 15000
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $html = $sr.ReadToEnd()
        $sr.Close(); $resp.Close()

        $results = @(); $seen = @{}
        $m = [regex]::Match($html, 'var ytInitialData = (\{.+?\});</script>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
        if ($m.Success) {
            try {
                $ytData = $m.Groups[1].Value | ConvertFrom-Json
                $sections = $ytData.contents.twoColumnSearchResultsRenderer.primaryContents.sectionListRenderer.contents
                foreach ($sec in $sections) {
                    $items = $sec.itemSectionRenderer.contents
                    if (-not $items) { continue }
                    foreach ($it in $items) {
                        $vr = $it.videoRenderer
                        if (-not $vr -or -not $vr.videoId) { continue }
                        $vid = [string]$vr.videoId
                        if ($seen.ContainsKey($vid)) { continue }
                        $seen[$vid] = $true
                        $title = if ($vr.title.runs) { ($vr.title.runs | ForEach-Object { $_.text }) -join "" } else { [string]$vr.title.simpleText }
                        $channel = if ($vr.ownerText.runs) { ($vr.ownerText.runs | ForEach-Object { $_.text }) -join "" } else { "YouTube" }
                        $dur = if ($vr.lengthText.simpleText) { [string]$vr.lengthText.simpleText } else { "LIVE" }
                        $views = if ($vr.shortViewCountText.simpleText) { [string]$vr.shortViewCountText.simpleText } else { "" }
                        $results += [ordered]@{
                            videoId = $vid; title = $title; channel = $channel; duration = $dur; views = $views
                            thumbnail = "https://i.ytimg.com/vi/$vid/hqdefault.jpg"
                            url = "https://www.youtube.com/watch?v=$vid"
                            embedUrl = "https://www.youtube.com/embed/$vid?autoplay=1&rel=0"
                        }
                        if ($results.Count -ge $maxResults) { break }
                    }
                    if ($results.Count -ge $maxResults) { break }
                }
            } catch {}
        }
        if ($results.Count -eq 0) {
            foreach ($mx in [regex]::Matches($html, '"videoId":"([a-zA-Z0-9_-]{11})"')) {
                $vid = $mx.Groups[1].Value
                if ($seen.ContainsKey($vid)) { continue }
                $seen[$vid] = $true
                $results += [ordered]@{
                    videoId = $vid; title = "$query ($vid)"; channel = "YouTube"; duration = ""; views = ""
                    thumbnail = "https://i.ytimg.com/vi/$vid/hqdefault.jpg"
                    url = "https://www.youtube.com/watch?v=$vid"
                    embedUrl = "https://www.youtube.com/embed/$vid?autoplay=1&rel=0"
                }
                if ($results.Count -ge $maxResults) { break }
            }
        }
        return $results
    } catch { return @() }
}

function Build-GoogleCalendarUrl($evt) {
    $startStr = ""; $endStr = ""
    try {
        $s = [datetime]::Parse($evt.startIso)
        $e = if ($evt.endIso) { [datetime]::Parse($evt.endIso) } else { $s.AddMinutes(30) }
        $startStr = $s.ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
        $endStr = $e.ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
    } catch {}
    $qTitle = [System.Uri]::EscapeDataString([string]$evt.title)
    $qDesc = [System.Uri]::EscapeDataString(([string]$evt.description) + $(if ($evt.meetUrl) { "`nMeet: $($evt.meetUrl)" } else { "" }))
    $qLoc = [System.Uri]::EscapeDataString([string]$evt.location)
    $url = "https://calendar.google.com/calendar/render?action=TEMPLATE&text=$qTitle&details=$qDesc&location=$qLoc"
    if ($startStr -and $endStr) { $url += "&dates=$startStr/$endStr" }
    return $url
}

function Invoke-UltronTool([string]$name, $toolArgs, [ref]$uiActions) {
    $nowIso = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
    switch ($name) {
        "youtube_search" {
            $q = [string]$toolArgs.query
            $max = if ($toolArgs.maxResults) { [int]$toolArgs.maxResults } else { 6 }
            $videos = @(Invoke-YouTubeSearch $q $max)
            $uiActions.Value += [ordered]@{ type = "youtube_results"; query = $q; videos = $videos }
            return @{ ok = $true; query = $q; count = $videos.Count; videos = $videos }
        }
        "youtube_play" {
            $vid = [string]$toolArgs.videoId; $q = [string]$toolArgs.query; $video = $null
            if ($vid) {
                $video = [ordered]@{
                    videoId = $vid; title = if ($q) { $q } else { "YouTube Video ($vid)" }; channel = "YouTube"
                    thumbnail = "https://i.ytimg.com/vi/$vid/hqdefault.jpg"
                    url = "https://www.youtube.com/watch?v=$vid"; embedUrl = "https://www.youtube.com/embed/$vid?autoplay=1&rel=0"
                }
            } elseif ($q) {
                $vids = @(Invoke-YouTubeSearch $q 4)
                if ($vids.Count -gt 0) {
                    $video = $vids[0]
                    $uiActions.Value += [ordered]@{ type = "youtube_results"; query = $q; videos = $vids }
                }
            }
            if ($video) {
                $uiActions.Value += [ordered]@{ type = "youtube_play"; video = $video }
                return @{ ok = $true; playing = $video }
            }
            return @{ ok = $false; message = "No matching YouTube video found." }
        }
        "calendar_list" {
            $events = @(Read-Store "calendar")
            $dateFilter = [string]$toolArgs.date
            if ($dateFilter) { $events = @($events | Where-Object { ([string]$_.startIso).StartsWith($dateFilter) }) }
            $events = @($events | Sort-Object { $_.startIso })
            return @{ ok = $true; count = $events.Count; events = $events }
        }
        "calendar_create" {
            $events = @(Read-Store "calendar")
            if (-not ([string]$toolArgs.title).Trim()) { return @{ ok = $false; error = "Event title cannot be empty." } }; $id = "evt_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
            $startIso = [string]$toolArgs.startIso; $endIso = [string]$toolArgs.endIso
            if (-not $endIso -and $startIso) {
                try { $endIso = ([datetime]::Parse($startIso)).AddMinutes(45).ToString("yyyy-MM-ddTHH:mm:ss") } catch {}
            }
            $withMeet = [bool]$toolArgs.withMeet
            $meetUrl = if ($withMeet) { "https://meet.google.com/new" } else { "" }
            $evt = [ordered]@{
                id = $id; title = [string]$toolArgs.title; startIso = $startIso; endIso = $endIso
                description = [string]$toolArgs.description
                location = if ($toolArgs.location) { [string]$toolArgs.location } elseif ($withMeet) { "Google Meet" } else { "" }
                meetUrl = $meetUrl; createdAt = $nowIso
            }
            $evt["googleCalendarUrl"] = Build-GoogleCalendarUrl $evt
            $events += $evt
            Write-Store "calendar" $events
            $uiActions.Value += [ordered]@{ type = "calendar_updated"; event = $evt }
            if ($withMeet) {
                $meets = @(Read-Store "meets")
                $mRec = [ordered]@{ id = "meet_" + [guid]::NewGuid().ToString("N").Substring(0, 8); title = $evt.title; meetUrl = $meetUrl; scheduledFor = $startIso; participants = @(); createdAt = $nowIso }
                $meets += $mRec; Write-Store "meets" $meets
                $uiActions.Value += [ordered]@{ type = "meet_created"; meet = $mRec }
            }
            return @{ ok = $true; event = $evt }
        }
        "calendar_delete" {
            $events = @(Read-Store "calendar")
            $targetId = [string]$toolArgs.eventId; $targetTitle = ([string]$toolArgs.title).ToLower()
            $kept = @(); $removed = @()
            foreach ($e in $events) {
                if (($targetId -and $e.id -eq $targetId) -or ($targetTitle -and ([string]$e.title).ToLower().Contains($targetTitle))) { $removed += $e } else { $kept += $e }
            }
            Write-Store "calendar" $kept
            $uiActions.Value += [ordered]@{ type = "calendar_updated" }
            return @{ ok = $true; removedCount = $removed.Count; removed = $removed }
        }
        "meet_create" {
            $meets = @(Read-Store "meets")
            $rec = [ordered]@{
                id = "meet_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
                title = if ($toolArgs.title) { [string]$toolArgs.title } else { "Ultron Instant Meet" }
                meetUrl = if ($toolArgs.customUrl) { [string]$toolArgs.customUrl } else { "https://meet.google.com/new" }
                scheduledFor = if ($toolArgs.scheduledFor) { [string]$toolArgs.scheduledFor } else { $nowIso }
                participants = if ($toolArgs.participants) { @($toolArgs.participants) } else { @() }
                createdAt = $nowIso
            }
            $meets = @($rec) + $meets
            Write-Store "meets" $meets
            $uiActions.Value += [ordered]@{ type = "meet_launch"; meet = $rec }
            return @{ ok = $true; meet = $rec }
        }
        "meet_list" { $meets = @(Read-Store "meets"); return @{ ok = $true; count = $meets.Count; meets = $meets } }
        "contact_save" {
            $contacts = @(Read-Store "contacts")
            $nameVal = [string]$toolArgs.name
            $existing = $contacts | Where-Object { ([string]$_.name).ToLower() -eq $nameVal.ToLower() } | Select-Object -First 1
            if ($existing) {
                if ($toolArgs.phone) { $existing.phone = [string]$toolArgs.phone }
                if ($toolArgs.email) { $existing.email = [string]$toolArgs.email }
                if ($toolArgs.notes) { $existing.notes = [string]$toolArgs.notes }
                Write-Store "contacts" $contacts
                $uiActions.Value += [ordered]@{ type = "contacts_updated"; contact = $existing }
                return @{ ok = $true; updated = $true; contact = $existing }
            } else {
                $cnt = [ordered]@{ id = "cnt_" + [guid]::NewGuid().ToString("N").Substring(0, 8); name = $nameVal; phone = [string]$toolArgs.phone; email = [string]$toolArgs.email; notes = [string]$toolArgs.notes }
                $contacts += $cnt; Write-Store "contacts" $contacts
                $uiActions.Value += [ordered]@{ type = "contacts_updated"; contact = $cnt }
                return @{ ok = $true; updated = $false; contact = $cnt }
            }
        }
        "contact_list" {
            $contacts = @(Read-Store "contacts"); $q = ([string]$toolArgs.query).ToLower()
            if ($q) { $contacts = @($contacts | Where-Object { ([string]$_.name).ToLower().Contains($q) -or ([string]$_.phone).ToLower().Contains($q) -or ([string]$_.email).ToLower().Contains($q) }) }
            return @{ ok = $true; count = $contacts.Count; contacts = $contacts }
        }
        "call_contact" {
            $target = [string]$toolArgs.target; $mode = if ($toolArgs.mode -eq "video") { "video" } else { "voice" }
            $contacts = @(Read-Store "contacts")
            $match = $contacts | Where-Object { ([string]$_.name).ToLower().Contains($target.ToLower()) -or ([string]$_.phone) -eq $target -or ([string]$_.email).ToLower() -eq $target.ToLower() } | Select-Object -First 1
            $targetName = if ($match) { [string]$match.name } else { $target }
            $phone = if ($match -and $match.phone) { [string]$match.phone } elseif ($target -match '^\+?[\d\-\s\(\)]{5,}$') { $target } else { "" }
            $email = if ($match -and $match.email) { [string]$match.email } else { "" }
            $dialUri = if ($mode -eq "video") { "https://meet.google.com/new" } elseif ($phone) { "tel:" + ($phone -replace '[^\d\+]', '') } else { "" }
            $calls = @(Read-Store "calls")
            $callRec = [ordered]@{ id = "call_" + [guid]::NewGuid().ToString("N").Substring(0, 8); targetName = $targetName; phone = $phone; email = $email; mode = $mode; dialUri = $dialUri; timestamp = $nowIso; status = "initiated" }
            $calls = @($callRec) + $calls
            if ($calls.Count -gt 40) { $calls = $calls[0..39] }
            Write-Store "calls" $calls
            $uiActions.Value += [ordered]@{ type = "call_start"; call = $callRec }
            return @{ ok = $true; call = $callRec }
        }
        "memory_save" {
            $mems = @(Read-Store "memory")
            $content = ([string]$toolArgs.content).Trim(); if (-not $content) { return @{ ok = $false; error = "Memory content cannot be empty." } }
            $cat = if ($toolArgs.category) { [string]$toolArgs.category } else { "fact" }
            $imp = if ($toolArgs.importance) { [string]$toolArgs.importance } else { "medium" }
            $dup = $mems | Where-Object { ([string]$_.content).ToLower() -eq $content.ToLower() } | Select-Object -First 1
            if ($dup) { return @{ ok = $true; deduplicated = $true; memory = $dup } }
            $mem = [ordered]@{ id = "mem_" + [guid]::NewGuid().ToString("N").Substring(0, 8); category = $cat; content = $content; importance = $imp; createdAt = $nowIso }
            $mems = @($mem) + $mems
            Write-Store "memory" $mems
            $uiActions.Value += [ordered]@{ type = "memory_updated"; memory = $mem }
            return @{ ok = $true; memory = $mem }
        }
        "memory_search" {
            $mems = @(Read-Store "memory"); $q = ([string]$toolArgs.query).ToLower()
            if ($q) { $mems = @($mems | Where-Object { ([string]$_.content).ToLower().Contains($q) -or ([string]$_.category).ToLower().Contains($q) }) }
            return @{ ok = $true; count = $mems.Count; memories = $mems }
        }
        "memory_delete" {
            $mems = @(Read-Store "memory"); $id = [string]$toolArgs.id; $q = ([string]$toolArgs.query).ToLower()
            $kept = @(); $removed = 0
            foreach ($m in $mems) {
                if (($id -and $m.id -eq $id) -or ($q -and ([string]$m.content).ToLower().Contains($q))) { $removed++ } else { $kept += $m }
            }
            Write-Store "memory" $kept
            $uiActions.Value += [ordered]@{ type = "memory_updated" }
            return @{ ok = $true; removed = $removed }
        }
        default { return @{ ok = $false; error = "Unknown tool: $name" } }
    }
}
$script:ToolDeclarations = @(
    @{ name = "youtube_search"; description = "Search YouTube for videos, tutorials, music, or podcasts and display results in the YouTube HUD bay."; parameters = @{ type = "OBJECT"; properties = @{ query = @{ type = "STRING"; description = "Search query for YouTube" }; maxResults = @{ type = "INTEGER"; description = "Max results (1-10)" } }; required = @("query") } },
    @{ name = "youtube_play"; description = "Play a specific YouTube video in Ultron embedded player by query or videoId."; parameters = @{ type = "OBJECT"; properties = @{ query = @{ type = "STRING"; description = "Search query to find and play the top video" }; videoId = @{ type = "STRING"; description = "Optional 11-char YouTube video ID" } } } },
    @{ name = "calendar_list"; description = "List upcoming or date-filtered calendar events."; parameters = @{ type = "OBJECT"; properties = @{ date = @{ type = "STRING"; description = "Optional YYYY-MM-DD prefix filter" } } } },
    @{ name = "calendar_create"; description = "Create a new calendar event. Use current local time context to compute exact ISO timestamps."; parameters = @{ type = "OBJECT"; properties = @{ title = @{ type = "STRING" }; startIso = @{ type = "STRING"; description = "ISO 8601 e.g. 2026-12-05T15:00:00" }; endIso = @{ type = "STRING" }; description = @{ type = "STRING" }; location = @{ type = "STRING" }; withMeet = @{ type = "BOOLEAN" } }; required = @("title", "startIso") } },
    @{ name = "calendar_delete"; description = "Delete a calendar event by eventId or matching title."; parameters = @{ type = "OBJECT"; properties = @{ eventId = @{ type = "STRING" }; title = @{ type = "STRING" } } } },
    @{ name = "meet_create"; description = "Create or launch a Google Meet video meeting room."; parameters = @{ type = "OBJECT"; properties = @{ title = @{ type = "STRING" }; participants = @{ type = "ARRAY"; items = @{ type = "STRING" } }; scheduledFor = @{ type = "STRING" }; customUrl = @{ type = "STRING" } } } },
    @{ name = "meet_list"; description = "List recent and scheduled Google Meet sessions."; parameters = @{ type = "OBJECT"; properties = @{} } },
    @{ name = "call_contact"; description = "Initiate a voice or video call to a contact name, phone number, or email."; parameters = @{ type = "OBJECT"; properties = @{ target = @{ type = "STRING" }; mode = @{ type = "STRING"; description = "voice or video" } }; required = @("target") } },
    @{ name = "contact_save"; description = "Save or update a person in the Contacts directory."; parameters = @{ type = "OBJECT"; properties = @{ name = @{ type = "STRING" }; phone = @{ type = "STRING" }; email = @{ type = "STRING" }; notes = @{ type = "STRING" } }; required = @("name") } },
    @{ name = "contact_list"; description = "Search or list saved contacts."; parameters = @{ type = "OBJECT"; properties = @{ query = @{ type = "STRING" } } } },
    @{ name = "memory_save"; description = "Save an important fact, user preference, person detail, task, or note into persistent long-term memory."; parameters = @{ type = "OBJECT"; properties = @{ category = @{ type = "STRING"; description = "fact, preference, person, task, or note" }; content = @{ type = "STRING" }; importance = @{ type = "STRING"; description = "low, medium, or high" } }; required = @("content") } },
    @{ name = "memory_search"; description = "Search persistent memory."; parameters = @{ type = "OBJECT"; properties = @{ query = @{ type = "STRING" } } } },
    @{ name = "memory_delete"; description = "Delete a memory by id or matching text."; parameters = @{ type = "OBJECT"; properties = @{ id = @{ type = "STRING" }; query = @{ type = "STRING" } } } }
)

function Invoke-UltronBrain([string]$userMessage, $clientHistory, [string]$modelOverride, [bool]$voiceMode) {
    $apiKey = $script:Config.GEMINI_API_KEY
    if (-not $apiKey) { return @{ ok = $false; error = "GEMINI_API_KEY is not configured." } }
    $model = if ($modelOverride) { $modelOverride } else { $script:Config.GEMINI_MODEL }
    if ($model.StartsWith("models/")) { $model = $model.Substring(7) }

    $memories = @(Read-Store "memory")
    $events = @(Read-Store "calendar")
    $contacts = @(Read-Store "contacts")
    $nowStr = (Get-Date).ToString("dddd, yyyy-MM-dd HH:mm:ss (zzz)")

    $memText = if ($memories.Count -gt 0) { ($memories | Select-Object -First 30 | ForEach-Object { "- [$($_.category)] $($_.content) (id=$($_.id))" }) -join "`n" } else { "(none yet)" }
    $evtText = if ($events.Count -gt 0) { ($events | Sort-Object { $_.startIso } | Select-Object -First 15 | ForEach-Object { "- $($_.title) | $($_.startIso) | id=$($_.id)" }) -join "`n" } else { "(no upcoming events)" }
    $cntText = if ($contacts.Count -gt 0) { ($contacts | Select-Object -First 20 | ForEach-Object { "- $($_.name) | phone=$($_.phone) | email=$($_.email)" }) -join "`n" } else { "(no contacts saved)" }

    $voiceHint = if ($voiceMode) {
        "Voice-first mode is ACTIVE: keep spoken answers crisp, natural, punchy, and free of raw markdown clutter unless sharing code or structured details."
    } else {
        "Chatbot mode is active: answer user questions thoroughly, clearly, and accurately."
    }

    $sysPrompt = @"
You are ULTRON, an advanced voice-first AI assistant and general-purpose intelligent chatbot.
Current local date/time: $nowStr
$voiceHint

CAPABILITIES & TOOLS:
1. YouTube (youtube_search, youtube_play) - search videos and launch playback directly in the HUD.
2. Calendar (calendar_list, calendar_create, calendar_delete) - manage events and generate Google Calendar links.
3. Google Meet (meet_create, meet_list) - create and track Meet video rooms.
4. Calls & Contacts (call_contact, contact_save, contact_list) - dial contacts via voice/video and manage the directory.
5. Persistent Memory (memory_save, memory_search, memory_delete) - remember facts, preferences, people, and notes across sessions.

MEMORY RULES:
- Whenever the user shares personal info, preferences, contacts, routines, or asks you to remember anything, proactively call memory_save.
- Reference stored memories, calendar, and contacts automatically without asking the user to repeat themselves.

STORED LONG-TERM MEMORIES:
$memText

CALENDAR EVENTS:
$evtText

CONTACTS:
$cntText
"@

    $contents = @()
    if ($clientHistory) {
        foreach ($msg in $clientHistory) {
            $r = if ($msg.role -eq "assistant" -or $msg.role -eq "model") { "model" } else { "user" }
            $txt = [string]$msg.text
            if ($txt) { $contents += @{ role = $r; parts = @(@{ text = $txt }) } }
        }
    }
    $contents += @{ role = "user"; parts = @(@{ text = $userMessage }) }

    $uiActions = @(); $toolsCalled = @(); $finalReply = ""
    $candidateModels = @($model, "gemini-3-flash-preview", "gemini-4-hydrogen", "gemini-flash-latest") | Select-Object -Unique

    for ($step = 0; $step -lt 6; $step++) {
        $payload = @{
            systemInstruction = @{ parts = @(@{ text = $sysPrompt }) }
            contents          = $contents
            tools             = @(@{ functionDeclarations = $script:ToolDeclarations })
        }
        $jsonPayload = $payload | ConvertTo-Json -Depth 20 -Compress
        $res = $null
        foreach ($tryModel in $candidateModels) {
            $tryUrl = "https://generativelanguage.googleapis.com/v1beta/models/${tryModel}:generateContent?key=$apiKey"
            $res = Invoke-HttpJsonPost $tryUrl $jsonPayload $null 45000
            if ($res.ok) { $model = $tryModel; break }
            if ($res.status -notin @(429, 500, 503)) { break }
        }
        if (-not $res.ok) { return @{ ok = $false; status = $res.status; error = "Brain temporarily unavailable (HTTP $($res.status)). Please retry." } }

        $cand = $res.data.candidates | Select-Object -First 1
        if (-not $cand -or -not $cand.content -or -not $cand.content.parts) {
            $finalReply = "No response generated by neural core."
            break
        }
        $parts = @($cand.content.parts)
        $fnCalls = @($parts | Where-Object { $null -ne $_.functionCall })
        if ($fnCalls.Count -eq 0) {
            $textParts = @($parts | Where-Object { $null -ne $_.text } | ForEach-Object { [string]$_.text })
            $finalReply = ($textParts -join "`n").Trim()
            break
        }
        $contents += @{ role = "model"; parts = $parts }
        $fnResponses = @()
        foreach ($p in $fnCalls) {
            $fc = $p.functionCall
            $tName = [string]$fc.name
            $tArgs = if ($fc.args) { $fc.args } else { @{} }
            $toolOut = Invoke-UltronTool $tName $tArgs ([ref]$uiActions)
            $toolsCalled += [ordered]@{ name = $tName; args = $tArgs; result = $toolOut }
            $fnResponses += @{ functionResponse = @{ name = $tName; response = @{ result = $toolOut } } }
        }
        $contents += @{ role = "user"; parts = $fnResponses }
    }

    if (-not $finalReply) { $finalReply = "Command executed." }

    $hist = @(Read-Store "history")
    $ts = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
    $hist += [ordered]@{ id = "msg_" + [guid]::NewGuid().ToString("N").Substring(0, 8); role = "user"; text = $userMessage; timestamp = $ts }
    $hist += [ordered]@{ id = "msg_" + [guid]::NewGuid().ToString("N").Substring(0, 8); role = "assistant"; text = $finalReply; tools = $toolsCalled; timestamp = $ts }
    if ($hist.Count -gt 80) { $hist = $hist[($hist.Count - 80)..($hist.Count - 1)] }
    Write-Store "history" $hist

    return [ordered]@{ ok = $true; reply = $finalReply; modelUsed = $model; toolsCalled = $toolsCalled; uiActions = $uiActions }
}

$script:VoicesCache = $null
function Get-AllVoices {
    $geminiVoices = @(
        @{ voice_id = "gemini:Charon"; name = "Charon (Neural Ultron)"; provider = "gemini"; accent = "Deep / Tactical" },
        @{ voice_id = "gemini:Fenrir"; name = "Fenrir (Neural Commander)"; provider = "gemini"; accent = "Resonant / Bold" },
        @{ voice_id = "gemini:Orus"; name = "Orus (Neural Sentinel)"; provider = "gemini"; accent = "Firm / Clear" },
        @{ voice_id = "gemini:Puck"; name = "Puck (Neural Agile)"; provider = "gemini"; accent = "Upbeat / Crisp" },
        @{ voice_id = "gemini:Kore"; name = "Kore (Neural Nova)"; provider = "gemini"; accent = "Warm / Clear" },
        @{ voice_id = "gemini:Aoede"; name = "Aoede (Neural Aria)"; provider = "gemini"; accent = "Breezy / Smooth" }
    )
    $elVoices = @()
    if ($script:VoicesCache) { $elVoices = $script:VoicesCache }
    elseif ($script:Config.ELEVENLABS_API_KEY) {
        try {
            $req = [System.Net.HttpWebRequest]::Create("https://api.elevenlabs.io/v1/voices")
            $req.Method = "GET"
            $req.Headers["xi-api-key"] = $script:Config.ELEVENLABS_API_KEY
            $req.Timeout = 12000
            $resp = $req.GetResponse()
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $data = ($sr.ReadToEnd() | ConvertFrom-Json)
            $sr.Close(); $resp.Close()
            foreach ($v in $data.voices) {
                $elVoices += @{ voice_id = [string]$v.voice_id; name = [string]$v.name; provider = "elevenlabs"; accent = if ($v.labels.accent) { [string]$v.labels.accent } else { "elevenlabs" } }
            }
            $script:VoicesCache = $elVoices
        } catch {}
    }
    return @{ elevenlabs = $elVoices; gemini = $geminiVoices; defaultVoiceId = $script:Config.ELEVENLABS_VOICE_ID; defaultGeminiVoice = $script:Config.GEMINI_TTS_VOICE }
}
$listener = New-Object System.Net.HttpListener
$listenUrl = "http://localhost:$ListenPort/"
$listener.Prefixes.Add($listenUrl)
$listener.Start()
Write-Host "ULTRON Core listening on $listenUrl"

$mimeMap = @{
    ".html" = "text/html; charset=utf-8"; ".css" = "text/css; charset=utf-8"
    ".js"   = "application/javascript; charset=utf-8"; ".json" = "application/json; charset=utf-8"
    ".png"  = "image/png"; ".jpg" = "image/jpeg"; ".svg" = "image/svg+xml"
    ".ico"  = "image/x-icon"; ".wav" = "audio/wav"; ".mp3" = "audio/mpeg"
}

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        $request = $context.Request
        $response = $context.Response
        try {
            $method = $request.HttpMethod
            $path = $request.Url.LocalPath
            if ($method -eq "OPTIONS") { Send-Bytes $response ([byte[]]@()) "text/plain" 204; $response.Close(); continue }

            if ($path -eq "/api/health") {
                Send-Json $response ([ordered]@{
                    status = "online"; brainConfigured = [bool]$script:Config.GEMINI_API_KEY
                    voiceConfigured = [bool]$script:Config.ELEVENLABS_API_KEY; model = $script:Config.GEMINI_MODEL
                    elevenlabsVoiceId = $script:Config.ELEVENLABS_VOICE_ID; geminiTtsVoice = $script:Config.GEMINI_TTS_VOICE
                    localTime = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
                })
            }
            elseif ($path -eq "/api/config" -and $method -eq "GET") {
                Send-Json $response ([ordered]@{
                    geminiModel = $script:Config.GEMINI_MODEL; elevenlabsVoiceId = $script:Config.ELEVENLABS_VOICE_ID
                    geminiTtsVoice = $script:Config.GEMINI_TTS_VOICE
                    geminiKeyMasked = Mask-Secret $script:Config.GEMINI_API_KEY
                    elevenlabsKeyMasked = Mask-Secret $script:Config.ELEVENLABS_API_KEY
                })
            }
            elseif ($path -eq "/api/config" -and $method -eq "POST") {
                $body = (Read-RequestBody $request) | ConvertFrom-Json
                if ($body.geminiApiKey) { $script:Config.GEMINI_API_KEY = [string]$body.geminiApiKey }
                if ($body.elevenlabsApiKey) { $script:Config.ELEVENLABS_API_KEY = [string]$body.elevenlabsApiKey; $script:VoicesCache = $null }
                if ($body.geminiModel) { $script:Config.GEMINI_MODEL = [string]$body.geminiModel }
                if ($body.elevenlabsVoiceId) { $script:Config.ELEVENLABS_VOICE_ID = [string]$body.elevenlabsVoiceId }
                if ($body.geminiTtsVoice) { $script:Config.GEMINI_TTS_VOICE = [string]$body.geminiTtsVoice }
                Save-Config $script:Config
                Send-Json $response @{ ok = $true }
            }
            elseif ($path -eq "/api/voices" -and $method -eq "GET") {
                Send-Json $response (Get-AllVoices)
            }
            elseif ($path -eq "/api/chat" -and $method -eq "POST") {
                $body = (Read-RequestBody $request) | ConvertFrom-Json
                $msg = [string]$body.message
                if (-not $msg.Trim()) { Send-Json $response @{ ok = $false; error = "Empty message" } 400 }
                else {
                    $vm = if ($null -ne $body.voiceMode) { [bool]$body.voiceMode } else { $true }
                    $res = Invoke-UltronBrain $msg $body.history ([string]$body.model) $vm
                    Send-Json $response $res $(if ($res.ok) { 200 } else { 502 })
                }
            }
            elseif ($path -eq "/api/tts" -and $method -eq "POST") {
                $body = (Read-RequestBody $request) | ConvertFrom-Json
                $text = ([string]$body.text).Trim()
                if (-not $text) { Send-Json $response @{ ok = $false; error = "Empty text" } 400; $response.Close(); continue }
                if ($text.Length -gt 1200) { $text = $text.Substring(0, 1200) + "..." }
                $requestedVoice = [string]$body.voiceId
                $preferEngine = [string]$body.engine
                $elWarning = ""; $served = $false
                $useGeminiOnly = ($preferEngine -eq "gemini") -or ($requestedVoice.StartsWith("gemini:"))

                if (-not $useGeminiOnly -and $script:Config.ELEVENLABS_API_KEY) {
                    $vid = if ($requestedVoice -and -not $requestedVoice.StartsWith("gemini:")) { $requestedVoice } else { $script:Config.ELEVENLABS_VOICE_ID }
                    $elBody = (@{ text = $text; model_id = "eleven_flash_v2_5"; voice_settings = @{ stability = 0.48; similarity_boost = 0.78 } } | ConvertTo-Json -Depth 5 -Compress)
                    $elRes = Invoke-HttpBinaryPost "https://api.elevenlabs.io/v1/text-to-speech/$vid" $elBody @{ "xi-api-key" = $script:Config.ELEVENLABS_API_KEY; "Accept" = "audio/mpeg" } 20000
                    if ($elRes.ok) {
                        Send-Bytes $response $elRes.bytes "audio/mpeg" 200 @{ "X-Voice-Engine" = "elevenlabs" }
                        $served = $true
                    } else {
                        $elWarning = "ElevenLabs ($($elRes.status)): missing text_to_speech permission"
                    }
                }
                if (-not $served -and $preferEngine -ne "elevenlabs" -and $script:Config.GEMINI_API_KEY) {
                    $gVoice = if ($requestedVoice.StartsWith("gemini:")) { $requestedVoice.Substring(7) } elseif ($body.geminiVoice) { [string]$body.geminiVoice } else { $script:Config.GEMINI_TTS_VOICE }
                    $gModel = $script:Config.GEMINI_TTS_MODEL
                    $ttsPayload = (@{
                        contents = @(@{ parts = @(@{ text = $text }) })
                        generationConfig = @{ responseModalities = @("AUDIO"); speechConfig = @{ voiceConfig = @{ prebuiltVoiceConfig = @{ voiceName = $gVoice } } } }
                    } | ConvertTo-Json -Depth 10 -Compress)
                    $gRes = Invoke-HttpJsonPost "https://generativelanguage.googleapis.com/v1beta/models/${gModel}:generateContent?key=$($script:Config.GEMINI_API_KEY)" $ttsPayload $null 25000
                    if ($gRes.ok) {
                        $part = $gRes.data.candidates[0].content.parts[0]
                        if ($part.inlineData.data) {
                            $audioBytes = [Convert]::FromBase64String([string]$part.inlineData.data)
                            $mime = if ($part.inlineData.mimeType) { [string]$part.inlineData.mimeType } else { "audio/wav" }
                            $hdrs = @{ "X-Voice-Engine" = "gemini-tts" }
                            if ($elWarning) { $hdrs["X-Voice-Warning"] = $elWarning }
                            Send-Bytes $response $audioBytes $mime 200 $hdrs
                            $served = $true
                        }
                    }
                }
                if (-not $served) { Send-Json $response @{ ok = $false; fallback = "webspeech"; warning = $elWarning } 502 }
            }
            elseif ($path -eq "/api/youtube" -and $method -eq "GET") {
                $q = $request.QueryString["q"]
                Send-Json $response @{ ok = $true; query = $q; videos = @(Invoke-YouTubeSearch $q 8) }
            }
            elseif ($path -eq "/api/memory") {
                if ($method -eq "GET") { Send-Json $response @(Read-Store "memory") -AsArray }
                elseif ($method -eq "POST") {
                    $body = (Read-RequestBody $request) | ConvertFrom-Json
                    $mems = @(Read-Store "memory")
                    $mem = [ordered]@{ id = "mem_" + [guid]::NewGuid().ToString("N").Substring(0, 8); category = if ($body.category) { [string]$body.category } else { "note" }; content = [string]$body.content; importance = if ($body.importance) { [string]$body.importance } else { "medium" }; createdAt = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK") }
                    Write-Store "memory" (@($mem) + $mems)
                    Send-Json $response $mem
                } elseif ($method -eq "DELETE") {
                    $id = $request.QueryString["id"]
                    Write-Store "memory" @((Read-Store "memory") | Where-Object { $_.id -ne $id })
                    Send-Json $response @{ ok = $true }
                }
            }
            elseif ($path -eq "/api/calendar") {
                if ($method -eq "GET") { Send-Json $response @((Read-Store "calendar") | Sort-Object { $_.startIso }) -AsArray }
                elseif ($method -eq "POST") { $body = (Read-RequestBody $request) | ConvertFrom-Json; $uiRef = @(); Send-Json $response (Invoke-UltronTool "calendar_create" $body ([ref]$uiRef)) }
                elseif ($method -eq "DELETE") { $id = $request.QueryString["id"]; Write-Store "calendar" @((Read-Store "calendar") | Where-Object { $_.id -ne $id }); Send-Json $response @{ ok = $true } }
            }
            elseif ($path -eq "/api/calendar.ics") {
                $events = @(Read-Store "calendar")
                $lines = @("BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//ULTRON AI//Command HUD//EN")
                foreach ($e in $events) {
                    try {
                        $s = ([datetime]::Parse($e.startIso)).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
                        $en = if ($e.endIso) { ([datetime]::Parse($e.endIso)).ToUniversalTime().ToString("yyyyMMddTHHmmssZ") } else { ([datetime]::Parse($e.startIso)).AddMinutes(30).ToUniversalTime().ToString("yyyyMMddTHHmmssZ") }
                        $lines += @("BEGIN:VEVENT", "UID:$($e.id)@ultron.local", "DTSTART:$s", "DTEND:$en", "SUMMARY:$($e.title)", "DESCRIPTION:$($e.description)", "LOCATION:$($e.location)", "END:VEVENT")
                    } catch {}
                }
                $lines += "END:VCALENDAR"
                Send-Bytes $response ([System.Text.Encoding]::UTF8.GetBytes(($lines -join "`r`n"))) "text/calendar; charset=utf-8" 200 @{ "Content-Disposition" = "attachment; filename=ultron-calendar.ics" }
            }
            elseif ($path -eq "/api/contacts") {
                if ($method -eq "GET") { Send-Json $response @(Read-Store "contacts") -AsArray }
                elseif ($method -eq "POST") { $body = (Read-RequestBody $request) | ConvertFrom-Json; $uiRef = @(); Send-Json $response (Invoke-UltronTool "contact_save" $body ([ref]$uiRef)) }
                elseif ($method -eq "DELETE") { $id = $request.QueryString["id"]; Write-Store "contacts" @((Read-Store "contacts") | Where-Object { $_.id -ne $id }); Send-Json $response @{ ok = $true } }
            }
            elseif ($path -eq "/api/calls") {
                if ($method -eq "GET") { Send-Json $response @(Read-Store "calls") -AsArray }
                elseif ($method -eq "POST") { $body = (Read-RequestBody $request) | ConvertFrom-Json; $uiRef = @(); Send-Json $response (Invoke-UltronTool "call_contact" $body ([ref]$uiRef)) }
            }
            elseif ($path -eq "/api/meets") {
                if ($method -eq "GET") { Send-Json $response @(Read-Store "meets") -AsArray }
                elseif ($method -eq "POST") { $body = (Read-RequestBody $request) | ConvertFrom-Json; $uiRef = @(); Send-Json $response (Invoke-UltronTool "meet_create" $body ([ref]$uiRef)) }
            }
            elseif ($path -eq "/api/history") {
                if ($method -eq "GET") { Send-Json $response @(Read-Store "history") -AsArray }
                elseif ($method -eq "DELETE") { Write-Store "history" @(); Send-Json $response @{ ok = $true } }
            }
            else {
                $rel = if ($path -eq "/") { "index.html" } else { $path.TrimStart("/") }
                $rel = $rel.Replace("/", "\")
                $full = [System.IO.Path]::GetFullPath((Join-Path $RootDir $rel))
                $rootFull = [System.IO.Path]::GetFullPath($RootDir)
                if ($full.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase) -and (Test-Path $full -PathType Leaf) -and (-not $full.Contains("\.env"))) {
                    $ext = [System.IO.Path]::GetExtension($full).ToLower()
                    $ct = if ($mimeMap.ContainsKey($ext)) { $mimeMap[$ext] } else { "application/octet-stream" }
                    Send-Bytes $response ([System.IO.File]::ReadAllBytes($full)) $ct 200
                } else {
                    Send-Json $response @{ error = "Not Found" } 404
                }
            }
        } catch {
            try { Send-Json $response @{ ok = $false; error = $_.Exception.Message } 500 } catch {}
        } finally {
            try { $response.Close() } catch {}
        }
    }
} finally {
    $listener.Stop()
}
