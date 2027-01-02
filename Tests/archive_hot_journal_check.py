"""A real killed SQLite process left a hot rollback journal. No mocked disk calls."""
import os
import sqlite3
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

if len(sys.argv) == 3 and sys.argv[1] == "--crash":
    db = sqlite3.connect(sys.argv[2], isolation_level=None)
    db.executescript("PRAGMA synchronous=FULL; PRAGMA cache_size=2; BEGIN EXCLUSIVE;"
                     "UPDATE chunks SET payload=zeroblob(4096); CREATE TABLE uncommitted(x);")
    # Spill dirty pages before abruptly leaving; this is not a clean connection close.
    for _ in range(50):
        db.execute("INSERT INTO uncommitted VALUES(zeroblob(8192))")
    os._exit(86)

with tempfile.TemporaryDirectory() as directory:
    file = Path(directory, f"INS_1700000000_{str(uuid.uuid4()).upper()}.sqlite")
    with sqlite3.connect(file) as db:
        db.execute("CREATE TABLE chunks(payload BLOB NOT NULL)")
        db.execute("INSERT INTO chunks VALUES(?)", (b"previously committed",))
    db.close()
    assert subprocess.run([sys.executable, __file__, "--crash", str(file)]).returncode == 86
    assert Path(str(file)+"-journal").is_file()
    def read():
        conn = sqlite3.connect(file.as_uri()+"?mode=ro", uri=True)
        try:
            return (conn.execute("SELECT payload FROM chunks").fetchall(),
                    conn.execute("SELECT name FROM sqlite_master WHERE name='uncommitted'").fetchall())
        finally:
            conn.close()
    try:
        read()
    except sqlite3.OperationalError as error:
        assert "readonly" in str(error).lower(), error
    else:
        raise AssertionError("fixture was not a hot rollback journal")
    subprocess.run([sys.argv[1], "--recover-sqlite", directory], check=True)
    assert read() == ([(b"previously committed",)], [])
    assert not Path(str(file)+"-journal").exists()
    print("PASS killed SQLite transaction: read-only reopen failed before production recovery; prior committed row restored, uncommitted changes absent")
