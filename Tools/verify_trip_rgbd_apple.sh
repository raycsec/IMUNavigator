#!/usr/bin/env bash
# Apple ABI/type verification only, not a camera or picture-in-picture test.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun --sdk iphoneos swiftc -typecheck -parse-as-library -swift-version 5 \
    -target arm64-apple-ios26.0 -sdk "$sdk" -default-isolation MainActor \
    IMUNavigator/Engine/TripRGBDPolicy.swift IMUNavigator/Engine/TripSynchronizedCamera.swift
echo 'PASS Apple SDK typechecked native RGB-D backend (no assertion about physical camera)'
