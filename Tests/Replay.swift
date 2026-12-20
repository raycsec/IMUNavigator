import Foundation
import simd

@main struct Replay {
    static func main() {
        verifyTransitions()
        verifyVisualRecovery()
        verifyPressure()
        for hz in [40,60,100,200] {
            var n = Navigation()
            func advance(_ i: Int, _ a: Double, _ riding: Bool = false) {
                _ = n.tick(time: Double(i)/Double(hz),acceleration: Vector(a,0,0), gravity: Vector(0,0,-1), quiet: a == 0,vehicle: riding,walking: false,gnss:nil,steps:nil,altitude:nil,learn:true,zupt:true,damping:Vector(repeating:1))
            }
            for i in 0...hz { advance(i,0) }
            precondition(n.stopped)
            for i in (hz+1)...(2*hz) { advance(i,2,true) }
            for i in (2*hz+1)...(12*hz) { advance(i,0,true) }
            precondition(!n.stopped && abs(n.distance-21)<0.1)
            let p = n.position
            advance(1,2)
            advance(50*hz,1)
            precondition(n.position == p && n.velocity == .zero)
            n.observe(Vector(100,0,0),time:51,rejectJumps:true)
            n.observe(Vector(-200,0,0),time:51.02,rejectJumps:true)
            precondition(n.visualPosition == p)
            print("PASS", hz, n.distance)
        }
        for favorNew in [true,false] {
            var selector = WalkingSelector()
            let good = Vector(1,0,0)
            let bad = Vector(1.31,0,0)
            let a = favorNew ? good : bad
            let b = favorNew ? bad : good
            for i in 0..<10 { selector.compare(time:Double(i),reference:good,recurrent:a,short:b) }
            precondition(selector.decide(time:10,recurrent:a,short:b)==good)
            precondition(selector.decide(time:11,recurrent:favorNew ? nil : bad,short:favorNew ? bad : nil)==nil)
            precondition(selector.decide(time:61,recurrent:good,short: -good)==nil)
        }
        var gateML = VelocityGate()
        let v = SIMD2<Double>(1.2,0)
        precondition(gateML.estimate(v,time:0)==nil)
        for i in 0..<36 { gateML.observe(v,teacher:v,time:Double(i)) }
        precondition(gateML.estimate(v,time:36) != nil && gateML.estimate(v,time:91)==nil)
        gateML.observe(v,teacher: -v,time:37)
        precondition(!gateML.ready)
        var aid = PositionAid()
        let first = SatelliteFix(time:0,latitude:30,longitude:120,accuracy:2)
        precondition(aid.correction(first,estimate:.zero,speed:2,visual:false) == .zero)
        let fix = SatelliteFix(time:1,latitude:30.00003,longitude:120,accuracy:2)
        let adjustment = aid.correction(fix,estimate:.zero,speed:2,visual:false)
        precondition(adjustment.y>0 && length(adjustment)<=0.401)
        precondition(aid.correction(fix,estimate:.zero,speed:2,visual:false) == .zero)
        let jump = SatelliteFix(time:2,latitude:30.1,longitude:120,accuracy:2)
        precondition(aid.correction(jump,estimate:.zero,speed:2,visual:false) == .zero)
        var pressure = PressureAid()
        pressure.ingest(height:0,stamp:1,z:3,constrained:false)
        pressure.ingest(height:10,stamp:2,z:3,constrained:false)
        precondition(pressure.value(at:2)==3 && pressure.value(at:6)==nil)
        var heading = HeadingTracker()
        _ = heading.update(measured:359,turn:0,dt:0,magnetic:true)
        let angle = heading.update(measured:1,turn:0.4,dt:0.1,magnetic:true)
        precondition(angle<2 && heading.update(measured:180,turn:0,dt:3,magnetic:true)==angle)
        var still = Stillness()
        for _ in 0..<200 { _ = still.test(Vector(0.28,0,0),gyro:.zero,dt:0.005,accLimit:0.05,gyroLimit:0.1) }
        precondition(!still.test(Vector(0.28,0,0),gyro:.zero,dt:0.005,accLimit:0.05,gyroLimit:0.1))
        var train = Navigation()
        for i in 0...1000 {
            _ = train.tick(time:Double(i)/100,acceleration:.zero,gravity:.zero,quiet:true,
                           vehicle:false,walking:false,gnss:i<150 ? Vector(12,0,0) : nil,steps:nil,
                           altitude:nil,learn:true,zupt:true,damping:.zero,fixTime:1)
        }
        precondition(!train.stopped && train.distance > 110 && train.distance < 121)
        var walk = Navigation()
        for i in 0...200 {
            let step: Vector? = i <= 100 ? Vector(0.015,0,0) : nil
            _ = walk.tick(time:Double(i)/100,acceleration:.zero,gravity:.zero,quiet:true,vehicle:false,walking:true,gnss:nil,steps:step,altitude:nil,learn:false,zupt:true,damping:.zero)
            precondition(length(walk.velocity) < 1.51)
        }
        precondition(abs(walk.distance-1.5)<1e-6)
        var gate = LockGate()
        for i in 0..<30 {
            let matched = gate.accept(Vector(i < 10 ? 0 : 20,0,0),time:Double(i)/30)
            if i < 22 { precondition(!matched) }
            if i > 23 { precondition(matched) }
        }
        var nav = Navigation()
        nav.distance = 35
        nav.relock(Vector(50,30,0))
        precondition(nav.distance == 35 && nav.position.x == 50)
        var prolonged = Navigation()
        for i in 0...1440000 {
            _ = prolonged.tick(time:Double(i)/200,acceleration:Vector(0.02,0.01,0),gravity:Vector(0,0,-1),
                               quiet:true,vehicle:false,walking:false,gnss:nil,steps:nil,
                               altitude:nil,learn:true,zupt:true,damping:Vector(repeating:0.5))
        }
        precondition(prolonged.stopped && prolonged.distance<0.01 && length(prolonged.corrected)<0.001)
        print("PASS two hours simulated at 200 Hz",prolonged.distance)
        var b = BiasLearner()
        for _ in 0..<3000 { _ = b.estimate(gravity:.zero,target:Vector(0.1,0,0),dt:0.01) }
        precondition(abs(b.estimate(gravity:.zero,target:nil,dt:0.01).x-0.1)<0.001)
    }
}

private extension Replay {
    static func verifyPressure() {
        func replay(camera: Bool, visibleClimb: Bool = false, riding: Bool = false) {
            var pressure = PressureAid()
            var nav = Navigation()
            nav.position.z = 1.75
            var detected = false
            for i in 0...1_700 {
                let t = Double(i)/100
                let height = max(0,min(4,min(t-2,14-t)))
                if camera && i%2==0 {
                    nav.observe(Vector(0,0,visibleClimb ? height : 0),time:t,rejectJumps:true)
                }
                if i%100==0 {
                    pressure.ingest(height:60+height,stamp:t,z:nav.position.z,
                                    constrained:nav.usedVisual || nav.stopped,riding:riding)
                    detected = detected || pressure.sustained
                }
                _ = nav.tick(time:t,acceleration:.zero,gravity:Vector(0,0,-1),quiet:true,
                             vehicle:riding,walking:false,gnss:nil,steps:nil,altitude:pressure.value(at:t),
                             learn:false,zupt:true,damping:Vector(repeating:1),pressureMotion:pressure.sustained)
                if i==850 {
                    precondition(abs(nav.position.z-(riding ? 1.75 : 5.75))<0.12)
                    if !riding { precondition(nav.stopped) }
                }
            }
            precondition(detected == (!riding && !visibleClimb))
            precondition(abs(nav.position.z-1.75)<0.12)
            precondition(abs(nav.distance-(visibleClimb ? 8 : 0))<0.12)
        }
        replay(camera:true)
        replay(camera:false)
        replay(camera:true,visibleClimb:true)
        replay(camera:false,riding:true)

        var pressure = PressureAid()
        for i in 0...180 {
            let t = Double(i)
            let height = 0.025*t+0.03*sin(t)+(i==30 ? 1.1 : 0)
            pressure.ingest(height:height,stamp:t,z:2,constrained:true)
            precondition(!pressure.sustained && pressure.value(at:t)==2)
        }
        pressure = PressureAid()
        pressure.ingest(height:20,stamp:1,z:2,constrained:true)
        pressure.ingest(height:21,stamp:2,z:2,constrained:true)
        pressure.interrupt(duration:2)
        pressure.ingest(height:23,stamp:4,z:2,constrained:true)
        precondition(pressure.sustained && pressure.value(at:4)==5 && !pressure.uncertain)
        pressure.ingest(height:50,stamp:3,z:2,constrained:true)
        precondition(pressure.value(at:4)==5)
        pressure.interrupt(duration:10)
        precondition(pressure.uncertain && !pressure.sustained && pressure.value(at:14)==nil)
        pressure.ingest(height:35,stamp:14,z:5,constrained:true)
        precondition(pressure.value(at:14)==5)
        pressure.ingest(height:37,stamp:15,z:5,constrained:false,riding:true)
        pressure.ingest(height:39,stamp:16,z:5,constrained:false,riding:true)
        pressure.ingest(height:42,stamp:17,z:5,constrained:false)
        precondition(!pressure.sustained && pressure.value(at:17)==5)
        print("PASS lift, visible ascent, pressure drift, vehicle and altitude gaps")
    }

    @discardableResult
    static func sample(_ nav: inout Navigation, _ t: Double, course: Vector? = nil,
                       speed: Double? = nil, stamp: Double = 0, manual: Bool = false,
                       foot: Bool = false, quiet: Bool = true, gap: Bool = false) -> Double {
        nav.tick(time:t,acceleration:.zero,gravity:Vector(0,0,-1),quiet:quiet,
                 vehicle:false,walking:foot,gnss:course,steps:nil,altitude:nil,
                 learn:false,zupt:true,damping:Vector(repeating:1),fixTime:stamp,
                 groundSpeed:speed,footActivity:foot,manualVehicle:manual,forceGap:gap)
    }

    static func verifyTransitions() {
        var nav = Navigation()
        for i in 0...100 { sample(&nav,Double(i)/100) }
        precondition(nav.stopped)
        sample(&nav,1.01,speed:13,stamp:1)
        precondition(nav.isRiding && !nav.stopped && nav.reportedSpeed==13)
        for i in 102...200 { sample(&nav,Double(i)/100,speed:13,stamp:1) }
        precondition(abs(nav.distance-13)<1e-6 && nav.position == .zero)
        sample(&nav,2.01,course:Vector(12,0,0),stamp:2)
        precondition(nav.velocity.x>10)
        sample(&nav,2.02,course:Vector(4,0,0),stamp:3,foot:true)
        precondition(!nav.isRiding && nav.velocity.x<5 && nav.velocity.x>0)
        sample(&nav,2.03,speed:12,stamp:4,manual:true,foot:true)
        precondition(nav.isRiding)
        for i in 204...280 { sample(&nav,Double(i)/100,speed:0,stamp:5,manual:true) }
        precondition(nav.isRiding && nav.stopped && nav.velocity == .zero)
        sample(&nav,2.81,manual:true)
        precondition(nav.isRiding && !nav.stopped)
        sample(&nav,2.82)
        precondition(!nav.isRiding && nav.velocity == .zero,"manual vehicle hold persisted after exit")
        nav.velocity = Vector(0,0,3)
        sample(&nav,2.83,course:Vector(1,0,-100),stamp:6,quiet:false)
        precondition(abs(nav.velocity.z-3*exp(-0.018))<1e-8)
        let v = nav.velocity.x
        sample(&nav,2.84,course:Vector(-1,0,0),stamp:6,quiet:false)
        precondition(abs(nav.velocity.x-v)<1e-8)
        let before = nav.distance
        precondition(sample(&nav,2.84,gap:true)==0)
        precondition(nav.distance==before && nav.velocity == .zero && !nav.stopped)
        print("PASS speed-only, vehicle exit, horizontal GNSS, suspended clock")
    }

    static func verifyVisualRecovery() {
        var nav = Navigation()
        sample(&nav,0)
        nav.velocity = Vector(30,0,0)
        precondition(!nav.observe(.zero,time:0.01,rejectJumps:true))
        precondition(!nav.visualReady && !nav.usedVisual)
        let p = Vector(0.04,0,0)
        precondition(nav.observe(p,time:0.05,rejectJumps:true))
        precondition(abs(nav.visualVelocity.x-1)<1e-8)
        sample(&nav,0.05)
        precondition(nav.usedVisual && abs(nav.distance-0.04)<1e-8)
        for i in 6...10 { sample(&nav,Double(i)/100) }
        precondition(abs(nav.distance-0.04)<1e-8)
        precondition(!nav.observe(p,time:0.05,rejectJumps:true))
        precondition(!nav.observe(Vector(900,0,0),time:0.11,rejectJumps:true))
        precondition(!nav.visualReady && !nav.usedVisual && nav.visualVelocity == .zero)
        precondition(nav.observe(Vector(900.04,0,0),time:0.15,rejectJumps:true))
        sample(&nav,0.15)
        precondition(abs(nav.distance-0.08)<1e-8)
        sample(&nav,0.3)
        precondition(!nav.usedVisual && !nav.visualReady)
        let before = nav.distance
        precondition(!nav.observe(Vector(4,2,0),time:0.31,rejectJumps:true))
        precondition(nav.observe(Vector(4,2,0),time:0.35,rejectJumps:true))
        sample(&nav,0.35)
        precondition(nav.distance==before && nav.visualVelocity == .zero)
        sample(&nav,0.36,gap:true)
        precondition(!nav.visualReady && !nav.usedVisual && nav.velocity == .zero)
        print("PASS VIO seed, jump rejection, no repeated mileage and reacquisition")
    }
}
