#!/usr/bin/env python3
"""Seed/verify private synthetic archives in the free CI simulator. Never overwrite another file."""
from __future__ import annotations
from pathlib import Path
import argparse
import json
import sqlite3
import struct
from tempfile import TemporaryDirectory
import uuid

NAMES = {
    # Seed the extra archive first so old fixtures keep their relative list positions.
    "IMU430 Test Keep.sqlite": True,
    "IMU430 Test Tap.json": True,
    "IMU430 Test Swipe.json": True,
    "IMU430 Test Keep.json": False,
    "IMU430 Test Detail.json": False,
}

def session_json(name: str) -> bytes:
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

def archive(name: str) -> bytes:
    data = session_json(name)
    if not name.endswith(".sqlite"):
        return data
    # SessionWriter's real chunks(payload BLOB NOT NULL) format. LZFSE's
    # uncompressed block carries this small JSON verbatim, followed by end of stream.
    chunk = b"bvx-" + struct.pack("<I", len(data)) + data + b"bvx$"
    with TemporaryDirectory() as folder:
        file = Path(folder) / "fixture.sqlite"
        db = sqlite3.connect(file)
        try:
            db.execute("PRAGMA page_size=2048")
            db.execute("CREATE TABLE chunks(payload BLOB NOT NULL)")
            db.execute("INSERT INTO chunks(rowid,payload) VALUES (1,?)", (chunk,))
            db.commit()
            assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        finally:
            db.close()
        body = file.read_bytes()
    if len(body) != 4096:
        raise ValueError("synthetic SQLite archive exceeded its two-page contract")
    return body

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
    # Called only after this invocation successfully created this fixture set.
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
    print(f"PASS: only {sum(NAMES.values())} confirmed synthetic archives were deleted; all controls are byte-identical.")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("seed", "verify", "cleanup"))
    parser.add_argument("documents", type=Path)
    args = parser.parse_args()
    {"seed": seed, "verify": verify, "cleanup": cleanup}[args.action](args.documents)
