# Freeband design review · 2026-12-21

## Research and plan

[CODE] Build 139 already has score arcs, timed stages, overnight beat windows, range checks, VoiceOver chart descriptors and single-date selection. The priority is making those pieces readable together. Preserve pairing, sync, scoring, storage and sensor settings. Keep the four tabs, the existing dynamic palette and the score legend.

1. Give Today a single score group and an immediately visible comparison with the previous day. Retain all drill-downs and confidence labels.
2. Let users inspect exact sleep stage times, along with recorded pulse samples. Move the timeline above the longer review. [Apple Sleep](https://support.apple.com/en-gu/108906) illustrates durations alongside stages and vitals.
3. Give nightly HRV its own history. Use the existing Freeband baseline from earlier valid nights only. [Oura](https://support.ouraring.com/hc/en-us/articles/360057791533-Readiness-Contributors) uses personal history for context. Freeband keeps its own calculation.
4. Compare adjacent equal windows, keep gaps, support one-finger selection, pinch and button zoom, and label the selected date. Follow [Swift Charts](https://developer.apple.com/videos/play/wwdc2023/10037/) and [chart design guidance](https://developer.apple.com/design/human-interface-guidelines/charts).
5. Explain changes using the recorded score weights, without inferring medical causes. Hide attribution when input coverage differs.
6. Check large sizes, Turkish, English, reduced motion and [dark appearance](https://developer.apple.com/design/human-interface-guidelines/dark-mode). Use synthetic data for screenshots.

## Score changes

[CODE] Recovery.swift and SleepScore.swift normalize the weighted sum over available inputs. A point change is a subscore change multiplied by its normalized weight. When the sleep duration limit changes, account for its effect separately. Explain only like-for-like scores and identify rounding. Strain is cumulative, so avoid comparing an unfinished day to a full one. Analytics tests cover missing inputs, weight changes and the duration limit.

## Sleep

[CODE] The main night pairs the hypnogram and its stage totals with a selected interval. Clicks and step buttons inspect the same recorded segment. The interval is half-open, so a pulse exactly at a transition belongs to the later segment. Omit the average if no sample was recorded. Percentages include awake time and exclude gaps. The sleep need card needs a measured duration.

## Chart inspection

[CODE] PlotPeriod groups equal local calendar dates for both periods. The 90-day view compares each partial week with the same offset days in the prior window. Headline values weight individual days equally. Missing samples stay empty on selection. HRV uses Analysis.range and Baseline.Floor.hrv on up to 14 valid nights from the prior 60 calendar days. No shading below three earlier values. Each weekly point uses its own week start as the cutoff. The range describes personal history without medical interpretation. HRV insights now open the HRV detail.

[CODE] Trends goes back 6 months, 1 year and 2 years as well (`TrendRange`, `PlotPeriod.spans`). A point is a calendar week's mean up to 1 year and a calendar month's for 2 years; the average line still weights days equally. The review's charts draw the average day of each week or month from 6 months on (`AnalysisRow.averaged`): a value's mean is over the days that have it, a night's stages are shares of the mean sleep, and naps are averaged over the same days as the nights. The list under a metric shows those averages instead of up to 730 days.

Use iOS Simulator only for the interaction test. Generate the test scheme with `xcodegen generate --spec experience.yml` inside ios, then run the Experience scheme on a disposable simulator. Its synthetic demo replaces simulator data. Normal project generation omits this scheme.

## Readability

[CODE] The selected interval uses action foreground and background, including on white cards. The shared palette strengthens light-theme green and amber, dark-theme deep sleep and light-theme REM. Run `python3 -I scripts/check_chart_colors.py` for 92 solid foreground checks, including the high contrast variants. This check excludes transparency and overlays. Check generated sources with `python3 -I scripts/gen_tokens.py --check`.

The day legend and section headers stack earlier at large sizes. Shared state transitions respect Reduce Motion, including the onboarding and device finder. The system setting is read from SwiftUI's environment.

## Trend shortcuts and checks

[CODE] Each of the six summary cells opens the related time series. The overview explains that sleep includes naps and unfinished activity days are omitted. The detailed sleep series is overnight sleep. Hide the comparison heading until at least one change is supported on both sides.

[SIMULATOR] Verified with synthetic records. The Turkish UI test steps through sleep intervals, clears and reselects by touch, opens HRV from the review, changes range, compares, taps, drags and pinches. English navigation and selection were also exercised. The analytics runner passed 324 checks. The shared hub passed type checking and 16 tests. These checks provide no evidence about live sensor accuracy or battery performance.
