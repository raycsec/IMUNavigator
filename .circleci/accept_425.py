"""CircleCI-only adapter for the unchanged 425 product. No signing, upload API or release."""
from __future__ import annotations

import hashlib
import json
import os
import platform
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from zipfile import ZipFile

PRODUCT = "ff1216f558ef024d90f18c965161d6ce26b07acf"
TREE = "d9cd7a100e12d73860f6e890099d2e4c14badfa1"
BASE = "a5ca706f5daa359063fa73762ea23f4b4097ebca"
WORKFLOW_SHA = "761ad199d58ec421b0b197cd12b3561803f9fb57cf220bdc30feda54e87166f8"
# These are hashes of the ORIGINAL GitHub 'run' strings, parsed independently with YAML.
GATE_HASH = {
    "replay": "b035f9378a53fa71d3296dfbeaa99312f5055f33da87f6edd0b9b79df578e5eb",
    "presentation": "ff9dd730b9d95f1c0ca3ce0d972d4abf01a1f90faaef8f46205a453a380a14ad",
    "history": "53efd4ad00755b342b4915b1aee3d74226860f214857c43a72b5eb041e962a77",
    "model": "7becd82ef74a591d05e92105188ee71629bc9d60da4d1dbd9f5ddc77b099af02",
    "device": "4a6767b7129ad6e87b60ef1ac333e78c563f50d8777b7d61c6feb7b7d68c83b7",
    "paired": "49c7fad6ce72d659edcd6784b51c6e259af806c7a0afe4c2d25e08e98f8a6f92",
    "simulator": "25b91db64d66251ef319301f52546d68d3724c0d68f7b918691e2a438ac7ffe7",
    "ui": "a9a6765ceb2eba61681ba52b3b34ad86a2b9b5a775d0ca2fb80aba0c1ae73069",
    "package": "75678712bf853defda72110d989727fd9a603756ad51a43b238a63a52f122ad4",
}
GATES = tuple(GATE_HASH)
MINUTES = {"presentation": 5, "history": 5, "model": 5, "paired": 9, "simulator": 28, "ui": 30}
PNG = ('startup.png', 'hud.png', 'hud-en.png', 'memory.png', 'memory-en.png', 'ready.png', 'ready-en.png', 'archive.png', 'archive-en.png', 'models.png', 'models-en.png', '2d.png', 'settings.png', 'history.png', 'activity.png', 'depth.png', 'return.png', 'settings-en.png', 'history-en.png', 'return-en.png', 'controls.png', 'controls-en.png', 'activity-en.png')
IPA = ("IMUNavigator_Unsigned.ipa", "IMUNavigator_Feather_STORE.ipa")
ROOT = Path("/tmp/imu425-ci")
SRC, OUT, RUNTIME = (ROOT / n for n in ("product", "evidence", "runtime"))


def require(condition, why):
    if not condition:
        raise ValueError(why)


def sha_file(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def write_json(path, obj):
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n")


def workflow_gates(path):
    """Exact immutable workflow, not a general-purpose YAML runner."""
    raw = path.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == WORKFLOW_SHA, "unexpected GitHub workflow bytes")
    result = {}
    for block in raw.decode().split("\n  release:\n")[0].split("\n      - ")[1:]:
        id_match = re.search(r"^        id: (\w+)$", block, re.M)
        if not id_match or id_match[1] == "sdk":
            continue
        name = id_match[1]
        literal = re.search(r"^        run: (.+)$", block, re.M)
        require(literal is not None, f"{name}: run missing")
        if literal[1] == "|":
            lines = block[literal.end():].lstrip("\n").splitlines()
            require(all(not s or s.startswith(" " * 10) for s in lines), "changed block indentation")
            body = "\n".join(s[10:] for s in lines).rstrip("\n") + "\n"
        else:
            body = literal[1]
        require(hashlib.sha256(body.encode()).hexdigest() == GATE_HASH.get(name),
                f"{name}: run body changed")
        result[name] = body
    require(tuple(result) == GATES, "missing, extra or reordered original gates")
    return result


def simulator_capture_command(original, worktree):
    """Keep the executable, device, scene loop and assertions; qualify only the two output argv."""
    require(hashlib.sha256(original.encode()).hexdigest() == GATE_HASH["simulator"],
            "unknown simulator gate, refusing screenshot path translation")
    target = worktree.resolve(strict=True)
    require(target.is_dir() and not any(os.path.lexists(target / n) for n in PNG),
            "screenshot output needs a fresh worktree without prior images")
    # Fail before launching the app if the host destination itself isn't writable.
    with tempfile.TemporaryFile(dir=target) as probe:
        probe.write(b"1"); probe.flush()
    before = ('xcrun simctl io "$id" screenshot startup.png',
              'xcrun simctl io "$id" screenshot "$scene.png"')
    after = ('xcrun simctl io "$id" screenshot "$CI_CAPTURE_DIR/startup.png"',
             'xcrun simctl io "$id" screenshot "$CI_CAPTURE_DIR/$scene.png"')
    require(all(original.count(old) == 1 for old in before) and
            original.count('xcrun simctl io "$id" screenshot ') == 2 and
            all(new not in original for new in after), "unexpected screenshot capture layout")
    effective = original.replace(before[0], after[0]).replace(before[1], after[1])
    return effective, str(target)


def capture_record(path):
    # Each file must be freshly created by the actual simctl process in this run.
    require(path.is_file() and not path.is_symlink(), "missing screenshot: " + path.name)
    with path.open("rb") as f:
        head = f.read(24)
    require(len(head) == 24 and head[:16] == bytes.fromhex("89504e470d0a1a0a0000000d49484452")
            and path.stat().st_size > 33, "not a PNG screenshot: " + path.name)
    width, height = (int.from_bytes(head[i:i+4], "big") for i in (16, 20))
    require(width > 0 and height > 0, "invalid screenshot size: " + path.name)
    return {"width": width, "height": height, "bytes": path.stat().st_size, "sha256": sha_file(path)}


def short(*args, env, cwd=SRC, seconds=30):
    return subprocess.check_output(args, cwd=cwd, env=env, timeout=seconds, text=True).strip()


def bounded(args, *, cwd, env, deadline, log):
    """Run a phase in its own process group; preserve complete stdout/stderr on every exit."""
    remain = deadline - time.monotonic()
    if remain <= 0:
        raise TimeoutError("job's work deadline passed before phase start")
    with log.open("wb") as stream:
        proc = subprocess.Popen(args, cwd=cwd, env=env, stdout=stream, stderr=subprocess.STDOUT,
                                start_new_session=True)
        try:
            while True:
                remain = deadline - time.monotonic()
                if remain <= 0:
                    raise TimeoutError(log.name + " exceeded work deadline")
                try:
                    rc = proc.wait(timeout=min(40, remain))
                except subprocess.TimeoutExpired:
                    print(f"  {log.name}: working; {int(max(0,remain-40))}s remaining in phase", flush=True)
                    continue
                if rc:
                    raise subprocess.CalledProcessError(rc, [log.name])
                return
        finally:
            if proc.poll() is None:
                try:
                    os.killpg(proc.pid, signal.SIGTERM)
                    try:
                        proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        pass
                    # The shell can exit before an xcodebuild child accepts SIGTERM.
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                except ProcessLookupError:
                    pass
                proc.wait(timeout=3)


def find_result(log, tmp):
    """Original test script prints its mktemp owner directory; do not change simulator TMPDIR."""
    if not log.is_file():
        return None
    with log.open(errors="replace") as stream:
        paths = [m[1] for line in stream if (m := re.fullmatch(
            r"Slider UI test results in (.+)", line.rstrip("\r\n")))]
    if not paths:
        return None
    require(len(paths) == 1, "ambiguous native result path")
    owner = Path(paths[0])
    require(owner.is_absolute() and not owner.is_symlink() and
            re.fullmatch(r"raysec-slider\.[A-Za-z0-9]{8}", owner.name) and
            owner.resolve().parent == Path(tmp).resolve(), "native result outside this run's temp directory")
    bundle = owner / "Slider.xcresult"
    return bundle if bundle.is_dir() and not bundle.is_symlink() else None


def ui_names(script):
    methods = re.findall(r"-only-testing:SliderUITests/SliderUITests/(test\w+)", script)
    require(len(methods) == len(set(methods)) == 12, "expected exact 12 distinct original XCTest methods")
    return set(methods)


def check_ui(summary, details, required, simulator_id):
    require(summary.get("result") == "Passed" and summary.get("passedTests") == 12
            and summary.get("totalTestCount") == 12 and summary.get("failedTests") == 0
            and summary.get("skippedTests") == 0 and summary.get("expectedFailures", 0) == 0,
            "XCTest summary not 12 passed/0 failed/0 skipped")
    devices = summary.get("devicesAndConfigurations", [])
    require(len(devices) == 1, "ambiguous XCTest device")
    # SDK 26.4 is not the simulated device's OS version. This pinned VM ran
    # iOS 26.4.1 (23E254a), independently recorded in the result's destination.
    # A changed runtime needs a new review, not a prefix match on the SDK version.
    require(isinstance(simulator_id, str) and
            re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", simulator_id),
            "invalid selected simulator identifier")
    config = devices[0]
    device = config["device"]
    expected = {"architecture": "arm64", "deviceId": simulator_id,
                "deviceName": "iPhone 17 Pro", "modelName": "iPhone 17 Pro",
                "platform": "iOS Simulator", "osVersion": "26.4.1", "osBuildNumber": "23E254a"}
    for field, value in expected.items():
        require(device.get(field) == value, f"xcresult device mismatch: {field}")
    require(all(config.get(field) == count for field, count in
                (("passedTests", 12), ("failedTests", 0), ("skippedTests", 0), ("expectedFailures", 0))),
            "per-device XCTest counts differ from summary")
    actual = []
    def visit(obj):
        if isinstance(obj, list):
            for x in obj:
                visit(x)
        elif isinstance(obj, dict):
            if obj.get("nodeType") == "Test Case":
                # From xcresulttool's own test node, not stdout/test source.
                name = str(obj.get("name", "")).removesuffix("()")
                require(obj.get("result") == "Passed", f"method not passed: {name}")
                actual.append(name)
            visit(obj.get("children", []))
    visit(details.get("testNodes", []))
    require(len(actual) == 12 and set(actual) == required, "result method names differ from requested suite")
    return {field: device[field] for field in expected}


def observe_ab(path):
    r = json.loads(path.read_text())
    require((r.get("candidate"), r.get("baseline")) == (PRODUCT, BASE), "Core ML source pair mismatch")
    runs = r["runs"]
    require(len(runs) == 24 and all(len(z["A"]["samples"]) == len(z["B"]["samples"]) == 13 for z in runs),
            "incomplete real Core ML A/B report")
    want = {(i, model, policy) for i in range(1, 5)
            for model in ("ronin", "tartan-walk", "tartan-ride") for policy in ("CPU", "CPU_ANE_ALLOWED")}
    require({(x["pair"],x["model"],x["policy"]) for x in runs} == want and
            all(x["order"] == ("AB" if x["pair"] % 2 else "BA") for x in runs),
            "wrong A/B groups or order")
    return {"report_sha256": sha_file(path), "pairs": len(runs), "compared_windows": len(runs)*13,
            "max_abs_mps": max(z["maxAbsErrorMps"] for z in runs),
            "host": r["hostModel"], "xcode": r["xcode"], "ane_on_physical_phone": "not tested"}


def check_pair(src):
    report = {}
    sums = (src / "SHA256SUMS.txt").read_text().splitlines()
    require(len(sums) == 2, "missing/wrong checksum list")
    for name in IPA:
        path = src / name
        sha = sha_file(path)
        require(f"{sha}  {name}" in sums, "package checksum mismatch")
        with ZipFile(path) as pkg:
            for prefix in ("Payload/IMUNavigator.app/",
                           "Payload/IMUNavigator.app/PlugIns/INSLiveActivityExtension.appex/"):
                pl = plistlib.loads(pkg.read(prefix + "Info.plist"))
                require((pl["CFBundleShortVersionString"], pl["CFBundleVersion"]) == ("4.2.5", "425"),
                        "version or build does not equal intended product")
        report[name] = {"bytes": path.stat().st_size, "sha256": sha}
    return report


def main():
    # Include setup/fetch time. Stop native work by 52m; retained evidence by 56m.
    # Platform's Free plan 60m cap is independent and the last four minutes are for artifact upload.
    elapsed_bc = time.time() - int((ROOT / "start").read_text())
    require(0 <= elapsed_bc < 52*60, "invalid setup clock or expired budget")
    start = time.monotonic() - elapsed_bc
    deadline = start + 52*60
    collect_deadline = start + 56*60
    for d in (OUT / "logs", RUNTIME):
        d.mkdir(exist_ok=False)
    # Do not pass CI/connector credentials to build/test children or xcresult logs.
    env = {k:os.environ[k] for k in ("PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR")
           if k in os.environ}
    env.update(RUNNER_TEMP=str(RUNTIME), GITHUB_OUTPUT=str(RUNTIME / "package-output"), CI="true",
               GIT_TERMINAL_PROMPT="0", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null",
               GIT_ASKPASS="/usr/bin/false", PYTHONDONTWRITEBYTECODE="1")
    record = {"schema": 1, "state": "running", "target": PRODUCT, "target_tree": TREE,
              "base_ab": BASE, "config_commit": os.environ["CONFIG_COMMIT"], "image": "26.4.1",
              "phases": [], "hardware_claims": "Mac VM and simulator only; no real phone/ANE/PiP claims"}
    xcresult = None
    body_ok = False
    capture_started = False
    try:
        require(short("git", "rev-parse", "HEAD", env=env) == PRODUCT and
                short("git", "rev-parse", "HEAD^{tree}", env=env) == TREE, "product/source mismatch")
        require(not short("git","status","--porcelain","--untracked-files=all",env=env), "dirty product input")
        require(platform.system() == "Darwin" and platform.machine() == "arm64", "not an arm64 Mac")
        xcode = short("xcodebuild", "-version", env=env)
        require(xcode.splitlines() == ["Xcode 26.4.1", "Build version 17E202"], "not pinned Xcode: "+xcode)
        dev_sdk = short("xcrun","--sdk","iphoneos","--show-sdk-version",env=env)
        sim_sdk = short("xcrun","--sdk","iphonesimulator","--show-sdk-version",env=env)
        require((dev_sdk,sim_sdk) == ("26.4","26.4"), "wrong SDKs")
        sims = json.loads(short("xcrun","simctl","list","devices","available","-j",env=env,seconds=90))
        runtime_id = "com.apple.CoreSimulator.SimRuntime.iOS-26-4"
        sims = [x for x in sims["devices"].get(runtime_id,[]) if x["name"] == "iPhone 17 Pro" and x["isAvailable"]]
        require(len(sims)==1, "exactly one available iOS 26.4 iPhone 17 Pro required")
        env["SIMULATOR_ID"] = sims[0]["udid"]
        record.update(xcode=xcode, arch=platform.machine(), iphoneos=dev_sdk, iphonesimulator=sim_sdk,
                      simulator={"model":sims[0]["name"], "runtime": runtime_id, "udid": env["SIMULATOR_ID"]})
        scripts = workflow_gates(SRC / ".github/workflows/build.yml")
        for name, body in scripts.items():
            print("Running original gate:", name, flush=True)
            phase = {"id":name, "command_sha256":GATE_HASH[name], "status":"running"}
            t = time.monotonic()
            record["phases"].append(phase); write_json(OUT/"receipt.json", record)
            try:
                effective, phase_env = body, env
                if name == "simulator":
                    effective, capture_dir = simulator_capture_command(body, SRC)
                    phase_env = {**env, "CI_CAPTURE_DIR": capture_dir}
                    phase.update(effective_sha256=hashlib.sha256(effective.encode()).hexdigest(),
                                 path_translation="two simctl output operands made absolute; original 23 names",
                                 capture_dir=capture_dir)
                    capture_started = True
                bounded(["/bin/bash","-eo","pipefail","-c",effective],cwd=SRC,env=phase_env,
                        deadline=min(deadline,t+MINUTES.get(name,52)*60),log=OUT/"logs"/(name+".log"))
                if name == "paired":
                    src = RUNTIME/"phone-model-ab.json"
                    record["coreml"] = observe_ab(src)
                    shutil.copyfile(src, OUT/src.name)
                elif name == "simulator":
                    record["screenshots"] = {n: capture_record(SRC/n) for n in PNG}
                elif name == "ui":
                    xcresult = find_result(OUT/"logs"/"ui.log", env.get("TMPDIR", "/tmp"))
                    require(xcresult is not None, "missing original Apple result bundle")
                    details = json.loads(short("xcrun","xcresulttool","get","test-results","tests",
                                               "--path", str(xcresult), env=env,seconds=60))
                    summary = json.loads((RUNTIME/"imu-ui-evidence"/"summary.json").read_text())
                    # Archive the original Apple method tree even if identity validation fails.
                    write_json(OUT/"xctest-methods.json", details)
                    destination = check_ui(summary, details, ui_names((SRC/"Tools/ui_test.sh").read_text()),
                                           env["SIMULATOR_ID"])
                    record["ui"] = {"passed":12,"failed":0,"skipped":0,"device":destination}
                elif name == "package":
                    record["packages"] = check_pair(SRC)
                phase["status"] = "passed"
            except Exception:
                phase["status"] = "failed"
                raise
            finally:
                phase["seconds"] = round(time.monotonic()-t, 3)
                write_json(OUT/"receipt.json", record)
        body_ok = True
    except Exception as exc:
        record["error"] = str(exc)
        print("Acceptance failed:", repr(exc), file=sys.stderr)
    finally:
        try:
            shots = [SRC/n for n in PNG if capture_started and (SRC/n).is_file() and not (SRC/n).is_symlink()]
            if shots:
                dest = OUT/"simulator"; dest.mkdir()
                for p in shots:
                    target = dest/p.name
                    shutil.copyfile(p,target)
                    if "screenshots" in record:
                        require(sha_file(target) == record["screenshots"][p.name]["sha256"],
                                "archived screenshot differs: " + p.name)
            ui_out = RUNTIME/"imu-ui-evidence"
            if ui_out.is_dir():
                shutil.copytree(ui_out, OUT/"imu-ui-evidence")
            xcresult = find_result(OUT/"logs"/"ui.log", env.get("TMPDIR", "/tmp"))
            if xcresult is not None:
                # Package only the synthetic xcresult; never DerivedData, HOME, git or signing material.
                target = OUT/"Slider.xcresult.zip"
                bounded(["/usr/bin/ditto","-c","-k","--keepParent",str(xcresult),str(target)],
                        cwd=SRC,env=env,deadline=collect_deadline,log=OUT/"logs"/"xcresult-archive.log")
                record["xcresult"] = {"bytes": target.stat().st_size, "sha256": sha_file(target)}
            if body_ok:
                require(record.get("xcresult",{}).get("bytes",0) > 0,"full xcresult not saved")
                # No IPA enters the artifact path before all gates AND the original result have passed.
                stage = ROOT/"verified-unsigned"; stage.mkdir()
                for n in (*IPA,"SHA256SUMS.txt"):
                    shutil.copyfile(SRC/n, stage/n)
                require(check_pair(stage) == record["packages"],"copied artifact changed")
                stage.rename(OUT/"verified-unsigned")
                record["state"] = "passed"
        except Exception as exc:
            record["evidence_error"] = str(exc)
            print("Evidence incomplete:", repr(exc), file=sys.stderr)
        if record["state"] != "passed": record["state"] = "failed"
        write_json(OUT/"receipt.json",record)
    return 0 if record["state"]=="passed" else 1


if __name__ == "__main__":
    sys.exit(main())
