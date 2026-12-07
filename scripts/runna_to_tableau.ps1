# Turns the useful parts of the Runna export into runna_runs.csv (public-safe: no locations, maps or notes).
# Matches each Runna activity to a run_id in runs_clean.csv using its start time and distance.
$proj = '<your project folder>'
$out  = "$proj\strava_clean_outputs"
$ra   = Get-Content "$proj\runna_export\activities.json" -Raw | ConvertFrom-Json
$rc   = Import-Csv "$out\runs_clean.csv"

# Strava export: start time + distance for each run, to match against Runna
$p = "$proj\colab_upload\strava_runs.zip"
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($p)
$entry = $zip.Entries | Where-Object { $_.FullName -eq 'activities.csv' }
$reader = New-Object IO.StreamReader($entry.Open(), [Text.Encoding]::UTF8); $raw = $reader.ReadToEnd(); $reader.Close(); $zip.Dispose()
$nl = $raw.IndexOf("`n"); $hdr = $raw.Substring(0, $nl).TrimEnd("`r") -split ','
$seen = @{}; $uniq = foreach ($h in $hdr) { if ($seen.ContainsKey($h)) { $seen[$h]++; "$h`_$($seen[$h])" } else { $seen[$h] = 1; $h } }
$strava = $raw.Substring($nl + 1) | ConvertFrom-Csv -Header $uniq | Where-Object { $_.'Activity Type' -eq 'Run' }
$ci = [Globalization.CultureInfo]::InvariantCulture

# run_id lookup by (distance km rounded to 3, moving minutes)
$runByKm = @{}
foreach ($r in $rc) { $runByKm["$([double]$r.distance_km)"] += , $r }
function Find-RunId($km, $movMin) {
    $c = $runByKm["$([math]::Round($km, 3))"]
    if (-not $c) { return $null }
    $best = $c | Sort-Object { [math]::Abs([double]$_.moving_min - $movMin) } | Select-Object -First 1
    if ([math]::Abs([double]$best.moving_min - $movMin) -lt 0.01) { return $best.run_id } else { return $null }
}
# Strava start minute -> run_id
$runByMinute = @{}
foreach ($s in $strava) {
    $dt = [datetime]::ParseExact(($s.'Activity Date' -replace '\u202f', ' '), 'MMM d, yyyy, h:mm:ss tt', $ci)
    $id = Find-RunId ([double]$s.'Distance_2' / 1000) ([double]$s.'Moving Time' / 60)
    if ($id) { $runByMinute[$dt.ToString('yyyy-MM-dd HH:mm')] = $id }
}

$rows = foreach ($x in ($ra | Where-Object { $_.type -eq 'RUN' })) {
    # summary.startTimestamp is true UTC; createdOn is shifted by the local time zone on Garmin-recorded runs
    $ms = if ($x.summary -and $x.summary.startTimestamp) { [long]$x.summary.startTimestamp } else { [long]$x.createdOn }
    $t = [DateTimeOffset]::FromUnixTimeMilliseconds($ms).UtcDateTime
    # Garmin and Strava can disagree on the start time by a minute or two, so look up to 3 minutes either side
    $runId = $null
    foreach ($off in 0, -1, 1, -2, 2, -3, 3) {
        $k = $t.AddMinutes($off).ToString('yyyy-MM-dd HH:mm')
        if ($runByMinute.ContainsKey($k)) { $runId = $runByMinute[$k]; break }
    }
    if (-not $runId) { continue }
    $session = ''; $week = ''; $block = ''
    if ($x.workoutId) {
        $w = $x.workoutId -replace '^[0-9a-f-]+_', ''
        if ($w -match 'week_(\d+)_([A-Z_]+?)_\d+$') {
            $week = [int]$Matches[1]
            $label = ($Matches[2].ToLower() -replace '_', ' ')
            $session = (Get-Culture).TextInfo.ToTitleCase($label)
        }
        if ($t.Year -eq 2024) { $block = 'Earlier plan (2024)' }
        elseif ($t -lt [datetime]'2026-10-20') { $block = 'Plan block 1 (from 30 Sep)' }
        else { $block = 'Plan block 2 (from 21 Oct)' }
    }
    # Pacing: compare first-half vs second-half full-km splits (seconds per km)
    $splits = @($x.kmSplits | Where-Object { $_ -and $_[0] -ge 999 })
    $first = ''; $second = ''; $diff = ''
    if ($splits.Count -ge 4) {
        $h = [math]::Floor($splits.Count / 2)
        $a = ($splits[0..($h - 1)] | ForEach-Object { $_[1] / 1000 } | Measure-Object -Average).Average
        $b = ($splits[$h..($splits.Count - 1)] | ForEach-Object { $_[1] / 1000 } | Measure-Object -Average).Average
        $first = [math]::Round($a, 1); $second = [math]::Round($b, 1); $diff = [math]::Round($b - $a, 1)
    }
    $watch = $x.deviceName -replace 'v.{1,2}voactive', 'vivoactive'
    [pscustomobject]@{
        run_id = $runId; plan_session = $session; plan_week = $week; plan_block = $block
        runna_feedback = $x.feedback; full_km_splits = $splits.Count
        first_half_s_per_km = $first; second_half_s_per_km = $second; split_change_s_per_km = $diff
        watch = $(if ($watch -match 'Apple') { 'Apple Watch SE' } elseif ($watch -match 'vivoactive') { 'Garmin vivoactive 5' } else { 'Other / phone' })
    }
}
# Runna can hold the same run twice (Garmin copy + Strava copy): keep the copy linked to a plan workout, else the one with most splits
$rows = $rows | Group-Object run_id | ForEach-Object {
    $_.Group | Sort-Object @{ e = { [bool]$_.plan_session }; Descending = $true }, @{ e = { [int]$_.full_km_splits }; Descending = $true } | Select-Object -First 1
} | Sort-Object { [int]$_.run_id }
$csv = ($rows | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
[IO.File]::WriteAllText("$out\runna_runs.csv", $csv, (New-Object Text.UTF8Encoding $false))
"Runna runs matched to run_ids: $(@($rows).Count)"
"Plan sessions: " + ((@($rows) | Where-Object plan_session | Group-Object plan_session | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ', ')
"Runs with pacing data: $(@($rows | Where-Object { $_.split_change_s_per_km -ne '' }).Count)"
