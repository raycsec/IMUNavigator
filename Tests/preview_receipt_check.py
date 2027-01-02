from pathlib import Path
import sys
import subprocess
import tempfile
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"Tools"))
from wait_preview_receipt import observation


class TestReceipt(unittest.TestCase):
    def setUp(self):
        temp=tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dir=Path(temp.name)
        self.write("depth.memory","56")
        self.write("depth.ready","ready")
        self.mark("foreground-window","gpu-history-complete")

    def write(self,name,value):
        (self.dir/name).write_text(value,encoding="utf-8")

    def mark(self,*stages):
        self.write("preview-audit.log","token|1234|depth\n"+"\n".join(stages)+"\n")

    def check(self,mode="depth",nonce="token",pid=1234,scene="depth"):
        return observation(self.dir,nonce,pid,scene,mode)[0]

    def test_all_required(self):
        self.assertTrue(self.check())
        for value in ("","0","-1","١","arbitrary","12001"):
            self.write("depth.memory",value)
            self.assertFalse(self.check())
        self.write("depth.memory","56")
        self.write("depth.ready","wrong")
        self.assertFalse(self.check())

    def test_foreground_is_not_gpu(self):
        self.mark("foreground-window","drawable-ready","gpu-live-only")
        self.assertTrue(self.check("window"))
        self.assertFalse(self.check())

    def test_never_accept_stale(self):
        for options in (dict(nonce="last"),dict(pid=900),dict(scene="memory")):
            self.assertFalse(self.check(**options))
        self.mark("root-attached","gpu-history-complete")
        self.assertFalse(self.check())

    def test_real_pid_success_dead_and_no_receipt_deadline(self):
        tool=Path(__file__).resolve().parents[1]/"Tools"/"wait_preview_receipt.py"
        owner=subprocess.Popen([sys.executable,"-c","import time;time.sleep(10)"])
        try:
            args=[sys.executable,str(tool),str(self.dir),"token",str(owner.pid),"depth","depth","--timeout","1"]
            r=subprocess.run(args,capture_output=True,timeout=4)
            self.assertNotEqual(r.returncode,0)
            self.assertIn(b"awaiting-current-launch",r.stderr)
            self.write("preview-audit.log",f"token|{owner.pid}|depth\nforeground-window\ngpu-history-complete\n")
            self.assertEqual(subprocess.run(args,capture_output=True,timeout=4).returncode,0)
        finally:
            owner.terminate();owner.wait(timeout=4)
        self.assertNotEqual(subprocess.run(args,capture_output=True,timeout=4).returncode,0)

    def test_error_rejects_even_existing_success(self):
        self.write("depth.error","command not completed")
        with self.assertRaises(RuntimeError): self.check()

if __name__=="__main__": unittest.main()
