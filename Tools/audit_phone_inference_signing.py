#!/usr/bin/env python3
"""Read-only audit of a signed or unsigned IMUNavigator .app using macOS Apple tools.
No signing, installation, network requests, keychain enumeration, or private-key access.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys

KEY = "com.apple.developer.background-tasks.continued-processing.inference"

def classification(signed, claim, listed):
    if not signed: return "unsigned-no-effective-claim"
    if not claim: return "not-claimed-in-signature"
    if listed is False: return "claimed-but-not-listed-by-profile"
    if listed is None: return "claimed-profile-not-inspected"
    return "claimed-and-listed-not-a-device-test"

def self_check():
    for signed, claim, listed, expected in [
        (False,False,True,"unsigned-no-effective-claim"),
        (True,False,True,"not-claimed-in-signature"),
        (True,True,False,"claimed-but-not-listed-by-profile"),
        (True,True,None,"claimed-profile-not-inspected"),
        (True,True,True,"claimed-and-listed-not-a-device-test")]:
        assert classification(signed,claim,listed)==expected
    print("PASS synthetic claim/profile separation only; no signed-device validation")

def run(tool, *args):
    return subprocess.run([tool,*map(str,args)],timeout=25,capture_output=True,check=False,
                          env=dict(os.environ,LC_ALL="C",LANG="C"))

def inspect(path):
    if sys.platform!="darwin": raise ValueError("Actual signature audit needs Apple codesign on macOS")
    app=Path(path).resolve(strict=True)
    if app.suffix!=".app" or not app.is_dir(): raise ValueError("Expected a .app bundle")
    with (app/"Info.plist").open("rb") as f: info=plistlib.load(f)
    if info.get("CFBundleIdentifier")!="com.raysec.IMUNavigator": raise ValueError("Unexpected main app ID")
    code=run("/usr/bin/codesign","--display","--entitlements","-",app)
    # Only classify Apple's explicit unsigned diagnostic, not generic failure.
    signed=code.returncode==0
    if not signed and b"code object is not signed at all" not in code.stderr:
        raise ValueError("Could not determine signature state")
    if signed and run("/usr/bin/codesign","--verify","--strict",app).returncode:
        raise ValueError("Code signature verification failed")
    ents=plistlib.loads(code.stdout) if signed and code.stdout.strip() else {}
    if not isinstance(ents,dict): raise ValueError("Invalid entitlements plist")
    claim=ents.get(KEY) is True
    listed=None; valid_date=None
    profile=app/"embedded.mobileprovision"
    if profile.is_file():
        if profile.is_symlink() or profile.stat().st_size>16*1024*1024: raise ValueError("Unexpected profile input")
        cms=run("/usr/bin/security","cms","-D","-i",profile)
        if cms.returncode: raise ValueError("Embedded profile not decodable")
        p=plistlib.loads(cms.stdout)
        listed=p.get("Entitlements",{}).get(KEY) is True
        end=p.get("ExpirationDate")
        if isinstance(end,datetime.datetime):
            if end.tzinfo is None: end=end.replace(tzinfo=datetime.timezone.utc)
            valid_date=end>datetime.datetime.now(datetime.timezone.utc)
    return {"artifactSigned":signed,"codeSealVerified":signed,"inferenceClaimedInSignature":claim,
            "profileExplicitlyListsInference":listed,"profileNotExpiredByDate":valid_date,
            "classification":classification(signed,claim,listed),
            "runtimeMeaning":"Artifact observation only; not full provisioning validation, a scheduling grant, model execution, or ANE operator tracing."}

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",nargs="?");parser.add_argument("--self-test",action="store_true")
    parser.add_argument("--expect-default",action="store_true",help="Fail if the generic build claims the protected entitlement")
    a=parser.parse_args()
    if a.self_test:self_check()
    elif a.app:
        result=inspect(a.app);print(json.dumps(result,indent=2))
        if a.expect_default and result["inferenceClaimedInSignature"]: sys.exit(1)
    else:parser.error("specify a .app or --self-test")
