#!/bin/bash
set -euo pipefail
device=${1:?expected a booted iOS simulator UDID}
cd "$(dirname "$0")/.."
bundle=com.raysec.IMUNavigator
documents="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents"
counter="$documents/ui-stress.count"
xcrun simctl terminate "$device" "$bundle" >/dev/null 2>&1 || true
rm -f "$counter" "$documents/mode-probe"
results=$(mktemp -d "${TMPDIR:-/tmp}/raysec-slider.XXXXXXXX")
echo "Slider UI test results in $results"
# Save original simulator evidence without changing the test's exit status.
# The CI runs only synthetic fixtures and does not have a user's photo library.
collect_ui_evidence() {
  local status=$?
  trap - EXIT
  set +e
  if [[ -n "${RUNNER_TEMP:-}" && -f "$results/native-test.log" ]]; then
    mkdir -p "$RUNNER_TEMP/imu-ui-evidence"
    python3 -B Tools/native_ui_deadline.py observe "$results/native-test.log" "$RUNNER_TEMP/imu-ui-evidence/observed-cases.json"
  fi
  if [[ -n "${RUNNER_TEMP:-}" && -d "$results/Slider.xcresult" ]]; then
    local out="$RUNNER_TEMP/imu-ui-evidence"
    mkdir -p "$out"
    xcrun xcresulttool get test-results summary --path "$results/Slider.xcresult" > "$out/summary.json"
    xcrun xcresulttool export attachments --path "$results/Slider.xcresult" --output-path "$results/exported" >/dev/null
    python3 - "$results/exported" "$out" <<'EXPORT'
from pathlib import Path
import json,shutil,sys
root,out=map(Path,sys.argv[1:])
if (root/"manifest.json").is_file():
    data=json.loads((root/"manifest.json").read_text())
    # Retain bounded tester-created screenshots/AX text (no video/log bundles).
    def walk(node):
        if isinstance(node,list):
            for item in node: yield from walk(item)
        elif isinstance(node,dict):
            if "exportedFileName" in node: yield node
            for v in node.values(): yield from walk(v)
    budget=32*1024*1024; selected=[]
    def priority(row):
        title=str(row.get("suggestedHumanReadableName","")).lower()
        return 0 if any(tag in title for tag in ("orbit heading","foreground restored","history row","disarming first","centered system history")) else 1
    for row in sorted(walk(data),key=priority):
        name=Path(str(row["exportedFileName"])).name
        if Path(name).suffix.lower() not in {".png",".jpeg",".jpg",".txt"}: continue
        file=root/name
        if not file.is_file() or file.stat().st_size>min(budget,8*1024*1024): continue
        if not (out/name).exists():
            shutil.copyfile(file,out/name);budget-=file.stat().st_size
        selected.append({k:row[k] for k in ("suggestedHumanReadableName","exportedFileName","timestamp") if k in row})
    (out/"attachments.json").write_text(json.dumps(selected,indent=2))
EXPORT
  fi
  if [[ "${owns_history_fixtures:-0}" == 1 ]]; then
    if [[ -n "${RUNNER_TEMP:-}" ]]; then
      mkdir -p "$RUNNER_TEMP/imu-ui-evidence"
      python3 -B Tools/history_fixture_receipt.py "$documents" "$RUNNER_TEMP/imu-ui-evidence/fixture-after.json"
    fi
    python3 -B Tools/history_delete_fixture.py cleanup "$documents"
  fi
  exit "$status"
}
trap collect_ui_evidence EXIT
python3 -B Tools/history_delete_fixture.py seed "$documents"
owns_history_fixtures=1
if [[ -n "${RUNNER_TEMP:-}" ]]; then
  mkdir -p "$RUNNER_TEMP/imu-ui-evidence"
  python3 -B Tools/history_fixture_receipt.py "$documents" "$RUNNER_TEMP/imu-ui-evidence/fixture-before.json"
fi
python3 -B Tools/native_ui_deadline.py run xcodebuild test -project Tools/SliderUITests/SliderUITests.xcodeproj \
  -scheme SliderUITests -sdk iphonesimulator -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
  -derivedDataPath "$results/DerivedData" -resultBundlePath "$results/Slider.xcresult" \
  -only-testing:SliderUITests/SliderUITests/testCameraFreeImmediateDeparture \
  -only-testing:SliderUITests/SliderUITests/testCameraFreeStartCalibrationChoices \
  -only-testing:SliderUITests/SliderUITests/testYawUnderEngineUpdates \
  -only-testing:SliderUITests/SliderUITests/testRealLocationPrivacyDecisionAndReturn \
  -only-testing:SliderUITests/SliderUITests/testNoTripCameraReceiptDoesNotInventRGBDepthOrPose \
  -only-testing:SliderUITests/SliderUITests/testSingleAutomaticPiPSettingAndNoForegroundMini \
  -only-testing:SliderUITests/SliderUITests/testAutomaticPiPHomeAndRestoreNoForegroundMini \
  -only-testing:SliderUITests/SliderUITests/testFiniteHistoryMovieAtSystemPlayerEntry \
  -only-testing:SliderUITests/SliderUITests/testPhonePassengerSpeedStates \
  -only-testing:SliderUITests/SliderUITests/testGeographicOverlayAndFocus \
  -only-testing:SliderUITests/SliderUITests/testCameraFocusControlWithoutHardware \
  -only-testing:SliderUITests/SliderUITests/testHistoryReadsCommittedTripAfterProcessTermination \
  -only-testing:SliderUITests/SliderUITests/testMemoryAndStatistics \
  -only-testing:SliderUITests/SliderUITests/testOrbitActualCameraMotion \
  -only-testing:SliderUITests/SliderUITests/testOrbitHUDCanCoexistWithHeadingInLandscape \
  -only-testing:SliderUITests/SliderUITests/testOrbitGeometryWithoutFPS \
  -only-testing:SliderUITests/SliderUITests/testOrbitHeaderLargerText \
  -only-testing:SliderUITests/SliderUITests/testOrbitCompactHeightAndAccessibilityText \
  -only-testing:SliderUITests/SliderUITests/testOrbitRestoresCloudAfterHomeWithoutNewFrames \
  -only-testing:SliderUITests/SliderUITests/testHistoryRejectsMissingOrUnreadableCloud \
  -only-testing:SliderUITests/SliderUITests/testPairedAlignmentPresentation \
  -only-testing:SliderUITests/SliderUITests/testPersonalReturnReadouts \
  -only-testing:SliderUITests/SliderUITests/testHistoryDestinationNoFixAndPerMapRemoval \
  -only-testing:SliderUITests/SliderUITests/testHistoryAlignment \
  -only-testing:SliderUITests/SliderUITests/testModeSwitchPreservesRetrace \
  -only-testing:SliderUITests/SliderUITests/testHistoryInlineConfirmAndPersistence \
  -only-testing:SliderUITests/SliderUITests/testHistorySecondSwipeAndRowIsolation \
  -only-testing:SliderUITests/SliderUITests/testHistoryDetailCenteredConfirmationAndCancel \
  CODE_SIGN_IDENTITY=- 2>&1 | tee "$results/native-test.log"
# xcodebuild may exit cleanly for a partial selection. Never release such a run.
xcrun xcresulttool get test-results summary --path "$results/Slider.xcresult" > "$results/strict-summary.json"
python3 -B Tools/verify_phone_ui_run.py "$results/strict-summary.json"
python3 -B Tools/history_delete_fixture.py verify "$documents"
updates=$(cat "$counter")
[[ "$updates" =~ ^[0-9]+$ && "$updates" -gt 0 ]]
echo "PASS high-rate engine notifications during slider test ($updates updates)"

python3 - "$documents/mode-probe" <<'PY'
import json,sys
from pathlib import Path
states = [json.loads(s) for s in Path(sys.argv[1]).read_text().splitlines()]
assert [s.pop("mode") for s in states] == ["initial","inertial","fusion"],states
assert states[0] == states[1] == states[2],states
s=states[0]
assert s["active"] and s["returning"] and len(s["target"])==3 and s["remaining"]>40 and s["distance"]>40
print('PASS navigation mode switch, same session, position, target, distance and remaining route',s["remaining"])
PY
