# Mi Fitness history

The band deletes its records once Mi Fitness has collected them. So that history from before Freeband isn't lost, Freeband can import it from Mi Fitness, in two ways that can be used together:

| | Goes back | Newer days | Needs |
|---|---|---|---|
| **The copy Xiaomi sends** of what is in the account (sections 1 to 6) | to the start | ask for another copy | a request to Xiaomi, and its password |
| **Mi Fitness's folder on the iPhone** (section 8) | about a year, with gaps | Freeband looks by itself | Mi Fitness on the same iPhone |
| the same folder as a zip, for copies of Freeband that iOS gives no folders | the same | make another zip | the same |

This file is the format as Freeband reads it (`ios/Freeband/Data/MiFitnessExport.swift`, `ZipArchive.swift`, `MiFitnessFolder.swift`) and how an import is stored (section 7).

Sources:

- `[MEASURED]`: one real copy, downloaded 2026-12-24. Smart Band 9, one time zone, 21 months. Only counts are noted here.
- `[GUIDE]`: `MiFitness_data_copy_guide.pdf`, the guide Xiaomi puts in the same download. It names the files and columns and says nothing about the JSON inside them.
- `[ZIP]`: PKWARE APPNOTE.TXT 6.3.x, the zip specification (4.3 records, 4.4 fields, 6.1 traditional encryption).
- `[UNVERIFIED]`: inferred.

## 1. The download

- One zip per Xiaomi server region: `<date>_<account id>_MiFitness_<region>_data_copy.zip`. Only the region that holds the account's data has rows; the other zips have the same files with a header line or nothing in them. [MEASURED] (four zips, one with data)
- **File names and the first column of every row hold the account id.** Freeband doesn't keep, log or show either.
- Every entry is encrypted with the traditional zip encryption and has a data descriptor (flags `0x0009`), stored or deflated (method 0 or 8). Sizes and CRC are in the central directory. No zip64. [MEASURED]
- One password, which Xiaomi gives with the download, opens all of them.
- With flag bit 3 set, the last byte of the 12-byte encryption header is the high byte of the entry's DOS time, otherwise the high byte of its CRC. One wrong password in 256 passes that check, so the CRC decides. [ZIP] 6.1, flag bit 3 as Info-ZIP writes it

Size: 4.9 MB zipped; the largest file is 52 MB with 525,592 rows. [MEASURED]

## 2. The files

UTF-8 without a BOM, lines end in LF, first line is the header, fields with a comma or quote are quoted and quotes inside doubled. `Value` is a JSON object. Rows are newest first within a key. [MEASURED]

| File name ends in | Columns | Holds |
|---|---|---|
| `hlth_center_fitness_data.csv` | `Uid,Sid,Key,Time,Value,UpdateTime` | everything measured, by `Key` |
| `hlth_center_aggregated_fitness_data.csv` | `Uid,Sid,Tag,Key,Time,Value,UpdateTime` | one row per day, `Tag` and `Key` |
| `hlth_center_sport_record.csv` | `Uid,Sid,Key,Time,Category,Value,UpdateTime` | workout summaries |

`Uid` is the account, `Sid` the source of the row (a device). The other files (profile, devices, goals, GPS tracks) are not read. The table is recognised by its header, not its name: `Tag` is the daily one, `Category` the workouts.

## 3. Measured values (`fitness_data`)

`Time` is Unix seconds, UTC. For the minute keys it is the start of the minute and equals `time` in the JSON.

| Key | JSON | Rows | Notes |
|---|---|---|---|
| `steps` | `steps`, `distance` (m), `calories` (kcal), `time` | 46,142 | only minutes with steps |
| `calories` | `calories` (kcal), `time` | 256,829 | active calories, only minutes above 0. It covers the `steps` rows' calories: of 46,142 step minutes, those missing here have 0 |
| `heart_rate` | `bpm`, `type`, `time` | 207,200 | from some 100 to 700 minutes a day; `type` always 0 |
| `resting_heart_rate` | `bpm`, `date_time` | 608 | `date_time` is a day label, see below |
| `max_heart_rate`, `min_heart_rate` | `bpm`, `time`, `date_time`, `timezone` | 616 each | used for `timezone` |
| `sleep` | section 4 | 673 | `Time` is the wake time |
| `single_heart_rate` | `bpm`, `time` | 609 on 68 days | started by hand, to the second, several a minute; 600 are in minutes `heart_rate` has too |
| `single_spo2`, `spo2` | `spo2`, `time` | 10, 13 | `single_` is to the second. 9 of the 10 are also under `spo2`, with the start of the minute as their time |
| `single_stress`, `stress` | `stress`, `time` | 8, 9 | the same; all 8 are in both |
| `intensity` | `time` | 4,436 on 502 days | one row for a minute of medium intensity or more, see below |
| `valid_stand` | `start_time`, `end_time` | 6,982 on 612 days | one row for an hour stood in, always a whole local hour |
| `vitality` | `latest_accumulated_vitality`, `daily_low_intensity_vitality`, `daily_medium_intensity_vitality`, `daily_high_intensity_vitality`, `date_time` | 627 | one a day, also on days the band wasn't worn |
| `training_load` | `current_day_train_load`, `wtl_sum`, `current_train_load_level`, `date_time` | 183 | the first is missing on some |

All [MEASURED]. No key has two rows for one time. **No row means nothing was measured**, not zero.

**Blood oxygen and stress** are a few readings by hand here: all-day measuring was off on this band. How a copy with it on looks is [UNVERIFIED]; every row of `spo2` and `stress` would be read as a reading.

**Intensity.** Mi Fitness writes such a row for every minute whose activity level is 3 (medium), 4 or 5 in the band's minute file (`docs/MIFITNESS-2026-11-13.md` Q2). That is what Freeband counts as Moving (`MinuteSeries.movingMinutes`), so those minutes get level 3; the exact level isn't in the copy.

**Vitality and load** go to the fields the band's own daily summary has for them (`docs/ACTIVITY.md`, slots 24 to 27 and the training load). That they are the same numbers is [UNVERIFIED].

Not read, because Freeband has no place for them: `weight` (6 rows), `low_heart_rate` (9 alerts), `grade_prediction` (all 0), the breathing rate of a night, Mi Fitness's own sleep score, and GPS tracks (3). **There is no HRV in the copy.**

**Days.** `timezone` is the UTC offset in quarter hours (22 = +5:30). A minute belongs to the local day in the offset that was in use then: the newest `timezone` seen at or before it. [MEASURED] with one offset; a trip is [UNVERIFIED]. In day labels (`date_time`, and `Time` in the daily file) local midnight is written as if it were UTC, so `Time / 86400` is the local day number.

## 4. Sleep

`bedtime`, `wake_up_time` (Unix seconds), `timezone`, `duration`, `sleep_deep_duration`, `sleep_light_duration`, `sleep_rem_duration`, `sleep_awake_duration` (minutes), `awake_count`, `has_stage`, `has_rem`, `items` (`start_time`, `end_time`, `state`).

- `state`: 2 deep, 3 light, 4 REM, 5 awake. The items add up to the four durations on 578 of 578 staged sleeps, follow each other without gaps and span exactly bed time to wake time. [MEASURED]
- `duration` = deep + light + REM, without the time awake. For a sleep without stages it is the whole span. [MEASURED]
- **`has_stage` false** (95, all under 3 hours): no items and every duration 0. The stage minutes are missing, not 0.
- **`has_rem` false** (330 of 578 staged): REM is 0. It is so for whole blocks of months, so REM wasn't measured then. It is imported as missing.
- 24 sleeps are in the copy twice, with the same bed time and an earlier wake time: the band's unfinished copy. The later wake time is the night. With those dropped, the sleep of each day adds up to the daily report's `total_duration` on 577 of 577 days. [MEASURED]

## 5. Daily report (`aggregated_fitness_data`, `Tag` = `daily_report`)

| Key | JSON used |
|---|---|
| `steps` | `steps`, `distance`, `calories` |
| `calories` | `calories`: active calories, the number on the band's Calories screen |
| `heart_rate` | `avg_hr`, `max_hr`, `min_hr`, `avg_rhr` (resting) |
| `spo2`, `stress` | `avg_…`, `min_…`, `max_…` |

Against the minutes [MEASURED]:

- steps: the same on 602 of 616 days; on 11 the minutes add up to less, on 3 to more (at most 22% off)
- active calories: the same on 588 of 619 days
- blood oxygen and stress: lowest and highest are those of the readings on 11 of 11 and 9 of 9 days
- hours stood: the report's `count` equals the hours on 615 of 616 days
- resting heart rate: `avg_rhr` equals the `resting_heart_rate` row on 607 of 608 days

The day's total in Freeband is the report's; the minutes are what the copy has.

## 6. Workouts (`sport_record`)

`start_time`, `end_time` (Unix seconds), `timezone`, `duration` (s), `distance` and `corrected_distance` (m), `steps`, `calories` and `total_cal` (kcal), `avg_hrm`, `max_hrm`, `min_hrm`, `avg_pace`, `max_pace` (s/km, `max_pace` the fastest), `avg_speed`, `max_speed` (km/h), `avg_cadence`, `max_cadence`, `train_effect`, `anaerobic_train_effect`, `vo2_max`, `recover_time`, `train_load`, `vitality`.

- 0 means "not measured", as in the band's own summary files (`docs/ACTIVITY.md` 6.6). [MEASURED]: `min_hrm` is 0 on 18 of 29, `vo2_max` on 13.
- `corrected_distance` is the distance set by hand on a treadmill; 0 when it wasn't.
- One of 29 has an `end_time` before its start and a `duration` of hours: the end is then start + `duration`. [MEASURED]
- `recover_time` is taken as hours, as in the band's files. [UNVERIFIED]
- `did` is the device's id. It is not read.

| `Key` | `proto_type` | In Freeband |
|---|---|---|
| `outdoor_walking` | 22 | `outdoor_walking` |
| `indoor_running` | 3 | `treadmill` |
| `indoor_riding` | 7 | `indoor_cycling` |
| `spinning_bike` | 8 | `indoor_cycling` |
| `free_training` | 8 | `freestyle` |

[MEASURED]. `proto_type` is the sport number of the band's own files (`docs/ACTIVITY.md` 6.6); another key goes by it. 8 is the band's general type, so an unknown key with 8 keeps its own name.

## 7. How an import is stored

- **`ImportedDay`** is to an import what a raw file is to the band's records: one row per local day with that day's minutes, totals, sleeps and workouts. The rows the screens read (`MinuteDay`, `DaySummary`, `SleepRecord`, `Workout`) are made from it, so "Parse all files again" and a new parser version rebuild them.
- Imported rows are marked by their source id, which starts with `mifitness` (`ImportSource.isImported`). A minute day made from both lists it next to the band's file ids.
- **The band's own data wins.** A minute the band has a record for is the band's, whole. A reading the band has for the same second and kind is the band's. The band's daily summary replaces the imported one. An imported sleep or workout that overlaps one of the band's isn't used.
- The CSV and JSON export has the imported days too, marked `mifitness`, or `mixed` where the band has a part of the day (`docs/API.md`, "Telefondan dışa aktarma").
- Importing the same copy again changes nothing. Another copy adds to what is there.
- **A day that is incomplete in one import never takes from the other.** Steps, calories, highs, lows and hours stood only grow over a day, so the larger (for lows the smaller) stays. Average and resting pulse, load and vitality are those of the import with more minutes. Of one night read twice, the longer stays. The order of the imports doesn't matter. [MEASURED] in one account the folder on the phone and Xiaomi's copy have different steps for 27 of 364 shared days. The larger one is at least what the minutes of both add up to on 26 of them.
- "Remove band" and "Delete data on this phone" delete the import too; the app says so first.
- **Every imported day is scored**, oldest first, 15 days at a time with a pause between, since each day is compared with the ones before it. Days left without a score (the app was closed in the middle, or an earlier version only did the last 90 days) are found at launch and done then. HRV stays empty, so recovery comes from resting heart rate, sleep and the day before's strain, with medium confidence at most.
- The first three days have no recovery: there is nothing to compare them with yet.
- [MEASURED] 620 made-up days, not optimised, on a Mac (M4), 2026-12-24: scored in 3.3 s, never more than 0.2 s without a pause; looking for days without a score at launch 0.1 s. Not measured on an iPhone.

### On the screens

- Everything is under Settings › Data › "Import and backup". It asks one question a page: bring data in or save it, then where the data is ("Mi Fitness on this iPhone", "Another Freeband", "A copy from Xiaomi"). Each of those pages has short steps and one button.
- The page only decides which steps are shown. Any page reads any file Freeband knows: a backup (`docs/BACKUP.md`), Xiaomi's zip or the unlocked CSV files, or a zip of the folder (section 8). The password is asked for only when the file is locked, and the band only when there is more than one.
- A file can also be shared to Freeband from Files or Mail, which doesn't need the file browser; it is read when "Import" is pressed. iOS hands over a copy, and it is deleted once it has been read.
- The result gives the number of new days. When all of them are new it also gives the sleeps and workouts; otherwise how many days got more data and how many were looked at. On how many days the minutes add up to Xiaomi's own steps is in the log.
- "Imported days", on the first page, has how many there are and takes them out again.
- Today, a night and a workout say "Imported from Mi Fitness". A day the band recorded a part of says "Partly imported".
- Today, Sleep and Trends wait with "Updating your history…" while the days go in or all files are parsed again. [MEASURED] 620 made-up days, optimised build in the simulator on a Bitrise M2 Pro, 2026-12-24: with two years of Trends open the screens were drawn again after every step, the import took 16 s instead of 1.7 s and the app stopped 38 times, for up to 1.1 s. Waiting: 2.5 s, two pauses, the longest 0.33 s. Most of the cost of a redraw is fetching the daily summaries and sleeps again (about 0.1 s) and drawing the charts, not the calculations (under 0.02 s).

## 8. The folder on the iPhone

Mi Fitness shows its Documents folder in the Files app (On My iPhone › Mi Fitness; Freeband reads the band's key from it). Its health data is in there too, in a plain SQLite database, so newer days need no data copy from Xiaomi.

Source of the layout: the README of github.com/artyomxx/xiaomi-band-ios-export, facts only. Everything below was then [MEASURED] on one folder of 2026-12-24 (Smart Band 9, one account, Mi Fitness installed again shortly before).

- **`DataBase/<account id>/<region>/<account id>.db`**, 58 MB, UTF-8, in WAL mode: the newest rows are in the `-wal` file beside it. `<region>` was `cn` for this account. There is a second database named `notlogin` for use without an account; Freeband leaves it out. Of several accounts or regions, Freeband takes the database written last.
- **The path holds the account id.** Freeband doesn't keep, log or show it.
- One table per kind of value. Columns Freeband reads: `key`, `time`, `value` (the JSON object of the data copy), `deleted`. Also there: `sid`, `zone_offset` (seconds), `time_zero`, `zone_name`, `isUploaded`, `endTime`.

| Tables | Same as in the copy |
|---|---|
| `steps`, `calories`, `heart_rate`, `sleep`, `spo2`, `stress`, `intensity`, `valid_stand`, `vitality`, `training_load` | sections 3 and 4, with the same `key` names; `heart_rate` holds every key about the pulse |
| `steps_day`, `calories_day`, `heart_rate_day`, `spo2_day`, `stress_day` | section 5; `tag` is `daily_report` |
| `MIWDBSportTable` | section 6 |

- **Every row that is in both the database and the data copy is the same**, over 280,000 of them. The database had no row from before the copy's last day that the copy lacks.
- It goes back a year (from 2025-12-14), workouts further. The copy went back 21 months.
- **It has gaps.** 11 days of that year are missing, and about 16 have only a part of their minutes. The day's own total is then the sum of that part. Hence the rule for incomplete days in section 7.
- New since the copy, after monitoring was turned on: blood oxygen and stress about every 10 minutes under `spo2` and `stress`, without a `single_` row. They are stored like readings, and give the day's average, low and high. No HRV in any table.

How Freeband reads it:

- The user picks the folder once. Freeband keeps a bookmark of it (iOS's lasting permission), and looks at the database's size and date each time the app comes to the front, at most every 15 minutes. When it changed, the last 30 days are read again; the first time and by hand, everything.
- The database and its `-wal` are copied to a temporary folder first and only the copy is opened. Mi Fitness may be writing: when size or date changed during the copying, it is copied again. The copy is deleted at once.
- Nothing is ever written to Mi Fitness's folder.
- Or the user zips the `DataBase` folder in the Files app and picks the zip like Xiaomi's copy. It is read once; of several accounts the one with the largest database counts.
- **In a re-signed copy the file browser's Open button does nothing for a folder.** [MEASURED] iPhone, app signed again with Feather, 2026-12-24; picking a file as a copy works there. The app's bundle id is not the one it was signed with there [MEASURED], and LiveContainer has a switch for the same symptom that gives the file browser the id from the `application-identifier` entitlement instead (`TweakLoader/DocumentPicker.m`, `hook_setHostIdentifier:`; issue 267 there) [CODE]. Tried in a test build: the browser took the signed id and Open still did nothing [MEASURED]. The README of github.com/VoidyWay/FilePickerFixer has the likely reason: the browser hands over a bookmark made for the bundle id, and the file provider service, which is not in the app, looks it up for the signed id. For a file the app can ask for a copy instead; iOS makes no copies of folders. So code in the app can't mend it, but signing can: the bundle id has to be the certificate's app id, or the profile a wildcard one (that README; a comment in github.com/claration/Feather issue 610 says the same). [MEASURED] iPhone, 2026-12-24: signed in Feather with the certificate's own app id (a fixed one) as the identifier, Open takes the folder. A wildcard profile is [UNVERIFIED] for Freeband. A copy signed with another identifier than before installs as another, empty app. Where the ids don't match, the zip is the way.
- **"Mi Fitness on this iPhone" shows the way that works in the copy it runs in.** Copies from the App Store and TestFlight, and copies signed with their own id, offer the folder and don't mention the zip. A copy signed with another app's id has the steps to make `DataBase.zip` and "Choose file", and not the folder. It knows from the provisioning profile inside the app (`embedded.mobileprovision`, a property list with `application-identifier` in it), which App Store and TestFlight copies don't have (`SignedCopy.swift`). A profile that is missing or can't be read counts as fine. Both kinds of copy read both files.
- "Remove imported days" and "Delete data on this phone" also forget the folder, or the days would come back. "Stop reading Mi Fitness" forgets the folder and keeps the days.

To check on a device:

- [UNVERIFIED] That the bookmark still opens the folder after the iPhone was restarted, and after Mi Fitness updated.
- [UNVERIFIED] That Open works for the folder in a copy from TestFlight.
- How soon Mi Fitness writes a synced night into the database.

## 9. Tried on a device

[MEASURED] iPhone with a Smart Band 9 (`M2345B1`, firmware 3.1.35), a re-signed test build, 2026-12-24, with a real copy of 619 days:

- A wrong password is refused, the right one imports. The same copy again gives nothing new.
- The days read back out of the app are the same as this repo's Python reading of the copy: 3,577,201 values (minutes, totals, sleeps, readings), none different; workouts were compared by number only.
- Every day has a strain score; 571 have a sleep score and 570 a recovery score, of 577 days with a sleep.
- The file picker opens in the re-signed copy, and the zip can be shared from Files.
- The band had no records for the imported days then, so "the band's own data wins" is checked by the tests only. On 2026-12-25 the same iPhone had 625 days, 2 of them with both imported and band data; what those two show was not compared with the band.

The `DataBase` folder as a zip, same iPhone and day, into a store that already had the copy: 369 days, 370 sleeps and 29 workouts from 290,882 rows, none unreadable, steps equal to Mi Fitness's own on 360 of 360 days. Read in 1.0 s, stored in 1.2 s. 9 days were new or changed, as this repo's Python reading of the same database says: 5 after the copy's last day and 4 that the folder knew more of.

The folder itself, same iPhone, 2026-12-24 and 25, in a copy signed with the certificate's own app id. Seen on the screen, no log was read:

- Open took the Mi Fitness folder, and 369 days came in, as many as from the zip.
- "Last read" moved by itself once, without "Look for new days". The steps were to swipe the app away, open Mi Fitness, wait more than 15 minutes and open Freeband again, so the bookmark most likely also works after the app was closed.
- After a newer build was installed over that copy (same identifier), "Mi Fitness on this iPhone" still said "Connected" without choosing the folder again, and "Look for new days" worked. So the bookmark outlives an update of Freeband (2026-12-25).

Still to check:

- Memory of a full import on an iPhone.
- A copy from another band, another region, and one with a trip across time zones in it.
