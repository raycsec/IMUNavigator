# Build 436: dashboard speed availability

## What failed in 435

[GitHub job 165172103352](https://github.com/raycsec/IMUNavigator/actions/runs/53334382931/job/165172103352), at `5e570aecf0ec27653a3fb8c324860d06a00da803`, failed the native UI step with exit 65. The public job metadata records successful replay, presentation/Live Activity, route/archive, model/diagnostics, device build, paired Core ML and simulator steps. It does not report a passing native suite; packaging was skipped. The supplied failure excerpt identifies `testPhonePassengerSpeedStates`, line 893 (waiter timed out). Public access to the complete job log and downloadable UI evidence required authorization (403 and 401 respectively); the failure screenshot and xcresult were not inspected.

The failing assertion is about the displayed button, *before* the test asks for real location permission. It requires **Awaiting speed** and **Location access not granted** together. In 434 the empty-value slot used `reading.source.rawValue`. In 435 the slot became `engine.speedMissingReason(reading) ?? reading.source.rawValue`. While recording without a numeric reading, every path through `speedMissingReason` returns a non-nil explanation. The slot therefore never displayed the state. This is a deterministic presentation regression, not evidence that permission failed, or that a longer timeout would help. The same substitution hides **Awaiting update** for stale data.

## Change and limits

The speed column renders the state, with the source-availability reason and optional sensor context on a separate full-width line. They use the same reading/timestamp and feed the real button's combined accessibility label. The UI test retains the same real privacy prompt, button, English tokens, time budget and negative check for the unauthorized fixture value. It additionally rejects “Stationary” for that case and reports the observed card label on a timeout.

Numeric source selection and expiry, Core Location admission, underlying estimator and persistence are unchanged. A fresh relative speed is labeled relative and is not archived as proven ground speed; a still passenger cabin does not imply a stopped vehicle. Fresh trusted ground speed wins. The first-valid-depth, historical point-cloud and system PiP implementations are unchanged; no new camera/background entitlement, VoIP or private API. See [435's hardware checks](Phone-QA-435.zh-CN.md).

## Portable checks executed for the candidate

Linux x86_64, Swift 6.2.4. Use a writable temporary module cache/output directory if needed:

```sh
bash Tools/check_phone_speed_427.sh
bash Tools/check_history_scene.sh
work=$(mktemp -d)
swiftc -O -module-cache-path "$work/cache" IMUNavigator/Engine/DepthDisplayPolicy.swift Tests/DepthImmediateFrameCheck.swift -o "$work/depth" && "$work/depth"
swiftc -O -module-cache-path "$work/cache" IMUNavigator/Views/TripPiPLifecycle.swift Tests/TripAutoPiPLifecycleCheck.swift -o "$work/pip" && "$work/pip"
swiftc -O -module-cache-path "$work/cache" -default-isolation MainActor IMUNavigator/Engine/TripRGBDPolicy.swift Tests/TripRGBDPairsCheck.swift -o "$work/pairs" && "$work/pairs"
swiftc -frontend -parse IMUNavigator/Views/DashboardView.swift IMUNavigator/Engine/SensorFusionEngine.swift Tools/SliderUITests/SliderUITests.swift
python3 -B Tools/check_locales.py
python3 -B Tests/NativeUIDeadlineCheck.py
python3 -B Tests/HistoryFixtureReceiptCheck.py
python3 -B Tests/TripRGBDReceiptToolCheck.py
python3 -B Tools/verify_phone_ui_run.py --require-count 28
```

The speed executable exercises the production message for blocked/disabled/missing location, display-only cabin-relative zero, accepted 14.2 m/s, and exact expiry. It also passed the 1200 s synthetic replay (0/55,000 cruise false zeros; all 1,800 blind archive samples unknown). The portable depth admission, scene history transform, lifecycle/pair policies and Python checks passed. These measure code and synthetic inputs, not phone sensors. The last command confirms **registration only**, not 28 native passes. Swift parsing is not an Apple SDK build, a layout/VoiceOver observation or simulator execution.

## Acceptance and unsigned prerelease

On the exact reviewed `feature/phone-navigation-b436` push, the existing verification workflow retains the device/simulator builds, replay, Core ML, archives, all 28 native cases (zero failed/skipped/expected failures) and the actual result-summary gate. It checks 4.3.6/436 in both the app and extension and verifies both unsigned IPA forms. Only the dependent release job can publish `v4.3.6-b436-beta.1` to that commit after verification, with SHA256SUMS, as a prerelease, never latest. No action is triggered by this local candidate. Xcode build, Simulator UI/VoiceOver, signed physical-device privacy, LiDAR, trip history alignment, PiP controls, cross-app/background capture, performance and field speed accuracy remain unverified on 436.
