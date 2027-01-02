import runpy
from pathlib import Path
verify=runpy.run_path(str(Path(__file__).resolve().parents[1] / "Tools/verify_rgbd_evidence.py"))["verify"]
def row(event, **fields): return dict(capture_trip="sample",event="capture."+event,**fields)
def pair(t):
    return row("rgbd",source="avLocal",system_pip_confirmed="true",rgb_fresh="true",depth_fresh="true",registered_pose_fresh="false",
               rgb_monotonic_s=str(t),depth_monotonic_s=str(t+.001),app_state="background")
events=[row("native.starting"),row("system_pip_did_start"),pair(123.),pair(132.),row("release"),row("hardware_released")]
assert verify(events,"background-pairs").startswith("2 background")
assert verify([row("native.unsupported")],"declined").startswith("Rejected")
for bad in (events[:-1], events[1:], events[:3]+events[2:], events[:2]+[dict(events[2],app_state="active")]+events[3:],
            events[:2]+[dict(events[2],registered_pose_monotonic_s="123")]+events[3:], events[:2]+[row("system_pip_handoff_ended")]+events[2:]):
    try: verify(bad,"background-pairs")
    except ValueError: continue
    raise AssertionError("accepted invalid receipt")
print("PASS offline receipt validator distinguishes genuine in-background pairs, absent overlays, duplicates, missing stop fences, and nonregistered data (synthetic log fixtures only)")
