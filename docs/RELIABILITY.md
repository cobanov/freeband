# Notification and sync review

[CODE] At b74a95d, BandLink.swift:339–349 interrupted every held session. Lines 477–515 deferred even a known reconnect to an in-process timer. Lines 1532–1535 only logged restored peripherals. AppModel.swift:130–147 reset the buffers before BandLink could reject a busy start. Intents.swift:36–37 reported a send either way. AppModel+Background.swift:76–89 recorded a morning summary before the notification center accepted it.

Three separate paths need separate checks.

* [CODE] iOS can share system alerts directly over [ANCS](https://developer.apple.com/library/archive/documentation/CoreBluetooth/Reference/AppleNotificationCenterServiceSpecification/Introduction/Introduction.html). [Xiaomi's 10 Pro FAQ, notification Q9](https://www.mi.com/global/support/faq/details/KA-703579/) lists Bluetooth sharing, source application alerts and band Do Not Disturb. A positive CBPeripheral.ancsAuthorized describes permission alone. [UNVERIFIED] Whether this band subscribes, filters an app or vibrates for a specific event cannot be inferred from the permission.
* [CODE] Explicit Freeband messages use the existing command from CAPABILITIES.md §3. A session completing does not certify that a person saw a banner. Do not forward other apps' private content or blindly resend an ambiguous send.
* [CODE] The morning summary uses the [local notification center](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/add(_:withcompletionhandler:)). Only mark the day on successful return. An authorization or scheduling failure can retry after another eligible sync. Acceptance cannot guarantee presentation under Focus.

[CODE] Apple documents [outstanding connection requests and restoration](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html). Reuse only a verified same-band V2 channel for sync or commands, retain its transport sequence, and revoke old timeouts when changing ownership. Hand a lost known connection back to Core Bluetooth immediately, preserving backoff for login and channel failures. No new protocol or permission is needed. iOS controls wake times. Force-quit is outside this guarantee.

Test with the reliability harness, build for Simulator, then check that a normal sync returns to connected when Stay connected was already enabled. Verify a real source notification on a locked iPhone separately from the manual band test.

[CODE] BandLink.swift at b74a95d:1289–1304 assigns the outgoing V2 frame sequence before incrementing it. Lines 1334–1340 match that sequence on a received transport ACK (the Live sample). Use the same existing framing for a manual notification, display confirmation only on its matching ACK and leave V1 explicitly unconfirmed. Keep the bounded protocol retransmission behavior on NACK. No automatic application-level retries. [UNVERIFIED] Receipt does not prove vibration.

[CODE] Read the selected band's share authorization only when Core Bluetooth reports it connected. Check by stored peripheral ID. A missing connection is unknown. A false value is unconfirmed, since this app does not require ANCS at connect time. Show the iOS permission for Freeband alerts separately. The optional developer launch flag -connection-review samples only the state labels in Library/Caches within the application container. No health samples, device identifiers, contacts, message content, keys or other apps' details are captured. Normal launches never write this snapshot.

## Pulse and energy

[CODE] b74a95d Analytics/Series.swift:273–281 already defines Freeband's valid ranges. BandLink.swift:705–731, 1048–1061, LiveSheet.swift:36–43 and Payload.swift:196 used different criteria or waited up to the 120 s file deadline when a live frame never arrived. Band/MiProtocol.swift:379–381 and 408–415 pass unsigned values to Data/Models.swift:200–202. Reject a battery percentage over 100, ignore unusable pulses consistently and preserve the other live counters. The raw activity file parser and health scoring are unchanged.

[CODE] Limit the ordinary sync's existing 8/45 stream with the existing 8/46 stop. Stop after a valid reading or 12 s, then let files finish independently. Once the file phase is done, allow up to 8 s for a missing pulse even when no packet arrived. Intentional Live mode keeps its own two-minute limit. This is app-level energy work in line with Apple's [timer guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/MinimizeTimerUse.html). [UNVERIFIED] No change in physical battery life or sensor accuracy is claimed.

## Reading trends

[CODE] TrendChart.swift at b74a95d:190–225 gave each weekly point the same weight for the quarter, even for a partial week. The header and accessibility summary now average the individual recorded days. One week of seven 10s and one day at 90 average to 20. The displayed points remain weekly means and are labeled. Trend cards request two full windows for prior-period comparisons. Review series include gaps for absent days and exclude today's unfinished step and strain totals exactly as the review mean does. A measured zero counts. The overview uses visible coverage counts alongside color and shape, in keeping with [Apple’s chart guidance](https://developer.apple.com/design/human-interface-guidelines/charts).

[CODE] Run the new session and receipt checks from ios with the command below. The other harnesses are listed in AGENTS.md.

```sh
swiftc Freeband/App/SessionPolicy.swift tests/reliability/main.swift -o /tmp/freeband-session && /tmp/freeband-session
```

## System sharing follow-up

[MEASURED] On a Smart Band 10 Pro, model M2552B1, firmware 3.201.026, on 2026-12-21 the build 138 review sampled a connected Freeband hold three times. The passive Core Bluetooth query did not confirm notification sharing. [UNVERIFIED] This does not establish the cause of a particular missed message.

[CODE] [Apple WWDC19, What's New in Core Bluetooth](https://developer.apple.com/videos/play/wwdc2019/901/) describes the flow after pairing. A foreground user action can connect with CBConnectPeripheralOptionRequiresANCS and observe didUpdateANCSAuthorizationFor and ancsAuthorized. Only offer the action when a previously authenticated device matches the one connected by iOS. A temporary central asks about that exact peripheral, does not scan or authenticate, never writes data, and releases its own request. Keep the Settings route for a previously answered prompt. Normal sync must never ask for this permission. A separate developer test can send a single fixed Freeband test message to the owner's already authenticated band and record only the transport result.

[MEASURED] On 2026-12-21 build 139 ran on an iPhone with a Xiaomi Smart Band 10 Pro (M2552B1, 3.201.026). The authenticated held session was connected before and after the single developer test message. The matching V2 packet acknowledgment completed the message session. The passive iOS sharing check was still unconfirmed. [UNVERIFIED] Display, vibration, third-party notification delivery, the permission prompt, overnight reconnection, morning summary presentation and a battery-life delta remain unverified. The test did not prompt for sharing or change any monitoring setting.

[CODE] The simulator and signed Release builds succeeded. The twelve test groups passed, including 69 session, timing and consent assertions, 86 protocol vectors, 100 store assertions and 293 analytics assertions. Only synthetic data was used for the UI screenshots.
