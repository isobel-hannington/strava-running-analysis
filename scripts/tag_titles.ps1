# Applies title_tag_rules.csv to run titles and writes run_tags.csv (public-safe: no titles, no names).
# Also adds a data-based "good run" measure: fitness pace vs your own recent normal.
$proj  = '<your project folder>'
$out   = "$proj\strava_clean_outputs"
$rules = Import-Csv "$proj\title_tag_rules.csv" -Encoding UTF8
$titles = Import-Csv "$out\run_titles_PRIVATE.csv" -Encoding UTF8
$runs   = Import-Csv "$out\runs_clean.csv"
$default = '^(Morning|Afternoon|Evening|Lunch|Night) Run$'
$opt = [Text.RegularExpressions.RegexOptions]::IgnoreCase
function Test-Rule($text, $label) {
    $p = ($rules | Where-Object { $_.label -eq $label }).pattern
    return [regex]::IsMatch($text, $p, $opt)
}
$runById = @{}; foreach ($r in $runs) { $runById[$r.run_id] = $r }
# Runs you know are wrong (e.g. watch died mid-race): kept for distance totals, left out of pace/fitness analysis
$manual = @{}; Import-Csv "$proj\manual_exclusions.csv" | ForEach-Object { $manual[$_.run_id] = $_.reason }
# Tags I know are true but the title doesn't say (checked with me by hand)
$overrides = Import-Csv "$proj\manual_tag_overrides.csv"
# Interval sessions skew average pace + heart rate, so they're left out of fitness measures too
$workoutIds = @{}
foreach ($t in $titles) { if ($t.title -and [regex]::IsMatch($t.title, ($rules | Where-Object { $_.label -eq 'workout' }).pattern, $opt)) { $workoutIds[$t.run_id] = $true } }

# ---- "good run" by data: fitness pace vs median of previous 42 days (new watch, fitness runs, not workouts) ----
$fit = @()
foreach ($r in $runs) {
    if ($r.use_for_fitness -eq 'True' -and $r.device_era -eq 'New watch' -and -not $manual.ContainsKey($r.run_id) -and -not $workoutIds.ContainsKey($r.run_id)) {
        $fit += [pscustomobject]@{ id = $r.run_id; date = [datetime]$r.date; fp = [double]$r.fitness_pace_min_km }
    }
}

$review = @()
$rows = foreach ($t in $titles) {
    $title = $t.title
    $custom = $title -and ($title -notmatch $default)
    $mood = ''
    $tags = @()
    if ($custom) {
        $pos = Test-Rule $title 'positive'; $neg = Test-Rule $title 'negative'
        if ($pos -and $neg) { $mood = if (Test-Rule $title 'positive_override') { 1 } else { 0 } }
        elseif ($pos) { $mood = 1 } elseif ($neg) { $mood = -1 } else { $mood = 0 }
        foreach ($tg in 'social','utility','travel','heat','cold_wet','injury_illness','workout','race','easy_intent','big_night_before') {
            if (Test-Rule $title $tg) { $tags += $tg }
        }
    }
    $r = $runById[$t.run_id]
    foreach ($ov in ($overrides | Where-Object { $_.run_id -eq $t.run_id })) { if ($tags -notcontains $ov.add_tag) { $tags += $ov.add_tag } }
    if ($r.period -eq '2 Travelling' -and $tags -notcontains 'travel') { $tags += 'travel' }
    $isWorkout = $tags -contains 'workout'

    $manualOut = $manual.ContainsKey($t.run_id)
    $fitnessFinal = ($r.use_for_fitness -eq 'True') -and -not $isWorkout -and -not $manualOut
    $vsRecent = ''
    if ($fitnessFinal -and $r.device_era -eq 'New watch') {
        $d = [datetime]$r.date
        $prior = @($fit | Where-Object { $_.date -lt $d -and $_.date -ge $d.AddDays(-42) -and $_.id -ne $r.run_id } | ForEach-Object fp | Sort-Object)
        if ($prior.Count -ge 3) {
            $med = $prior[[math]::Floor($prior.Count / 2)]
            $vsRecent = [math]::Round(($med - [double]$r.fitness_pace_min_km) * 60, 1)   # + = faster than recent normal (seconds/km)
        }
    }
    if ($custom) { $review += "{0,3} {1,2} [{2}] {3}" -f $t.run_id, $mood, ($tags -join ','), $title }
    [pscustomobject]@{
        run_id = $t.run_id; has_custom_title = [bool]$custom; title_mood = $mood
        tags = ($tags -join '|'); is_workout = $isWorkout
        is_social = $tags -contains 'social'; is_utility = $tags -contains 'utility'
        is_injury_illness = $tags -contains 'injury_illness'; is_easy_intent = $tags -contains 'easy_intent'
        fitness_vs_recent_s = $vsRecent
        manual_exclude = $manualOut; exclude_reason = $(if ($manualOut) { $manual[$t.run_id] } else { '' })
        use_for_fitness_final = $fitnessFinal
    }
}
$csv = ($rows | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
[IO.File]::WriteAllText("$out\run_tags.csv", $csv, (New-Object Text.UTF8Encoding $true))
$review | Set-Content "$out\title_coding_review_PRIVATE.txt" -Encoding UTF8
$review
