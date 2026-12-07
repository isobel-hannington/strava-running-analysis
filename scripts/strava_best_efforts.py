# =====================================================================
#  STRAVA BEST EFFORTS: finds your fastest 1 km, 1 mile, 5 km, 10 km
#  and half marathon inside every run, plus how your records progressed.
#  Paste this whole block into ONE Google Colab cell, then press ▶
#  When asked, select THREE files at once (hold Ctrl):
#     strava_runs.zip   runs_clean.csv   run_tags.csv
# =====================================================================

# ---------- 1. Settings ----------
TARGETS = {                     # name: metres
    "400 m": 400,
    "1/2 mile": 804.67,
    "1 km": 1000,
    "1 mile": 1609.34,
    "2 miles": 3218.69,
    "5 km": 5000,
    "10 km": 10000,
    "15 km": 15000,
    "Half marathon": 21097.5,
}
MAX_GAP_S       = 10     # a gap longer than this = watch paused; not counted
MAX_SPEED_MS    = 8.0    # faster than this between two points = GPS jump; ignored
SUSPICIOUS_PACE = 3.0    # efforts faster than 3:00/km get flagged as "check this"
# Short efforts are more easily faked by GPS wobble, so they get a stricter limit (min/km)
SUSPICIOUS_PACE_SHORT = {"400 m": 3.33, "1/2 mile": 3.5}

# ---------- 2. Install & load tools ----------
import subprocess, sys
subprocess.run([sys.executable, "-m", "pip", "install", "-q", "fitparse", "gpxpy"], check=True)

import io, gzip, zipfile
import numpy as np
import pandas as pd
import gpxpy
from fitparse import FitFile
from google.colab import files

def fmt_time(s):
    if pd.isna(s):
        return ""
    s = int(round(s))
    h, rem = divmod(s, 3600)
    m, sec = divmod(rem, 60)
    return f"{h}:{m:02d}:{sec:02d}" if h else f"{m}:{sec:02d}"

def fmt_pace(min_per_km):
    if pd.isna(min_per_km) or min_per_km <= 0:
        return ""
    m = int(min_per_km); s = int(round((min_per_km - m) * 60))
    if s == 60:
        m, s = m + 1, 0
    return f"{m}:{s:02d}"

# ---------- 3. Upload ----------
print("👉 Click 'Choose files' and select strava_runs.zip, runs_clean.csv AND run_tags.csv (hold Ctrl)")
up = files.upload()
names = {k.lower(): k for k in up}
def find(word):
    for low, real in names.items():
        if word in low:
            return real
    return None
zip_name, clean_name, tags_name = find(".zip"), find("runs_clean"), find("run_tags")
missing = [n for n, v in [("strava_runs.zip", zip_name), ("runs_clean.csv", clean_name), ("run_tags.csv", tags_name)] if v is None]
if missing:
    raise SystemExit("❌ Missing: " + ", ".join(missing) + ". Run the cell again and select all three files.")
z = zipfile.ZipFile(io.BytesIO(up[zip_name]))
by_base = {n.replace("\\", "/").split("/")[-1]: n for n in z.namelist()}
clean = pd.read_csv(io.BytesIO(up[clean_name]), encoding="utf-8-sig")
tags = pd.read_csv(io.BytesIO(up[tags_name]), encoding="utf-8-sig")
print("✅ Files loaded")

# ---------- 4. Match each run in the export to its run_id ----------
df = pd.read_csv(z.open(by_base["activities.csv"]))
df = df[df["Activity Type"] == "Run"].copy()
df["distance_km"] = (pd.to_numeric(df["Distance.1"], errors="coerce") / 1000).round(3)
df["moving_min"]  = (pd.to_numeric(df["Moving Time"], errors="coerce") / 60).round(3)
clean["distance_km"] = clean["distance_km"].round(3)
clean["moving_min"]  = clean["moving_min"].round(3)
runs = clean.merge(df[["distance_km", "moving_min", "Filename"]], on=["distance_km", "moving_min"], how="left")
runs = runs.drop_duplicates("run_id")
runs = runs.merge(tags[["run_id", "manual_exclude"]], on="run_id", how="left")
todo = runs[(runs["use_for_general"] == True) & (runs["manual_exclude"] != True) & runs["Filename"].notna()]
print(f"   {len(todo)} runs to scan (duplicates, accidental starts and the half-marathon mix-up left out)")

# ---------- 5. Read a run's second-by-second track ----------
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
                         "dist": v.get("distance")})
    elif key.endswith(".gpx"):
        gp = gpxpy.parse(raw.decode("utf-8", errors="ignore"))
        for trk in gp.tracks:
            for seg in trk.segments:
                for p in seg.points:
                    rows.append({"time": p.time, "lat": p.latitude, "lon": p.longitude, "dist": np.nan})
    tr = pd.DataFrame(rows)
    if len(tr) == 0:
        return tr
    tr["time"] = pd.to_datetime(tr["time"], utc=True, errors="coerce")
    for c in ["lat", "lon", "dist"]:
        tr[c] = pd.to_numeric(tr[c], errors="coerce")
    tr = tr.dropna(subset=["time"]).sort_values("time").reset_index(drop=True)
    if tr["dist"].isna().all() and tr["lat"].notna().sum() > 10:
        g2 = tr.dropna(subset=["lat", "lon"]).reset_index(drop=True)
        la, lo = np.radians(g2["lat"]), np.radians(g2["lon"])
        a = np.sin(la.diff() / 2) ** 2 + np.cos(la) * np.cos(la.shift()) * np.sin(lo.diff() / 2) ** 2
        g2["dist"] = (2 * 6371000 * np.arcsin(np.sqrt(a))).fillna(0).cumsum()
        tr = g2
    return tr

# ---------- 6. Fastest stretch of each distance inside one run ----------
def best_efforts(tr):
    t = tr.dropna(subset=["dist"])
    if len(t) < 30:
        return {}
    dt = t["time"].diff().dt.total_seconds().fillna(0).to_numpy()
    dd = t["dist"].diff().fillna(0).to_numpy()
    with np.errstate(divide="ignore", invalid="ignore"):
        spd = np.where(dt > 0, dd / dt, 0)
    ok = (dt <= MAX_GAP_S) & (spd <= MAX_SPEED_MS)
    clock = np.cumsum(np.where(ok, dt, 0))                 # moving time only
    dist = np.cumsum(np.where(ok, np.clip(dd, 0, None), 0))  # distance only while moving
    out = {}
    for name, L in TARGETS.items():
        if dist[-1] < L:
            continue
        j = np.searchsorted(dist, dist + L, side="left")
        valid = j < len(dist)
        if not valid.any():
            continue
        i = np.nonzero(valid)[0]
        jj = j[valid]
        d0, d1 = dist[jj - 1], dist[jj]
        c0, c1 = clock[jj - 1], clock[jj]
        target = dist[i] + L
        frac = np.where(d1 > d0, (target - d0) / np.where(d1 > d0, d1 - d0, 1), 0)
        t_end = c0 + frac * (c1 - c0)
        out[name] = float((t_end - clock[i]).min())
    return out

# ---------- 7. Scan every run ----------
print("⏳ Scanning runs for best efforts (about 5 minutes)…")
rows = []
for n, (_, r) in enumerate(todo.iterrows(), 1):
    try:
        for name, secs in best_efforts(read_track(r["Filename"])).items():
            rows.append({"run_id": r["run_id"], "date": r["date"], "period": r["period"],
                         "device_era": r["device_era"], "effort": name,
                         "distance_m": TARGETS[name], "time_s": round(secs, 1)})
    except Exception as e:
        print(f"   (skipped run {r['run_id']}: {e})")
    if n % 25 == 0:
        print(f"   …{n} of {len(todo)} done")

be = pd.DataFrame(rows)
if be.empty:
    raise SystemExit("❌ No efforts found. Send Claude the last lines above.")
be["date"] = pd.to_datetime(be["date"])
be["pace_min_per_km"] = be["time_s"] / 60 / (be["distance_m"] / 1000)
be["time_label"] = be["time_s"].apply(fmt_time)
be["pace_label"] = be["pace_min_per_km"].apply(fmt_pace)
be["suspicious"] = be["pace_min_per_km"] < be["effort"].map(SUSPICIOUS_PACE_SHORT).fillna(SUSPICIOUS_PACE)
be["effort_order"] = be["effort"].map({name: i + 1 for i, name in enumerate(TARGETS)})   # so Tableau sorts 1 km → half

# ---------- 8. Record progression ----------
be = be.sort_values(["effort", "date", "time_s"]).reset_index(drop=True)
be["is_record_at_the_time"] = False
be["record_before_this_s"] = np.nan
for name, g in be[~be["suspicious"]].groupby("effort"):
    best = np.inf
    for idx in g.index:
        be.at[idx, "record_before_this_s"] = best if np.isfinite(best) else np.nan
        if be.at[idx, "time_s"] < best:
            be.at[idx, "is_record_at_the_time"] = True
            best = be.at[idx, "time_s"]
be["rank_all_time"] = be[~be["suspicious"]].groupby("effort")["time_s"].rank(method="min")
be["date"] = be["date"].dt.date
be.round(2).to_csv("best_efforts.csv", index=False)

# ---------- 9. Summary ----------
print("\n✅ DONE: your current personal bests")
good = be[~be["suspicious"]]
for name in TARGETS:
    g = good[good["effort"] == name]
    if len(g) == 0:
        print(f"   {name:<14} no run long enough")
        continue
    b = g.loc[g["time_s"].idxmin()]
    print(f"   {name:<14} {b['time_label']:>8}  ({b['pace_label']}/km)  on {b['date']}  · {b['period']}  · from {len(g)} runs")
print(f"\n   Efforts flagged as suspicious (GPS?): {int(be['suspicious'].sum())}")
files.download("best_efforts.csv")
