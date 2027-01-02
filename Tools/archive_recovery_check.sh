#!/bin/bash
# Production JSON writer, model, journal and Foundation file I/O. On macOS also verify
# the real SQLite/LZFSE writer, lock handling, historical identity and ordinal lookup.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/trip-archive-check.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
sw=${SWIFTC:-swiftc}
e=IMUNavigator/Engine
sources=(IMUNavigator/Models/TrackingData.swift "$e/WorldBinding.swift" "$e/TripArchiveJournal.swift" "$e/StorageManager.swift")
if [[ -f IMUNavigator/Views/TripMapLayers.swift ]]; then
    sources+=(IMUNavigator/Views/TripMapLayers.swift IMUNavigator/Views/TripMapArchive.swift)
fi
sed -n '/^nonisolated enum StorageFormat/p' IMUNavigator/Models/AppSettings.swift > "$tmp/Format.swift"
flags=(-Onone -module-cache-path "$tmp/cache")
hot=0
if [[ $(uname -s) == Darwin ]]; then
    hot=1
    sources+=("$e/Navigation.swift" "$e/PersonalRouteGoal.swift")
    "$sw" "${flags[@]}" "${sources[@]}" "$tmp/Format.swift" Tests/Archive.swift -o "$tmp/archive"
    "$tmp/archive"
elif [[ $(uname -s) == Linux ]]; then
    # No Apple simd / Foundation Documents convenience on Linux. No replacement
    # for compression or SQLite: don't manufacture an apparent Apple test pass.
    cat > "$tmp/simd.swift" <<'SWIFT'
public func dot(_ a:SIMD2<Double>,_ b:SIMD2<Double>)->Double { a.x*b.x+a.y*b.y }
public func dot(_ a:SIMD3<Double>,_ b:SIMD3<Double>)->Double { a.x*b.x+a.y*b.y+a.z*b.z }
public func length(_ a:SIMD2<Double>)->Double { dot(a,a).squareRoot() }
public func length(_ a:SIMD3<Double>)->Double { dot(a,a).squareRoot() }
public func cross(_ a:SIMD3<Double>,_ b:SIMD3<Double>)->SIMD3<Double> { .init(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) }
SWIFT
    "$sw" "${flags[@]}" -emit-library -emit-module -module-name simd "$tmp/simd.swift" -o "$tmp/libsimd.so"
    cat > "$tmp/SDK.swift" <<'SWIFT'
import Foundation
extension URL { static var documentsDirectory:URL { FileManager.default.temporaryDirectory } }
SWIFT
    # Only the two declaration dependencies, verbatim; no substitute navigation/recording logic.
    sed -n -e '/^typealias Vector =/p' -e '/^struct SatelliteFix {/,/^}/p' "$e/Navigation.swift" >> "$tmp/SDK.swift"
    flags+=(-I "$tmp" -L "$tmp" -lsimd)
    sources+=("$tmp/SDK.swift")
    export LD_LIBRARY_PATH="$tmp${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    # Use the real system SQLite runtime even on a minimal image with no dev headers.
    # These are C ABI declarations only; the calls are resolved by libsqlite3.so.0.
    lib=$(cc -print-file-name=libsqlite3.so.0 2>/dev/null || true)
    if [[ -f "$lib" ]]; then
        mkdir -p "$tmp/sqlite"
        cat > "$tmp/sqlite/module.modulemap" <<'MODULE'
module SQLite3 [system] { header "api.h" export * }
MODULE
        cat > "$tmp/sqlite/api.h" <<'API'
typedef struct sqlite3 sqlite3;
int sqlite3_open_v2(const char *, sqlite3 **, int, const char *);
int sqlite3_close(sqlite3 *);
int sqlite3_busy_timeout(sqlite3 *, int);
int sqlite3_exec(sqlite3 *, const char *, int (*)(void *,int,char **,char **), void *, char **);
#define SQLITE_OK 0
#define SQLITE_OPEN_READWRITE 0x00000002
API
        flags+=(-I "$tmp/sqlite" -Xlinker "$lib")
        hot=1
    fi
    echo "Linux: exercising JSON; Apple-specific LZFSE round-trip not available"
else
    echo "This check supports Linux or macOS hosts" >&2; exit 2
fi
"$sw" "${flags[@]}" "${sources[@]}" "$tmp/Format.swift" Tests/ArchiveRecoveryCheck.swift -o "$tmp/recovery"
"$tmp/recovery"
"$sw" "${flags[@]}" "${sources[@]}" "$e/PhoneSpeedDisplay.swift" "$tmp/Format.swift" Tests/PhoneSpeedArchiveTransitions.swift -o "$tmp/speed-records"
"$tmp/speed-records"
if [[ "$hot" == 1 ]]; then python3 Tests/archive_hot_journal_check.py "$tmp/recovery"; else echo "SKIP: system SQLite runtime unavailable for hot-journal test"; fi
