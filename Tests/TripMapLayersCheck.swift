import Foundation

@main struct TripMapLayersCheck {
    typealias P = SIMD2<Double>
    static func main() {
        var sys=TripMapTrack<P>(limit:8), fused=TripMapTrack<P>(limit:8)
        let shanghai=P(31.22,121.47), sydney=P(-33.86,151.21)
        sys.accept(shanghai,time:100,quality:3)
        fused.accept(P(31.2201,121.47),time:101,quality:4,flags:[.aligned])
        var a=sys.project{$0}; let b=fused.project{$0}
        precondition(a.runs==[[shanghai]] && b.runs==[[P(31.2201,121.47)]])
        precondition(TripMapFocus.system.center(system:a,fused:b,live:true,now:102)==shanghai)
        precondition(TripMapFocus.system.center(system:a,fused:b,live:true,now:103)==nil)
        precondition(TripMapFocus.fused.center(system:a,fused:b,live:true,now:103)==b.tip?.point)
        for badFlags:TripMapFlags in [[],[.aligned,.weak],[.aligned,.retrospective]] {
            var untrusted=TripMapTrack<P>()
            untrusted.accept(shanghai,time:101,quality:2,flags:badFlags)
            let weak=untrusted.project{$0}
            precondition(weak.isCurrent(at:102)) // A recent estimate isn't necessarily a safe camera center.
            precondition(TripMapFocus.fused.center(system:a,fused:weak,live:true,now:102)==nil)
            precondition(TripMapFocus.fused.center(system:a,fused:weak,live:false,now:102)==shanghai)
        }
        precondition(TripMapFocus.system.center(system:.init(),fused:b,live:false,now:0)==nil)
        precondition(!a.isCurrent(at:99))
        sys.split(); precondition(!sys.project{$0}.isCurrent(at:101))
        sys.accept(sydney,time:110,quality:2); sys.accept(sydney,time:111,quality:1)
        a=sys.project{$0}
        precondition(a.runs==[[shanghai],[sydney]] && a.tip?.time==111 && a.tip?.quality==1)
        sys.accept(sydney,time:110,quality:2); precondition(!sys.project{$0}.isCurrent(at:112))
        sys.accept(sydney,time:113,quality:2,flags:.logClock)
        precondition(!sys.project{$0}.isCurrent(at:114))
        var long=TripMapTrack<P>(limit:32)
        for i in 0..<20_003 {
            let group=i/600
            long.accept(P(Double(group),Double(i%600)/1000),time:Double(i),quality:1,gap:i%600==0)
        }
        let reduced=long.project{$0}
        precondition(reduced.runs.flatMap{$0}.count<=33 && reduced.tip?.time==20_002)
        precondition(reduced.runs.allSatisfy{ r in r.allSatisfy{$0.x==r.first!.x} })
        precondition(!TripMapLayer.valid(P(.nan,0)) && !TripMapLayer.valid(P(0,181)))
        var gated=TripMapTrack<P>()
        gated.observeFix(lat:31,lon:121,time:1,accuracy:10)
        for q in [0.0, 10.01, .nan, .infinity] {
            gated.observeFix(lat:31,lon:121,time:2,accuracy:q)
            precondition(gated.project{$0}.interrupted && gated.project{$0}.tip?.time==1)
        }
        gated.observeFix(lat:32,lon:121,time:2,accuracy:3)
        gated.observeFix(lat:nil,lon:121,time:3,accuracy:2)
        gated.observeFix(lat:33,lon:121,time:3,accuracy:3)
        gated.observeFix(lat:34,lon:121,time:16,accuracy:4)
        gated.observeFix(lat:35,lon:121,time:16,accuracy:4) // conflicting same-time callback
        let gatedResult=gated.project{$0}
        precondition(gatedResult.runs==[[P(31,121)],[P(32,121)],[P(33,121)],[P(34,121)]])
        precondition(gatedResult.interrupted && gatedResult.tip?.point==P(34,121))
        var clocked=TripMapTrack<P>()
        clocked.accept(P(1,1),time:99,quality:1)
        clocked.accept(P(1,2),time:100,quality:2)
        clocked.split()
        clocked.accept(P(9,9),time:50,quality:2)
        precondition(clocked.last?.time==100 && clocked.project{$0}.interrupted)
        clocked.beginClockEpoch(1)
        precondition(!clocked.project{$0}.isCurrent(at:100.5))
        clocked.accept(P(2,1),time:50,quality:1,epoch:1)
        clocked.accept(P(9,9),time:101,quality:2,epoch:0) // old delayed event, even though wall stamp is greater
        clocked.accept(P(2,2),time:51,quality:2,epoch:1)
        let clockRoute=clocked.project{$0}
        precondition(clockRoute.isCurrent(at:51.25) && clockRoute.tip?.point==P(2,2))
        precondition(clockRoute.runs==[[P(1,1),P(1,2)],[P(2,1),P(2,2)]])
        clocked.beginClockEpoch(1) // duplicate notice cannot authorize another rollback
        clocked.accept(P(9,9),time:48,quality:1,epoch:1)
        precondition(clocked.last?.time==51)
        print("PASS verified clock epoch: ordinary gap/late sample rejected; rollback resumes at new stamp; no join across epochs")
        print("PASS dual independent map layers: WGS84 pass-through, gaps through 20k samples, stationary timestamps, historical vs live follow, stale/future/no fallback")
    }
}
