#!/usr/bin/env bash
set -euo pipefail
sdk=iphonesimulator
target="$(uname -m)-apple-ios16.0-simulator"
zipdir="$1/Zip"
shift
out=$(mktemp -d)
for file in ioapi unzip zip; do
  xcrun -sdk "$sdk" clang -target "$target" -O2 -I "$zipdir/minizip/include" -c "$zipdir/minizip/$file.c" -o "$out/$file.o"
done
xcrun -sdk "$sdk" swiftc -target "$target" -parse-as-library -I "$zipdir/minizip/module" \
  "$zipdir"/*.swift Tools/feather_import.swift "$out"/*.o -lz -o "$out/import-check"
codesign -s - "$out/import-check" --force
id=$(xcrun simctl list devices available -j | python3 -c 'import json,sys;print(next(d["udid"] for k,v in reversed(list(json.load(sys.stdin)["devices"].items())) if "iOS-26" in k for d in v if "iPhone" in d["name"]))')
xcrun simctl bootstatus "$id" -b
xcrun simctl spawn "$id" "$out/import-check" "$@"
