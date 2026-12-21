# Freeband Scores · user-initiated snapshots

[CODE] The Band 10 Pro 3.201.026 already accepts a Lua face via Freeband. Reuse the 4/0, 4/4, 22/0, data and 4/5 flow in [FREEBAND-TAP.md](FREEBAND-TAP.md). Use a third ID, 167287614, named Freeband Scores. No weather commands, notifications, changes to health records, automatic installs, deletions, or changes to other faces. Do not read the Live test values.

[CODE] UI/Today/TodayView.swift displays HealthHistory.score(.recovery, day) and .score(.sleep, day). UI/Common/HealthHistory.swift reads the selected band's DailyScore.recoveryScore and .sleepScore for the local DayKey. Use these integer fields exactly. Use the device's local date at the time of the tap. Leave an absent field as dashes. Refuse an empty pair, values outside 0...100, demo data and records from another day or device.

[CODE] The bundled template must have the expected ID, byte length, SHA-256 and one fixed ASCII token FBS1:---:---:00000000 in plain Lua. In memory only, substitute two three-character decimal fields or dashes and a DDMMHHmm timestamp. Keep all lengths and offsets unchanged. Then compute the standard Xiaomi file identifier and envelope using the final bytes. No arbitrary file selection or Lua input, no location permission, no scores or personalized binaries in logs, archives or the source tree. The template and examples contain no personal readings.

[CODE] The upstream [installation guide](https://github.com/hassan-xsf/band-face-pack/blob/main/INSTALL.md) and [build script](https://github.com/hassan-xsf/band-face-pack/blob/main/build_face.ps1) describe reusing an ID for replacement. Allow replacement only for Scores, only when both ID and title match. Never delete a face to make room. Live and Tap keep their existing skip-on-match behavior.

[UNVERIFIED] Verify on wrist that the numbers match Today, the clock advances and the timestamp shows the last manual send. Repeat once with a later timestamp to verify replacement on this firmware. A transfer ACK alone is insufficient.

## Repeat send · version handling

[MEASURED] Build 126 installed successfully. The owner confirmed both scores matched the iPhone and the clock was visible. A repeat send to the installed Scores face stopped at 4/4 with status 5. The template had version 0 and the old prepare request reused it.

[CODE] [wear_common.proto:17-24](https://github.com/AstralSightStudios/AstroBox-NG-Module-Pb/blob/03a9201/protos/xiaomi/wear_common.proto#L17-L24) names status 5 DOWNGRADE. In wear_watch_face.proto:83-88,122-125 the installed version is field 5 and the new prepare version is field 3. AstroBox-NG-Module-Core 4bb246d, components/install.rs:610-625 and resutils.rs:178-203 describe strictly increasing version codes and a little-endian UInt32 at file bytes 4..<8. The original synthetic repeat tests checked only a nominal success response. They failed to simulate the version rule.

[CODE] Pick a revision above the listed Scores version and a local high-water mark, even when the list omits field 5. Store only this counter. Match the file header and prepare request exactly, then use the final file for the mass identifier and envelope. Fail on overflow. Keep the original template pin and collision checks. Other faces retain their bundled version.

[MEASURED] On 2026-12-21 the owner tested Freeband 0.5.3 (127), commit 6cf9619, on the original 3.201.026 device with the Scores face from build 126 still installed. One transfer reported a dropped connection even with the devices side by side. The owner tapped Send again and confirmed the face updated. This verifies an in-place refresh after a retry. The stage and cause of the disconnect remain unknown. Do not infer low signal strength from the generic disconnect text.

The build 127 harness independently checks the header and request versions, including a missing and a stale installed revision and the UInt32 upper bound. Run from ios/tests/scores with `swiftc ../../Freeband/Band/MiProtocol.swift ../../Freeband/Band/TapTransfer.swift main.swift -o /tmp/fb-score-test && /tmp/fb-score-test | python3 check.py`. Other device models, automatic updates and restart persistence of Scores were not tested.
