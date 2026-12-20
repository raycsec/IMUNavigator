#!/bin/bash
set -euo pipefail
device=${1:?expected a booted iOS simulator UDID}
cd "$(dirname "$0")/.."
bundle=com.raysec.IMUNavigator
documents="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents"
counter="$documents/ui-stress.count"
xcrun simctl terminate "$device" "$bundle" >/dev/null 2>&1 || true
rm -f "$counter"
results=$(mktemp -d "${TMPDIR:-/tmp}/raysec-slider.XXXXXXXX")
echo "Slider UI test results in $results"
xcodebuild test -project Tools/SliderUITests/SliderUITests.xcodeproj \
  -scheme SliderUITests -sdk iphonesimulator -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
  -derivedDataPath "$results/DerivedData" -resultBundlePath "$results/Slider.xcresult" \
  -only-testing:SliderUITests/SliderUITests/testYawUnderEngineUpdates \
  -only-testing:SliderUITests/SliderUITests/testModeSwitchPreservesRetrace \
  CODE_SIGN_IDENTITY=-
updates=$(cat "$counter")
[[ "$updates" =~ ^[0-9]+$ && "$updates" -gt 0 ]]
echo "PASS high-rate engine notifications during slider test ($updates updates)"
