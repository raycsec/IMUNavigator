# 4.3.1 (431) — native validation record

**This is a candidate, not a native pass.** For 430, the [official run](https://github.com/raycsec/IMUNavigator/actions/runs/53262832509) reached the simulator and then hit its 30-minute UI step deadline. No native XCResult summary was uploaded. Its console shows 24 distinct terminal test cases (16 passed, 8 failed), not 24 out of 28 passing. One more began without a result; three had no observed start. Paired alignment alone passed in 346.482 s. Named completed durations total 1,656.449 s before startup and reporting overhead.

| 430 observation | What 431 changes or checks |
| --- | --- |
| Two actual list-delete UI cases passed; the detail alert case failed before the row tap (line 127). | Preserve both real gesture paths, the existing no-modal/centered-alert assertions, and original neighboring-file checks. Keep the detail-navigation precondition separate from the eventual alert check. |
| Home/PiP never observed a system background transition. A Motion & Fitness prompt was still visible on return. | Check the known authorized simulated system interaction, the actual app state, same-scene transition, and untampered PiP callbacks. No simulated native start. |
| The 429 PiP switch test forced the very setting it tried to edit. In 430 it never reached a terminal result. | Use the real writable setting and restore its initial value. Exit/relaunch before turning it back on to test persistence. |
| Two camera-free start tests observed neither the intended settings UI nor the expected departure outcome. The same tests passed in 428/429. | Observe actual app foreground, distinguish recognized system sheets, assert the selected mode and hittable live controls. Preserve the authentic unsupported-motion alert or real moving status. This does not change the navigation algorithm or assert a device cause. |
| One memory adjustment read 20 s before and after. | Go through Settings → Display; measure actual starting values; choose a distinct target, drag the native slider, inspect both readouts and cross-control isolation, and relaunch to verify persistence. |
| One no-trip camera status read a decorative icon called “Depth Effect” although a separate static text read “Not recording”. | Only the real text provides the status identifier. Test requires exactly one result and the correct text. |
| The orbit camera evidence was empty before a gesture. | Read the actual active renderer’s POV on demand in simulator diagnostics. Missing data still fails. |
| Cloud restore did not reach a verified background state in 430. | Keep default PiP behavior unchanged; require actual OS background/suspended, foreground, the same scene and process, and compact points without new frames. |

## Equal-title archive checks

The locally executed production reducer/filesystem test uses two synthetic originals, a valid SQLite file and a JSON file with the same displayed stem but different paths, archive UUIDs and SHA-256 identities. A canceled button activation cannot borrow a newer confirmation, even on the same URL. Only a newly armed B is removed; A is reread and compared by exact bytes. Both library rows and detail commands capture a file revision before removal. The native test extends an existing case to scroll, switch rows, filter and confirm through accessible row controls; it has not been rerun in the candidate. A normal focusable ellipsis replaces a trailing chevron, never deletes by itself, and uses the same reducer as swipe/keyboard/VoiceOver actions. Physical assistive hardware is not part of this local proof.

## CI evidence & release conditions

Use one standard runner and one simulator UI invocation. Application-level supervision interrupts at 48 minutes, with a 55-minute UI step and 105-minute job deadline to leave time for evidence. This is not an unbounded retry. On a nonzero test result or internal deadline the run fails. Console case observations and synthetic-fixture SHA-256 receipts aid diagnosis, never acceptance. A killed host may still lose partial artifacts.

Only the official full suite on the precise candidate, zero failed/skipped/expected failures, all original code/asset/package gates, and actual surviving fixture bytes allow a non-Latest unsigned prerelease. No portfolio of partial runs may be combined and represented as a passing run. No physical iPhone, real-world navigation, device PiP, accessibility assistive hardware, or background LiDAR success follows from simulator results.
