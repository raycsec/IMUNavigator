# Native interaction acceptance · 4.3.2 (432)

Input: [431 on GitHub Actions](https://github.com/raycsec/IMUNavigator/actions/runs/53269481155), commit cd0e0ad24474a98af180722dfb3abc8de3441cbc. UI artifact 18456857562 included the XCResult summary and AX attachments: **25 passed, 3 failed, 0 skipped**. There was no release.

| Case | 431 evidence | 432 change / required evidence |
| --- | --- | --- |
| Camera-free calibration choices | Tapping the secondary action left the departure page up. Native hierarchy in the same PID: window 402×874 and button 253.3×20.3 pt. XCT failure text: window 134×291.3. Neither proves a physical miniwindow or that calibration ran. | The native button covers the row with at least 44 pt height; one identified route owns controls/details/calibration. Keep independent checks for skip, switch, restart/restore, no-motion alert and no fabricated state. |
| Large-text Orbit | The test found the 32 pt segment but XCTest logged invalid hit point {-1,-1}; the tree still selected 2D. No proof that a 3D title was clipped. | Distinct SF buttons with visible state and ≥44×44 pt targets. A single user tap must select 3D and deselect 2D before the original positive counts, on-screen geometry, non-overlap and details checks. |
| Auto PiP preference | The AX row center (370×52) was outside the inner switch at (309,163,63,28); value and unavailable note remained on. The separate Home/restore case passed. | An identified native UISwitch owns valueChanged and the stored preference. Title/padding is also tappable without intercepting or toggling twice. Check on/off, note, persistence through a new process, no foreground mini. |

A debug-simulator-only geometry receipt is derived on demand from the real button in its foreground key window, with a positive UIKit hit test. XCTest delivers just one physical tap; postconditions come independently from the presented sheet or actual mode and rendered content. No assumed 3× scale, direct selector, duplicate tap, or destination override. Nothing is exposed in release builds.

Acceptance: all original 28 cases; zero failed, skipped or expected failures. Replay, Core ML, device and simulator build checks, original fixture integrity and both unsigned packages remain mandatory. 432 is unverified until its own Apple run passes; simulator results cannot establish physical-device permission grants, cross-app PiP, camera or LiDAR use.
