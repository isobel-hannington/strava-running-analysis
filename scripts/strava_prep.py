# =====================================================================
#  STRAVA RUN PREP: cleans your runs, adds weather + heart-rate drift
#  Paste this whole block into ONE Google Colab cell, then press ▶
# =====================================================================

# ---------- 1. SETTINGS (edit if these dates are wrong) ----------
TRAVEL_START = "2026-03-03"   # first day away
TRAVEL_END   = "2026-07-01"   # first day back home
WATCH_SWITCH = "2026-01-22"   # first run recorded on your new watch
REF_HR       = 155            # heart rate used for "fitness pace"

# ---------- 2. Install & load tools (about 30 seconds) ----------
import subprocess, sys
subprocess.run([sys.executable, "-m", "pip", "install", "-q", "fitparse", "gpxpy"], check=True)

import io, gzip, zipfile, time
import numpy as np
import pandas as pd
import requests
import gpxpy
from fitparse import FitFile
from google.colab import files

def fmt_pace(p):
    if pd.isna(p) or p <= 0:
        return ""
    m = int(p); s = int(round((p - m) * 60))
    if s == 60:
        m, s = m + 1, 0
    return f"{m}:{s:02d}"

# ---------- 3. Upload your zip ----------
print("👉 Click 'Choose files' and pick strava_runs.zip")
uploaded = files.upload()
if not uploaded:
    raise SystemExit("❌ No file uploaded. Run the cell again and choose strava_runs.zip.")
z = zipfile.ZipFile(io.BytesIO(list(uploaded.values())[0]))
by_base = {n.replace("\\", "/").split("/")[-1]: n for n in z.namelist()}
if "activities.csv" not in by_base:
    raise SystemExit("❌ activities.csv isn't in the zip. Re-make it with activities.csv AND the activities folder.")
print("✅ Zip opened")

# ---------- 4. Load & tidy every activity ----------
df = pd.read_csv(z.open(by_base["activities.csv"]))
dates = df["Activity Date"].astype(str).str.replace(" ", " ", regex=False)
df["start_utc"] = pd.to_datetime(dates, format="%b %d, %Y, %I:%M:%S %p", errors="coerce")
bad = df["start_utc"].isna()
if bad.any():
    df.loc[bad, "start_utc"] = pd.to_datetime(dates[bad], errors="coerce")
df = df.dropna(subset=["start_utc"]).copy()

def col(name):
    return pd.to_numeric(df[name], errors="coerce") if name in df.columns else pd.Series(np.nan, index=df.index)

df["distance_km"]     = col("Distance.1") / 1000      # 2nd Distance column is metres
df["moving_min"]      = col("Moving Time") / 60
df["elapsed_min"]     = col("Elapsed Time.1") / 60
df["avg_hr"]          = col("Average Heart Rate")
df["max_hr"]          = col("Max Heart Rate.1")
df["cadence_spm"]     = col("Average Cadence") * 2    # Strava stores one leg; x2 = steps/min
df["elev_gain_m"]     = col("Elevation Gain")
df["relative_effort"] = col("Relative Effort.1")
gap = col("Average Grade Adjusted Pace")              # metres/second with hills evened out
df["gap_speed"] = gap.where(gap > 0)

CROSS = ["Stair-Stepper", "Weight Training", "Workout", "Elliptical"]
cross = df[df["Activity Type"].isin(CROSS)][["start_utc", "moving_min"]]
all_acts = df[["start_utc", "Activity Type", "moving_min", "distance_km"]].rename(columns={"Activity Type": "activity_type"})
all_acts["date"] = all_acts["start_utc"].dt.date

# ---------- 5. Runs: find duplicates & flag problems ----------
runs = df[df["Activity Type"] == "Run"].sort_values("start_utc").reset_index(drop=True)
runs["pace_min_per_km"] = runs["moving_min"] / runs["distance_km"].where(runs["distance_km"] > 0)

group, g, anchor_t, anchor_d = [], 0, None, None
for t, d in zip(runs["start_utc"], runs["distance_km"]):
    same = anchor_t is not None and (t - anchor_t).total_seconds() <= 300 and d > 1 and anchor_d > 1
    if not same:
        g += 1; anchor_t, anchor_d = t, d
    group.append(g)
runs["dup_group"] = group
runs["has_hr"] = runs["avg_hr"].notna()
runs = runs.sort_values(["dup_group", "has_hr", "distance_km"], ascending=[True, False, False])
runs["is_duplicate"] = runs.duplicated("dup_group", keep="first")
runs = runs.sort_values("start_utc").reset_index(drop=True)

runs["flag_too_short"]  = runs["distance_km"] < 1
runs["flag_odd_pace"]   = (runs["pace_min_per_km"] < 3.5) | (runs["pace_min_per_km"] > 9)
runs["flag_long_pause"] = runs["elapsed_min"] > runs["moving_min"] * 1.5
runs["use_for_general"] = (~runs["is_duplicate"] & ~runs["flag_too_short"]
                           & ~runs["flag_odd_pace"] & runs["pace_min_per_km"].notna())
runs["use_for_fitness"] = (runs["use_for_general"] & runs["has_hr"] & (runs["avg_hr"] > 100)
                           & (runs["distance_km"] >= 3) & runs["pace_min_per_km"].between(4, 8))

t0, t1, sw = pd.Timestamp(TRAVEL_START), pd.Timestamp(TRAVEL_END), pd.Timestamp(WATCH_SWITCH)
runs["period"] = np.select([runs["start_utc"] < t0, runs["start_utc"] < t1],
                           ["1 Before travel", "2 Travelling"], default="3 Back home")
runs["device_era"] = np.where(runs["start_utc"] < sw, "Old watch", "New watch")

# ---------- 6. Training context before each run ----------
good = runs[runs["use_for_general"]]
for c in ["days_since_last_run", "km_last_7d", "km_last_28d", "gym_min_prev_48h"]:
    runs[c] = np.nan
for i, r in runs.iterrows():
    t = r["start_utc"]
    prev = good[good["start_utc"] < t - pd.Timedelta(minutes=30)]
    if len(prev):
        runs.at[i, "days_since_last_run"] = round((t - prev["start_utc"].max()).total_seconds() / 86400, 1)
    runs.at[i, "km_last_7d"]  = prev.loc[prev["start_utc"] >= t - pd.Timedelta(days=7), "distance_km"].sum()
    runs.at[i, "km_last_28d"] = prev.loc[prev["start_utc"] >= t - pd.Timedelta(days=28), "distance_km"].sum()
    runs.at[i, "gym_min_prev_48h"] = cross.loc[(cross["start_utc"] < t) &
                                               (cross["start_utc"] >= t - pd.Timedelta(hours=48)), "moving_min"].sum()
runs["load_ratio"] = runs["km_last_7d"] / (runs["km_last_28d"] / 4).where(runs["km_last_28d"] > 0)

# ---------- 7. Read second-by-second files ----------
def read_track(fname):
    key = str(fname).replace("\\", "/").split("/")[-1]
    if key not in by_base:
        return pd.DataFrame()
    raw = z.read(by_base[key])
    if key.endswith(".gz"):
        raw = gzip.decompress(raw); key = key[:-3]
    rows = []
    if key.endswith(".fit"):
        for msg in FitFile(io.BytesIO(raw)).get_messages("record"):
            v = msg.get_values()
            la, lo = v.get("position_lat"), v.get("position_long")
            rows.append({"time": v.get("timestamp"),
                         "lat": la * 180 / 2**31 if la is not None else np.nan,
                         "lon": lo * 180 / 2**31 if lo is not None else np.nan,
                         "hr": v.get("heart_rate"), "dist": v.get("distance")})
    elif key.endswith(".gpx"):
        gp = gpxpy.parse(raw.decode("utf-8", errors="ignore"))
        for trk in gp.tracks:
            for seg in trk.segments:
                for p in seg.points:
                    rows.append({"time": p.time, "lat": p.latitude, "lon": p.longitude, "hr": np.nan, "dist": np.nan})
    tr = pd.DataFrame(rows)
    if len(tr) == 0:
        return tr
    tr["time"] = pd.to_datetime(tr["time"], utc=True, errors="coerce")
    for c in ["lat", "lon", "hr", "dist"]:
        tr[c] = pd.to_numeric(tr[c], errors="coerce")
    tr = tr.dropna(subset=["time"]).sort_values("time").reset_index(drop=True)
    if tr["dist"].isna().all() and tr["lat"].notna().sum() > 10:
        g2 = tr.dropna(subset=["lat", "lon"]).reset_index(drop=True)
        la, lo = np.radians(g2["lat"]), np.radians(g2["lon"])
        a = np.sin(la.diff() / 2) ** 2 + np.cos(la) * np.cos(la.shift()) * np.sin(lo.diff() / 2) ** 2
        g2["dist"] = (2 * 6371000 * np.arcsin(np.sqrt(a))).fillna(0).cumsum()
        tr = g2
    return tr

def hr_drift(tr):
    t = tr.dropna(subset=["hr", "dist"])
    t = t[t["hr"] > 60]
    if len(t) < 100:
        return np.nan
    dt = t["time"].diff().dt.total_seconds()
    dd = t["dist"].diff()
    ok = (dt > 0) & (dt <= 10) & (dd / dt).between(1.5, 7)
    t = t[ok].assign(dt=dt[ok], dd=dd[ok])
    if len(t) < 100:
        return np.nan
    t["moving_s"] = t["dt"].cumsum()
    total = t["moving_s"].iloc[-1]
    if total < 30 * 60:
        return np.nan
    t = t[t["moving_s"] > 5 * 60]                 # skip warm-up while HR settles
    mid = (5 * 60 + total) / 2
    a, b = t[t["moving_s"] <= mid], t[t["moving_s"] > mid]
    ef_a = (a["dd"].sum() / a["dt"].sum()) / a["hr"].mean()
    ef_b = (b["dd"].sum() / b["dt"].sum()) / b["hr"].mean()
    return round((ef_a - ef_b) / ef_a * 100, 1)

# ---------- 8. Weather (free Open-Meteo archive) ----------
LAST_DAY = pd.Timestamp.today().normalize() - pd.Timedelta(days=2)
weather_cache = {}
def weather_at(lat, lon, when_utc):
    day = when_utc.normalize()
    key = (lat, lon, day)
    if key not in weather_cache:
        start, end = day - pd.Timedelta(days=1), min(day + pd.Timedelta(days=1), LAST_DAY)
        weather_cache[key] = None
        if end >= start:
            try:
                r = requests.get("https://archive-api.open-meteo.com/v1/archive", timeout=30, params={
                    "latitude": lat, "longitude": lon,
                    "start_date": start.strftime("%Y-%m-%d"), "end_date": end.strftime("%Y-%m-%d"),
                    "hourly": "temperature_2m,apparent_temperature,relative_humidity_2m,dew_point_2m,wind_speed_10m,precipitation",
                    "timezone": "auto"})
                if r.status_code == 200:
                    weather_cache[key] = r.json()
            except Exception:
                pass
            time.sleep(0.3)
    j = weather_cache[key]
    if not j or "hourly" not in j:
        return {}
    off = j.get("utc_offset_seconds", 0)
    stamp = (when_utc + pd.Timedelta(seconds=off)).strftime("%Y-%m-%dT%H:00")
    h = j["hourly"]
    if stamp not in h["time"]:
        return {"utc_offset_h": off / 3600}
    k = h["time"].index(stamp)
    return {"utc_offset_h": off / 3600, "temp_c": h["temperature_2m"][k],
            "feels_like_c": h["apparent_temperature"][k], "humidity_pct": h["relative_humidity_2m"][k],
            "dew_point_c": h["dew_point_2m"][k], "wind_kmh": h["wind_speed_10m"][k],
            "rain_mm": h["precipitation"][k]}

# ---------- 9. Process every run ----------
todo = runs[runs["use_for_general"]]
print(f"⏳ Reading {len(todo)} run files and fetching weather. Takes 5–10 minutes…")
extra = []
for n, (i, r) in enumerate(todo.iterrows(), 1):
    out = {"idx": i}
    try:
        tr = read_track(r.get("Filename", ""))
        if len(tr):
            out["hr_drift_pct"] = hr_drift(tr)
            pos = tr.dropna(subset=["lat", "lon"])
            if len(pos):
                lat, lon = round(float(pos["lat"].iloc[0]), 1), round(float(pos["lon"].iloc[0]), 1)
                mins = 0 if pd.isna(r["moving_min"]) else r["moving_min"]
                out.update(weather_at(lat, lon, r["start_utc"] + pd.Timedelta(minutes=mins / 2)))
    except Exception as e:
        print(f"   (skipped one file: {e})")
    extra.append(out)
    if n % 20 == 0:
        print(f"   …{n} of {len(todo)} done")
runs = runs.join(pd.DataFrame(extra).set_index("idx"))
for c in ["hr_drift_pct", "utc_offset_h", "temp_c", "feels_like_c", "humidity_pct", "dew_point_c", "wind_kmh", "rain_mm"]:
    if c not in runs.columns:
        runs[c] = np.nan

# ---------- 10. Local time & fitness pace ----------
off = runs["utc_offset_h"].ffill().bfill().fillna(0)
runs["local_start"] = runs["start_utc"] + pd.to_timedelta(off, unit="h")
spd = runs["gap_speed"].fillna(1000 / (runs["pace_min_per_km"] * 60))
fit_rows = runs["use_for_fitness"] & (runs["device_era"] == "New watch")
slope = np.polyfit(runs.loc[fit_rows, "avg_hr"], spd[fit_rows], 1)[0] if fit_rows.sum() >= 10 else 0.012
adj = spd + slope * (REF_HR - runs["avg_hr"])
runs["fitness_pace_min_km"]  = np.where(runs["use_for_fitness"], 1000 / (adj * 60), np.nan)
runs["metres_per_heartbeat"] = np.where(runs["use_for_fitness"], spd * 60 / runs["avg_hr"], np.nan)

# ---------- 11. Save files ----------
runs["run_id"]     = np.arange(1, len(runs) + 1)
runs["date"]       = runs["local_start"].dt.date
runs["start_hour"] = runs["local_start"].dt.hour
runs["weekday"]    = runs["local_start"].dt.day_name()
runs["pace_label"] = runs["pace_min_per_km"].apply(fmt_pace)
runs["fitness_pace_label"] = runs["fitness_pace_min_km"].apply(fmt_pace)

public = ["run_id", "date", "start_hour", "weekday", "period", "device_era", "distance_km", "moving_min",
          "elapsed_min", "pace_min_per_km", "pace_label", "avg_hr", "max_hr", "cadence_spm", "elev_gain_m",
          "relative_effort", "fitness_pace_min_km", "fitness_pace_label", "metres_per_heartbeat", "hr_drift_pct",
          "temp_c", "feels_like_c", "humidity_pct", "dew_point_c", "wind_kmh", "rain_mm",
          "days_since_last_run", "km_last_7d", "km_last_28d", "load_ratio", "gym_min_prev_48h",
          "is_duplicate", "flag_too_short", "flag_odd_pace", "flag_long_pause", "use_for_general", "use_for_fitness"]
runs[public].round(3).to_csv("runs_clean.csv", index=False)
(runs[["run_id", "date", "distance_km", "Activity Name"]].rename(columns={"Activity Name": "title"})
     .assign(feel_score="", tags="").round(2).to_csv("run_titles_PRIVATE.csv", index=False, encoding="utf-8-sig"))
all_acts[["date", "activity_type", "moving_min", "distance_km"]].round(2).to_csv("all_activities_daily.csv", index=False)

with zipfile.ZipFile("strava_clean_outputs.zip", "w") as out:
    for f in ["runs_clean.csv", "run_titles_PRIVATE.csv", "all_activities_daily.csv"]:
        out.write(f)

print("\n✅ DONE")
print(f"   Runs in file:             {len(runs)}")
print(f"   Duplicates flagged:       {int(runs['is_duplicate'].sum())}")
print(f"   Runs kept for analysis:   {int(runs['use_for_general'].sum())}")
print(f"   Runs usable for fitness:  {int(runs['use_for_fitness'].sum())}")
print(f"   Weather found for:        {int(runs['temp_c'].notna().sum())}")
print(f"   Heart-rate drift for:     {int(runs['hr_drift_pct'].notna().sum())}")
print(f"   Fitness slope:            {slope:.4f} m/s per bpm")
files.download("strava_clean_outputs.zip")
