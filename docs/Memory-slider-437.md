# Build 437: scene-memory slider release

## What failed on 436

[Navigation verification job 165207545148](https://github.com/raycsec/IMUNavigator/actions/runs/53345452033/job/165207545148) ran at `4fe2d1b0d3d43100c024bd4d2f899c073c567abb`. The public job metadata shows replay, presentation/Live Activity, route/archive, model/diagnostics, device build, paired Core ML and simulator steps succeeded; native UI failed (exit 65) and IPA packaging was skipped. The supplied result identifies 27 passes among 28 executed UI cases, including passenger speed; `testMemoryAndStatistics` failed in 31.252 s on the Intel iOS 26.5 Simulator / Xcode 26.6. Its seconds readback was 86 against 106.8 ±15.

On the real 10…120 s slider this means the requested position was 88%, the reported value was about 69.1%, and the error was 20.8 s (5.8 s outside the band). This is not a one-second rounding discrepancy. Both memory controls used SwiftUI’s stepped Slider: the binding wrote sampled changes into a draft; the end callback committed the last draft without observing the final finger position. Only yaw used the UIKit control that resolves the original finger at release. The old test also used [XCTest’s best-effort normalized adjustment](https://developer.apple.com/documentation/xcuiautomation/xcuielement/adjust%28tonormalizedsliderposition%3A%29). The failure alone does **not** identify the control, the actual touch-up point, or whether the gesture fell short, a sample was missed, or both. The failed runner’s xcresult and screenshots were not inspected. With failure continuation off, the later statistics assertions are not evidence of a pass on 436.

## Change

- The SLAM and point-cloud rows opt into the same native UISlider transaction as yaw. Its signed travel uses UIKit’s real endpoint thumb centers and the original grab offset; a touch-up commits the stepped release value rather than the last intermediate draft. Touch cancellation discards the draft. Non-touch value changes still go through the control. Other SwiftUI sliders keep their existing behavior.
- Identifiers, visible seconds, bounds, step, independent AppStorage keys and engine callbacks are unchanged. No changes to sensors, model selection, speed, recorded routes, PiP, entitlements or device permissions.
- The memory UI case selects the same targets from the two **actual** starting values. For each slider it makes **one** real drag from the rendered thumb to the selected position. The Simulator/Debug-only observer returns geometry/event information, never an expected value or a setting. The test additionally requires a normal touch-up and attaches a receipt identifying the control, its geometry and observed value. It still checks the original ±15 s region, visible readout, untouched sibling, termination/relaunch persistence and orbit statistics. There are no retries, defaults resets, synthetic gesture successes, extra timeouts or skipped assertions.

## Local verification and its limits

An independent numerical check enumerated all 111² = 12,321 ordered integer starting pairs for the two controls. Across both drags the selected target was always at least 21.0 s from either avoided value. Signed example tracks in both directions with zero and nonzero grab offsets land on the same whole-second result; 88% rounds to 107 s. The reported 86 s still fails the original tolerance. This exercises test geometry and selection arithmetic, **not** UIKit event delivery.

Four changed Swift files were syntax-parsed with the tree-sitter Swift grammar (no syntax diagnostics in base or candidate; not an Apple typecheck). Workflow structure, app/extension versions, identical suite selectors and the original memory assertions were checked against 436. These repository checks also ran using Python on Linux:

```sh
python3 -B Tools/check_locales.py
python3 -B Tests/NativeUIDeadlineCheck.py
python3 -B Tests/HistoryFixtureReceiptCheck.py
python3 -B Tests/TripRGBDReceiptToolCheck.py
python3 -B Tests/store_ipa_check.py
python3 -B Tools/verify_phone_ui_run.py --require-count 28  # registration only
```

**437 has not been built with Xcode or run on an iOS simulator or phone here.** To accept it, the branch workflow must build both Apple targets and run the complete native suite via `Tools/ui_test.sh` on the installed Debug Simulator app. Inspect both memory receipts and the actual xcresult. As before, the required 28-case summary must show 28 passed, none failed/skipped/expected failures. Verify ordinary and STORE unsigned IPAs and 4.3.7/437 in both the application and extension. Only a successful dependent release job for the exact branch push can publish `v4.3.7-b437-beta.1` as a prerelease, never latest. No workflow or release is triggered by preparing this candidate. Device touch/VoiceOver behavior, PiP, background LiDAR and field navigation remain unverified here.
