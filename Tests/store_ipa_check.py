"""Portable packaging regression: ordinary compressed IPA fixture -> import-friendly STORE."""
from pathlib import Path
import sys, tempfile, unittest, warnings
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo, BadZipFile
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Tools"))
from store_ipa import canonical_extra, repack

class StoreTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        self.addCleanup(self.t.cleanup)
        d=Path(self.t.name)
        self.src=d/"source.ipa"; self.dst=d/"stored.ipa"
        self.base="Payload/Fixture.app/"
        with ZipFile(self.src,"w",compression=ZIP_DEFLATED) as z:
            z.comment=b"fixture"
            z.writestr(self.base,"")
            i=ZipInfo(self.base+"Fixture",(2020,1,1,0,0,0))
            i.compress_type=ZIP_DEFLATED; i.external_attr=0o100755<<16
            z.writestr(i,b"compiled synthetic contents"*10000)
            z.writestr(self.base+"地图库.txt","个人步行回溯".encode())
            link=ZipInfo(self.base+"symlink"); link.external_attr=0o120777<<16
            z.writestr(link,b"Fixture")
    def test_roundtrip(self):
        repack(self.src,self.dst)
        with ZipFile(self.src) as a, ZipFile(self.dst) as b:
            self.assertEqual(a.namelist(),b.namelist()); self.assertEqual(a.comment,b.comment)
            for x,y in zip(a.infolist(),b.infolist()):
                self.assertEqual(a.read(x),b.read(y)); self.assertEqual(y.compress_type,ZIP_STORED)
                self.assertEqual(x.external_attr,y.external_attr)
        self.assertFalse(list(self.dst.parent.glob(".store-ipa-*")))
    def test_central_unix_time_metadata_to_local(self):
        import struct
        unchanged=b"ux"+struct.pack("<H",3)+b"abc"
        for flags in [1,3,5,7]:
            ut=b"UT"+struct.pack("<H",5)+bytes([flags])+b"1234"
            self.assertEqual(canonical_extra(unchanged+ut),unchanged+b"UT"+bytes([5,0,1])+b"1234")
        info=ZipInfo(self.base+"timestamp-fixture")
        info.extra=ut+unchanged
        with ZipFile(self.src,"a") as z: z.writestr(info,b"d")
        repack(self.src,self.dst)
        with ZipFile(self.dst) as z, self.dst.open("rb") as raw:
            dst=z.getinfo(info.filename)
            self.assertEqual(dst.extra,canonical_extra(info.extra))
            raw.seek(dst.header_offset);header=raw.read(30)
            n,e=struct.unpack_from("<HH",header,26);raw.read(n)
            self.assertEqual(raw.read(e),dst.extra)
            self.assertEqual(z.read(dst),b"d")
        for bad in [b"x",b"UT"+bytes([5,0,97])]:
            with self.assertRaises(ValueError):canonical_extra(bad)
    def test_no_clobber(self):
        self.dst.write_bytes(b"KEEP")
        with self.assertRaises(FileExistsError): repack(self.src,self.dst)
        self.assertEqual(self.dst.read_bytes(),b"KEEP")
        with self.assertRaises(ValueError): repack(self.src,self.src)
    def test_duplicates_and_corruption(self):
        with warnings.catch_warnings(), ZipFile(self.src,"a") as z:
            warnings.simplefilter("ignore",UserWarning); z.writestr(self.base+"Fixture","duplicate")
        with self.assertRaises(ValueError): repack(self.src,self.dst)
        self.src.write_bytes(b"not an archive")
        with self.assertRaises(BadZipFile): repack(self.src,self.dst)
        self.assertFalse(self.dst.exists()); self.assertFalse(list(self.dst.parent.glob(".store-ipa-*")))

if __name__=="__main__": unittest.main()
