# Moving everything to another Freeband

Settings › Data › "Import and backup" writes one file with everything Freeband keeps ("Save my data" › "Full backup"), and reads such a file back ("Bring data in"): on a new iPhone, in another copy of the app, or after deleting data. This is the app's own format, so everything here is `[CODE]` (`FreebandBackup.swift`, `BackupStore.swift`).

## 1. What is in it

| In the file | Why |
|---|---|
| Bands: id, name, address, firmware, last sync | The records hang on them |
| The band's raw files, as received | Minutes, daily summaries, sleep, HRV and workouts are made from them |
| Imported Mi Fitness days | The same for imported history (`docs/MIFITNESS-EXPORT.md` section 7) |
| Readings started on the band | The band keeps one file for them and overwrites it, so they can't be made again |
| Live and battery readings | Nothing else has them |
| Daily scores | They are there at once, and stay should computing them again be cut short |
| The profile: birth year, sex, height, weight, sleep need | Scores depend on it |

Not in it: **the band's key** (whoever has it can connect to the band, and this file isn't locked), webhooks and their secrets, and the app's settings. Rows that are made from the above are left out and made again.

The file isn't encrypted. It holds health data and the band's Bluetooth address.

## 2. The file

A zip named `freeband-backup-<date>.zip` (the day it was made, in the phone's time zone) with one deflated entry, `freeband.jsonl`: UTF-8, one JSON object a line, `\n` after each. Each object has one key that says what it is.

| Key | Value |
|---|---|
| `backup` | First line. `format` = `freeband-backup`, `version` = 1, `app`, `createdAt` |
| `profile` | `age`, `sex` (`male`, `female`, `unknown`), `heightCm`, `weightKg`, `maxHROverride`, `sleepNeedMinutes` |
| `band` | `id`, `name`, `model`, `mac`, `addedAt`, `lastSyncAt`, `lastBattery`, `firmware`, `hardwareModel` |
| `file` | `band`, `id` (the 7-byte file id, hex), `fetchedAt`, `data` |
| `day` | An imported day: `band`, `day` (`yyyy-MM-dd`), `tzOffsetMinutes`, `steps`, `distance`, `kcal`, `heartRate`, `records` |
| `readings` | List of `band`, `sourceFileID`, `ts`, `day`, `kind`, `value`, `celsius` |
| `samples` | List of `band`, `kind`, `ts`, `steps`, `calories`, `heartRate`, `standingHours`, `level` |
| `scores` | List of `band`, `day` and the columns of `DailyScore` |
| `end` | Last line: how many lines came before it |

- Dates are seconds since 2001-01-01 00:00 UTC, with fractions, as `JSONEncoder` writes them. They come back exactly.
- `data`, the minute arrays (`Packed`: 1440 values, 0xFF or 0xFFFF for none; empty when there are none) and a score's `contributors` are base64.
- `records` is `ImportedRecords` as the store has it: `summary`, `sleeps`, `workouts`, `readings`, `moving`.
- A key without a value is left out.
- A reader skips keys it doesn't know, so new kinds of rows don't need a new `version`. A higher `version` means an old app would misread the file: it says so and stores nothing.

## 3. Reading it back

Nothing is stored unless the whole file could be read: the zip's CRC, the first line and `end` must be right.

- **Bands.** A band in the file is the one here with the same id, or with the same last four digits of the address: the rule Freeband has for telling bands apart everywhere (`AppModel.add`). The name decides when an address is missing. Any other band is added, without a key.
- **It adds, it doesn't replace.** Raw files the phone doesn't have are added. Where both have a file (today's grows), the one fetched later stays. An imported day that both have keeps the phone's minutes and gets the file's where the phone has none; its totals and nights are put together as those of two imports (`docs/MIFITNESS-EXPORT.md` section 7): the larger total, the longer of one night. Readings, samples and scores that are already there stay.
- The profile is taken only when none is set on the phone.
- Then the new files are parsed, the imported days applied and every day scored.
- Reading the same file again changes nothing.

On the screens (Settings › Data › "Import and backup"):

- "Save my data" has the full backup, and every stored day as CSV or JSON for other programs (`docs/API.md`, "Telefondan dışa aktarma"; Freeband does not read those back). The finished backup goes straight to the share sheet; the date under "Last backup" changes only when it was really sent or saved somewhere.
- "Bring data in" › "Another Freeband" reads a backup. So does every other import page: Freeband looks at the file, not at the way the user came (`docs/MIFITNESS-EXPORT.md` section 7).
- On a new iPhone the first screen has "Bring my data over" with the same page, because the settings open only after setup; the band's key is asked for afterwards or can wait.
- A backup shared to Freeband from Files, Mail or AirDrop opens that page too, and is read when "Import" is pressed.

## 4. Tried on a device

[MEASURED] iPhone, 2026-12-24, 619 imported days, 13 files from the band and 620 scores: the file is 1,552 KB and was written in 0.6 s. Reading it back into the same app took 0.5 s and changed nothing.

The same iPhone, 2026-12-24 or 25: a backup from one copy of Freeband was read into another copy that was new and empty. The app said "Imported, all there"; no counts were noted and no log was read.

The pages of section 3, same iPhone, 2026-12-25, seen on the screen, no log was read: a full backup was made and saved to Files, "Last backup" then said today, and reading that file back worked.

Still to check:

- Bringing a history to another iPhone: AirDrop, then opening the file from there.
