import Foundation
import simd

@main struct Replay {
    static func main() {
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
        var bridge = HeadingBridge()
        bridge.push(time:1,attitude:simd_quatd(angle:0,axis:Vector(0,0,1)))
        bridge.fit(time:1,x:Vector(1,0,0),y:Vector(0,1,0),z:Vector(0,0,1))
        precondition(abs(bridge.angle+Double.pi/2)<1e-6)
        bridge.fit(time:2,x:Vector(0,1,0),y:Vector(-1,0,0),z:Vector(0,0,1))
        precondition(abs(bridge.angle+Double.pi/2)<1e-6)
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
