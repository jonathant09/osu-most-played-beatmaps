<#
.SYNOPSIS
Export an osu! user's "most played" beatmaps to a CSV file.

.DESCRIPTION
For Windows (PowerShell 5.1, which is built in, or newer). The macOS and
Linux version is mostplayed.sh; both produce the same files.

Windows blocks downloaded scripts by default. To run this one:

    powershell -ExecutionPolicy Bypass -File .\mostplayed.ps1

Credentials: the osu! API needs an OAuth application, which is free and takes
a minute to create in your osu! account settings. The script asks for its
client ID and secret on first run and can save them next to itself in
mostplayed.config. You can also set OSU_CLIENT_ID, OSU_CLIENT_SECRET and
OSU_USER as environment variables, which take priority over the file.

Speed: osu! asks for no more than one request per second. The list of
beatmaps comes 100 at a time and their details 50 at a time, so the quick
export takes minutes. Scores can only be fetched one beatmap per request, so
the full exports take about a second per beatmap.

Stopping and continuing: a full export can be stopped with Ctrl+C, or cut off
by a crash or a closed window. Run the same command again and it picks up
where it stopped. It keeps its place in a ".work" file next to the output,
which it removes when the export finishes.

.PARAMETER User
osu! username or numeric user ID.

.PARAMETER Mode
quick: play counts and beatmap details only (minutes).
best:  also the user's best score on each beatmap (hours).
all:   as "best", plus a second file with every score the user has on each
       beatmap (hours).
Without -Mode the script asks.

.PARAMETER MaxResults
Stop after this many beatmaps (handy for a quick test). 0 means all of them.

.PARAMETER Output
Output file. Default: most_played.csv in the current folder.

.EXAMPLE
.\mostplayed.ps1 Tangy -Mode quick
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$User,
    [ValidateSet('quick', 'best', 'all')][string]$Mode,
    [ValidateRange(0, [int]::MaxValue)][int]$MaxResults = 0,
    [string]$Output = 'most_played.csv'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the download progress bar slows PowerShell 5.1 badly
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$BaseUrl = if ($env:OSU_BASE_URL) { $env:OSU_BASE_URL } else { 'https://osu.ppy.sh' }   # only overridden for testing
$Api = "$BaseUrl/api/v2"
$ApiVersion = '20220705'                   # the current score format
$ListPageSize = 100                        # most the API returns per page of the list
$DetailBatchSize = 50                      # most beatmaps the API describes per request
$RequestDelay = if ($env:OSU_REQUEST_DELAY) { [double]::Parse($env:OSU_REQUEST_DELAY, [Globalization.CultureInfo]::InvariantCulture) } else { 1 }   # seconds to wait after every request
$MaxRetries = 5

$ConfigFile = Join-Path $PSScriptRoot 'mostplayed.config'
$Invariant = [Globalization.CultureInfo]::InvariantCulture
$Utf8 = New-Object Text.UTF8Encoding($false)
$Utf8WithMarker = New-Object Text.UTF8Encoding($true)
$WorkMagic = '#mostplayed-work-1'

$BeatmapColumns = 'count,artist,title,version,mode,status,difficulty_rating,bpm,total_length,hit_length,cs,ar,od,hp,beatmap_max_combo,count_circles,count_sliders,count_spinners,mapper,mapper_id,creator,creator_id,artist_unicode,title_unicode,source,genre,language,tags,submitted_date,ranked_date,last_updated,favourite_count,beatmap_playcount,beatmap_passcount,beatmapset_id,beatmap_id,checksum,url'
$ScoreColumns = 'ended_at,mods,rank,accuracy,pp,max_combo,is_perfect_combo,total_score,legacy_total_score,perfect,great,good,ok,meh,miss'
$ScoreTailColumns = 'has_replay,score_id,score_url'
# In the main file the score columns are: ScoreColumns, position, ScoreTailColumns.
# This is what they look like when there is no score: just the commas.
$EmptyScore = "$ScoreColumns,position,$ScoreTailColumns" -replace '[^,]', ''

# osu! sends genre and language as numbers; these turn them into names.
$Genres = @{ '1' = 'Unspecified'; '2' = 'Video Game'; '3' = 'Anime'; '4' = 'Rock'; '5' = 'Pop'; '6' = 'Other'; '7' = 'Novelty'
    '9' = 'Hip Hop'; '10' = 'Electronic'; '11' = 'Metal'; '12' = 'Classical'; '13' = 'Folk'; '14' = 'Jazz'
}
$Languages = @{ '1' = 'Unspecified'; '2' = 'English'; '3' = 'Japanese'; '4' = 'Chinese'; '5' = 'Instrumental'; '6' = 'Korean'
    '7' = 'French'; '8' = 'German'; '9' = 'Swedish'; '10' = 'Spanish'; '11' = 'Italian'; '12' = 'Russian'
    '13' = 'Polish'; '14' = 'Other'
}

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

# Read KEY=value settings from the config file into a table.
function Read-Config {
    $settings = @{}
    if (Test-Path -LiteralPath $ConfigFile) {
        foreach ($line in Get-Content -LiteralPath $ConfigFile) {
            if ($line -match '^\s*([A-Za-z_]+)\s*=\s*(.*?)\s*$') { $settings[$Matches[1]] = $Matches[2] }
        }
    }
    return $settings
}

# Return the first argument that has a value.
function Get-First {
    foreach ($candidate in $args) {
        if ($null -ne $candidate -and "$candidate" -ne '') { return $candidate }
    }
    return $null
}

# Ask a yes/no question. $Default is used when the user just presses Enter;
# $Unattended when nobody can be asked (the script is run by another program).
function Read-YesNo([string]$Question, [bool]$Default, [bool]$Unattended) {
    $hint = if ($Default) { '[Y/n]' } else { '[y/N]' }
    try { $reply = Read-Host "$Question $hint" } catch { return $Unattended }
    if ($reply -match '^[Yy]') { return $true }
    if ($reply -match '^[Nn]') { return $false }
    return $Default
}

# Turn a number of requests into a rough duration, e.g. "about 4 minutes".
function Get-Estimate([int]$Requests) {
    $minutes = [Math]::Floor(([Math]::Floor($Requests * 13 / 10) + 59) / 60)
    if ($minutes -le 1) { return 'about a minute' }
    if ($minutes -lt 90) { return "about $minutes minutes" }
    return "about $([Math]::Floor($minutes / 60)).$([Math]::Floor($minutes % 60 * 10 / 60)) hours"
}

# Replace tabs and line breaks, which would break the file layout.
function Format-Clean([string]$Text) {
    return $Text -replace '[\t\r\n]', ' '
}

# "2014-07-31T19:02:23Z" -> "2014-07-31 19:02:23" (UTC), which Excel reads as
# a date. Newer PowerShell versions hand dates over already converted, older
# ones as text, so both are handled.
function Format-Date($Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss', $Invariant) }
    if ($Value -is [datetimeoffset]) { return $Value.UtcDateTime.ToString('yyyy-MM-dd HH:mm:ss', $Invariant) }
    $text = [string]$Value
    if ($text.Length -lt 19) { return $text }
    return $text.Substring(0, 10) + ' ' + $text.Substring(11, 8)
}

# Turn one value into a CSV field, quoting it only if it needs it. Numbers
# are written with a "." decimal point whatever the Windows region setting.
function Format-Field($Value) {
    if ($null -eq $Value) { return '' }
    if ($Value -is [bool]) { $text = if ($Value) { 'true' } else { 'false' } }
    elseif ($Value -is [double] -or $Value -is [single]) { $text = $Value.ToString('R', $Invariant) }
    elseif ($Value -is [IFormattable]) { $text = $Value.ToString($null, $Invariant) }
    else { $text = [string]$Value }
    $text = Format-Clean $text
    if ($text.IndexOf(',') -ge 0 -or $text.IndexOf('"') -ge 0) {
        return '"' + $text.Replace('"', '""') + '"'
    }
    return $text
}

function Format-Row($Values) {
    return (($Values | ForEach-Object { Format-Field $_ }) -join ',')
}

function Get-Name($Table, $Id) {
    if ($null -eq $Id) { return $null }
    return (Get-First $Table[[string]$Id] $Id)
}

# The columns describing one score.
function Get-ScoreColumns($Score) {
    $mods = @($Score.mods | Where-Object { $null -ne $_ } | ForEach-Object { $_.acronym }) -join ''
    if ($mods -eq '') { $mods = 'NM' }
    $stats = $Score.statistics
    return @(
        (Format-Date (Get-First $Score.ended_at $Score.created_at)), $mods, $Score.rank, $Score.accuracy, $Score.pp,
        $Score.max_combo, $Score.is_perfect_combo, $Score.total_score, $Score.legacy_total_score,
        (Get-First $stats.perfect 0), (Get-First $stats.great 0), (Get-First $stats.good 0),
        (Get-First $stats.ok 0), (Get-First $stats.meh 0), (Get-First $stats.miss 0)
    )
}

function Get-ScoreTail($Score) {
    $url = if ($null -ne $Score.id) { "https://osu.ppy.sh/scores/$($Score.id)" } else { $null }
    return @($Score.has_replay, $Score.id, $url)
}

# Every row is written with a Windows line ending. If the script was cut off
# mid-write, the last line of a file can be incomplete; this removes it (and
# any line the caller's filter rejects) and returns the lines that are left.
function Repair-File([string]$Path, [scriptblock]$Keep = { $true }) {
    $text = $Utf8.GetString([IO.File]::ReadAllBytes($Path))
    $lines = @($text -split "`n" | Where-Object { $_.EndsWith("`r") -and (& $Keep $_) })
    $fixed = if ($lines.Count -gt 0) { ($lines -join "`n") + "`n" } else { '' }
    [IO.File]::WriteAllBytes($Path, $Utf8.GetBytes($fixed))
    return $lines.Count
}

function Open-ForAppend([string]$Path) {
    $writer = New-Object IO.StreamWriter($Path, $true, $Utf8)
    $writer.NewLine = "`r`n"
    $writer.AutoFlush = $true
    return $writer
}

# ---------------------------------------------------------------------------
# Talking to the osu! API
# ---------------------------------------------------------------------------

# Send one request and return its status code and parsed JSON. Waits after
# every request to respect the rate limit, retries when the server is busy,
# and stops the script on any error other than 404 (which the caller handles).
function Invoke-Osu {
    param([string]$Uri, [string]$Method = 'Get', $Body = $null, [switch]$AllowError)

    for ($attempt = 1; ; $attempt++) {
        $status = 0
        $text = ''
        try {
            $request = @{ Uri = $Uri; Method = $Method; Headers = $script:Headers; UseBasicParsing = $true }
            if ($null -ne $Body) { $request.Body = $Body }
            $response = Invoke-WebRequest @request
            $status = [int]$response.StatusCode
            # Decode as UTF-8 ourselves: PowerShell 5.1 otherwise garbles
            # non-English characters in titles and artist names.
            $text = $Utf8.GetString($response.RawContentStream.ToArray())
        }
        catch {
            if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
            $text = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { $_.Exception.Message }
        }
        Start-Sleep -Milliseconds ([int]($RequestDelay * 1000))

        if ($status -ge 200 -and $status -lt 300) { return @{ Status = $status; Data = ($text | ConvertFrom-Json) } }
        if ($status -eq 404 -or $AllowError) { return @{ Status = $status; Data = $null; Text = $text } }
        if ($status -eq 429 -or $status -ge 500 -or $status -eq 0) {
            if ($attempt -ge $MaxRetries) { throw "the osu! API kept failing (HTTP $status) for $Uri" }
            $waitSeconds = $attempt * 15
            Write-Host "  osu! API is busy or unreachable (HTTP $status). Trying again in ${waitSeconds}s..."
            Start-Sleep -Seconds $waitSeconds
            continue
        }
        if ($text.Length -gt 300) { $text = $text.Substring(0, 300) }
        throw "the osu! API returned HTTP $status for ${Uri}: $text"
    }
}

# A JSON list arrives differently in old and new PowerShell versions (and an
# empty one can arrive as nothing at all), so always go through this.
function Get-Items($List) {
    return , @($List | Where-Object { $null -ne $_ })
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

$mainWriter = $null
$scoresWriter = $null
$inProgress = $false
try {
    $outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
    $scoresPath = if ($outputPath -match '\.csv$') { $outputPath -replace '\.csv$', '_scores.csv' } else { "${outputPath}_scores.csv" }
    $workPath = "$outputPath.work"

    # --- Settings: command line, then environment variables, then the
    # --- config file, then ask.
    $config = Read-Config
    $clientId = Get-First $env:OSU_CLIENT_ID $config['OSU_CLIENT_ID']
    $clientSecret = Get-First $env:OSU_CLIENT_SECRET $config['OSU_CLIENT_SECRET']
    $userInput = Get-First $User $env:OSU_USER $config['OSU_USER']
    $asked = $false

    try {
        if (-not $clientId -or -not $clientSecret) {
            Write-Host 'To read from the osu! API you need your own OAuth application (free, takes a minute):'
            Write-Host '  1. Open https://osu.ppy.sh/home/account/edit#oauth'
            Write-Host "  2. Click 'New OAuth Application', give it any name, leave the callback URL empty"
            Write-Host '  3. Copy the Client ID and Client Secret it shows you'
            Write-Host ''
            $clientId = (Read-Host 'Client ID').Trim()
            $secure = Read-Host 'Client Secret (hidden as you type or paste)' -AsSecureString
            $clientSecret = (New-Object Net.NetworkCredential('', $secure)).Password.Trim()
            $asked = $true
        }
        if (-not $userInput) {
            $userInput = (Read-Host 'osu! username or user ID to export').Trim()
            $asked = $true
        }
    }
    catch [System.Management.Automation.Host.HostException], [System.InvalidOperationException] {
        throw "some settings are missing and this session can't ask for them. Set OSU_CLIENT_ID, OSU_CLIENT_SECRET and OSU_USER, or create $ConfigFile."
    }
    if (-not $clientId -or -not $clientSecret -or -not $userInput) {
        throw 'client ID, client secret and user are all required.'
    }
    if ($asked -and (Read-YesNo "Save these to $ConfigFile so you aren't asked again? (The secret is stored as plain text, so keep that file private.)" $false $false)) {
        Set-Content -LiteralPath $ConfigFile -Encoding ASCII -Value @(
            "OSU_CLIENT_ID=$clientId"
            "OSU_CLIENT_SECRET=$clientSecret"
            "OSU_USER=$userInput"
        )
        Write-Host 'Saved.'
    }

    # --- 1. Get an access token (OAuth "client credentials": public data only)
    Write-Host 'Requesting access token...'
    $script:Headers = @{ Accept = 'application/json' }
    $tokenResult = Invoke-Osu -Uri "$BaseUrl/oauth/token" -Method Post -AllowError -Body @{
        client_id     = $clientId
        client_secret = $clientSecret
        grant_type    = 'client_credentials'
        scope         = 'public'
    }
    if ($tokenResult.Status -eq 0) { throw "couldn't reach $BaseUrl. Check your internet connection. ($($tokenResult.Text))" }
    if (-not $tokenResult.Data -or -not $tokenResult.Data.access_token) {
        throw "couldn't get an access token (HTTP $($tokenResult.Status)). Check the client ID and secret. The osu! server said: $($tokenResult.Text)"
    }
    $script:Headers = @{
        Accept          = 'application/json'
        Authorization   = "Bearer $($tokenResult.Data.access_token)"
        'x-api-version' = $ApiVersion
    }

    # --- 2. Look up the user
    $userKey = if ($userInput -match '^\d+$') { 'id' } else { 'username' }
    $userResult = Invoke-Osu "$Api/users/$([uri]::EscapeDataString($userInput))?key=$userKey"
    if ($userResult.Status -eq 404) { throw "no osu! user found for '$userInput'." }
    $userId = $userResult.Data.id
    $username = $userResult.Data.username
    $total = [int](Get-First $userResult.Data.beatmap_playcounts_count 0)
    if ($MaxResults -gt 0 -and ($total -eq 0 -or $MaxResults -lt $total)) { $total = $MaxResults }
    Write-Host "User: $username (ID $userId), $total most played beatmaps to export."

    # --- 3. Is there an unfinished export to continue?
    # The .work file's first line says who and what it was for. It only
    # exists while an export is unfinished.
    $resuming = $false
    $doneRows = 0
    $workLines = $null
    if ((Test-Path -LiteralPath $workPath) -and (Test-Path -LiteralPath $outputPath)) {
        $workLines = [IO.File]::ReadAllLines($workPath, $Utf8)
        $head = @()
        if ($workLines.Count -gt 0) { $head = $workLines[0].Split("`t") }
        if ($head.Count -ge 4 -and $head[0] -eq $WorkMagic -and $head[1] -eq [string]$userId -and
            (-not $Mode -or $Mode -eq $head[2]) -and
            ($head[2] -ne 'all' -or (Test-Path -LiteralPath $scoresPath))) {
            $doneRows = (Repair-File $outputPath) - 1
            if ($doneRows -ge 0 -and (Read-YesNo "Found an unfinished '$($head[2])' export for $username in $outputPath ($doneRows of $($head[3]) beatmaps done). Continue it?" $true $true)) {
                $resuming = $true
                $Mode = $head[2]
                $total = [int]$head[3]
            }
        }
    }

    # --- 4. Which export?
    if (-not $Mode) {
        $quickRequests = [Math]::Ceiling($total / $ListPageSize) + [Math]::Ceiling($total / $DetailBatchSize)
        Write-Host ''
        Write-Host 'What would you like to export?'
        Write-Host "  1) Quick: play counts and beatmap details only ($(Get-Estimate $quickRequests))"
        Write-Host "  2) Best scores: as 1, plus $username's best score on each beatmap ($(Get-Estimate ($quickRequests + $total)))"
        Write-Host "  3) All scores: as 2, plus a second file listing every score $username has on each"
        Write-Host '     beatmap. Same time as 2, but without the leaderboard position column.'
        Write-Host 'Options 2 and 3 can be stopped with Ctrl+C and continued later.'
        try { $choice = Read-Host 'Choice [1]' } catch { $choice = '' }
        $Mode = switch ($choice.Trim()) { '2' { 'best' } '3' { 'all' } default { 'quick' } }
    }

    $header = if ($Mode -eq 'quick') { $BeatmapColumns } else { "$BeatmapColumns,$ScoreColumns,position,$ScoreTailColumns" }
    $scoresHeader = "beatmap_id,artist,title,version,$ScoreColumns,$ScoreTailColumns"

    # --- 5. Fresh start: fetch the whole list and every beatmap's details
    # This is the cheap part, so it is done in full before any scores. The
    # result goes into the .work file, one line per beatmap: its ID, whether
    # it can have scores, a label for the progress display, the name columns
    # for the scores file, and the finished beatmap columns, separated by tabs.
    if (-not $resuming) {
        if ((Test-Path -LiteralPath $outputPath) -and -not (Read-YesNo "$outputPath already exists. Replace it?" $false $true)) {
            throw "stopped so that $outputPath is kept. Use -Output to write somewhere else."
        }
        if (Test-Path -LiteralPath $workPath) { Remove-Item -LiteralPath $workPath }

        Write-Host 'Reading the most played list and beatmap details...'
        $rows = New-Object Collections.Generic.List[string]
        $offset = 0
        while ($true) {
            $limit = $ListPageSize
            if ($MaxResults -gt 0 -and ($MaxResults - $rows.Count) -lt $limit) { $limit = $MaxResults - $rows.Count }

            # One request for a page of (beatmap, play count) pairs...
            $pageResult = Invoke-Osu "$Api/users/$userId/beatmapsets/most_played?limit=$limit&offset=$offset"
            if ($pageResult.Status -eq 404) { throw "couldn't read the most played list for user $userId." }
            $page = Get-Items $pageResult.Data
            if ($page.Count -eq 0) { break }

            # ...then the full details of those beatmaps, 50 per request.
            $detailsById = @{}
            for ($start = 0; $start -lt $page.Count; $start += $DetailBatchSize) {
                $batch = $page[$start..([Math]::Min($start + $DetailBatchSize, $page.Count) - 1)]
                $idsQuery = ($batch | ForEach-Object { "ids%5B%5D=$($_.beatmap_id)" }) -join '&'
                $detailsResult = Invoke-Osu "$Api/beatmaps?$idsQuery"
                if ($detailsResult.Data) {
                    foreach ($detail in (Get-Items $detailsResult.Data.beatmaps)) { $detailsById[[string]$detail.id] = $detail }
                }
            }

            foreach ($entry in $page) {
                $beatmapId = $entry.beatmap_id

                # If a beatmap is missing from the details, fall back to the
                # shorter description that came with the most played list.
                $map = $detailsById[[string]$beatmapId]
                if ($null -ne $map) { $set = $map.beatmapset } else { $map = $entry.beatmap; $set = $entry.beatmapset }
                $owners = Get-Items $map.owners
                if ($owners.Count -gt 0) {
                    $mapper = ($owners | ForEach-Object { $_.username }) -join ', '
                    $mapperId = ($owners | ForEach-Object { [string]$_.id }) -join ', '
                }
                else {
                    $mapper = $set.creator
                    $mapperId = Get-First $map.user_id $set.user_id
                }

                $columns = Format-Row @(
                    $entry.count, $set.artist, $set.title, $map.version, $map.mode, $map.status,
                    $map.difficulty_rating, (Get-First $map.bpm $set.bpm), $map.total_length, $map.hit_length,
                    $map.cs, $map.ar, $map.accuracy, $map.drain, $map.max_combo,
                    $map.count_circles, $map.count_sliders, $map.count_spinners,
                    $mapper, $mapperId,
                    $set.creator, $set.user_id, $set.artist_unicode, $set.title_unicode, $set.source,
                    (Get-Name $Genres $set.genre_id), (Get-Name $Languages $set.language_id), $set.tags,
                    (Format-Date $set.submitted_date), (Format-Date $set.ranked_date), (Format-Date $set.last_updated), $set.favourite_count,
                    $map.playcount, $map.passcount, (Get-First $map.beatmapset_id $set.id), $beatmapId, $map.checksum,
                    (Get-First $map.url "https://osu.ppy.sh/beatmaps/$beatmapId")
                )
                $scoreable = if ($map.is_scoreable -eq $false) { 0 } else { 1 }
                $label = Format-Clean "$($set.artist) - $($set.title) [$($map.version)]"
                $names = Format-Row @($set.artist, $set.title, $map.version)
                $rows.Add("$beatmapId`t$scoreable`t$label`t$names`t$columns")
            }
            Write-Host "  $($rows.Count) of $total"

            if ($MaxResults -gt 0 -and $rows.Count -ge $MaxResults) { break }
            if ($page.Count -lt $limit) { break }
            $offset += $page.Count
        }

        if ($rows.Count -ne $total) {
            Write-Host "The API returned $($rows.Count) beatmaps, not $total. The profile's count can include beatmaps that no longer exist."
        }
        $total = $rows.Count

        # Start the output files, then put the .work file in place. From here
        # on an interrupted run can be continued. Each file starts with a
        # UTF-8 marker and uses Windows line endings so that Excel opens it
        # correctly, and so it matches mostplayed.sh exactly.
        [IO.File]::WriteAllText($outputPath, "$header`r`n", $Utf8WithMarker)
        if ($Mode -eq 'all') { [IO.File]::WriteAllText($scoresPath, "$scoresHeader`r`n", $Utf8WithMarker) }
        $workLines = @("$WorkMagic`t$userId`t$Mode`t$total") + $rows
        [IO.File]::WriteAllText("$workPath.tmp", ($workLines -join "`n") + "`n", $Utf8)
        Move-Item -LiteralPath "$workPath.tmp" -Destination $workPath -Force
    }
    elseif ($Mode -eq 'all') {
        # Continuing an "all scores" export: the scores file may hold some
        # rows for the beatmap that was being written when the run stopped.
        # Remove them, as that beatmap is about to be done again.
        $nextId = if ($doneRows + 1 -lt $workLines.Count) { $workLines[$doneRows + 1].Split("`t")[0] } else { $null }
        $null = Repair-File $scoresPath { param($line) -not $nextId -or -not $line.StartsWith("$nextId,") }
    }

    # --- 6. Write the rows, fetching scores if asked to
    $inProgress = $true
    if ($Mode -ne 'quick') {
        Write-Host "Fetching scores, one beatmap per request ($(Get-Estimate ($total - $doneRows))). Ctrl+C stops; running again continues."
    }
    $mainWriter = Open-ForAppend $outputPath
    if ($Mode -eq 'all') { $scoresWriter = Open-ForAppend $scoresPath }

    $written = $doneRows
    for ($index = $doneRows + 1; $index -lt $workLines.Count; $index++) {
        if ($workLines[$index] -eq '') { continue }
        $beatmapId, $scoreable, $label, $names, $row = $workLines[$index].Split("`t", 5)
        $written++
        if ($Mode -eq 'quick') {
            $mainWriter.WriteLine($row)
            continue
        }
        Write-Host "[$written/$total] $label"

        # Beatmaps that can't have scores (graveyard, pending) are skipped,
        # and "not found" means the user has no score there. Either way the
        # score columns stay empty.
        $scoreColumns = $EmptyScore
        if ($scoreable -eq '1' -and $Mode -eq 'best') {
            # The user's best score, with its position on the beatmap's leaderboard.
            $scoreResult = Invoke-Osu "$Api/beatmaps/$beatmapId/scores/users/$userId"
            if ($scoreResult.Status -ne 404 -and $scoreResult.Data.score) {
                $score = $scoreResult.Data.score
                $scoreColumns = Format-Row ((Get-ScoreColumns $score) + @($scoreResult.Data.position) + (Get-ScoreTail $score))
            }
        }
        elseif ($scoreable -eq '1') {
            # Every score the user has on this beatmap, in one request. They
            # all go into the scores file, and the highest-scoring one into
            # the main file.
            $scoreResult = Invoke-Osu "$Api/beatmaps/$beatmapId/scores/users/$userId/all"
            if ($scoreResult.Status -ne 404) {
                $best = $null
                foreach ($score in (Get-Items $scoreResult.Data.scores)) {
                    $scoresWriter.WriteLine("$beatmapId,$names," + (Format-Row ((Get-ScoreColumns $score) + (Get-ScoreTail $score))))
                    if ($null -eq $best -or $score.total_score -gt $best.total_score) { $best = $score }
                }
                if ($null -ne $best) {
                    $scoreColumns = Format-Row ((Get-ScoreColumns $best) + @($null) + (Get-ScoreTail $best))
                }
            }
        }

        $mainWriter.WriteLine("$row,$scoreColumns")
    }

    $mainWriter.Dispose(); $mainWriter = $null
    if ($scoresWriter) { $scoresWriter.Dispose(); $scoresWriter = $null }
    Remove-Item -LiteralPath $workPath
    $inProgress = $false
    Write-Host "Done. Wrote $written beatmaps to $outputPath"
    if ($Mode -eq 'all') { Write-Host "Every score is listed in $scoresPath" }
}
catch {
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if ($mainWriter) { $mainWriter.Dispose() }
    if ($scoresWriter) { $scoresWriter.Dispose() }
    if ($inProgress) {
        Write-Host ''
        Write-Host 'Stopped before the export finished. Run the same command again to continue where it left off.'
    }
}
