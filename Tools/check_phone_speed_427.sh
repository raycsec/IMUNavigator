#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
compiler="${SWIFTC:-swiftc}"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
flags=(-module-cache-path "${SWIFT_MODULECACHE_PATH:-$t/cache}" -O)
e=IMUNavigator/Engine
for check in Replay TunnelCheck; do
  "$compiler" "${flags[@]}" "$e"/Navigation.swift Tests/"$check".swift -o "$t/check" && "$t/check" || exit 1
done
"$compiler" "${flags[@]}" "$e"/PhoneSpeedDisplay.swift Tests/PhoneSpeedDisplayCheck.swift -o "$t/display"
"$t/display"
"$compiler" "${flags[@]}" "$e"/{Navigation,ObservationPolicy,PhoneSpeedDisplay,PhoneSceneSpeed}.swift Tests/PhoneSpeed427Check.swift -o "$t/new"
"$t/new"
if [[ "${1:-}" == "--compare-426" ]]; then
  ref=c1faed6698771b85ceac601ba8d4fdf4f92c6b13
  for file in Navigation ObservationPolicy PhoneSpeedDisplay; do git show "$ref:$e/$file.swift" >"$t/$file.swift"; done
  if [[ "$(uname -s)" == Linux ]]; then
    # Preserve baseline estimator math. Only supply standard Swift vector
    # arithmetic to replace Apple's simd symbols; no AR/CoreLocation emulation.
    python3 - "$t" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1])
nav=p/'Navigation.swift'
new=pathlib.Path('IMUNavigator/Engine/Navigation.swift').read_text()
compat=new[new.index('#if canImport(simd)'):new.index('typealias Vector')]
nav.write_text(nav.read_text().replace('import simd',compat,1))
obs=p/'ObservationPolicy.swift'
s=obs.read_text()
s=s[:s.index('import simd')] + s[s.index('struct GroundObservation'):]
obs.write_text(s)
PY
  fi
  "$compiler" "${flags[@]}" -D SPEED_BASELINE "$t"/{Navigation,ObservationPolicy,PhoneSpeedDisplay}.swift Tests/PhoneSpeed427Check.swift -o "$t/old"
  echo "426 baseline, identical synthetic inputs:"
  "$t/old"
fi
