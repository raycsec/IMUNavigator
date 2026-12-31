import json,sys,tempfile,unittest,zipfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Tools"))
from phone_diagnostic_summary import summarize
# Actual session ID filename is milliseconds + UUID (8-4-4-4-12)
H="1700000000_11111111-2222-3333-4444-555555555555"
J="1700000001_22222222-2222-3333-4444-555555555555"
def line(t,idx,applied):
 return json.dumps({"event":"sample","sensor_s":t,"uptime_s":t+.01,"imu_hz":"100","tartan_count":idx,"tartan_applied_s":applied,"background":"false","heading":"PRIVATE_MARKER","gnss":"PRIVATE_MARKER"})+"\n"
class PhoneSummary(unittest.TestCase):
 def test_real_export_shape_without_data_disclosure(self):
  with tempfile.TemporaryDirectory() as d:
   f=Path(d)/"log.zip"
   with zipfile.ZipFile(f,"w") as z:
    z.writestr(H+"_000001.jsonl",line(3,7,4)+line(4,0,0)+line(5,1,1))
    z.writestr("folder/"+H+"_000000.jsonl",line(1,4,2)+line(2,5,3)+"not-json\n")
    z.writestr(J+"_000000.jsonl",line(1,300,80))
   s=summarize(f)
   self.assertEqual(s["sessions"],2); self.assertEqual(s["samples"],6)
   self.assertEqual(s["sample_to_log_call_ms"]["p95"],10)
   self.assertEqual(s["observed_counter_increase"]["tartan_count"],4)
   self.assertEqual(s["observed_counter_increase"]["tartan_applied_s"],3)
   self.assertIsNone(s["observed_counter_increase"]["ronin_count"]); self.assertEqual(s["counter_resets"]["tartan_count"],1)
   self.assertEqual(s["malformed_records"],1); self.assertNotIn("PRIVATE_MARKER",json.dumps(s))
 def test_cross_session_counters_are_not_compared(self):
  with tempfile.TemporaryDirectory() as d:
   f=Path(d)/"log.zip"
   with zipfile.ZipFile(f,"w") as z:
    z.writestr(H+"_000000.jsonl",line(1,50,2)); z.writestr(J+"_000000.jsonl",line(4,52,3))
   self.assertIsNone(summarize(f)["observed_counter_increase"]["tartan_count"])
 def test_unknown_and_duplicate_file(self):
  with tempfile.TemporaryDirectory() as d:
   f=Path(d)/"log.zip"
   with zipfile.ZipFile(f,"w") as z:z.writestr("Private.csv","sensitive")
   with self.assertRaises(ValueError):summarize(f)
   with zipfile.ZipFile(f,"a") as z:
    for root in ["one","two"]:z.writestr(root+"/"+H+"_000000.jsonl","{}\n")
   with self.assertRaises(ValueError):summarize(f)
if __name__=="__main__":unittest.main()
