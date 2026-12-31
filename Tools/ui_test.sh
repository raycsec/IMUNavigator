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
xcodebuild test -project Tools/SliderUITests/SliderUITests.xcodeproj \
  -scheme SliderUITests -sdk iphonesimulator -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
  -derivedDataPath "$results/DerivedData" -resultBundlePath "$results/Slider.xcresult" \
  -only-testing:SliderUITests/SliderUITests/testYawUnderEngineUpdates \
  -only-testing:SliderUITests/SliderUITests/testPhonePassengerSpeedStates \
  -only-testing:SliderUITests/SliderUITests/testMemoryAndStatistics \
  -only-testing:SliderUITests/SliderUITests/testPairedAlignmentPresentation \
  -only-testing:SliderUITests/SliderUITests/testPersonalReturnReadouts \
  -only-testing:SliderUITests/SliderUITests/testHistoryAlignment \
  -only-testing:SliderUITests/SliderUITests/testModeSwitchPreservesRetrace \
  CODE_SIGN_IDENTITY=-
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
