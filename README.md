# What 200 runs taught me about getting faster

**What makes me faster, what doesn't, and what my running apps got wrong.**

A personal data project built on three years of my own running data: 201 runs (about 1,000 km) and 1,065 activities in total, from December 2023 to December 2026, combining Strava, Garmin, Apple Health and Runna exports with historical weather.

**▶ [See the interactive story on Tableau Public](https://public.tableau.com/app/profile/isobel.hannington/viz/What200runstaughtmeaboutgettingfaster/What200runstaughtme)**

![Overview page](images/overview.png)

---

## The headline findings

| | Finding |
|---|---|
| **88%** | of the variation in my pace is explained by **stride length**. Cadence explains under 1%. |
| **70+ km** | in the previous 4 weeks made me **6–27 s/km fitter** at easy, steady and hard efforts alike. |
| **4 of 4** | injuries came after a **25%+ rise** in 4-week running volume. Only about a third of my 4-week stretches rose that much. |
| **48:55** | my 10k PB. Every record was checked against raw watch data, and four of Strava's short-distance "bests" turned out to be GPS glitches. |

## The chapters

**Part I: the break**
1. **The comeback.** After four months travelling, my pace at a fixed heart rate (155 bpm) was about 10 s/km slower from July to October. November and December look better but rest on only 7 runs, so I call it "nearly back", not "back". Altitude, heat and fresh legs didn't explain the gap.
2. **The watch mystery.** At the same pace, my heart rate dropped 13 bpm the week I switched from an Apple Watch SE to a Garmin vívoactive 5. Fitness doesn't change that fast. At rest the gap was only about 4 bpm, so most of it appeared while running. I only compare heart rate within the same watch.
3. **The heat tax.** Warm runs first looked 19 s/km slower, but they all fell in my comeback months. Comparing like with like (July–October only), heat made no clear difference (p = 0.32).
4. **Endurance.** Heart-rate drift jumped to about 10% in July and August, then fell back under 5% by the end of September, about a month before my pace recovered.

**Part II: what makes me faster**

5. **Feel vs facts.** I coded my run titles as positive, neutral or negative without looking at the numbers. Happy titles really were about 18 s/km better than my recent normal. Running with friends costs about 38 s/km at the same heart rate.
6. **Records.** My 23:02 5k and 48:55 10k both came on 24 February 2026, after my biggest training block. Since the trip only my 400 m (1:33) has improved, twice, both in interval sessions.
7. **Getting faster.** More training helped at every effort level. Before my best run: 88 km in four weeks, 3 rest days and a cool day.
8. **Sub-50 again.** My best 5 km since the trip is 25:05; a sub-50 10k needs about 24:00.
9. **How I run faster.** Speed = steps per minute × stride length. My cadence barely changes (about 170 steps/min at every pace), so stride length explains 88% of my pace. Garmin's own stride sensor agrees with my calculation. My stride has shrunk from 1.08 m to 1.03 m, worth about 13 s/km.
10. **How I train.** In late 2024 I did 40+ hours a quarter on the stair-stepper; by 2026 running had taken over. Only 18% of my running time is in the easy zones.
11. **My body.** Resting heart rate averaged 61 bpm in 2025 and about 49 since August 2026. Weeks with 25+ km had higher overnight HRV (94 ms) than weeks under 15 km (74 ms).
12. **My watch's VO2 max.** Garmin's estimate rose from 42 to 49 in my first six weeks while my measured fitness didn't change, then read 50–53 while I was slower after the trip. Across 60 runs it had no link with my fitness (r = −0.09). My race times are worth about 41–42 on Jack Daniels' VDOT scale; at 52, the same formula predicts a 40-minute 10k.
13. **What I'm trying next.** Four experiments with targets I track monthly (stride, easy running, tempo pace, cadence).
14. **Staying injury-free.** All four injuries I wrote about came after my running rose by 25% or more over four weeks (+26%, +26%, +32%, +250%).

## What I'm changing

- **Run more, mostly easy:** 70+ km every 4 weeks, with half my time in Zones 1–2.
- **Build in smaller steps:** keep 4-week rises under 25%, especially after a break.
- **Stride power:** strides, hill sprints and strength work twice a week.
- **Tempo runs:** a 24:00 5k, my marker for getting back under 50 minutes for 10k.

---

## How I did it

### Data sources
| Source | What I used |
|---|---|
| Strava bulk export | Every activity, plus the raw FIT/GPX files for each run |
| Garmin Connect export | Stride length, cadence, heart-rate zones, Training Effect, resting HR, HRV, sleep, VO2 max |
| Apple Health export | Resting HR, HRV, VO2 max and running metrics from the Apple Watch years |
| Runna export | Planned session types and km splits |
| Open-Meteo archive API | Temperature, "feels like", humidity, wind and rain for each run |

### Pipeline
1. **`strava_prep.py`** (Google Colab): reads the Strava export and every raw activity file, removes duplicates, flags problems, adds training context, weather and heart-rate drift, and calculates fitness pace.
2. **`tag_titles.ps1`**: codes run titles into mood and tags with keyword rules (`config/title_tag_rules.csv`), then applies manual exclusions (`config/manual_exclusions.csv`), each with a logged reason.
3. **`strava_best_efforts.py`** (Colab) + **`apply_pb_overrides.ps1`**: finds the fastest effort at each distance inside every run from the raw files, flags GPS spikes, and reconciles with Strava's official times (`config/pb_overrides.csv`).
4. **`garmin_to_tableau.ps1`, `garmin_runs_to_tableau.ps1`, `runna_to_tableau.ps1`, `AppleHealthReader.cs`, `vo2_to_tableau.ps1`**: turn the other exports into tidy tables, matched to Strava runs by start time.
5. **Tableau Public**: 12 dashboards in one Story, joined on `run_id`.

Some summary tables (heart-rate zones, activity mix, injury windows, weekly resting HR) were built with one-off PowerShell commands during the analysis; the resulting CSVs are in `data/`.

### Key measures
- **Fitness pace:** grade-adjusted pace adjusted to a heart rate of 155 bpm, using the speed-vs-heart-rate slope from my own runs. Shown as seconds per km faster (+) or slower (−) than my pre-trip average (5:35/km).
- **Heart-rate drift:** efficiency (speed per heartbeat) in the second half of a steady 30+ minute run vs the first half.
- **4-week change:** km run in the last 4 weeks vs the 4 weeks before.
- **VDOT:** Jack Daniels' formula for turning a race time into an equivalent VO2 max score.

### Cleaning decisions
- **Duplicates:** runs starting within 5 minutes of each other are one run recorded twice (9 found); the copy with heart rate is kept. 210 → 201 runs.
- **Problem runs:** under 1 km, or pace faster than 3:30 or slower than 9:00 per km, are left out of pace analysis (170 runs kept).
- **Fitness comparisons:** runs of 3 km+, with heart rate, at 4:00–8:00/km. Interval sessions, runs with friends and 7 manually excluded runs (watch failures, days my heart rate wasn't comparable) are left out. Heart rate is only compared within the same watch.
- **Records:** Strava's fastest 400 m, ½ mile, 1 km and mile came from GPS jumps (one recorded 137 km/h), so each record was rebuilt from the raw files.

## Limitations
- One runner and small samples: some months have only a handful of runs. I say "hint" rather than "proof" where the evidence is thin.
- Two different watches, which read heart rate differently.
- Injuries and how runs felt are only known from what I wrote in run titles.
- Correlation, not causation: for example, fitter periods may also be periods when I trained more.

## Repository contents
```
scripts/   the cleaning and analysis scripts (Python for Colab, PowerShell, C#)
config/    manual exclusions, PB checks and title keyword rules
data/      cleaned, analysis-ready CSVs used by the Tableau workbook
images/    dashboard screenshots
```
File paths in the scripts are placeholders (`<your project folder>` etc.); point them at your own exports to rerun.

## Privacy
Published data contains no GPS routes, no run titles and no names. Raw exports, run titles, daily health data and anything else personal stay offline. The title keyword rules have personal place names and a few words removed, so the published rules won't exactly reproduce my tags.

## Tools
Python (pandas, fitparse, gpxpy) in Google Colab · PowerShell · C# · Open-Meteo API · Tableau Public
