import Foundation
#if canImport(simd)
import simd
#endif

@main struct PhoneSpeed427Check {
    // Same deterministic inputs for both real Navigation implementations.
    // A numeric row measures estimator/reading values supplied to persistence;
    // this portable run doesn't pretend to run Core Location or a disk writer.
    static func paired() {
        var n=Navigation(), d=PhoneSpeedDisplay()
        let hz=50
        var lastStamp = -Double.infinity, g:GroundObservation?
        var falseStops=0, cruiseN=0, blindUnknown=0, blindN=0
        var firstZero: Double?, peakAfterStop=0.0, driftBefore=0.0
        var earliest:Double?
        for i in 0...1200*hz {
            let t=Double(i)/Double(hz)
            if i%hz==0 && (t<=1100 || t>=1140) {
                let speed=t>=1140 ? 0.10 : 7.0
                lastStamp=t
                g = GroundObservation.accept(time:t,speed:speed,sigma:0.15,course:90,accuracy:1,previous:g)
                if let g { d.observeLocation(speed:g.speed,accuracy:0.15,time:t,now:t) }
            }
            let fix=g.flatMap { $0.current(at:t) ? $0 : nil }
            // A still camera in the passenger cabin sees zero relative translation
            // during the 7 m/s cruise and the actual stop, indistinguishably.
            if i%2==0 { n.observe(.zero,time:t,rejectJumps:true) }
            let bias=Vector(0.135,0,0)
            #if SPEED_BASELINE
            _=n.tick(time:t,acceleration:bias,gravity:Vector(0,0,-1),quiet:true,vehicle:true,walking:false,
                gnss:fix?.velocity,steps:nil,altitude:nil,learn:true,zupt:false,damping:.zero,
                fixTime:lastStamp,fixSigma:fix?.sigma ?? 1,groundSpeed:fix?.speed,resolvedVehicle:true)
            d.observeLocal(speed:hypot(n.velocity.x,n.velocity.y),time:t,riding:true,
                anchoredCoast:n.hasGroundSpeedAnchor && !n.reacquiring && !n.coastExhausted,
                stopped:n.stopped,visual:n.usedVisual,steps:false,model:false)
            let archived:Double?=n.reportedSpeed
            #else
            _=n.tick(time:t,acceleration:bias,gravity:Vector(0,0,-1),quiet:true,vehicle:true,walking:false,
                gnss:fix?.velocity,steps:nil,altitude:nil,learn:true,zupt:false,damping:.zero,
                fixTime:lastStamp,fixSigma:fix?.sigma ?? 1,groundSpeed:fix?.speed,resolvedVehicle:true,
                groundUptime:fix?.time,independentStop:fix != nil)
            d.observeLocal(speed:hypot(n.velocity.x,n.velocity.y),time:t,riding:true,
                anchoredCoast:n.coastReadoutDeadline != nil,stopped:n.stopped,visual:n.usedVisual,
                steps:false,model:false,coastDeadline:n.coastReadoutDeadline)
            let archived=d.reading(at:t).speed
            #endif
            if t<1,earliest==nil,d.reading(at:t).speed==7 { earliest=t }
            if t>=1 && t<1101 {
                cruiseN+=1
                if d.reading(at:t).speed==0 || n.stopped { falseStops+=1 }
            }
            if t>=1104 && t<1140 {
                blindN+=1; if archived==nil { blindUnknown+=1 }
            }
            if i==1140*hz-1 { driftBefore=n.reportedSpeed }
            if t>=1140, firstZero==nil, n.reportedSpeed<0.001 { firstZero=t-1140 }
            if t>=1143 { peakAfterStop=max(peakAfterStop,n.reportedSpeed) }
        }
        precondition(falseStops==0 && earliest==0)
        #if !SPEED_BASELINE
        precondition(blindUnknown==blindN && firstZero==2 && peakAfterStop<1e-9 && n.stopped)
        #endif
        print(String(format:"1200s @50Hz: first 7 m/s read %.2fs; cruise false zeros %d/%d; pre-return internal %.3f m/s; revalidated stop latency %.2fs; max internal in confirmed stop %.3f m/s; archive unknown during 36s blind %d/%d.",earliest ?? -1,falseStops,cruiseN,driftBefore,firstZero ?? -1,peakAfterStop,blindUnknown,blindN))
    }

    // Fault injection: a vehicle-mode phone at rest without a single usable
    // initial ground fix. A 0.013 g DC error should not establish a velocity
    // origin. This reproduces an approximately 7 m/s *archived* reading in 426
    // without inventing knowledge of the stop in the new estimator.
    static func unanchoredBias() {
        var n=Navigation(), d=PhoneSpeedDisplay()
        var before=0.0, knownBefore:Double?, firstStop:Double?
        for i in 0...3050 {
            let t=Double(i)/50, fix=t>=58
            let stamp = fix ? floor(t) : 0
            if fix && i%50==0 { d.observeLocation(speed:0,accuracy:0.16,time:t,now:t) }
            let a=Vector(fix ? 0 : 0.122,0,0)
            #if SPEED_BASELINE
            _=n.tick(time:t,acceleration:a,gravity:Vector(0,0,-1),quiet:true,vehicle:true,walking:false,
                gnss:fix ? .zero : nil,steps:nil,altitude:nil,learn:true,zupt:true,damping:.zero,
                fixTime:stamp,fixSigma:0.16,groundSpeed:fix ? 0 : nil,resolvedVehicle:true)
            let stored:Double?=n.reportedSpeed
            #else
            _=n.tick(time:t,acceleration:a,gravity:Vector(0,0,-1),quiet:true,vehicle:true,walking:false,
                gnss:fix ? .zero : nil,steps:nil,altitude:nil,learn:true,zupt:true,damping:.zero,
                fixTime:stamp,fixSigma:0.16,groundSpeed:fix ? 0 : nil,resolvedVehicle:true,
                groundUptime:fix ? stamp : nil,independentStop:fix)
            let stored=d.reading(at:t).speed
            #endif
            if i==2899 { before=n.reportedSpeed; knownBefore=stored }
            if fix && n.stopped, firstStop==nil { firstStop=t-58 }
        }
        #if SPEED_BASELINE
        precondition(before>7 && (knownBefore ?? 0)>7)
        #else
        precondition(before==0 && knownBefore==nil && firstStop==0 && n.distance==0)
        #endif
        let archive = knownBefore.map { String(format:"%.3f",$0) } ?? "unknown"
        print(String(format:"Unanchored 58s parked bias: internal %.3f m/s; archive %@; first authoritative stop to filter stationary %.2fs.",before,archive,firstStop ?? -1))
    }

    #if !SPEED_BASELINE
    static func relativeReadout() {
        // Same camera samples inside a parked car or one cruising at constant
        // speed. Without an Earth-frame observation the two are indistinguishable.
        typealias Scene=PhoneSceneSpeed
        let f=Vector(1,0,0)
        func pose(_ t:Double, _ x:Double, range:Double? = nil) -> Scene.Pose {
            .init(time:t,point:Vector(x,0,0),forward:f,range:range)
        }
        var still=Scene(), d=PhoneSpeedDisplay()
        precondition(d.displayed(at:0) == .waiting)
        for i in 0...9 {
            let t=Double(i)/10
            still.observeRelative(pose(t,i%2 == 0 ? 0 : 0.001))
            if i<8 { precondition(still.current(at:t)==nil) }
        }
        guard let held=still.current(at:0.9) else { preconditionFailure("two still scene windows") }
        precondition(held.horizontal==0)
        d.observeRelative(speed:held.horizontal,measured:held.time,now:0.9,riding:true)
        precondition(d.displayed(at:0.9) == .init(speed:0,source:.rideRelative))
        precondition(d.displayed(at:0.9).source.frameLabel != PhoneSpeedDisplay.Source.stationary.frameLabel)
        precondition(d.reading(at:0.9) == .waiting) // no ground speed or archived stop
        // Bad fix cannot promote the local reading. Fresh, precise fix wins
        // immediately, even though the cabin is still relative to the camera.
        d.observeLocation(speed:13,accuracy:-1,time:1,now:1)
        precondition(d.displayed(at:1).source == .rideRelative)
        d.observeLocation(speed:13,accuracy:0.15,time:1,now:1)
        precondition(d.displayed(at:1) == .init(speed:13,source:.location))
        d.observeRelative(speed:0.7,measured:2.8,now:2.9,riding:true)
        precondition(d.displayed(at:2.9).speed==13 && d.validUntil(at:2.9)==3)
        precondition(d.displayed(at:3) == .init(speed:0.7,source:.rideRelative))
        precondition(d.measuredAt(at:3)==2.8 && d.reading(at:3).speed==nil)
        // Duplicate, delayed, future, nonfinite or implausible samples never renew.
        for (v,t) in [(0.8,2.8),(1.0,2.1),(1.0,4.0),(.nan,3.0),(7.0,3.0)] {
            d.observeRelative(speed:v,measured:t,now:3.05,riding:false)
        }
        precondition(d.displayed(at:3.39).source == .rideRelative && d.displayed(at:3.41) == .stale)
        d.forgetLocation()
        var walk=Scene()
        for i in 0...5 { let t=Double(i)/10+4; walk.observeRelative(pose(t,1.25*(t-4))) }
        let moving=walk.current(at:4.51)!
        precondition(abs(moving.horizontal-1.25)<1e-8)
        d.observeRelative(speed:moving.horizontal,measured:moving.time,now:4.51,riding:false)
        precondition(d.displayed(at:4.51).source == .relative && d.reading(at:4.51).speed==nil)
        // A grounded coast beats a cabin speed only to the independent anchor deadline.
        d.observeLocal(speed:9,time:4.5,riding:true,anchoredCoast:true,stopped:false,visual:false,
                       steps:false,model:false,coastDeadline:4.7)
        precondition(d.displayed(at:4.51).source == .coast && d.displayed(at:4.71).source == .relative)
        d.forgetVisual()
        precondition(d.displayed(at:4.71).speed==nil)
        d.forgetLocal()
        precondition(d.displayed(at:4.8) == .waiting)
        // Same rendered pose/timestamp is not a sequence of observations.
        var heldPose=Scene(), conflict=Scene(), jitter=Scene()
        for i in 0...10 {
            heldPose.observeRelative(pose(4,0))
            let t=Double(i)/10
            conflict.observeRelative(pose(t,0,range:3-t))
            jitter.observeRelative(pose(t,i%2==0 ? 0 : 0.1))
        }
        precondition(heldPose.current(at:4)==nil && conflict.current(at:1)==nil && jitter.current(at:1)==nil)
        walk.observeRelative(pose(7,24)) // resume / camera jump: no old baseline
        precondition(walk.current(at:7)==nil)
        print("PASS display-only relative scene: moving/still startup, no calibration, cabin ≠ ground, fresh ground/coast priority, exact expiry, withdrawals, conflict and gap")
    }

    static func scenes() {
        typealias Scene=PhoneSceneSpeed
        let f=Vector(1,0,0)
        func run(foot: Bool=true, normal: Bool=true, ranges: Bool=true, conflict: Bool=false, move:Bool=true) -> Scene {
            var scene=Scene()
            for i in 0...5 {
                let t=Double(i)/10
                let x=move ? t : 0
                let r:Double?=ranges ? (3-(conflict ? 0 : 1.06*x)) : nil
                scene.observe(.init(time:t,point:Vector(x,0,0),forward:f,range:r),pedestrian:foot,tracking:normal)
            }
            return scene
        }
        let good=run(), plain=run(ranges:false)
        precondition(abs((good.current(at:0.51)?.horizontal ?? 0)-1.018)<1e-7 && good.current(at:0.51)?.depthAssisted==true)
        precondition(good.current(at:0.51)?.agrees(groundSpeed:3,sigma:0.15)==false)
        precondition(good.current(at:0.51)?.agrees(groundSpeed:1.18,sigma:0.15)==true)
        precondition(plain.current(at:0.51)?.horizontal==1 && plain.current(at:0.51)?.depthAssisted==false)
        precondition(good.current(at:1.11)==nil && good.current(at:0.1)==nil)
        precondition(run(foot:false,move:false).current(at:0.51)==nil && run(foot:false).current(at:0.51)==nil)
        precondition(run(normal:false).current(at:0.51)==nil && run(conflict:true).current(at:0.51)==nil)
        precondition(Scene.centralRange(Array(repeating:3,count:18))==nil && Scene.centralRange(Array(repeating:3,count:25))==3)
        precondition(Scene.centralRange(Array(repeating:2,count:11)+Array(repeating:3,count:14))==nil)
        let repeated=Scene.Pose(time:0,point:.zero,forward:f,range:3)
        var noMovement=Scene()
        for _ in 0..<1000 { noMovement.observe(repeated,pedestrian:true,tracking:true) }
        precondition(noMovement.current(at:0)==nil)
        var interrupted=good
        interrupted.observe(.init(time:10,point:Vector(50,0,0),forward:f,range:3),pedestrian:true,tracking:true)
        precondition(interrupted.current(at:10)==nil)
        // Independent walking-context pose stillness can correct a drifting
        // estimator after a dwell, even with optional unaided IMU ZUPT disabled.
        var walk=Navigation()
        for i in 0...250 {
            let t=Double(i)/100
            if i%2==0 { walk.observe(.zero,time:t,rejectJumps:true) }
            _=walk.tick(time:t,acceleration:Vector(0.07,0,0),gravity:Vector(0,0,-1),quiet:true,
                vehicle:false,walking:true,gnss:nil,steps:nil,altitude:nil,learn:true,zupt:false,damping:.zero,
                footActivity:true,footSceneStill:i>50,groundedSceneVelocity:i>50 ? .zero : nil)
        }
        precondition(walk.stopped && walk.velocity == .zero)
        print("PASS measured walking pose and axial range: 1.000 / 1.018 m/s; camera-only fallback; no count-only, ambiguous depth, cabin, conflict, jump, stale or held-pose supervision; independent foot stop.")
    }

    static func independentStopsAndUnsignedTravel() {
        var n=Navigation(), d=PhoneSpeedDisplay(), w=FootSceneStopWitness()
        // Selected walking on a moving walkway: quiet IMU produces a legitimate
        // internal ZUPT, but no Earth-frame stop. A still cabin plus old step
        // evidence also cannot turn this into a numeric public/archived zero.
        for i in 0...200 {
            let t=Double(i)/100
            _=n.tick(time:t,acceleration:.zero,gravity:Vector(0,0,-1),quiet:true,vehicle:false,walking:false,
                gnss:nil,steps:nil,altitude:nil,learn:true,zupt:true,damping:.zero)
            let window=PhoneSceneSpeed.Estimate(time:floor(t*2)/2,velocity:.zero,depthAssisted:false)
            let verified=w.evaluate(window,time:t,footfalls:i<80,quiet:true,allowed:true)
            d.observeLocal(speed:n.reportedSpeed,time:t,riding:false,anchoredCoast:false,stopped:n.stopped,
                visual:true,steps:false,model:false,pedestrian:true,verifiedSceneStop:verified)
            precondition(!verified && d.reading(at:t).speed==nil)
        }
        precondition(n.stopped)
        d.observeLocation(speed:0.10,accuracy:0.18,time:2,now:2)
        precondition(d.reading(at:2).source == .stationary && d.measuredAt(at:2)==2 && d.validUntil(at:2)==4)
        precondition(d.reading(at:4).speed==nil)
        // Independent recent footfalls + two actual walking pose windows,
        // then two continuous still windows and ceased footfalls. Estimate only.
        w=FootSceneStopWitness()
        for i in 0...3 {
            let t=Double(i)*0.45+5
            let x=i<2 ? 1.1 : 0
            let scene=PhoneSceneSpeed.Estimate(time:t,velocity:Vector(x,0,0),depthAssisted:false)
            let supported=w.evaluate(scene,time:t,footfalls:i<2,quiet:i>=2,allowed:true)
            precondition(supported == (i==3))
            d.observeLocal(speed:x,time:t,riding:false,anchoredCoast:false,stopped:i>=2,visual:true,
                steps:false,model:false,pedestrian:true,verifiedSceneStop:supported)
            if i==3 { precondition(d.reading(at:t) == .init(speed:0,source:.visual)) }
        }
        precondition(d.reading(at:7).speed==nil)
        var track=Navigation()
        var xBefore=0.0
        for i in 0...732 {
            let t=Double(i)/10
            let sec=Int(floor(t))
            let hasFix=(1...70).contains(sec)
            let course=sec==1 ? Vector(7,0,0) : nil
            _=track.tick(time:t,acceleration:.zero,gravity:Vector(0,0,-1),quiet:true,vehicle:true,walking:false,
                gnss:hasFix ? course : nil,steps:nil,altitude:nil,learn:false,zupt:true,damping:.zero,
                fixTime:Double(sec),fixSigma:0.20,groundSpeed:hasFix ? 7 : nil,resolvedVehicle:true,
                groundUptime:hasFix ? Double(sec) : nil)
            if i==19 { xBefore=track.position.x; precondition(track.vehicleCourse==90) }
            if sec>=2 {
                precondition(track.vehicleCourse==nil && track.coastReadoutDeadline==nil)
                precondition(abs(track.position.x-xBefore)<1e-8)
                if hasFix { precondition(track.reportedSpeed==7) }
            }
        }
        precondition(track.distance>480 && track.vehicleUncertainty>470 && track.coastExhausted)
        print(String(format:"PASS 1 east fix + 69 unsigned 7 m/s fixes, identical on U-turn: x %.2f m, course nil, no coast readout, unsigned distance %.2f m, position uncertainty %.2f m at 73.2s.",track.position.x,track.distance,track.vehicleUncertainty))
        print("PASS manual pedestrian quiet ZUPT + still cabin never publish/record zero; real foot walk→stop estimated locally; precise Earth-frame stop immediate.")
    }

    static func observability() {
        var n=Navigation(), d=PhoneSpeedDisplay()
        var clock=GroundClock()
        precondition(!clock.refresh(wall:9000,uptime:10) && !clock.refresh(wall:9000.99,uptime:11))
        precondition(clock.refresh(wall:8000,uptime:12))
        precondition(GroundClock.measured(stamp:7998,wall:8000,uptime:12,notBefore:9)==nil)
        precondition(GroundClock.measured(stamp:8000.02,wall:8000,uptime:12,notBefore:9)==nil)
        precondition(GroundClock.measured(stamp:7999,wall:8000,uptime:12,notBefore:11.5)==nil)
        precondition(GroundClock.measured(stamp:7999.5,wall:8000,uptime:12,notBefore:11.5)==11.5)
        let bad=GroundObservation.accept(time:0,speed:0.12,sigma:1.25,course:0,accuracy:2,previous:nil)
        precondition(bad==nil)
        let course=GroundObservation.accept(time:10,speed:7,sigma:0.2,course:90,accuracy:24,previous:nil,measuredUptime:6)!
        precondition(course.speedSigma==0.2 && course.sigma>2 && course.measuredUptime==6)
        precondition(GroundObservation.accept(time:10,speed:7,sigma:0.2,course:90,accuracy:2,previous:course)==nil)
        precondition(GroundObservation.accept(time:11,speed:50,sigma:0.2,course:90,accuracy:2,previous:course)==nil)
        for i in 0...500 {
            let t=Double(i)/100
            _=n.tick(time:t,acceleration:Vector(0.14,0,0),gravity:Vector(0,0,-1),quiet:true,
                vehicle:true,walking:false,gnss:nil,steps:nil,altitude:nil,learn:true,zupt:true,damping:.zero,resolvedVehicle:true)
            d.observeLocal(speed:n.reportedSpeed,time:t,riding:true,anchoredCoast:false,stopped:n.stopped,visual:true,steps:false,model:false)
        }
        precondition(n.distance==0 && !n.stopped && d.reading(at:5).speed==nil)
        // Recording already underway in a vehicle with no fix: don't demand
        // three return fixes to validate a nonexistent prior. Scalar only.
        _=n.tick(time:5.01,acceleration:.zero,gravity:Vector(0,0,-1),quiet:true,vehicle:true,walking:false,
            gnss:nil,steps:nil,altitude:nil,learn:true,zupt:true,damping:.zero,
            fixTime:10,fixSigma:0.2,groundSpeed:7,resolvedVehicle:true,groundUptime:4.00)
        precondition(n.reportedSpeed==7 && n.vehicleCourse==nil)
        for i in 502...820 {
            let t=Double(i)/100
            _=n.tick(time:t,acceleration:.zero,gravity:.zero,quiet:true,vehicle:true,walking:false,
                gnss:nil,steps:nil,altitude:nil,learn:false,zupt:true,damping:.zero,
                fixTime:10,fixSigma:0.2,groundSpeed:7,resolvedVehicle:true,groundUptime:4.00)
        }
        precondition(n.coastExhausted && n.distance<7.1 && n.position == .zero && !n.stopped)
        print("PASS unknown without anchor; scalar-only mid-ride start; measured timestamp (not callback) terminates mileage; no course fabrication, no repeated fix calibration and poor stop rejected.")
    }
    #endif

    static func main() {
        paired(); unanchoredBias()
        #if !SPEED_BASELINE
        scenes(); observability(); independentStopsAndUnsignedTravel(); relativeReadout()
        #endif
    }
}
