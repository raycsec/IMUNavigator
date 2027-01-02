#!/usr/bin/env python3
"""Verify an exported *single trip's* local diagnostics. Does not collect data."""
import argparse
import json
import math
from pathlib import Path

def verify(events, mode):
    rows = [r for r in events if str(r.get("event","")).startswith("capture.")]
    trips = {r.get("capture_trip") for r in rows}
    if len(trips) != 1 or None in trips:
        raise ValueError("supply one complete trip with capture receipts")
    pairs = [r for r in rows if r["event"] == "capture.rgbd"]
    if mode == "declined":
        if pairs or not any(r["event"] in {"capture.native.unsupported","capture.native.unauthorized","capture.native.unprepared","capture.handoff_unavailable"} for r in rows):
            raise ValueError("expected an explicit rejection and zero delivered native pairs")
        return "Rejected with a recorded reason; no local AV pairs claimed."
    if mode != "background-pairs":
        raise ValueError("unknown verification mode")
    confirmed = False
    native_open = False
    hardware_released = False
    previous = (float("-inf"), float("-inf"))
    count = 0
    for r in rows:
        event = r["event"]
        if event == "capture.system_pip_did_start": confirmed = True
        if event == "capture.system_pip_handoff_ended": confirmed = False
        if event == "capture.native.starting":
            native_open = True
            hardware_released = False
        if event == "capture.release": native_open = False
        if event == "capture.hardware_released": hardware_released = True
        if event != "capture.rgbd": continue
        if not (native_open and confirmed and r.get("source") == "avLocal" and r.get("system_pip_confirmed") == "true"):
            raise ValueError("RGB-D reported without a native PiP handoff and active camera")
        if r.get("registered_pose_fresh") != "false" or r.get("registered_pose_monotonic_s") is not None:
            raise ValueError("unregistered AV sample reported as a world pose")
        if r.get("rgb_fresh") != "true" or r.get("depth_fresh") != "true":
            raise ValueError("new receipt is stale")
        rgb, depth = float(r["rgb_monotonic_s"]), float(r["depth_monotonic_s"])
        if not (math.isfinite(rgb) and math.isfinite(depth) and rgb > previous[0] and depth > previous[1] and abs(rgb-depth) <= 0.045001):
            raise ValueError("stale, duplicate or unsynchronized pair")
        previous = rgb, depth
        if r.get("app_state") == "background": count += 1
    if count < 2 or not hardware_released:
        raise ValueError("need at least two distinct actual background receipts and confirmed camera release")
    return f"{count} background pairs logged, no AV world pose, physical camera released. Does not prove continuous capture."

def main():
    parser = argparse.ArgumentParser(__doc__)
    parser.add_argument("mode", choices=("declined", "background-pairs"))
    parser.add_argument("segments", nargs="+", type=Path)
    args = parser.parse_args()
    rows = []
    for path in sorted(args.segments):
        with path.open(encoding="utf-8") as fh:
            rows.extend(json.loads(line) for line in fh if line.strip())
    print(verify(rows,args.mode))
if __name__ == "__main__": main()
