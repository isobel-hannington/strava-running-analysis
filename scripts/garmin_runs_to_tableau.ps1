# Builds garmin_runs.csv: Garmin's own per-run measurements (no locations), matched to run_id.
$proj = '<your project folder>'
$out  = "$proj\strava_clean_outputs"
$g    = '<your Garmin export folder>\DI_CONNECT\DI-Connect-Fitness'
$rc   = Import-Csv "$out\runs_clean.csv"
$ci   = [Globalization.CultureInfo]::InvariantCulture

# Strava start time (UTC, to the minute) -> run_id, via the Strava export
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead("$proj\colab_upload\strava_runs.zip"); $entry = $zip.Entries | Where-Object { $_.FullName -eq 'activities.csv' }
$reader = New-Object IO.StreamReader($entry.Open(), [Text.Encoding]::UTF8); $raw = $reader.ReadToEnd(); $reader.Close(); $zip.Dispose()
$nl = $raw.IndexOf("`n"); $hdr = $raw.Substring(0, $nl).TrimEnd("`r") -split ','; $seen = @{}; $uniq = foreach ($h in $hdr) { if ($seen.ContainsKey($h)) { $seen[$h]++; "$h`_$($seen[$h])" } else { $seen[$h] = 1; $h } }
$strava = $raw.Substring($nl + 1) | ConvertFrom-Csv -Header $uniq | Where-Object { $_.'Activity Type' -eq 'Run' }
$runByKm = @{}; foreach ($r in $rc) { $runByKm["$([double]$r.distance_km)"] += , $r }
$runByMinute = @{}
foreach ($s in $strava) {
    $dt = [datetime]::ParseExact(($s.'Activity Date' -replace '\u202f', ' '), 'MMM d, yyyy, h:mm:ss tt', $ci)
    $c = $runByKm["$([math]::Round([double]$s.'Distance_2' / 1000, 3))"]; if (-not $c) { continue }
    $b = $c | Sort-Object { [math]::Abs([double]$_.moving_min - [double]$s.'Moving Time' / 60) } | Select-Object -First 1
    if ([math]::Abs([double]$b.moving_min - [double]$s.'Moving Time' / 60) -lt 0.01) { $runByMinute[$dt.ToString('yyyy-MM-dd HH:mm')] = $b.run_id }
}

$labels = @{ RECOVERY = 'Recovery'; AEROBIC_BASE = 'Base'; TEMPO = 'Tempo'; LACTATE_THRESHOLD = 'Threshold'; VO2MAX = 'VO2 max'; ANAEROBIC_CAPACITY = 'Anaerobic'; SPEED = 'Speed'; NONE = 'No benefit' }
$order  = @{ 'Recovery' = 1; 'Base' = 2; 'Tempo' = 3; 'Threshold' = 4; 'VO2 max' = 5; 'Anaerobic' = 6; 'Speed' = 7; 'No benefit' = 8 }
$acts = Get-ChildItem $g -Filter '*summarizedActivities.json' | ForEach-Object { (Get-Content $_.FullName -Raw | ConvertFrom-Json) | ForEach-Object { $_.summarizedActivitiesExport } | ForEach-Object { $_ } }
$rows = foreach ($a in ($acts | Where-Object { $_.activityType -in 'running', 'treadmill_running' })) {
    $t = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$a.startTimeGmt).UtcDateTime
    $runId = $null; foreach ($off in 0, -1, 1, -2, 2, -3, 3) { $k = $t.AddMinutes($off).ToString('yyyy-MM-dd HH:mm'); if ($runByMinute.ContainsKey($k)) { $runId = $runByMinute[$k]; break } }
    $zones = 0..5 | ForEach-Object { $v = $a."hrTimeInZone_$_"; if ($v) { [double]$v / 60000 } else { 0 } }   # ms -> minutes
    $lab = if ($a.trainingEffectLabel -and $labels.ContainsKey($a.trainingEffectLabel)) { $labels[$a.trainingEffectLabel] } elseif ($a.trainingEffectLabel) { $a.trainingEffectLabel } else { '' }
    $aero = if ($a.aerobicTrainingEffectMessage -match '_(\d+)$') { [double]$Matches[1] / 10 } else { '' }
    [pscustomobject]@{
        run_id = $(if ($runId) { $runId } else { '' }); garmin_date = $t.ToString('yyyy-MM-dd'); treadmill = ($a.activityType -eq 'treadmill_running')
        distance_km = [math]::Round([double]$a.distance / 100000, 3); moving_min = [math]::Round([double]$a.movingDuration / 60000, 2)
        garmin_stride_m = $(if ($a.avgStrideLength) { [math]::Round([double]$a.avgStrideLength / 100, 3) } else { '' })
        cadence_precise = $(if ($a.avgDoubleCadence) { [math]::Round([double]$a.avgDoubleCadence, 1) } else { '' })
        training_effect = $lab; training_effect_order = $(if ($order.ContainsKey($lab)) { $order[$lab] } else { 9 }); aerobic_te = $aero
        z1_min = [math]::Round($zones[1], 2); z2_min = [math]::Round($zones[2], 2); z3_min = [math]::Round($zones[3], 2); z4_min = [math]::Round($zones[4], 2); z5_min = [math]::Round($zones[5], 2); below_z1_min = [math]::Round($zones[0], 2)
    }
}
$csv = ($rows | Sort-Object garmin_date | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
[IO.File]::WriteAllText("$out\garmin_runs.csv", $csv, (New-Object Text.UTF8Encoding $false))
"garmin_runs.csv: $(@($rows).Count) Garmin runs, $(@($rows | Where-Object run_id).Count) matched to a Strava run_id, $(@($rows | Where-Object treadmill).Count) treadmill"
