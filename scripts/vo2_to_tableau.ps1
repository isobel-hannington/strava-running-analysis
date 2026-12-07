# Builds the VO2 max files for Tableau (all publishable: no titles, GPS or personal health data beyond VO2 max).
#   vo2_max_daily.csv  : every VO2 max estimate from each watch (Apple Watch 2024 - Jan 2026, Garmin from 22 Jan 2026)
#   vo2_vs_fitness.csv : per month, the Garmin estimate next to my measured fitness (same runs as the Comeback chart)
#   vo2_race_check.csv : what race times the watch's number implies (Daniels' VDOT formula) vs my checked PBs
$proj = '<your project folder>'; $o = "$proj\strava_clean_outputs"
$garminFile = (Get-ChildItem '<your Garmin export folder>\DI_CONNECT\DI-Connect-Metrics' -Filter 'MetricsMaxMetData_*.json' | Select-Object -First 1).FullName
$appleFile = '<your Apple Health output folder>\apple_daily.csv'
$ci = [Globalization.CultureInfo]::InvariantCulture

# ---- 1. Daily estimates from both watches ----
$gj = Get-Content $garminFile -Raw | ConvertFrom-Json; $gv = @($gj | ForEach-Object { $_ } | Where-Object sport -eq 'RUNNING' | Sort-Object calendarDate)
$daily = @()
$daily += Import-Csv $appleFile | Where-Object vo2max_apple | ForEach-Object { [pscustomobject]@{ date = $_.date; watch = 'Apple Watch'; vo2_max = [math]::Round([double]$_.vo2max_apple, 1) } }
# Garmin can post more than one update a day: keep the last one
$daily += $gv | Group-Object calendarDate | ForEach-Object { [pscustomobject]@{ date = $_.Name; watch = 'Garmin'; vo2_max = [double]($_.Group[-1].vo2MaxValue) } }
$daily | Sort-Object date, watch | Export-Csv "$o\vo2_max_daily.csv" -NoTypeInformation -Encoding UTF8

# ---- 2. Monthly: watch VO2 max vs measured fitness (Garmin era, fitness runs, runs with friends excluded) ----
$tg = @{}; Import-Csv "$o\run_tags.csv" | ForEach-Object { $tg[$_.run_id] = $_ }
$runs = foreach ($r in Import-Csv "$o\runs_clean.csv") {
    $t = $tg[$r.run_id]
    if ($r.device_era -ne 'New watch' -or $t.use_for_fitness_final -ne 'True' -or $t.is_social -eq 'True' -or -not $r.fitness_pace_min_km) { continue }
    $last = $gv | Where-Object { $_.calendarDate -le $r.date } | Select-Object -Last 1; if (-not $last) { continue }
    [pscustomobject]@{ month = $r.date.Substring(0, 7); fit = (5.58 - [double]$r.fitness_pace_min_km) * 60; vo2 = [double]$last.vo2MaxValue }
}
$runs | Group-Object month | Sort-Object Name | ForEach-Object {
    [pscustomobject]@{
        month             = $_.Name + '-01'
        runs              = $_.Count
        fitness_s         = [math]::Round(($_.Group | Measure-Object fit -Average).Average, 1)
        garmin_vo2_max    = [math]::Round(($_.Group | Measure-Object vo2 -Average).Average, 1)
        period            = if ($_.Name -lt '2026-03') { 'Before the trip' } elseif ($_.Name -lt '2026-07') { 'During the trip' } else { 'After the trip' }
    }
} | Export-Csv "$o\vo2_vs_fitness.csv" -NoTypeInformation -Encoding UTF8

# ---- 3. Race check: Daniels' VDOT ----
function Get-Vdot($metres, $minutes) {
    $v = $metres / $minutes
    (-4.60 + 0.182258 * $v + 0.000104 * $v * $v) / (0.8 + 0.1894393 * [math]::Exp(-0.012778 * $minutes) + 0.2989558 * [math]::Exp(-0.1932605 * $minutes))
}
function Get-Minutes($metres, $vdot) { $lo = 1.0; $hi = 300.0; for ($i = 0; $i -lt 60; $i++) { $mid = ($lo + $hi) / 2; if ((Get-Vdot $metres $mid) -gt $vdot) { $lo = $mid } else { $hi = $mid } }; $lo }
function Format-Clock($min) { $s = [int][math]::Round($min * 60); if ($s -ge 3600) { '{0}:{1:00}:{2:00}' -f [math]::Floor($s / 3600), [math]::Floor(($s % 3600) / 60), ($s % 60) } else { '{0}:{1:00}' -f [math]::Floor($s / 60), ($s % 60) } }
$watchNow = [double]($gv[-1].vo2MaxValue)
# Long format (one row per distance per source) so Tableau can draw paired bars with mm:ss labels.
# The 15 km is left out: it was a training run, not a race-level effort.
$pbs = @(@('1 mile', 1609.34, 7.0), @('5 km', 5000, (23 + 2 / 60)), @('10 km', 10000, (48 + 55 / 60)))
$i = 0
$rows = foreach ($p in $pbs) {
    $i++; $implied = Get-Minutes $p[1] $watchNow
    [pscustomobject]@{ distance = $p[0]; distance_order = $i; source = 'My best'; source_order = 1; time_min = [math]::Round($p[2], 2); time_label = Format-Clock $p[2]; vo2_equivalent = [math]::Round((Get-Vdot $p[1] $p[2]), 1) }
    [pscustomobject]@{ distance = $p[0]; distance_order = $i; source = "Watch's guess"; source_order = 2; time_min = [math]::Round($implied, 2); time_label = Format-Clock $implied; vo2_equivalent = $watchNow }
}
$rows | Export-Csv "$o\vo2_race_check.csv" -NoTypeInformation -Encoding UTF8
"Done: vo2_max_daily.csv ($($daily.Count) rows), vo2_vs_fitness.csv, vo2_race_check.csv (watch now $watchNow)"

