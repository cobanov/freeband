# Freeband Live · two-value experiment

[MEASURED] On 2026-12-21 the owner restarted a global Smart Band 10 Pro (M2552B1, 3.201.026). Freeband Tap remained a working watch face. The separate menu application was gone. This motivates a separate Lua face for the live test.

## Contract before implementation

[CODE] See docs/FREEBAND-TAP.md for the face transfer. Keep the original installed face. Live will use a new package, a separate ID (167287613) and its own digest. No native loader is needed.

[CODE] The existing BLE V2 session carries a current-conditions update. Field numbers and units come from docs/CAPABILITIES.md §6 and Gadgetbridge's GBProtobufGenerator/src/main/proto/xiaomi/wear_weather.proto:6-47 and app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/XiaomiWeatherService.java:69,260-285,304-328. Use Command 10/0, weather field 12, current field 1. The metadata at field 1 contains an ISO timestamp with offset, an empty city string, a location name, a location key and current-location flag. Weather code is field 2. Fields 3-7 are temperature, humidity, wind, UV and AQI. Encode each as unit string 1 and signed zigzag value 2. Send empty warnings in field 8. The unit and value fields are required. No city list, setting changes, warnings or forecast messages. The entire BLE command remains on the authenticated connection.

[CODE] The data manager lists weatherCurrentTemperature and weatherCurrentHumidity in m0tral/MiWatchLuaWatchfaces, MiBand8Pro/dataman_dataSrc_list.txt:87-90. See also https://docs.b4qaq.cn/docs/vela/LUA/capabilities/dataman/ for the subscription API and fixed-point encoding. This is evidence for a candidate data source, not proof that it updates on 10 Pro.

[UNVERIFIED] This is a foreground, user-initiated experiment. Label the current conditions as Freeband Test. The two sample tuples are 17 °C / 43% and 32 °C / 68%. They overwrite current weather until a real sync. Never send automatically, change cities, or claim the face displayed a value from an ACK. Verify both values on the wrist without changing or reinstalling the face. If only the system Weather app changes, distinguish that from a Lua update after wake or a live callback. No screenshots, location, health records, or keys are required.
