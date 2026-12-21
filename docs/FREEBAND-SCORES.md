# Freeband Scores · user-initiated snapshots

[CODE] The Band 10 Pro 3.201.026 already accepts a Lua face via Freeband. Reuse the 4/0, 4/4, 22/0, data and 4/5 flow in [FREEBAND-TAP.md](FREEBAND-TAP.md). Use a third ID, 167287614, named Freeband Scores. No weather commands, notifications, changes to health records, automatic installs, deletions, or changes to other faces. Do not read the Live test values.

[CODE] UI/Today/TodayView.swift displays HealthHistory.score(.recovery, day) and .score(.sleep, day). UI/Common/HealthHistory.swift reads the selected band's DailyScore.recoveryScore and .sleepScore for the local DayKey. Use these integer fields exactly. Use the device's local date at the time of the tap. Leave an absent field as dashes. Refuse an empty pair, values outside 0...100, demo data and records from another day or device.

[CODE] The bundled template must have the expected ID, byte length, SHA-256 and one fixed ASCII token FBS1:---:---:00000000 in plain Lua. In memory only, substitute two three-character decimal fields or dashes and a DDMMHHmm timestamp. Keep all lengths and offsets unchanged. Then compute the standard Xiaomi file identifier and envelope using the final bytes. No arbitrary file selection or Lua input, no location permission, no scores or personalized binaries in logs, archives or the source tree. The template and examples contain no personal readings.

[CODE] The upstream [installation guide](https://github.com/hassan-xsf/band-face-pack/blob/main/INSTALL.md) and [build script](https://github.com/hassan-xsf/band-face-pack/blob/main/build_face.ps1) describe reusing an ID for replacement. Allow replacement only for Scores, only when both ID and title match. Never delete a face to make room. Live and Tap keep their existing skip-on-match behavior.

[UNVERIFIED] Verify on wrist that the numbers match Today, the clock advances and the timestamp shows the last manual send. Repeat once with a later timestamp to verify replacement on this firmware. A transfer ACK alone is insufficient.
