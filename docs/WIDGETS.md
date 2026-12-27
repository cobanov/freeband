# Home Screen widgets

[CODE] The small widget shows Recovery. The medium widget shows Sleep, Recovery and Strain. Both use the app's score bands, number formats and colours. Large text switches the medium widget to rows. VoiceOver reads the score, scale, band and confidence. See `ios/FreebandWidgets/HealthWidgetView.swift` and `ios/Freeband/UI/Design/Tokens.swift`.

## Build with widgets

[CODE] The regular `project.yml` build and existing signing and sideload scripts stay app-only. To include the extension, generate the project with the optional spec from `ios/`:

```sh
xcodegen generate --spec widgets.yml
xcodebuild -project Freeband.xcodeproj -scheme Freeband -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

[CODE] Running plain `xcodegen generate` restores the app-only project. The existing TestFlight script supplies a single provisioning profile. Do not use it to distribute a widget build.

[UNVERIFIED] For a signed build, the team needs a second App ID for the extension and the same [App Group](https://developer.apple.com/documentation/xcode/configuring-app-groups) enabled on both App IDs. Use matching provisioning profiles for both targets. The proposed IDs are `dev.cobanov.freeband.widgets` and `group.dev.cobanov.freeband`. Registration and availability need verification by the owner. For a fork, keep the extension ID under your own app ID and set `WIDGET_APP_GROUP` in your local `widgets.yml`. Both targets use the same entitlements file. Keep local signing changes out of commits.

## Data and refresh

- [CODE] Only the app queries today's `DailyScore` for the selected band. Only a completed sync advances `Band.lastSyncAt`. Recomputing a score preserves the sync time. See `AppModel.swift:396–415`, `WidgetPublisher.swift:35–54` and `HealthModels.swift:369–405`.
- [CODE] The app atomically replaces a protected file in the group's `Library/Caches/FreebandWidget` directory. It contains only the sync time, local day boundary and available scores with their confidence levels. The file is accessible after first unlock so background sync can update it. SwiftData stays in the app container (`DemoMode.swift:48–71`). The extension reads the file and marks the view as privacy sensitive. It has no band connection, HealthKit access or database.
- [CODE] Low confidence gets a neutral arc and a label. Missing values and scores with no confidence show a dash. A real zero remains visible. Without any usable score or a successful sync today, the app removes the snapshot, including the timestamp. Changing bands replaces it with the current selection or clears it. Deleting all data and entering the in-memory demo clear it.
- [CODE] Six hours is a display rule for sync age. At local midnight the timeline switches to an empty entry. Missing, invalid and expired snapshots yield no scores. The app requests a reload after changes. WidgetKit [controls the actual refresh time](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date), so a cached view can persist briefly. See `HealthSnapshot.swift:27–56` and `HealthEntry.swift:8–18`.

## Check without a band

1. [CODE] Run the Mac harness at the top of `ios/tests/widgets/main.swift`. It uses temporary files, in-memory SwiftData and the app's synthetic demo generator.
2. [CODE] Open the previews in `HealthWidget.swift` for full, stale, partial and empty states.
3. [UNVERIFIED] On a **fresh disposable simulator only**, run the Debug app with `-freeband-demo full -freeband-screen today`. The argument replaces the simulator's stored data. Add both Freeband widgets from the Home Screen gallery and compare them with Today.
4. [UNVERIFIED] Check English and Turkish, light and dark appearance, large text and VoiceOver. Relaunch with `-freeband-demo empty` and check that both widgets clear. Use synthetic data for every screenshot.
