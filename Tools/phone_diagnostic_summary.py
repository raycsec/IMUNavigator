"""Summarize an explicitly selected local IMUNavigator diagnostics ZIP; no network.

Outputs aggregate counters only, never file names, raw events or location/time
series. Samples record sensor-to-log timing, NOT screen latency or ANE activity.
"""
import argparse, json, math, re
from pathlib import Path, PurePosixPath
from zipfile import ZipFile
from collections import Counter, defaultdict

MAX_TOTAL=128*1024*1024
MAX_ROWS=400_000
MAX_LINE=64*1024
NAME=re.compile(r"(\d+_[A-Fa-f0-9-]{36})_(\d{6})\.jsonl$")
COUNTERS=("tartan_count","ronin_count","tartan_applied_s","ronin_applied_s")


def number(row,key):
    try:
        v=float(row[key])
        return v if math.isfinite(v) and v>=0 else None
    except (ValueError,TypeError,KeyError,OverflowError): return None


def percentile_summary(values):
    if not values: return None
    values.sort()
    def pick(q): return round(values[max(0,math.ceil(q*len(values))-1)],3)
    return {"count":len(values),"p50":pick(0.5),"p95":pick(0.95),"max":round(values[-1],3)}


def summarize(path):
    lag=[]; hz=[]; phase=Counter(); count=Counter()
    changes=defaultdict(float); comparable=Counter(); resets=Counter()
    with ZipFile(path) as z:
        selected=[]
        for info in z.infolist():
            m=NAME.fullmatch(PurePosixPath(info.filename).name)
            if m: selected.append((m[1],int(m[2]),info))
        if not selected: raise ValueError("No recognizable IMUNavigator diagnostics segments")
        if len(selected)>4096 or sum(i.file_size for _,_,i in selected)>MAX_TOTAL:
            raise ValueError("Diagnostics exceed analysis limits")
        if len({(s,n) for s,n,_ in selected})!=len(selected): raise ValueError("Duplicate session segment")
        prev_session=None; prev={}
        for session,_,info in sorted(selected,key=lambda x:(x[0],x[1])):
            if session!=prev_session:
                count["sessions"]+=1; prev.clear(); prev_session=session
            with z.open(info) as f:
                while True:
                    line=f.readline(MAX_LINE+1)
                    if not line: break
                    if len(line)>MAX_LINE: raise ValueError("Oversized diagnostics record")
                    count["records"]+=1
                    if count["records"]>MAX_ROWS: raise ValueError("Too many records")
                    try: r=json.loads(line)
                    except (ValueError,UnicodeDecodeError): count["malformed"]+=1; continue
                    if not isinstance(r,dict): count["malformed"]+=1; continue
                    if r.get("event") not in ("state","sample"): continue
                    count["samples"]+=1
                    t=number(r,"sensor_s"); end=number(r,"uptime_s")
                    if t is not None and end is not None:
                        dt=end-t
                        if dt >= -0.001: lag.append(max(0,dt)*1000)
                        else: count["noncomparable_clocks"]+=1
                    f_hz=number(r,"imu_hz")
                    if f_hz is not None: hz.append(f_hz)
                    if r.get("background") in ("true","false"): phase["background" if r["background"]=="true" else "foreground"]+=1
                    for k in COUNTERS:
                        v=number(r,k)
                        if v is None: continue
                        if k in prev and v>=prev[k]:
                            comparable[k]+=1; changes[k]+=v-prev[k]
                        elif k in prev: resets[k]+=1
                        prev[k]=v
    return {"schema":1,"sessions":count["sessions"],"records":count["records"],
            "samples":count["samples"],"malformed_records":count["malformed"],
            "sample_to_log_call_ms":percentile_summary(lag),"noncomparable_clock_samples":count["noncomparable_clocks"],
            "imu_hz":percentile_summary(hz),"sample_context":dict(phase),
            "observed_counter_increase":{k:round(changes[k],4) if comparable[k] else None for k in COUNTERS},
            "counter_resets":dict(resets),
            "limitations":["No ground-truth speed or position","No screen latency measurement",
                           "Core ML backend policy does not prove ANE execution",
                           "Counts describe recorded samples, not wall-time fractions; unobserved intervals and starts may be missing"]}


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__);p.add_argument("diagnostics_zip",type=Path)
    print(json.dumps(summarize(p.parse_args().diagnostics_zip),ensure_ascii=False,indent=2))
