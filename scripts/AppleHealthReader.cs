using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Xml;

// Streams export.xml straight out of the zip and keeps only what the running project needs.
// Everything else in the export (cycle data, medical records, locations, etc.) is skipped unread.
public static class AppleHealthReader
{
    static DateTime ParseDate(string s)
    {
        // "2025-01-14 10:23:45 +0000" -> UTC
        var dto = DateTimeOffset.ParseExact(s.Substring(0, 19) + " " + s.Substring(20, 3) + ":" + s.Substring(23, 2),
            "yyyy-MM-dd HH:mm:ss zzz", CultureInfo.InvariantCulture);
        return dto.UtcDateTime;
    }
    static string D(double v) { return v.ToString("0.###", CultureInfo.InvariantCulture); }

    class Sample { public DateTime S; public DateTime E; public double V; }

    public static string Run(string zipPath, string outDir, string sinceIso)
    {
        DateTime since = DateTime.Parse(sinceIso, CultureInfo.InvariantCulture);
        var typeCounts = new Dictionary<string, int>();
        var restHr = new Dictionary<string, double>();
        var hrvSum = new Dictionary<string, double>(); var hrvN = new Dictionary<string, int>();
        var vo2 = new Dictionary<string, double>();
        var sleepSec = new Dictionary<string, double>();
        var hr = new List<Sample>(); var steps = new List<Sample>();
        var workouts = new StringBuilder();
        workouts.AppendLine("start_utc,end_utc,type,duration_min,distance_km,avg_hr,max_hr,source");
        var runWindows = new List<DateTime[]>();
        var metrics = new StringBuilder(); metrics.AppendLine("start_utc,end_utc,metric,value,unit");

        using (var zip = ZipFile.OpenRead(zipPath))
        {
            ZipArchiveEntry entry = null;
            foreach (var e in zip.Entries) if (e.FullName.EndsWith("/export.xml") || e.FullName == "export.xml") entry = e;
            var settings = new XmlReaderSettings(); settings.DtdProcessing = DtdProcessing.Ignore; settings.XmlResolver = null;
            using (var stream = entry.Open())
            using (var r = XmlReader.Create(stream, settings))
            {
                while (r.Read())
                {
                    if (r.NodeType != XmlNodeType.Element) continue;
                    if (r.Name == "Record")
                    {
                        string type = r.GetAttribute("type");
                        int c; typeCounts.TryGetValue(type, out c); typeCounts[type] = c + 1;
                        string src = r.GetAttribute("sourceName") ?? "";
                        bool watch = src.IndexOf("Watch", StringComparison.OrdinalIgnoreCase) >= 0;
                        if (type == "HKQuantityTypeIdentifierRestingHeartRate" && watch)
                        { var day = ParseDate(r.GetAttribute("startDate")).ToString("yyyy-MM-dd"); restHr[day] = double.Parse(r.GetAttribute("value"), CultureInfo.InvariantCulture); }
                        else if (type == "HKQuantityTypeIdentifierHeartRateVariabilitySDNN" && watch)
                        { var day = ParseDate(r.GetAttribute("startDate")).ToString("yyyy-MM-dd"); double v = double.Parse(r.GetAttribute("value"), CultureInfo.InvariantCulture); double s0; hrvSum.TryGetValue(day, out s0); hrvSum[day] = s0 + v; int n0; hrvN.TryGetValue(day, out n0); hrvN[day] = n0 + 1; }
                        else if (type == "HKQuantityTypeIdentifierVO2Max")
                        { var day = ParseDate(r.GetAttribute("startDate")).ToString("yyyy-MM-dd"); vo2[day] = double.Parse(r.GetAttribute("value"), CultureInfo.InvariantCulture); }
                        else if (type == "HKCategoryTypeIdentifierSleepAnalysis" && watch)
                        {
                            string val = r.GetAttribute("value") ?? "";
                            if (val.Contains("Asleep"))
                            { var s = ParseDate(r.GetAttribute("startDate")); var e = ParseDate(r.GetAttribute("endDate")); var night = e.ToString("yyyy-MM-dd"); double t0; sleepSec.TryGetValue(night, out t0); sleepSec[night] = t0 + (e - s).TotalSeconds; }
                        }
                        else if ((type == "HKQuantityTypeIdentifierRunningStrideLength" || type == "HKQuantityTypeIdentifierRunningSpeed" || type == "HKQuantityTypeIdentifierRunningPower" || type == "HKQuantityTypeIdentifierRunningGroundContactTime" || type == "HKQuantityTypeIdentifierRunningVerticalOscillation") && watch)
                        {
                            metrics.AppendLine(ParseDate(r.GetAttribute("startDate")).ToString("yyyy-MM-dd HH:mm:ss") + "," + ParseDate(r.GetAttribute("endDate")).ToString("yyyy-MM-dd HH:mm:ss") + "," + type.Replace("HKQuantityTypeIdentifierRunning", "") + "," + r.GetAttribute("value") + "," + r.GetAttribute("unit"));
                        }
                        else if ((type == "HKQuantityTypeIdentifierHeartRate" || type == "HKQuantityTypeIdentifierStepCount") && watch)
                        {
                            var s = ParseDate(r.GetAttribute("startDate"));
                            if (s >= since)
                            {
                                var smp = new Sample { S = s, E = ParseDate(r.GetAttribute("endDate")), V = double.Parse(r.GetAttribute("value"), CultureInfo.InvariantCulture) };
                                if (type == "HKQuantityTypeIdentifierHeartRate") hr.Add(smp); else steps.Add(smp);
                            }
                        }
                    }
                    else if (r.Name == "Workout")
                    {
                        string wtype = (r.GetAttribute("workoutActivityType") ?? "").Replace("HKWorkoutActivityType", "");
                        var s = ParseDate(r.GetAttribute("startDate")); var e = ParseDate(r.GetAttribute("endDate"));
                        double dur = 0; double.TryParse(r.GetAttribute("duration") ?? "0", NumberStyles.Float, CultureInfo.InvariantCulture, out dur);
                        string unit = r.GetAttribute("durationUnit") ?? "min"; if (unit == "s") dur = dur / 60.0; if (unit == "hr") dur = dur * 60.0;
                        double dist = -1; string td = r.GetAttribute("totalDistance"); if (td != null) double.TryParse(td, NumberStyles.Float, CultureInfo.InvariantCulture, out dist);
                        if (dist >= 0 && (r.GetAttribute("totalDistanceUnit") ?? "km") == "mi") dist *= 1.609344;
                        double avgHr = -1, maxHr = -1;
                        string src = r.GetAttribute("sourceName") ?? "";
                        if (!r.IsEmptyElement)
                        {
                            int depth = r.Depth;
                            while (r.Read() && !(r.NodeType == XmlNodeType.EndElement && r.Depth == depth))
                            {
                                if (r.NodeType == XmlNodeType.Element && r.Name == "WorkoutStatistics")
                                {
                                    string st = r.GetAttribute("type");
                                    if (st == "HKQuantityTypeIdentifierHeartRate")
                                    { double.TryParse(r.GetAttribute("average") ?? "-1", NumberStyles.Float, CultureInfo.InvariantCulture, out avgHr); double.TryParse(r.GetAttribute("maximum") ?? "-1", NumberStyles.Float, CultureInfo.InvariantCulture, out maxHr); }
                                    else if (st == "HKQuantityTypeIdentifierDistanceWalkingRunning" && dist < 0)
                                    { double.TryParse(r.GetAttribute("sum") ?? "-1", NumberStyles.Float, CultureInfo.InvariantCulture, out dist); if ((r.GetAttribute("unit") ?? "km") == "mi") dist *= 1.609344; }
                                }
                            }
                        }
                        workouts.AppendLine(s.ToString("yyyy-MM-dd HH:mm:ss") + "," + e.ToString("yyyy-MM-dd HH:mm:ss") + "," + wtype + "," + D(dur) + "," + (dist >= 0 ? D(dist) : "") + "," + (avgHr > 0 ? D(avgHr) : "") + "," + (maxHr > 0 ? D(maxHr) : "") + "," + src.Replace(",", " "));
                        if (wtype == "Running" && s >= since) runWindows.Add(new DateTime[] { s, e });
                    }
                }
            }
        }

        // Daily file
        var days = new SortedSet<string>(); foreach (var k in restHr.Keys) days.Add(k); foreach (var k in hrvSum.Keys) days.Add(k); foreach (var k in vo2.Keys) days.Add(k); foreach (var k in sleepSec.Keys) days.Add(k);
        var daily = new StringBuilder(); daily.AppendLine("date,resting_hr,hrv_sdnn_ms,vo2max_apple,sleep_hours");
        foreach (var d in days)
        {
            double a; int n;
            daily.AppendLine(d + "," + (restHr.TryGetValue(d, out a) ? D(a) : "") + "," + (hrvSum.TryGetValue(d, out a) && hrvN.TryGetValue(d, out n) ? D(a / n) : "") + "," + (vo2.TryGetValue(d, out a) ? D(a) : "") + "," + (sleepSec.TryGetValue(d, out a) ? D(a / 3600.0) : ""));
        }
        File.WriteAllText(Path.Combine(outDir, "apple_daily.csv"), daily.ToString());
        File.WriteAllText(Path.Combine(outDir, "apple_workouts.csv"), workouts.ToString());
        File.WriteAllText(Path.Combine(outDir, "apple_running_metrics.csv"), metrics.ToString());

        // Minute-by-minute heart rate and cadence inside each run (for the step-rate lock test)
        var mins = new StringBuilder(); mins.AppendLine("run_start_utc,minute,hr,cadence_spm");
        hr.Sort((x, y) => x.S.CompareTo(y.S)); steps.Sort((x, y) => x.S.CompareTo(y.S));
        foreach (var w in runWindows)
        {
            int total = (int)Math.Floor((w[1] - w[0]).TotalMinutes);
            var hrSum = new double[total + 1]; var hrCnt = new int[total + 1]; var stepSum = new double[total + 1]; var stepSec = new double[total + 1];
            foreach (var h in hr) { if (h.S < w[0]) continue; if (h.S >= w[1]) break; int m = (int)((h.S - w[0]).TotalMinutes); hrSum[m] += h.V; hrCnt[m]++; }
            foreach (var st in steps)
            {
                if (st.E <= w[0]) continue; if (st.S >= w[1]) break;
                double secs = (st.E - st.S).TotalSeconds; if (secs <= 0 || secs > 600) continue;
                int m = (int)((st.S - w[0]).TotalMinutes); if (m < 0 || m > total) continue;
                stepSum[m] += st.V; stepSec[m] += secs;
            }
            for (int m = 0; m <= total; m++)
            {
                if (hrCnt[m] == 0 && stepSec[m] == 0) continue;
                mins.AppendLine(w[0].ToString("yyyy-MM-dd HH:mm:ss") + "," + m + "," + (hrCnt[m] > 0 ? D(hrSum[m] / hrCnt[m]) : "") + "," + (stepSec[m] >= 20 ? D(stepSum[m] / stepSec[m] * 60.0) : ""));
            }
        }
        File.WriteAllText(Path.Combine(outDir, "apple_run_minutes.csv"), mins.ToString());

        var tc = new StringBuilder(); var keys = new List<string>(typeCounts.Keys); keys.Sort((a, b) => typeCounts[b].CompareTo(typeCounts[a]));
        foreach (var k in keys) tc.AppendLine(k + "\t" + typeCounts[k]);
        File.WriteAllText(Path.Combine(outDir, "record_type_counts.txt"), tc.ToString());
        return "days=" + days.Count + " hrSamples=" + hr.Count + " stepSamples=" + steps.Count + " runWindows=" + runWindows.Count;
    }
}
