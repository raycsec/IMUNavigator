#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sources=(IMUNavigator/Engine/{SceneMemory,SceneStore}.swift)
opts=()
# The complete archive/lock check uses Apple's simd module. The portable
# check exercises the same serial display store and projection functions.
if [[ $(uname -s) == Darwin ]]; then
  opts+=(-D CHECK_ARCHIVE_READ)
  sources+=(IMUNavigator/Engine/{Navigation,WorldBinding,RouteRecovery}.swift IMUNavigator/Models/TrackingData.swift)
fi
"${SWIFTC:-swiftc}" -O -module-cache-path "$out/cache" ${opts[@]+"${opts[@]}"} "${sources[@]}" Tests/HistorySceneAlignmentCheck.swift -o "$out/check"
"$out/check"
