# Builds garmin_daily.csv: one row per day from the Garmin export (no locations, no personal profile data).
# Reads only: daily summaries (UDS), sleep, overnight health status (HRV etc.) and VO2 max.
$proj = '<your project folder>'
$g    = '<your Garmin export folder>\DI_CONNECT'
$out  = "$proj\strava_clean_outputs\garmin_daily.csv"

function Read-JsonSet($filter) {
    Get-ChildItem $g -Recurse -Filter $filter | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } | ForEach-Object { $_ } | Where-Object { $_.calendarDate }
}
$days = @{}
function Get-Day($d) { $k = "$d".Substring(0, 10); if (-not $days.ContainsKey($k)) { $days[$k] = [ordered]@{ date = $k } }; $days[$k] }

foreach ($u in (Read-JsonSet 'UDSFile*.json')) {
    $row = Get-Day $u.calendarDate
    $row.resting_hr = $u.restingHeartRate
    $row.steps = $u.totalSteps
    $row.vigorous_min = $u.vigorousIntensityMinutes
    $row.moderate_min = $u.moderateIntensityMinutes
    $stress = @($u.allDayStress.aggregatorList | Where-Object { $_.type -eq 'TOTAL' })[0]
    $row.avg_stress = $(if ($stress -and $stress.averageStressLevel -ge 0) { $stress.averageStressLevel } else { '' })
    $row.body_battery_charged = $u.bodyBattery.chargedValue
    $row.waking_respiration = $u.respiration.avgWakingRespirationValue
}
foreach ($s in (Read-JsonSet '*sleepData.json')) {
    $row = Get-Day $s.calendarDate
    $secs = [double]$s.deepSleepSeconds + [double]$s.lightSleepSeconds + [double]$s.remSleepSeconds
    $row.sleep_hours = $(if ($secs -gt 0) { [math]::Round($secs / 3600, 2) } else { '' })
    $row.sleep_score = $s.sleepScores.overallScore
    $row.deep_sleep_hours = $(if ($s.deepSleepSeconds) { [math]::Round([double]$s.deepSleepSeconds / 3600, 2) } else { '' })
}
foreach ($h in (Read-JsonSet '*healthStatusData.json')) {
    $row = Get-Day $h.calendarDate
    foreach ($m in $h.metrics) {
        switch ($m.type) {
            'HRV'         { $row.hrv_overnight_ms = $m.value }
            'HR'          { $row.sleeping_hr = $m.value }
            'SPO2'        { $row.spo2_pct = $m.value }
            'RESPIRATION' { $row.sleep_respiration = $m.value }
        }
    }
}
$vo = Get-Content (Get-ChildItem $g -Recurse -Filter 'MetricsMaxMetData*.json')[0].FullName -Raw | ConvertFrom-Json
foreach ($v in ($vo | Where-Object { $_.sport -eq 'RUNNING' -and $_.vo2MaxValue })) {
    $row = Get-Day $v.calendarDate
    $row.vo2max_garmin = $v.vo2MaxValue
}

$cols = 'date','resting_hr','sleeping_hr','hrv_overnight_ms','sleep_hours','deep_sleep_hours','sleep_score','avg_stress','body_battery_charged','steps','vigorous_min','moderate_min','waking_respiration','sleep_respiration','spo2_pct','vo2max_garmin'
$rows = $days.Values | Sort-Object { $_.date } | ForEach-Object { $r = $_; $o = [ordered]@{}; foreach ($c in $cols) { $o[$c] = $(if ($r.Contains($c)) { $r[$c] } else { '' }) }; [pscustomobject]$o }
$csv = ($rows | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
[IO.File]::WriteAllText($out, $csv, (New-Object Text.UTF8Encoding $false))
"garmin_daily.csv: $(@($rows).Count) days, $($rows[0].date) to $($rows[-1].date)"
