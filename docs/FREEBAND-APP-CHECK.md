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
