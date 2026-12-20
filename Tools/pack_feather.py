"""Repack a verified IMUNavigator IPA, preserving all bundle bytes and modes."""
import hashlib
import plistlib
import re
import stat
import sys
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_STORED

ROOT = 'Payload/IMUNavigator.app/'


def repack(source, target):
    with ZipFile(source) as original:
        files = original.infolist()
        info = plistlib.loads(original.read(ROOT + 'Info.plist'))
        version = info['CFBundleShortVersionString']
        assert info['CFBundleIdentifier'] == 'com.raysec.IMUNavigator'
        assert re.fullmatch(r'\d+\.\d+\.\d+', version)
        assert len(files) == len({entry.filename.casefold() for entry in files})
        assert sum(entry.file_size for entry in files) < 256 * 1024**2
        first = ['Payload/', ROOT, ROOT + 'Info.plist', ROOT + info['CFBundleExecutable']]
        for entry in files:
            name = entry.filename
            assert name == 'Payload/' or name.startswith(ROOT)
            assert name.isascii() and '\\' not in name and ':' not in name
            assert not set(name.rstrip('/').split('/')) & {'', '.', '..'}
            assert not entry.flag_bits & 1 and not stat.S_ISLNK(entry.external_attr >> 16)
            assert entry.is_dir() or entry.file_size > 0

        target.mkdir(parents=True, exist_ok=True)
        output = target / f'IMUNavigator-{version}-Feather.ipa'
        assert output.resolve() != source.resolve()
        assert not output.is_symlink()
        def ordering(entry):
            path = entry.filename
            return (first.index(path) if path in first else 4, path.startswith(ROOT+'PlugIns/'), path)

        with ZipFile(output, 'w', allowZip64=False) as clean:
            for old in sorted(files, key=ordering):
                entry = ZipInfo(old.filename, date_time=(2001, 1, 1, 0, 0, 0))
                entry.create_system = 3
                entry.compress_type = ZIP_STORED
                entry.external_attr = old.external_attr
                clean.writestr(entry, original.read(old))
        with ZipFile(output) as clean:
            assert clean.namelist()[:4] == first
            assert set(clean.namelist()) == set(original.namelist())
            for old in files:
                entry = clean.getinfo(old.filename)
                assert not entry.extra and not entry.flag_bits and entry.compress_type == ZIP_STORED
                assert entry.external_attr == old.external_attr and entry.CRC == old.CRC
                assert clean.read(entry) == original.read(old)
    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    output.with_suffix('.ipa.sha256').write_bytes(f'{digest}  {output.name}\n'.encode('ascii'))
    print('PASS identical app files, modes and CRCs;', output.name, output.stat().st_size, digest)


if __name__ == '__main__':
    repack(Path(sys.argv[1]), Path(sys.argv[2]))
