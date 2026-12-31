#!/usr/bin/env python3
"""Real macOS b129/P-current Core ML wrapper acceptance: python3 Tools/phone_model_ab.py --report /tmp/phone-model-ab.json
Offline: needs b129 commit object (use fetch-depth: 0 in checkout), current checked-out candidate, Xcode.
--self-test on any platform tests comparison bookkeeping ONLY, not Core ML or Apple hardware.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import statistics
import subprocess
import sys
import tempfile

BASE = "ac8b4283d856a8799c6ba27a4dfcc84d13b67082"
WRAPPERS = ["IMUNavigator/Engine/RoNINModelWrapper.swift", "IMUNavigator/Engine/StreamingVelocity.swift",
            "IMUNavigator/Shared/Localization.swift"]
WEIGHTS = {"ronin":"RoNIN_Navigation","tartan-walk":"TartanVelocity","tartan-ride":"TartanVelocity"}
POLICIES = ("CPU", "CPU_ANE_ALLOWED")
# Preregistered numeric tolerances for output parity (m/s), not field accuracy.
ATOL, RTOL = 1e-4, 1e-4

def command(*args, cwd=None, timeout=120):
    return subprocess.check_output([str(a) for a in args], cwd=cwd, timeout=timeout)

def digest(data):
    return hashlib.sha256(data).hexdigest()

def check(ok, message):
    if not ok:
        raise ValueError(message)

def compare(a,b,model,policy,windows):
    for result in [a,b]:
        check((result["model"],result["policy"]) == (model,policy), "wrong model/policy")
        check(result["loads"] and result["loads"][0] == policy, "load trace missing requested policy")
        check(len(result["samples"]) == windows, "wrong window count")
        check(len(result["inputSHA256"]) == 64, "missing fingerprint")
    check(a["inputSHA256"] == b["inputSHA256"], "different test inputs")
    error = 0.0
    comparable = True
    for i,(x,y) in enumerate(zip(a["samples"],b["samples"])):
        check(x["window"] == i == y["window"], "unpaired windows")
        check(all(math.isfinite(row["milliseconds"]) and row["milliseconds"]>0 for row in [x,y]), "invalid elapsed time")
        comparable &= x["explicitCPUFallback"] == y["explicitCPUFallback"]
        check(len(x["velocity"]) == len(y["velocity"]) == (2 if model=="ronin" else 3), "wrong output shape")
        for u,v in zip(x["velocity"],y["velocity"]):
            check(math.isfinite(u) and math.isfinite(v) and abs(v-u)<=ATOL+RTOL*abs(u),
                  f"non-equivalent output {model} {policy} window={i}: {u}, {v}")
            error = max(error,abs(v-u))
    return error, comparable

def summarize(runs):
    out = {}
    for model in WEIGHTS:
        for policy in POLICIES:
            group = [r for r in runs if r["model"] == model and r["policy"] == policy]
            if not group:
                continue
            d = {}
            for phase in ["processFirst","warmMedian"]:
                av, bv, ratios = [], [], []
                for r in group:
                    a,b = r["A"]["samples"],r["B"]["samples"]
                    def ms(rows):
                        return rows[0]["milliseconds"] if phase=="processFirst" else statistics.median(x["milliseconds"] for x in rows[1:])
                    av.append(ms(a)); bv.append(ms(b))
                    if r["equivalentBackend"]:
                        ratios.append(av[-1]/bv[-1])
                d[phase] = {"aMedianMs":statistics.median(av),"bMedianMs":statistics.median(bv),
                            "comparablePairs":len(ratios),"candidateWins":sum(r>1 for r in ratios),
                            "medianPairedTimeRatioAOverB":statistics.median(ratios) if len(ratios)==len(group) else None}
            d["maxAbsErrorMps"] = max(r["maxAbsErrorMps"] for r in group)
            out[model+"/"+policy] = d
    return out

def selftest():
    from copy import deepcopy
    model,policy,n = "ronin","CPU_ANE_ALLOWED",3
    a = dict(model=model,policy=policy,inputSHA256="0"*64,loads=[policy],
             samples=[dict(window=i,milliseconds=1+i,velocity=[1.23,0.1],explicitCPUFallback=False) for i in range(n)])
    b=deepcopy(a)
    for row in b["samples"]: row["milliseconds"] /= 2
    assert compare(a,b,model,policy,n)==(0.0,True)
    run=dict(model=model,policy=policy,A=a,B=b,maxAbsErrorMps=0,equivalentBackend=True)
    assert summarize([run])[model+"/"+policy]["warmMedian"]["medianPairedTimeRatioAOverB"]==2
    b["samples"][-1]["explicitCPUFallback"] = True
    assert compare(a,b,model,policy,n)==(0.0,False)
    b["samples"][-1]["velocity"][0] += 1
    try: compare(a,b,model,policy,n)
    except ValueError: pass
    else: raise AssertionError("parity failure was not detected")
    print("PASS synthetic reporter fixture only: paired timing, fallback discrimination, changed output rejection")

def run(args):
    check(sys.platform=="darwin", "Real measurements require macOS/Xcode. Use --self-test for report tests.")
    root=Path(__file__).resolve().parents[1]
    def git(*a): return command("git",*a,cwd=root)
    command("git","cat-file","-e",BASE+"^{commit}",cwd=root)
    head=git("rev-parse","HEAD").decode().strip()
    weights={}
    for name in sorted(set(WEIGHTS.values())):
        rel=f"IMUNavigator/{name}.mlmodel"
        data=(root/rel).read_bytes()
        check(data==git("show",f"{BASE}:{rel}") and data==git("show",f"{head}:{rel}"),f"weights differ: {name}")
        weights[name]=digest(data)
    result={"schema":1,"baseline":BASE,"candidate":head,"weightsSHA256":weights,
            "os":platform.platform(),"hostModel":command("sysctl","-n","hw.model").decode().strip(),
            "xcode":command("xcodebuild","-version").decode().strip(),
            "swift":command("xcrun","swiftc","--version").decode().strip(),
            "method":"Sequential AB/BA on one Mac; first request per fresh process vs warm windows. OS caches are not flushed. CPU_ANE_ALLOWED is permission, not ANE operator or iPhone proof.",
            "atolMps":ATOL,"rtol":RTOL,"runs":[]}
    with tempfile.TemporaryDirectory(prefix="imu-phone-model-ab-") as temp:
        d=Path(temp)
        for name in weights:
            command("xcrun","coremlcompiler","compile",root/"IMUNavigator"/(name+".mlmodel"),d)
            check((d/(name+".mlmodelc")).is_dir(),"missing compiled model")
        for tag,commit in [("A",BASE),("B",head)]:
            src=d/tag;src.mkdir()
            for f in WRAPPERS:
                (src/Path(f).name).write_bytes(git("show",f"{commit}:{f}"))
            command("xcrun","swiftc","-O","-parse-as-library","-target",platform.machine()+"-apple-macos15.0",
                    *sorted(src.glob("*.swift")),root/"Tests/PhoneModelABProbe.swift","-o",d/("run"+tag))
        for pair in range(args.pairs):
            order="AB" if pair%2==0 else "BA"
            for model,name in WEIGHTS.items():
                for policy in POLICIES:
                    r=dict(pair=pair+1,order=order,model=model,policy=policy)
                    for tag in order:
                        raw=command(d/("run"+tag),model,policy,d/(name+".mlmodelc"),args.windows,timeout=60)
                        r[tag]=json.loads(raw)
                    error,match=compare(r["A"],r["B"],model,policy,args.windows)
                    r.update(maxAbsErrorMps=error,equivalentBackend=match)
                    result["runs"].append(r)
            print(f"Verified paired block {pair+1}/{args.pairs} ({order})",file=sys.stderr,flush=True)
    result["summary"]=summarize(result["runs"])
    text=json.dumps(result,indent=2)
    if args.report: Path(args.report).write_text(text+"\n")
    print(json.dumps(result["summary"],indent=2) if args.report else text)

if __name__=="__main__":
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--pairs",type=int,choices=[2,4,6,8],default=4)
    ap.add_argument("--windows",type=int,choices=range(3,66),default=13)
    ap.add_argument("--report")
    ap.add_argument("--self-test",action="store_true")
    args=ap.parse_args()
    if args.self_test:selftest()
    else:run(args)
