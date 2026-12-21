# Freeband Live · two-value experiment

[MEASURED] On 2026-12-21 the owner restarted a global Smart Band 10 Pro (M2552B1, 3.201.026). Freeband Tap remained a working watch face. The separate menu application was gone. This motivates a separate Lua face for the live test.

## Contract before implementation

[CODE] See docs/FREEBAND-TAP.md for the face transfer. Keep the original installed face. Live will use a new package, a separate ID (167287613) and its own digest. No native loader is needed.

[CODE] The existing BLE V2 session carries a current-conditions update. Field numbers and units come from docs/CAPABILITIES.md §6 and Gadgetbridge's GBProtobufGenerator/src/main/proto/xiaomi/wear_weather.proto:6-47 and app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/XiaomiWeatherService.java:69,260-285,304-328. Use Command 10/0, weather field 12, current field 1. The metadata at field 1 contains an ISO timestamp with offset, an empty city string, a location name, a location key and current-location flag. Weather code is field 2. Fields 3-7 are temperature, humidity, wind, UV and AQI. Encode each as unit string 1 and signed zigzag value 2. Send empty warnings in field 8. The unit and value fields are required. No city list, setting changes, warnings or forecast messages. The entire BLE command remains on the authenticated connection.

[CODE] The data manager lists weatherCurrentTemperature and weatherCurrentHumidity in m0tral/MiWatchLuaWatchfaces, MiBand8Pro/dataman_dataSrc_list.txt:87-90. See also https://docs.b4qaq.cn/docs/vela/LUA/capabilities/dataman/ for the subscription API and fixed-point encoding. This is evidence for a candidate data source, not proof that it updates on 10 Pro.

[UNVERIFIED] This is a foreground, user-initiated experiment. Label the current conditions as Freeband Test. The two sample tuples are 17 °C / 43% and 32 °C / 68%. They overwrite current weather until a real sync. Never send automatically, change cities, or claim the face displayed a value from an ACK. Verify both values on the wrist without changing or reinstalling the face. If only the system Weather app changes, distinguish that from a Lua update after wake or a live callback. No screenshots, location, health records, or keys are required.

## Device check and location selection

[MEASURED] On Freeband 0.5.3 (123) the owner installed and opened Freeband Live. The clock showed the time. Neither test value appeared. After pressing 32 again the phone showed "Sent from iPhone" and the band's own Weather application did not show 32 °C. No 10/0 reply was visible. This leaves the weather write unverified and cannot yet establish whether the Lua weather callbacks work.

[CODE] Gadgetbridge's XiaomiWeatherService.java:69-78,178-198,289-298,420-495,584-605 and wear_weather.proto:6-20,45-48,86-94 describe 10/5 (get), 10/7 (add) and 10/0 (current). The reference prepares a location before sending current conditions. The response to 10/5 has field 12 → 4 → repeated 1, each with UTF-8 key 1 and name 2. Read the first entry preserving order. Reuse the key and name in memory for this session only. Do not log the location, request GPS, reorder or delete entries. The absence of a location list on an error, timeout or malformed reply does not establish that the list is empty.

[UNVERIFIED] Check the list before 10/0 and report the preparation stage separately from the send and reply. Verify in the system Weather app and on the face. A 10/0 response may never be sent by some bands. Even a positive response cannot prove the screen changed.

## Verified device result · 2026-12-21

[MEASURED] Freeband 0.5.3 (124), commit 30945af, running on the owner's iPhone with a global Xiaomi Smart Band 10 Pro M2552B1 on 3.201.026. The same Freeband Live face installed using build 123 remained on the band. On the first tap the phone showed the packet receipt and the owner saw the reading on the face. With the face still visible, the second tap changed both values immediately from 17 °C and 43% to 32 °C and 68%. No change of face or wake cycle was required. The observation is from the owner, no timing was instrumented.

[CODE] Build 124 first asks for the saved weather list (10/5) and uses the first key and name in the current conditions command (10/0). No new city, list change, location permission or forecast write. An empty, unsupported or missing list stops the operation. The transport ACK is reported separately from a 10/0 application reply. The owner confirmed the visible result independently. This test leaves synthetic weather in place until a real weather update.

[UNVERIFIED] We have not tested arbitrary text, phone messages to the menu app, persistence of the Live face after a reboot, display updates while asleep, continuous background operation, or other models. The restart test was on the Tap face and its optional native menu app.

To repeat the packet tests from ios/tests/live, run `swiftc ../../Freeband/Band/MiProtocol.swift ../../Freeband/Band/TapTransfer.swift ../../Freeband/Band/LiveSample.swift main.swift -o /tmp/freeband-live-test && /tmp/freeband-live-test | python3 check.py`. For the physical test open Band → Freeband Live, install the face once or choose the already installed option. Keep the face awake, send 17, then 32. Check both readings on the band.
