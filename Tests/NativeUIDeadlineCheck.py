#!/usr/bin/env python3
"""Portable tests of deadline and case receipts, not native UI results."""
from pathlib import Path
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from native_ui_deadline import observations, run_bounded

assert run_bounded([sys.executable, "-c", "pass"], 3) == 0
assert run_bounded([sys.executable, "-c", "raise SystemExit(17)"], 3) == 17
assert run_bounded([sys.executable, "-c", "import time,signal; signal.signal(signal.SIGINT,signal.SIG_IGN); time.sleep(4)"], .2, grace=.1) == 124
with tempfile.TemporaryDirectory() as temp:
    log = Path(temp) / "native.log"
    log.write_text("""Test Case '-[SliderUITests.SliderUITests testOne]' started.
Test Case '-[SliderUITests.SliderUITests testOne]' passed (1 seconds).
Test Case '-[SliderUITests.SliderUITests testTwo]' failed (3 seconds).
Test Case '-[SliderUITests.SliderUITests testThree]' started.
Executed 3 tests with 1 failure
""")
    got = observations(log, ["testOne", "testTwo", "testThree", "testFour"])
    assert got["diagnosticOnly"] and len(got["observedResults"]) == 2
    assert got["withoutObservedResult"] == ["testFour", "testThree"]
    assert got["startedWithoutResult"] == ["testThree"] and not got["unexpectedNames"]
print("PASS UI subprocess success, failure and owned deadline; partial real-log classification (not acceptance)")
