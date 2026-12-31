"""Repackage an unsigned IPA for importers that require ZIP_STORED entries.

Retains every entry's uncompressed bytes, ordering, timestamp, creator OS and
POSIX permissions. A completed archive is validated before it is published.
This is packaging, not signing or changing an app binary.
"""
from __future__ import annotations
from copy import copy
from hashlib import sha256
from pathlib import Path
from tempfile import NamedTemporaryFile
from zipfile import ZIP_STORED, ZipFile
import argparse
import os

BLOCK = 1024 * 1024


def _read_digest(stream, out=None):
    h = sha256()
    while chunk := stream.read(BLOCK):
        h.update(chunk)
        if out is not None:
            out.write(chunk)
    return h.digest()


def repack(source: Path, destination: Path) -> None:
    if source.resolve() == destination.resolve():
        raise ValueError("source and destination must differ")
    if destination.exists():
        raise FileExistsError(destination)
    with NamedTemporaryFile(prefix=".store-ipa-", dir=destination.parent, delete=False) as tmp:
        temp = Path(tmp.name)
    try:
        with ZipFile(source) as src, ZipFile(temp, "w", allowZip64=True) as dst:
            src_data = src.infolist()
            names = [i.filename for i in src_data]
            if not names or len(names) != len(set(names)):
                raise ValueError("empty archive or duplicate archive entries")
            if any(i.flag_bits & 1 for i in src_data):
                raise ValueError("encrypted IPA entries are unsupported")
            dst.comment = src.comment
            hashes = []
            for entry in src_data:
                info = copy(entry)
                info.compress_type = ZIP_STORED
                with src.open(entry) as inp, dst.open(info, "w") as out:
                    hashes.append(_read_digest(inp, out))
        with ZipFile(temp) as verify:
            entries = verify.infolist()
            if [e.filename for e in entries] != names:
                raise ValueError("entry order or paths changed")
            for a, b, digest in zip(src_data, entries, hashes):
                for field in ("file_size", "CRC", "external_attr", "create_system", "date_time"):
                    if getattr(a, field) != getattr(b, field):
                        raise ValueError(f"{field} changed for {a.filename}")
                if b.compress_type != ZIP_STORED:
                    raise ValueError(f"not STORE: {b.filename}")
                with verify.open(b) as stream:
                    if _read_digest(stream) != digest:
                        raise ValueError(f"content changed: {b.filename}")
        # link is atomic and refuses to clobber a competing result.
        os.link(temp, destination)
    finally:
        temp.unlink(missing_ok=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=Path)
    p.add_argument("destination", type=Path)
    args=p.parse_args()
    repack(args.source, args.destination)
