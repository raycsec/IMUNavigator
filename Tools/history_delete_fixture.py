#!/usr/bin/env python3
"""Seed/verify private synthetic archives in the free CI simulator. Never overwrite another file."""
from __future__ import annotations
from pathlib import Path
import argparse
import json
import uuid

NAMES = {
    "IMU430 Test Tap.json": True,
    "IMU430 Test Swipe.json": True,
    "IMU430 Test Keep.json": False,
    "IMU430 Test Detail.json": False,
}

def archive(name: str) -> bytes:
    point = {"id": 0, "timestamp": 0.0, "source": "PDR", "x": 0, "y": 0, "z": 0,
             "speed": 0, "heading": 0, "stepDisplacement": 0, "headingChange": 0,
             "distanceFromStart": 0, "bearingFromStart": 0, "cumulativeError": 0,
             "residual": 0, "isZUPTActive": True, "slamConfidence": "Unavailable"}
    # Apple's default Codable Date uses seconds since 2001-01-01.
    encoded = json.dumps({"id": str(uuid.uuid5(uuid.NAMESPACE_DNS, "simulator.imu430." + name)),
                       "metadata": {"startTime": 700000000, "recordingMode": "Time",
                                    "timeInterval": 1.0, "spaceInterval": 0},
                       "endTime": 700000001, "totalDistance": 0,
                       "points": [point, dict(point, id=1, timestamp=1.0)]},
                      separators=(",", ":")).encode()
    # A known allocation-free serialized length makes the visible byte-total
    # assertion independent of OS formatting or the other archives on this device.
    if len(encoded) > 1024:
        raise ValueError("synthetic archive exceeded its 1 KiB fixture contract")
    return encoded.ljust(1024, b" ")

def seed(documents: Path) -> None:
    # xcodebuild test uses a disposable simulator. Refuse even a same-name symlink.
    for name in NAMES:
        path = documents / name
        if path.is_symlink() or path.exists():
            raise ValueError(f"refusing pre-existing test fixture: {name}")
    for name in NAMES:
        with (documents / name).open("xb") as out:
            out.write(archive(name))

def cleanup(documents: Path) -> None:
    # Called only after this invocation successfully created this four-file set.
    # Leave changed/unexpected objects untouched for inspection.
    for name in NAMES:
        path = documents / name
        if not path.is_symlink() and path.is_file() and path.read_bytes() == archive(name):
            path.unlink()

def verify(documents: Path) -> None:
    for name, deleted in NAMES.items():
        path = documents / name
        if path.is_symlink():
            raise ValueError(f"fixture replaced: {name}")
        if deleted:
            if path.exists():
                raise ValueError(f"confirmed fixture still present: {name}")
        elif not path.is_file() or path.read_bytes() != archive(name):
            raise ValueError(f"non-target fixture missing or changed: {name}")
    print("PASS: only the two confirmed synthetic archives were deleted; both controls are byte-identical.")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("seed", "verify", "cleanup"))
    parser.add_argument("documents", type=Path)
    args = parser.parse_args()
    {"seed": seed, "verify": verify, "cleanup": cleanup}[args.action](args.documents)
