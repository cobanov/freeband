"""What an export has to say, worked out a second time in Python (docs/API.md, "Telefondan dışa aktarma").

    /tmp/export DIR | python3 export_ref.py check DIR

DIR/<scenario>/ holds rows.json (every stored row as it is), csv.zip and json.zip (the app's files).
Nothing here looks at how the app gets from one to the other: the rules are those of the docs and of
the screens (UI/Common/HealthHistory.swift, UI/Today/TodayView.swift). The last part writes down by
hand what the made-up rows must give, and changes one value of every table to see that it is noticed.
"""
import base64
import collections
import copy
import csv
import datetime
import io
import json
import os
import struct
import sys
import zipfile
import zoneinfo

ZONE = zoneinfo.ZoneInfo("Europe/Berlin")
UTC = datetime.timezone.utc
EPOCH = datetime.date(1970, 1, 1)
LISTS = {"samples": None, "minutes": "minute", "sleep": "sleep", "scores": "score", "workouts": "workout", "readings": "reading", "days": "day"}
BASE = "device_id device_name date "
DAY_VALUES = ("steps active_calories total_calories moving_min active_min stood_hours sleep_min nap_min sleep_score recovery strain rhr hrv_rmssd "
              "hr_avg hr_min hr_max stress_avg stress_min stress_max spo2_avg spo2_min spo2_max training_load training_load_week vitality "
              "recovery_h workouts workout_s")
WORKOUT_VALUES = ("distance_m steps active_calories total_calories hr_avg hr_max hr_min pace_avg pace_best speed_avg speed_max cadence_avg cadence_max "
                  "aerobic_effect anaerobic_effect vo2max recovery_h load vitality")
COLUMNS = {
    "samples": BASE + "local_time ts tz_offset_min type steps calories heart_rate standing_hours level",
    "minutes": BASE + "local_time ts tz_offset_min source steps heart_rate spo2 stress active_calories distance_m",
    "sleep": BASE + "local_time local_end ts end tz_offset_min source is_nap asleep_min deep_min light_min rem_min awake_min wake_count efficiency "
                    "hr_min spo2_avg spo2_min hrv_rmssd stages",
    "scores": BASE + "ts tz_offset_min sleep recovery strain rhr hrv_rmssd sleep_confidence recovery_confidence strain_confidence algo contributors",
    "workouts": BASE + "local_time local_end ts end tz_offset_min source sport active_s " + WORKOUT_VALUES,
    "readings": BASE + "local_time ts tz_offset_min source kind value",
    "days": BASE + "ts tz_offset_min source " + DAY_VALUES,
}
csv.field_size_limit(1 << 30)


# --- small things ------------------------------------------------------------------------------

def half_up(v, digits=0):
    """Swift's rounded(): a half goes away from zero."""
    scale = 10 ** digits
    n = int(abs(v) * scale + 0.5)
    n = -n if v < 0 else n
    return n / scale if digits else n


def within(v, low, high):
    return v if v is not None and low <= v <= high else None


def iso(t):
    return datetime.datetime.fromtimestamp(int(t // 1), UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def wall(ts, offset):
    t = datetime.datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ") + datetime.timedelta(minutes=offset)
    return t.strftime("%Y-%m-%d %H:%M:%S")


def midnight(day, offset):
    return (datetime.date.fromisoformat(day) - EPOCH).days * 86400 - offset * 60


def phone(t):
    return int(datetime.datetime.fromtimestamp(t, ZONE).utcoffset().total_seconds() // 60)


def imported(file):
    return file.startswith("mifitness")


def source(file):
    return "mifitness" if imported(file) else "band"


def slots(text, width):
    data = base64.b64decode(text)
    none = 0xFF if width == 1 else 0xFFFF
    values = [None if v == none else v for v in struct.unpack("<%d%s" % (len(data) // width, "B" if width == 1 else "H"), data)]
    return (values + [None] * 1440)[:1440]


def drop(record):
    return {k: v for k, v in record.items() if v is not None}


# --- the records -------------------------------------------------------------------------------

STAGES = {0: "awake", 1: "light", 2: "deep", 3: "rem"}


def asleep(s):
    """Minutes asleep: the stages the band counted, or those of its timeline, or the time in bed less the time awake."""
    timeline = [struct.unpack("<IHB", base64.b64decode(s["stages"])[i:i + 7]) for i in range(0, len(base64.b64decode(s["stages"])) - 6, 7)]
    parts = {k: s[k] for k in ("deep", "light", "rem", "awake")}
    if all(parts[k] is None for k in ("deep", "light", "rem")) and any(kind in (1, 2, 3) for _, _, kind in timeline):
        parts = {name: sum(m for _, m, kind in timeline if kind == number) for number, name in STAGES.items()}
    bed = (s["wake"] - s["bed"]) / 60
    if all(parts[k] is None for k in ("deep", "light", "rem")):
        total = max(bed - (parts["awake"] or 0), 0)
    else:
        total = sum(parts[k] or 0 for k in ("deep", "light", "rem"))
    return total, parts, timeline


def sleep(s, scores):
    total, parts, timeline = asleep(s)
    bed, wake = s["bed"], s["wake"]
    minutes = (wake - bed) / 60
    if minutes < 1 or minutes > 1440:
        return None
    # Awake stretches between the first and the last sleep.
    ends = [(start, start + 60 * m, kind) for start, m, kind in sorted(timeline)]
    inside = [e for e in ends if e[2] in (1, 2, 3)]
    wakes = s["wakeCount"]
    if inside and wakes is None:
        first, last = min(e[0] for e in inside), max(e[1] for e in inside)
        kinds = [k for a, b, k in ends if a >= first and b <= last and k <= 3]
        wakes = sum(1 for i, k in enumerate(kinds) if k == 0 and (i == 0 or kinds[i - 1] != 0))
    # Heart rate per minute of the night; a value stands for its interval, at most 10 minutes.
    pulse = collections.defaultdict(list)
    span = min(max(s["hrEvery"], 1), 600)
    for i, v in enumerate(base64.b64decode(s["hr"])):
        if 30 <= v <= 220 and s["hrStart"] is not None:
            at = s["hrStart"] + i * s["hrEvery"] - bed
            for m in range(int(at // 60), int((at + span - 1) // 60) + 1):
                if 0 <= m < minutes:
                    pulse[m].append(v)
    means = [sum(v) / len(v) for v in pulse.values()]
    oxygen = [v for i, v in enumerate(base64.b64decode(s["spo2"]))
              if 70 <= v <= 100 and s["spo2Start"] is not None and bed <= s["spo2Start"] + i * s["spo2Every"] < wake]
    stages, cursor = [], 0
    for start, m, kind in sorted(timeline):
        if kind in STAGES:
            at = max(int((start - bed) / 60), cursor)
            m = min(m, int(minutes) - at)
            if m >= 1:
                stages.append([at, STAGES[kind], m])
                cursor = at + m
    out = {
        "type": "sleep", "ts": iso(bed), "end": iso(wake), "date": s["day"], "tz_offset_min": s["tz"], "source": source(s["file"]), "is_nap": s["nap"],
        "asleep_min": half_up(total), "minutes": parts, "wake_count": wakes,
        "efficiency": half_up(min(total / minutes, 1) * 100), "stages": stages, "hr_min": half_up(min(means)) if means else None,
        "spo2_avg": half_up(sum(oxygen) / len(oxygen), 1) if oxygen else None, "spo2_min": min(oxygen) if oxygen else None,
    }
    # The variability of a night is its day's, worked out by the tests in ios/tests/analytics.
    score = scores.get((s["band"], s["day"]))
    if s["hasRR"] and not s["nap"] and score and within(score["hrv"], 1, 300):
        out["hrv_rmssd"] = half_up(score["hrv"], 1)
    return out


def sample(s):
    offset = phone(s["ts"])
    out = {"type": s["kind"], "ts": iso(s["ts"]), "date": wall(iso(s["ts"]), offset)[:10], "tz_offset_min": offset}
    if s["kind"] == "battery":
        return dict(out, level=s["level"])
    return dict(out, steps=s["steps"], calories=s["calories"], standing_hours=s["standing"], **drop({"heart_rate": within(s["hr"], 30, 220)}))


def minutes(day):
    where = "mifitness" if day["files"] == ["mifitness"] else "mixed" if "mifitness" in day["files"] else "band"
    start = midnight(day["day"], day["tz"])
    columns = [slots(day[k], w) for k, w in (("steps", 2), ("hr", 1), ("spo2", 1), ("stress", 1), ("kcal", 1), ("distance", 2))]
    for i, (steps, hr, spo2, stress, kcal, distance) in enumerate(zip(*columns)):
        steps = within(steps, 0, 1000) or 0
        rest = drop({"heart_rate": within(hr, 30, 220), "spo2": within(spo2, 70, 100), "stress": within(stress, 1, 100),
                     "active_calories": within(kcal, 0, 100), "distance_m": within(distance, 0, 1000)})
        if steps or rest:
            yield dict(rest, type="minute", ts=iso(start + 60 * i), date=day["day"], tz_offset_min=day["tz"], source=where, steps=steps)


UNITS = {"duration": ("min", 1), "restfulness": ("min", 1), "regularity": ("min", 1), "efficiency": ("%", 100), "deep": ("%", 100),
         "rem": ("%", 100), "hr_dip": ("%", 100), "hrv": ("ms", 1), "resting_hr": ("bpm", 1)}


def score(s):
    result = json.loads(s["result"]) if s["result"] else None
    offset = phone(midnight(s["day"], 0))

    def one(v, scale=1):
        return None if v is None else half_up(v * scale, 1)

    contributors = []
    for name, rows in (("sleep", result["sleep"]["contributors"]), ("recovery", result["recovery"]["contributors"])) if result else ():
        for c in rows:
            unit, scale = UNITS.get(c["name"], (None, 1))
            if name == "recovery":
                scale, value, baseline = 1, c.get("today"), (c.get("baseline") or {}).get("median")
                unit = unit if c["name"] in ("hrv", "resting_hr") else None
            else:
                value, baseline = c.get("value"), c.get("baseline")
            sub = c.get("subscore")
            row = {"score": name, "key": c["name"], "weight": half_up(c["weight"]), "value": one(value, scale), "baseline": one(baseline, scale),
                   "subscore": None if sub is None else min(max(half_up(sub), 0), 100)}
            contributors.append(dict(row, unit=unit) if unit else row)
    return {
        "type": "score", "ts": iso(midnight(s["day"], offset)), "date": s["day"], "tz_offset_min": offset, "sleep": s["sleep"], "recovery": s["recovery"],
        "strain": one(s["strain"]), "rhr": within(None if s["rhr"] is None else half_up(s["rhr"]), 30, 220), "hrv_rmssd": one(within(s["hrv"], 1, 300)),
        "confidence": {k: s[k + "Confidence"] for k in ("sleep", "recovery", "strain")}, "contributors": contributors,
        "algo": "freeband-score/%d" % s["algo"],
    }


def workout(w):
    values = {k: half_up(w[k], 2) if k.startswith(("speed", "aerobic", "anaerobic")) and w[k] is not None else w[k] for k in WORKOUT_VALUES.split()}
    return dict(drop(values), type="workout", ts=iso(w["start"]), end=iso(w["end"]), date=w["day"], tz_offset_min=w["tz"], source=source(w["file"]),
                sport=w["sport"], active_s=w["active_s"])


# --- the day, as the screens show it -----------------------------------------------------------

def expect(rows):
    """Every record of the export, by list."""
    out = {name: [] for name in LISTS}
    of = collections.defaultdict(lambda: collections.defaultdict(list))  # (band, day) -> kind -> rows
    today = datetime.datetime.fromtimestamp(rows["now"], ZONE).date().isoformat()
    scores = {(s["band"], s["day"]): s for s in rows["scores"]}
    for s in sorted(rows["samples"], key=lambda s: s["ts"]):
        record = sample(s)
        out["samples"].append(dict(record, device_id=s["band"]))
        of[s["band"], record["date"]]["samples"].append(s)
    for d in rows["minutes"]:
        out["minutes"] += [dict(m, device_id=d["band"]) for m in minutes(d)]
    for s in rows["sleeps"]:
        record = sleep(s, scores) if s["primary"] else None
        if record:
            out["sleep"].append(dict(record, device_id=s["band"]))
    out["scores"] = [dict(score(s), device_id=s["band"]) for s in rows["scores"]]
    out["workouts"] = [dict(workout(w), device_id=w["band"]) for w in rows["workouts"]]
    for kind in ("minutes", "summaries", "scores", "workouts", "readings"):
        for r in rows[kind]:
            of[r["band"], r["day"]][kind].append(r)
    for s in rows["sleeps"]:
        if s["primary"]:
            of[s["band"], s["day"]]["sleeps"].append(s)

    for (band, day), kinds in of.items():
        first = [r[k] for r, k in [(r, "tz") for r in kinds["minutes"]] + [(r, "tzOffsetMinutes") for r in kinds["summaries"]]
                 + [(r, "tz") for r in sorted(kinds["sleeps"], key=lambda s: s["bed"])] + [(r, "tz") for r in sorted(kinds["workouts"], key=lambda w: w["start"])]]
        offset = first[0] if first else phone(midnight(day, 0))
        for r in kinds["readings"]:
            out["readings"].append({
                "type": "reading", "device_id": band, "ts": iso(r["ts"]), "date": day, "tz_offset_min": offset, "source": source(r["file"]), "kind": r["kind"],
                "value": r["value"] if r["celsius"] is None else half_up(r["celsius"], 2)})

        # Of several summaries the one with the most steps; the night is the longest sleep that is no nap.
        total = max(kinds["summaries"], key=lambda s: s.get("steps", -1), default=None)
        night = max((s for s in kinds["sleeps"] if not s["nap"]), key=lambda s: s["wake"] - s["bed"], default=None)
        minute = kinds["minutes"][0] if kinds["minutes"] else None
        result = json.loads(kinds["scores"][0]["result"]) if kinds["scores"] else {}
        shown = score(kinds["scores"][0]) if kinds["scores"] else {}
        summary = total or {}

        steps = summary.get("steps")
        if day == today:
            live = [s["steps"] for s in kinds["samples"] if s["kind"] == "live"]
            counted = [v for v in slots(minute["steps"], 2) if v is not None] if minute else []
            steps = max([v for v in [sum(counted) if counted else None, steps] + live[-1:] if v is not None], default=None)
        levels = [v for v in slots(minute["activity"], 1) if v is not None] if minute else []
        metrics = (result.get("sleep") or {}).get("metrics")
        # What the Sleep tab says: the scored night, or, without a score, the band's stages.
        slept = metrics["totalSleepMinutes"] if metrics else None
        if metrics and night:
            assert abs(slept - asleep(night)[0]) < 1e-6, "the scored night is another one"
        if slept is None and night and any(night[k] is not None for k in ("deep", "light", "rem")):
            slept = asleep(night)[0]
        strain = result.get("strain")
        oxygen = (result.get("spo2") or {}).get("average")
        rhr = kinds["scores"][0]["rhr"] if kinds["scores"] else None
        rhr = rhr if rhr is not None else within(summary.get("hrResting"), 30, 220)
        oxygen = oxygen if oxygen is not None else within(summary.get("spo2Avg"), 70, 100)

        marks = [minute["files"] == ["mifitness"]] if minute else []
        marks += [imported(r["sourceFileID"]) for r in [total] if r] + [imported(r["file"]) for r in [night] if r]
        if marks:
            some = any(marks) or bool(minute and "mifitness" in minute["files"])
            where = "band" if not some else "mifitness" if all(marks) else "mixed"
        else:
            others = {imported(r["file"]) for k in ("sleeps", "workouts", "readings") for r in kinds[k]} | {False for _ in kinds["samples"]}
            where = "band" if True not in others else "mixed" if False in others else "mifitness"
        out["days"].append({
            "type": "day", "device_id": band, "date": day, "ts": iso(midnight(day, offset)), "tz_offset_min": offset, "source": where, "steps": steps,
            "active_calories": summary.get("activeCalories"), "total_calories": summary.get("calories"),
            "moving_min": sum(1 for v in levels if 3 <= v <= 5) if levels else None,
            "active_min": sum(strain["zoneMinutes"][1:]) if strain else None,
            "stood_hours": bin(summary["standingMask"]).count("1") if "standingMask" in summary else None,
            "sleep_min": None if slept is None else half_up(slept),
            "nap_min": half_up(sum((s["wake"] - s["bed"]) / 60 for s in kinds["sleeps"] if s is not night)) if kinds["scores"] else None,
            "sleep_score": shown.get("sleep"), "recovery": shown.get("recovery"), "strain": shown.get("strain"), "hrv_rmssd": shown.get("hrv_rmssd"),
            "rhr": None if rhr is None else half_up(rhr),
            "hr_avg": summary.get("hrAvg"), "hr_min": summary.get("hrMin"), "hr_max": summary.get("hrMax"),
            "stress_avg": summary.get("stressAvg"), "stress_min": summary.get("stressMin"), "stress_max": summary.get("stressMax"),
            "spo2_avg": None if oxygen is None else half_up(oxygen, 1), "spo2_min": summary.get("spo2Min"), "spo2_max": summary.get("spo2Max"),
            "training_load": summary.get("trainingLoadDay"), "training_load_week": summary.get("trainingLoadWeek"),
            "vitality": summary.get("vitalityCurrent"), "recovery_h": summary.get("recoveryHours"),
            "workouts": len(kinds["workouts"]), "workout_s": sum(w["active_s"] for w in kinds["workouts"]),
        })
    return out


# --- the files ---------------------------------------------------------------------------------

def cells(name, record, names):
    """The CSV row of a record, as column -> value."""
    flat = dict(record, device_name=names[record["device_id"]])
    if name not in ("scores", "days"):
        flat["local_time"] = wall(record["ts"], record["tz_offset_min"])
    if "end" in record:
        flat["local_end"] = wall(record["end"], record["tz_offset_min"])
    if name == "sleep":
        flat.update({k + "_min": v for k, v in record["minutes"].items()})
    if name == "scores":
        flat.update({k + "_confidence": v for k, v in record["confidence"].items()})
    return {k: flat.get(k) for k in COLUMNS[name].split()}


def read_cell(text, column):
    if text == "":
        return None
    if column in ("stages", "contributors"):
        return json.loads(text)
    if column == "is_nap":
        return {"true": True, "false": False}[text]
    if column in ("device_id", "device_name", "date", "ts", "end", "local_time", "local_end", "source", "sport", "kind", "type", "algo") or "confidence" in column:
        return text
    return float(text)


def key(record):
    return tuple(str(record.get(k)) for k in ("device_id", "ts", "type", "kind", "end"))


def same(a, b):
    if isinstance(a, dict) and isinstance(b, dict):
        return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(map(same, a, b))
    if isinstance(a, bool) or isinstance(b, bool) or not (isinstance(a, (int, float)) and isinstance(b, (int, float))):
        return type(a) is type(b) and a == b
    return abs(a - b) < 1e-9


def differences(want, got):
    if len(want) != len(got):
        return ["%d records, want %d" % (len(got), len(want))]
    return ["%s: got %s, want %s" % (key(w), {k: g.get(k) for k in g.keys() | w.keys() if not same(g.get(k), w.get(k)) or (k in g) != (k in w)}, w)
            for w, g in zip(sorted(want, key=key), sorted(got, key=key)) if not same(w, g)]


def open_zip(path):
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None, path
        return {n: z.read(n) for n in z.namelist()}


def table(data, name):
    text = data.decode("utf-8")
    assert not text.startswith("\ufeff") and text.endswith("\r\n"), name
    rows = list(csv.reader(io.StringIO(text, newline=""), strict=True))
    columns = COLUMNS[name].split()
    assert rows[0] == columns, "%s: columns %s" % (name, rows[0])
    assert all(len(r) == len(columns) for r in rows), name
    return [{c: read_cell(v, c) for c, v in zip(columns, r)} for r in rows[1:]]


def compare(folder):
    """What the files say and what they should, and the differences."""
    with open(os.path.join(folder, "rows.json"), encoding="utf-8") as f:
        rows = json.load(f)
    want = expect(rows)
    names = {b["id"]: b["name"] for b in rows["bands"]}
    problems = []

    # JSON: one file, every record on a line of its own.
    files = open_zip(os.path.join(folder, "json.zip"))
    assert list(files) == ["freeband.json"], list(files)
    text = files["freeband.json"].decode("utf-8")
    whole = json.loads(text)
    assert set(whole) == set(LISTS) | {"schema", "exported_at", "app_version", "tz", "devices"}, whole.keys()
    assert (whole["schema"], whole["exported_at"], whole["tz"]) == ("freeband.v1", iso(rows["now"]), "Europe/Berlin")
    assert sorted(whole["devices"], key=str) == sorted(({k: b[k] for k in ("id", "name", "model")} for b in rows["bands"]), key=str)
    assert len(text.splitlines()) == sum(len(whole[k]) for k in LISTS) + 2 * len(LISTS) + 2, "records and lines"
    for name in LISTS:
        problems += ["json %s %s" % (name, d) for d in differences(want[name], whole[name])]

    # CSV: a file per table, minutes per year of their day.
    files = open_zip(os.path.join(folder, "csv.zip"))
    years = sorted({m["date"][:4] for m in want["minutes"]})
    expected = {n + ".csv" for n in LISTS if n != "minutes"} | {"devices.csv"} | {"minutes-%s.csv" % y for y in years}
    assert set(files) == expected, sorted(files)
    devices = list(csv.reader(io.StringIO(files["devices.csv"].decode("utf-8"), newline=""), strict=True))
    assert sorted(devices[1:]) == sorted([b["id"], b["name"], b["model"]] for b in rows["bands"]) and devices[0] == ["id", "name", "model"], devices
    tables = {name: table(files[name + ".csv"], name) for name in LISTS if name != "minutes"}
    tables["minutes"] = []
    for year in years:
        part = table(files["minutes-%s.csv" % year], "minutes")
        assert {m["date"][:4] for m in part} == {year}, year
        tables["minutes"] += part
    flat = {name: [cells(name, r, names) for r in want[name]] for name in LISTS}
    for name in LISTS:
        problems += ["csv %s %s" % (name, d) for d in differences(flat[name], tables[name])]

    # No address leaves the phone, in either file.
    macs = [b["mac"] for b in rows["bands"] if b["mac"] and ":" in b["mac"]]
    both = [text] + [d.decode("utf-8") for d in files.values()]
    problems += ["an address is in the file" for t in both if any(m in t or m.replace(":", "") in t for m in macs)]
    return rows, whole, tables, flat, problems


# --- by hand -----------------------------------------------------------------------------------

LEFT, INDIA = "11111111-2222-3333-4444-555555555555", "99999999-2222-3333-4444-555555555555"

# What tests/export/main.swift's `mixed` must give; worked out on paper from the rows it stores.
BY_HAND = [
    # Two walks, 1800 and 1200 s; 100+90+140+80 minutes asleep of 450; summary 5000 steps though the minutes have 220 and another summary 3100.
    ("days", dict(device_id=INDIA, date="2025-10-10"), dict(
        ts="2025-10-09T18:30:00Z", tz_offset_min=330, source="band", steps=5000, sleep_min=410, nap_min=35, workouts=2, workout_s=3000, moving_min=3,
        stood_hours=5, active_calories=320, total_calories=1900, vitality=77, recovery_h=9, spo2_avg=95.0, spo2_min=91)),
    ("sleep", dict(device_id=INDIA, date="2025-10-10", is_nap=False), dict(
        ts="2025-10-09T17:40:00Z", end="2025-10-10T01:10:00Z", asleep_min=410, efficiency=91, wake_count=1, spo2_avg=95.0, spo2_min=92, source="band",
        minutes=dict(deep=90, light=240, rem=80, awake=40),
        stages=[[0, "light", 100], [100, "deep", 90], [190, "awake", 25], [215, "light", 140], [355, "rem", 80], [435, "awake", 15]])),
    ("sleep", dict(device_id=INDIA, date="2025-10-10", is_nap=True), dict(
        asleep_min=30, minutes=dict(deep=None, light=None, rem=None, awake=5), wake_count=None, stages=[])),
    # Stages without REM, and no stages: what was not measured is empty, not 0.
    ("sleep", dict(device_id=LEFT, date="2024-12-31"), dict(asleep_min=440, minutes=dict(deep=80, light=360, rem=None, awake=10), wake_count=1)),
    ("sleep", dict(device_id=INDIA, date="2025-10-12"), dict(asleep_min=310, minutes=dict(deep=None, light=None, rem=None, awake=20), wake_count=None)),
    ("workouts", dict(device_id=INDIA, sport="outdoor_running"), dict(
        speed_avg=9.61, speed_max=11.01, anaerobic_effect=0.45, aerobic_effect=3.1, active_s=1200, date="2025-10-10", end="2025-10-10T18:40:00Z")),
    # Band and import on one day: marked as mixed, with the import's total.
    ("days", dict(device_id=INDIA, date="2025-10-11"), dict(source="mixed", steps=777, sleep_min=None, workouts=0, workout_s=0)),
    ("days", dict(device_id=INDIA, date="2025-10-12"), dict(source="mifitness", steps=None, sleep_min=310, nap_min=0)),
    ("days", dict(device_id=INDIA, date="2025-10-13"), dict(source="band", steps=None)),
    ("days", dict(device_id=INDIA, date="2025-10-14"), dict(source="band", steps=None, tz_offset_min=120)),
    # Today the band's last word counts: 3456 against 480 and 300.
    ("days", dict(device_id=INDIA, date="2025-10-15"), dict(source="band", steps=3456)),
    ("days", dict(device_id=INDIA, date="2025-06-01"), dict(source="mixed", ts="2025-05-31T22:00:00Z", sleep_score=None)),
    ("days", dict(device_id=INDIA, date="2025-05-20"), dict(source="mifitness", ts="2025-05-19T23:00:00Z", tz_offset_min=60, workouts=1, workout_s=600)),
    ("days", dict(device_id=LEFT, date="2025-01-21"), dict(source="band", ts="2025-01-20T23:00:00Z", tz_offset_min=60, workouts=0)),
    ("days", dict(device_id=LEFT, date="2024-12-31"), dict(
        source="mifitness", ts="2024-12-30T21:00:00Z", steps=4321, sleep_min=440, workouts=1, workout_s=1800, moving_min=2)),
    ("readings", dict(kind="spo2", ts="2024-12-31T10:00:07Z"), dict(value=97, source="mifitness", tz_offset_min=180, date="2024-12-31")),
    ("readings", dict(ts="2025-06-01T08:00:00Z"), dict(kind="temperature", value=36.6, source="band", tz_offset_min=120)),
    ("minutes", dict(device_id=LEFT, ts="2024-12-31T20:59:00Z"), dict(date="2024-12-31", steps=12, heart_rate=80, source="mifitness")),
    ("minutes", dict(device_id=LEFT, ts="2024-12-31T21:00:00Z"), dict(date="2025-01-01", steps=13, heart_rate=81)),
    ("minutes", dict(device_id=INDIA, ts="2025-10-10T04:31:00Z"), dict(steps=120, heart_rate=None, active_calories=7, distance_m=84)),
    ("minutes", dict(device_id=INDIA, ts="2025-10-10T18:29:00Z", date="2025-10-11"), None),
    ("minutes", dict(device_id=INDIA, ts="2025-10-11T18:29:00Z"), dict(date="2025-10-11", steps=51, source="mixed")),
    ("samples", dict(steps=9000), dict(date="2025-10-14", ts="2025-10-14T21:59:59Z")),
    ("samples", dict(steps=1), dict(date="2025-10-15", ts="2025-10-14T22:00:00Z", heart_rate=None)),
]


def by_hand(whole, tables):
    problems = []
    for name, where, want in BY_HAND:
        found = [r for r in whole[name] if all(r.get(k) == v for k, v in where.items())]
        if want is None:
            problems += ["%s %s is there" % (name, where)] if found else []
        elif len(found) != 1:
            problems.append("%s %s: %d records" % (name, where, len(found)))
        else:
            problems += ["%s %s: %s is %r, want %r" % (name, where, k, found[0].get(k), v) for k, v in want.items() if not same(found[0].get(k), v)]
    if sum(m["device_id"] == INDIA and m["date"] == "2025-10-10" for m in whole["minutes"]) != 4:
        problems.append("minutes without a value are in the file")
    if {r["device_name"] for r in tables["days"]} != {'Xiaomi Smart Band 10 Pro 5E6F, "left"', "Redmi Watch 5 Active 1A2B"}:
        problems.append("names of the bands")
    night = [r for r in tables["sleep"] if r["ts"] == "2025-10-09T17:40:00Z"][0]
    if (night["local_time"], night["local_end"]) != ("2025-10-09 23:10:00", "2025-10-10 06:40:00"):
        problems.append("local times of the night: %s" % night)
    return problems


def noticed(tables, flat):
    """Whether a single wrong value in each table would be found."""
    missed = []
    for name, column in (("samples", "steps"), ("minutes", "steps"), ("sleep", "asleep_min"), ("scores", "strain"), ("workouts", "active_s"),
                         ("readings", "value"), ("days", "steps"), ("days", "source"), ("sleep", "source")):
        broken = copy.deepcopy(tables[name])
        row = next(r for r in broken if r[column] is not None)
        row[column] = "other" if isinstance(row[column], str) else row[column] + 1
        if len(differences(flat[name], broken)) != 1:
            missed.append("a wrong %s in %s is not noticed" % (column, name))
        if not differences(flat[name], tables[name][1:]):
            missed.append("a lost row of %s is not noticed" % name)
    for column in ("rem_min", "wake_count"):
        broken = copy.deepcopy(tables["sleep"])
        next(r for r in broken if r[column] is None)[column] = 0
        if len(differences(flat["sleep"], broken)) != 1:
            missed.append("a 0 for an unknown %s is not noticed" % column)
    return missed


def large(folder):
    """Two years, too many to compare one by one here: how many there are of everything, and the sums."""
    with open(os.path.join(folder, "rows.json"), encoding="utf-8") as f:
        rows = json.load(f)
    want, years = collections.Counter(), set()
    for d in rows["minutes"]:
        years.add(d["day"][:4])
        steps, hr = slots(d["steps"], 2), slots(d["hr"], 1)
        want["minutes"] += sum(1 for s, h in zip(steps, hr) if s or h)
        want["steps"] += sum(s or 0 for s in steps)
        want["heart"] += sum(h or 0 for h in hr)
    want.update(sleep=len(rows["sleeps"]), scores=len(rows["scores"]), samples=len(rows["samples"]), days=len(rows["summaries"]))
    problems, days = [], []

    got, name = collections.Counter(), None
    with zipfile.ZipFile(os.path.join(folder, "json.zip")) as z, z.open("freeband.json") as f:
        for line in f:
            if line.startswith(b'{"') and name:
                record = json.loads(line.rstrip(b",\n"))
                got[name] += 1
                if name == "minutes":
                    got["steps"] += record["steps"]
                    got["heart"] += record["heart_rate"]
                elif name == "days":
                    days.append(record["steps"])
            elif line.startswith(b'"'):
                name = line.split(b'"')[1].decode()
    if got != want:
        problems.append("json: %s, want %s" % (dict(got), dict(want)))
    if days != [40_729 - i for i in range(730)]:
        problems.append("json: two years of days, oldest first")

    got = collections.Counter()
    with zipfile.ZipFile(os.path.join(folder, "csv.zip")) as z:
        parts = sorted(n for n in z.namelist() if n.startswith("minutes"))
        if parts != ["minutes-%s.csv" % y for y in sorted(years)]:
            problems.append("csv: %s" % parts)
        for part in parts:
            with z.open(part) as f:
                for row in csv.DictReader(io.TextIOWrapper(f, encoding="utf-8", newline=""), strict=True):
                    got.update(minutes=1, steps=int(row["steps"]), heart=int(row["heart_rate"]))
                    if row["date"][:4] != part[8:12]:
                        problems.append("csv: %s in %s" % (row["date"], part))
        for name in ("sleep", "scores", "samples", "days"):
            got[name] = len(table(z.read(name + ".csv"), name))
    if got != want:
        problems.append("csv: %s, want %s" % (dict(got), dict(want)))
    return want, problems


def main():
    if len(sys.argv) != 3 or sys.argv[1] != "check":
        sys.exit(__doc__)
    said = sys.stdin.read()
    print(said, end="")
    bad = "FAIL" in said
    for name in ("large", "mixed", "demo", "empty", "nothing"):
        folder = os.path.join(sys.argv[2], name)
        if name == "large":
            counts, problems = large(folder)
        else:
            rows, whole, tables, flat, problems = compare(folder)
            counts = {k: len(whole[k]) for k in LISTS}
            if name == "mixed":
                problems += by_hand(whole, tables) + noticed(tables, flat)
            if name in ("empty", "nothing") and any(counts.values()):
                problems.append("records out of nothing")
        print("%s %s: %s" % ("FAIL" if problems else "ok  ", name, ", ".join("%d %s" % (v, k) for k, v in counts.items())))
        for p in problems[:20]:
            print("     " + p[:900])
        bad = bad or bool(problems)
    sys.exit(1 if bad else 0)


main()
