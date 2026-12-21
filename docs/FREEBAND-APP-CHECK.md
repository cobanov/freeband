# App support on the global Smart Band 10 Pro

[MEASURED] Freeband Tap ran in the application menu on M2552B1, firmware 3.201.026. Following a normal restart the owner still had the Tap face and did not see the menu app. This alone does not tell us what the installed packages service exposes.

[CODE] [Xiaomi's global FAQ](https://www.mi.com/global/support/faq/details/KA-703579/) describes bringing back removed apps through Settings → Manage apps and separately states there is no supported third-party installation. The [native demo](https://github.com/m0tral/MiWatchNativeApps#current-limitations) describes the lifetime of a manually loaded module. A different route would be a Vela Quick App. Check for that service separately from the menu.

[CODE] Field references from AstroBox-NG-Module-Pb 03a9201, protos/xiaomi/. See also docs/CAPABILITIES.md sections 10.5 and 13.3, docs/FREEBAND-TAP.md, and MiProtocol.swift. Use the existing paired, authenticated BLE V2 connection and only these GETs after login.

| Request | Reply |
| --- | --- |
| 2/2 | Check the model and firmware using MiAuth.deviceInfo. |
| 4/0 | wear_watch_face.proto, field 6.1, repeated 1, ID 1 and name 2. Check only for our Tap installer. |
| 2/29 | wear_system.proto:72-73,143,399-411, field 4.10, repeated 1, id 1, name 2, hidden 3. Count items and check for Freeband Tap by name. |
| 2/1 | MiAuth.batteryLevel at 4.2.1.1. Validate the response without saving a reading. |
| 20/0 | wear.proto:49,73 and wear_thirdparty_app.proto:9-55. Field 22.1, repeated 1, package name 1, fingerprint 2, version 3, removable 4, display name 5. Only count well-formed entries. |

[UNVERIFIED] If no 20/0 response arrives within eight seconds, repeat once with a battery control in between. Require a final battery reply. A transport ACK is different from a service reply. A missing envelope, explicit error, valid empty list and no response are separate outcomes. Even a well-formed reply cannot prove that installing or launching an RPK will work.

This diagnostic launch must avoid the normal sync, clock update, app or face installation, menu edits, weather messages and sleep writeback. Use a dedicated developer launch flag. Save only a short status report with counts and booleans in the app cache. Keep package names, credentials, device identifiers and health data out of the report.

## First measurement and a separate install preflight

[MEASURED] On 2026-12-21, build 129 matched the owner's M2552B1 with 3.201.026. 4/0 returned 16 faces including Freeband Tap. 2/29 returned 27 menu items without the exact title Freeband Tap. All three 2/1 controls succeeded. Both 20/0 packets were acknowledged by the transport. Neither returned a service reply within its eight-second window. No Quick App list was obtained. This was not an empty list.

[CODE] A 20/0 timeout cannot rule out a 20/1 response. The separate developer flag -prepare-freeband-mini requests an install readiness result for our real Vela development package. Neither the regular app nor -check-band-apps can send this request. See wear_thirdparty_app.proto:9-66 and AstroBox-NG-Module-Core 4bb246d components/install.rs:640-660. The payload is command type 20, subtype 1, field 22.2 with package name 1, version code 2 and file length 3 from the local manifest and RPK. Only a 20/1 reply with 22.3.1 equal to zero indicates readiness. The readiness request can open a temporary install session. No binary, mass transfer, launch or delete command is sent in this preflight. Do not retry it automatically. Bracket with 2/1 and wait twelve seconds for the service.

The independent Freeband Mini counter uses the [Xiaomi Vela toolkit](https://iot.mi.com/vela/quickapp/en/tools/toolkit/start.html) 2.0.5 and the [storage API](https://iot.mi.com/vela/quickapp/en/features/data/storage.html) in the app's own scope. Package dev.cobanov.freebandmini, version 1, 12649 bytes. The RPK is a development build. No assumption of installation or persistence.

[MEASURED] On build 130, the separate preflight confirmed the same model, firmware, faces and menu counts. The 20/1 packet was acknowledged once by the transport but the service returned no readiness result in twelve seconds. Both 2/1 controls succeeded. The first developer launch produced no fresh report and is excluded. The fresh timestamp and prepare mode identified the completed run. No RPK file was sent. Launched Freeband normally afterwards.

This determines what this paired iPhone and firmware answered over BLE V2. It cannot prove whether a runtime exists in the firmware or whether a different transport or version behaves identically. The surviving Tap face and the lifetime of a registered native menu app are separate. The bundled Tap face still matches the earlier tested binary including all 23 resources. Re-adding the menu app from that surviving face after reboot has not been checked on the wrist.

Run from ios/tests/appcheck with `swiftc ../../Freeband/Band/MiProtocol.swift ../../Freeband/Band/TapTransfer.swift ../../Freeband/Band/AppSupportCheck.swift main.swift -o /tmp/freeband-app-check && /tmp/freeband-app-check | python3 check.py`.

## Tap before and after a restart

[CODE] Existing checks matched the display title only. Freeband Tap's own descriptor (work/FreebandTap/mb10pro/freeband.c:15-27) also has the name dev.cobanov.freeband.tap and numeric identifier 206. The 2/29 reply in wear_system.proto:399-411 has string id 1 and name 2, hidden 3 and an optional 4. AstroBox calls field 4 persist, while Gadgetbridge associates it with a non-removable item. Neither proves executable persistence. Do not write this field. A numeric ID alone is only a candidate.

[UNVERIFIED] Compare a baseline with an observation after manually re-adding Tap from its surviving face, one after the user moves its icon in the band's regular menu editor, and another after restart. A reordered shortcut alone does not count as success. Require an independent launch from a normal watch face and a working button. If Tap never appears in 2/29 even when running, this list cannot be used to prove absence. Record no other app names. With -check-tap-menu only GET identity, faces, ordered menu and one battery control are allowed, even if the preparation flag is present. Do not change firmware, write menu entries or initiate an app transfer.

[MEASURED] Build 132. With Scores active the menu contained 27 items with no Tap match. Choosing the Tap face alone still gave 27. The installed Tap face let the owner add the native menu item again without a file transfer. The package appeared at 28/28 and then 1/28 after the owner moved its icon in the band editor. It was visible with flag 4 false each time. Only one of the original 27 entries had this flag. The owner reported the app opening after a restart with the Tap face active. A later read showed the same position. There was no continuous connection observation between those reads.

[UNVERIFIED] Repeat with the Scores face active. The developer-only -observe-tap-restart launch performs the same four reads and waits up to three minutes for a disconnect. No reboot command is issued. Record link loss separately and then take a new -check-tap-menu measurement. A disconnect alone cannot prove a reboot. Confirm with the owner as well as a fresh connection. The post-restart test passes only if an existing menu entry opens while the other face is active, without re-adding the app.

## Controlled restart results · 2026-12-21

[MEASURED] Freeband 0.5.3 (133) on the paired iPhone. In both trials the owner used System → Restart, the phone observed disconnection and the owner saw the shortcut disappear. Each subsequent read established a new connection, verified M2552B1 / 3.201.026, read the face list and menu and validated a battery reply. All reads had 16 installed faces including Tap. The menu item before each restart matched the app package name at position 1 of 28, visible, field 4 false.

| Active face | Before | Disconnect | First read after reboot | Second read |
| --- | --- | --- | --- | --- |
| Scores | 16:11:47 | 16:12:11 | 16:12:24, 27 items without Tap | 16:12:47, same |
| Tap | 16:15:31 | 16:15:54 | 16:16:09, 27 items without Tap | 16:16:51, same |

[MEASURED] Between the trials, merely selecting the retained Tap face still gave 27 items at 16:13:42. Its manual add action restored the native entry at position 28 at 16:13:54 without sending a file. Switching faces after adding it did not remove it. The earlier unmonitored positive report did not reproduce. Menu ordering and retaining the installer as the active face are insufficient for automatic persistence. No menu writes or firmware changes were made by Freeband. Normal Freeband was relaunched.
