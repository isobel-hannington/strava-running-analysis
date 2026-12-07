# Replaces computed best-effort times with the official Strava figures listed in pb_overrides.csv,
# then recalculates labels, paces, records and ranks in best_efforts.csv.
$proj = '<your project folder>'
$f    = "$proj\strava_clean_outputs\best_efforts.csv"
$ov   = Import-Csv "$proj\pb_overrides.csv"
$b    = Import-Csv $f

function Convert-ToSeconds($t) { $p = $t.Split(':') | ForEach-Object { [double]$_ }; if ($p.Count -eq 3) { $p[0]*3600 + $p[1]*60 + $p[2] } else { $p[0]*60 + $p[1] } }
function Format-Time($s) { $s = [int][math]::Round($s); $h = [math]::Floor($s/3600); $m = [math]::Floor(($s%3600)/60); $x = $s%60; if ($h) { '{0}:{1:00}:{2:00}' -f $h,$m,$x } else { '{0}:{1:00}' -f $m,$x } }
function Format-Pace($minPerKm) { $m = [math]::Floor($minPerKm); $s = [int][math]::Round(($minPerKm-$m)*60); if ($s -eq 60) { $m++; $s = 0 }; '{0}:{1:00}' -f $m,$s }

foreach ($row in $b) {
    # Fresh downloads from Colab lack these columns, so add them
    foreach ($col in 'pace_s_per_km', 'current_record_s', 'current_record_pace_s_per_km') {
        if (-not ($row.PSObject.Properties.Name -contains $col)) { $row | Add-Member -NotePropertyName $col -NotePropertyValue '' }
    }
    if (-not ($row.PSObject.Properties.Name -contains 'time_source')) { $row | Add-Member -NotePropertyName time_source -NotePropertyValue 'computed from watch file' }
    $o = $ov | Where-Object { $_.effort -eq $row.effort -and $_.date -eq $row.date }
    if ($o) {
        $secs = Convert-ToSeconds $o.official_time
        $row.time_s = $secs
        $row.time_source = 'official Strava best effort'
    }
    $km = [double]$row.distance_m / 1000
    $pace = [double]$row.time_s / 60 / $km
    $row.pace_min_per_km = [math]::Round($pace, 4)
    $row.pace_s_per_km   = [math]::Round($pace * 60, 1)
    $row.time_label      = Format-Time ([double]$row.time_s)
    $row.pace_label      = Format-Pace $pace
}

# Recalculate records, running record and rank per distance
foreach ($g in ($b | Group-Object effort)) {
    $best = [double]::PositiveInfinity
    foreach ($row in ($g.Group | Sort-Object date, { [double]$_.time_s })) {
        $row.record_before_this_s = $(if ([double]::IsInfinity($best)) { '' } else { $best })
        $isRec = ($row.suspicious -ne 'True') -and ([double]$row.time_s -lt $best)
        $row.is_record_at_the_time = $isRec
        if ($isRec) { $best = [double]$row.time_s }
        $row.current_record_s = [math]::Round($best, 1)
        $row.current_record_pace_s_per_km = [math]::Round($best / ([double]$row.distance_m / 1000), 1)
    }
    $rank = 0
    foreach ($row in ($g.Group | Where-Object { $_.suspicious -ne 'True' } | Sort-Object { [double]$_.time_s })) { $rank++; $row.rank_all_time = $rank }
}

$csv = ($b | Sort-Object effort_order, date | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
[IO.File]::WriteAllText($f, $csv, (New-Object Text.UTF8Encoding $false))
$b | Where-Object { $_.rank_all_time -eq 1 } | Sort-Object effort_order | ForEach-Object { "{0,-14} PB {1,8} ({2}/km) on {3}  [{4}]" -f $_.effort, $_.time_label, $_.pace_label, $_.date, $_.time_source }
