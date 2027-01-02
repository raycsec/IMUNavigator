#!/usr/bin/env python3
"""Read only the named, synthetic UI test fixtures; never inventory other archives."""
from __future__ import annotations

import hashlib
import json
import stat
import sys
from pathlib import Path

from history_delete_fixture import NAMES, archive

def snapshot(directory: Path) -> dict:
    receipts = {}
    for name, intended_delete in NAMES.items():
        expected = archive(name)
        row = {"intendedDelete": intended_delete,
               "fixtureSha256": hashlib.sha256(expected).hexdigest()}
        path = directory / name
        try:
            meta = path.lstat()
        except FileNotFoundError:
            row["state"] = "absent"
        else:
            if stat.S_ISREG(meta.st_mode) and meta.st_size == len(expected):
                digest = hashlib.sha256(path.read_bytes()).hexdigest()
                row.update(state="unchanged" if digest == row["fixtureSha256"] else "changed",
                           actualSha256=digest, size=meta.st_size)
            else:
                row.update(state="changed-size-or-type", size=meta.st_size)
        receipts[name] = row
    return {"diagnosticOnly": True, "fixtures": receipts}


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: history_fixture_receipt.py private-fixture-directory output-json")
    Path(sys.argv[2]).write_text(json.dumps(snapshot(Path(sys.argv[1])), indent=2)+"\n")
