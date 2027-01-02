#!/usr/bin/env python3
"""Exercise the production Swift reducer/filesystem with private JSON + real SQLite copies."""
import hashlib
import json
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from history_delete_fixture import archive, seed

STEM = "IMU430 Test Keep"

def identity(path):
    raw = path.read_bytes()
    if path.suffix == ".json":
        record = raw
    else:
        db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
        try:
            assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
            [(chunk,)] = db.execute("SELECT payload FROM chunks ORDER BY rowid")
        finally:
            db.close()
        assert chunk[:4] == b"bvx-" and chunk[-4:] == b"bvx$"
        record = chunk[8:-4]
        assert len(record) == struct.unpack("<I", chunk[4:8])[0]
        if sys.platform == "darwin":
            # Also verify Apple's decoder accepts this raw LZFSE block, not just its header.
            import ctypes as c
            codec = c.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
            codec.restype = c.c_size_t
            codec.argtypes = [c.c_void_p, c.c_size_t, c.c_void_p, c.c_size_t, c.c_void_p, c.c_int]
            decoded = c.create_string_buffer(len(record) + 1)
            assert codec(decoded, len(decoded), chunk, len(chunk), None, 0x801) == len(record)
            assert decoded.raw[:-1] == record
    return {"uuid": json.loads(record)["id"], "sha256": hashlib.sha256(raw).hexdigest(), "bytes": len(raw)}

def run(binary):
    with TemporaryDirectory(prefix="imu431-twins-") as tmp:
        src = Path(tmp).resolve()
        seed(src)
        a, b = [src / (STEM + ext) for ext in [".json", ".sqlite"]]
        before = {p.name: identity(p) for p in (a, b)}
        # Pin the real session UUIDs independently of URL/list ordering.
        assert [before[p.name]["uuid"] for p in (a, b)] == [
            "139db0c1-8df0-5c03-a806-2f3c72a08e38", "8c47424a-8723-5dff-a6be-e9f26e391a35"]
        assert before[a.name]["sha256"] != before[b.name]["sha256"]
        print("Twin inputs: " + json.dumps(before, sort_keys=True), flush=True)
        subprocess.run([str(binary), str(src)], check=True)
        output = src / "fresh-twin-copies"
        assert identity(output / a.name) == before[a.name] and not (output / b.name).exists()
        for p in (a, b):
            assert identity(p) == before[p.name] and p.read_bytes() == archive(p.name)
        print("PASS post-commit: " + a.name + " " + before[a.name]["sha256"] + "; " + b.name + " absent; both sources unchanged")

if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
