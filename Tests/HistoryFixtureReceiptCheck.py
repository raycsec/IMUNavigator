#!/usr/bin/env python3
from pathlib import Path
import sys
import tempfile
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Tools"))
from history_delete_fixture import NAMES, archive, seed, verify
from history_fixture_receipt import snapshot
with tempfile.TemporaryDirectory() as name:
    root=Path(name)
    (root/"unrelated.json").write_text("not included")
    seed(root)
    before=snapshot(root)["fixtures"]
    assert set(before)==set(NAMES) and all(r["state"]=="unchanged" for r in before.values())
    keep=next(k for k,v in NAMES.items() if not v)
    (root/keep).write_bytes(b"-"*len(archive(keep)))
    observed=snapshot(root)["fixtures"]
    assert observed[keep]["state"]=="changed" and observed[keep]["actualSha256"]!=observed[keep]["fixtureSha256"]
    (root/keep).write_bytes(archive(keep))
    for k,v in NAMES.items():
        if v: (root/k).unlink()
    verify(root)
    assert all(row["state"]==("absent" if NAMES[k] else "unchanged") for k,row in snapshot(root)["fixtures"].items())
print("PASS selected synthetic fixture receipts before, after, and same-size changed control")
