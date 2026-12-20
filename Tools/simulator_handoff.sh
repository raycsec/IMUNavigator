#!/bin/bash
set -euo pipefail
device=$1
bundle=com.raysec.IMUNavigator
dir="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents"
before=$(xcrun simctl launch --terminate-running-process "$device" "$bundle" --verify-handoff | awk '{print $NF}')
for _ in {1..60}; do
  if test -e "$dir/probe.ready"; then break; fi
  sleep 1
done
test -e "$dir/probe.ready"
sleep 5
kill -0 "$before"
xcrun simctl launch "$device" com.apple.Preferences
sleep 5
after=$(xcrun simctl launch "$device" "$bundle" | awk '{print $NF}')
test "$before" = "$after"
for _ in {1..60}; do
  if compgen -G "$dir/INS_*.json" >/dev/null; then break; fi
  sleep 1
done
kill -0 "$after"
python3 - "$dir" <<'PY'
import json,sys
from pathlib import Path
sessions = [json.loads(f.read_text()) for f in Path(sys.argv[1]).glob('INS_*.json')]
run, = [s for s in sessions if s['metadata']['recordingMode']=='probe']
points = run['points']
assert len(points) == 120 and 0.95 < run['totalDistance'] < 1.01
assert run['endTime'] and all(p['heading']==359 for p in points)
assert all(a['timestamp'] < b['timestamp'] for a,b in zip(points,points[1:]))
assert any(p['source']=='VIO' for p in points) and points[-1]['source']=='Pure_IMU'
gaps=[p['gapSeconds'] for p in points if 'gapSeconds' in p]
assert len(gaps)==1 and gaps[0]>1
print('PASS simulator foreground/background foreground, single process, retrace preserved, source and sensor switches, ordered archive',len(points),gaps,run['totalDistance'])
PY
