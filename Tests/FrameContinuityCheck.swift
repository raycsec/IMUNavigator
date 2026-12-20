import Foundation
import simd

@main struct FrameContinuityCheck {
    static let up = Vector(0,0,1)
    static let tilt = simd_quatd(angle:1.15,axis:Vector(1,0,0))

    static func turn(_ radians: Double) -> simd_quatd {
        simd_quatd(angle:radians,axis:up)
    }

    static func checkAngle(_ actual: Double, _ expected: Double, tolerance: Double = 1e-6) {
        let difference = actual-expected
        precondition(abs(atan2(sin(difference),cos(difference))) < tolerance)
    }

    static func pose(_ bridge: inout FrameContinuity, t: Double, yaw: Double,
                     offset: Double = 0, rate: Double = 0) {
        let cm = turn(yaw+offset-Double.pi/2) * tilt
        bridge.push(time:t,attitude:cm,gyro:tilt.inverse.act(up)*rate)
    }

    @discardableResult
    static func image(_ bridge: inout FrameContinuity, t: Double, yaw: Double, frame: Double) -> Bool {
        let basis = simd_double3x3(turn(yaw-frame) * tilt)
        return bridge.fit(time:t,x: -basis[1],y:basis[0],z:basis[2])
    }

    static func checkRotationAndResume() {
        var bridge = FrameContinuity()
        bridge.begin(at:0,reset:true)
        let rate = 1.7
        let bias = Double.pi-0.11
        for i in 0...300 {
            let t = Double(i)/200
            pose(&bridge,t:t,yaw:t*rate,offset:i>=120 ? bias : 0,rate:rate)
            if i<=60 && i%4==0 { image(&bridge,t:t,yaw:t*rate,frame:0.3) }
        }
        precondition(bridge.ready)
        checkAngle(bridge.cameraYaw,0.3)
        checkAngle(bridge.angle,-bias)
        checkAngle(bridge.heading(140-bias*180 / .pi) * .pi/180,140 * .pi/180)
        bridge.begin(at:1.5,reset:true)
        precondition(!image(&bridge,t:1.49,yaw:1.49*rate,frame:0.3))
        for i in 301...360 {
            let t = Double(i)/200
            pose(&bridge,t:t,yaw:t*rate,offset:bias,rate:rate)
            if i%4==0 {
                let delta = i%8==0 ? 0.004 : -0.004
                image(&bridge,t:t-0.002,yaw:(t-0.002)*rate,frame:Double.pi+delta)
            }
        }
        precondition(bridge.ready)
        checkAngle(bridge.cameraYaw,.pi,tolerance:0.006)
        checkAngle(bridge.angle,-bias,tolerance:0.006)
        let raw = Vector(-2,1,0.3)
        let local = bridge.cameraToSession(raw)
        precondition(length(local-Vector(2,-1,0.3))<0.015)
        precondition(length(FrameContinuity.rotate(local,by: -bridge.cameraYaw)-raw)<1e-8)
        precondition(!image(&bridge,t:1.798,yaw:0,frame:0.3))
        precondition(!image(&bridge,t:2.2,yaw:0,frame:0.3))
    }

    static func checkConfidence() {
        var bridge = FrameContinuity()
        bridge.begin(at:0,reset:true)
        for i in 0...8 {
            let t = Double(i)/50
            bridge.push(time:t,attitude:turn(0),gyro:.zero)
            precondition(!image(&bridge,t:t,yaw:0,frame:0))
        }
        bridge.gap()
        for i in 0...12 {
            let t = 1+Double(i)/50
            pose(&bridge,t:t,yaw:0)
            precondition(!image(&bridge,t:t,yaw:0,frame:i%2==0 ? 1 : -1))
        }
        precondition(!bridge.ready)
    }

    static func checkRotationTiming() {
        let x = Vector(1,0,0)
        func run(offset: Double, constant: Bool = false) -> FrameContinuity {
            var bridge = FrameContinuity()
            bridge.begin(at:0,reset:true)
            func roll(_ t: Double) -> simd_quatd {
                simd_quatd(angle:1.1+(constant ? 0 : 0.08*sin(8.1*t)),axis:x)
            }
            func yaw(_ t: Double) -> Double { constant ? 1.2*t : 0.22*sin(6.3*t) }
            for i in 0...2_000 {
                let t = Double(i)/200
                let rate = constant ? 1.2 : 1.386*cos(6.3*t)
                let pitch = constant ? 0.0 : 0.648*cos(8.1*t)
                let gyro = roll(t).inverse.act(up)*rate+x*pitch
                bridge.push(time:t,attitude:turn(yaw(t)-Double.pi/2)*roll(t),gyro:gyro)
                if i%4 != 0 { continue }
                let exposure = t+offset
                let noise = i%508 == 0 && i>0 ? 0.8 : 0.0003*sin(79*t)
                let q = turn(yaw(exposure)-0.24+noise)*roll(exposure)
                let basis = simd_double3x3(q)
                let previous = bridge.timeOffset
                bridge.fit(time:t,x: -basis[1],y:basis[0],z:basis[2])
                precondition(abs(bridge.timeOffset-previous)<0.00601)
                precondition(abs(bridge.timeOffset)<=0.024 && (0...1).contains(bridge.timeConfidence))
            }
            return bridge
        }
        for offset in [-0.014,0.016,0] {
            var bridge = run(offset:offset)
            precondition(bridge.ready && bridge.timeConfidence>0.45)
            precondition(abs(bridge.timeOffset-offset)<0.0015)
            precondition(abs(bridge.yawResidual ?? 1)<0.006)
            var suspended = bridge
            for i in 1...80 {
                pose(&suspended,t:10+Double(i)/200,yaw:0)
            }
            precondition(suspended.timeOffset==0 && suspended.timeConfidence==0)
            bridge.gap()
            precondition(bridge.timeOffset==0 && bridge.timeConfidence==0 && bridge.yawResidual==nil)
        }
        let uniform = run(offset:0.012,constant:true)
        precondition(uniform.ready && uniform.timeOffset==0 && uniform.timeConfidence==0)
        let outside = run(offset:0.04)
        precondition(outside.timeOffset==0 && outside.timeConfidence==0)
    }

    static func checkTunnel() {
        var bridge = FrameContinuity()
        bridge.begin(at:0,reset:true)
        pose(&bridge,t:0,yaw:0)
        let wrong = simd_double3x3(tilt)
        precondition(!bridge.fit(time:0,x:wrong[0],y:wrong[1],z:wrong[2]))
        for i in 1...12 {
            let t = Double(i)/50
            pose(&bridge,t:t,yaw:0)
            image(&bridge,t:t,yaw:0,frame:0.35)
        }
        precondition(bridge.ready)
        pose(&bridge,t:0.26,yaw:0)
        precondition(!image(&bridge,t:0.26,yaw:0,frame:2.5) && bridge.ready)
        checkAngle(bridge.angle,0)
        pose(&bridge,t:0.28,yaw:0)
        precondition(image(&bridge,t:0.28,yaw:0,frame:0.35))
        bridge.gap()
        bridge.begin(at:14,reset:false)
        var corrected = false
        for i in 0...12 {
            let t = 14+Double(i)/50
            pose(&bridge,t:t,yaw:1.25,offset:0.84)
            image(&bridge,t:t,yaw:1.25,frame:0.35)
            corrected = corrected || bridge.didRestoreHeading
        }
        precondition(bridge.ready && corrected)
        checkAngle(bridge.angle,-0.84)
        checkAngle(bridge.cameraYaw,0.35)
        bridge.gap()
        bridge.begin(at:31,reset:true)
        for i in 0...12 {
            let t = 31+Double(i)/50
            pose(&bridge,t:t,yaw:1.25+Double.pi,offset:0.84)
            image(&bridge,t:t,yaw:1.25+Double.pi,frame: -0.37)
        }
        precondition(bridge.ready)
        checkAngle(bridge.angle,-0.84)
        checkAngle(bridge.cameraYaw,-0.37)
    }

    static func checkDropouts() {
        var bridge = FrameContinuity()
        bridge.begin(at:0,reset:true)
        for i in 0...10 {
            let t = Double(i)/50
            pose(&bridge,t:t,yaw:0)
            image(&bridge,t:t,yaw:0,frame:0.2)
        }
        precondition(bridge.ready)
        var repeated = bridge
        var highRate = bridge
        precondition(!image(&bridge,t:0.24,yaw:0,frame:0.2) && bridge.ready)
        pose(&bridge,t:0.25,yaw:0)
        precondition(image(&bridge,t:0.25,yaw:0,frame:0.2))
        checkAngle(bridge.cameraYaw,0.2)
        precondition(!image(&repeated,t:0.24,yaw:0,frame:0.2) && repeated.ready)
        precondition(!image(&repeated,t:0.26,yaw:0,frame:0.2) && !repeated.ready)
        pose(&highRate,t:0.22,yaw:0,rate:3)
        precondition(!image(&highRate,t:0.22,yaw:0,frame:0.2) && !highRate.ready)
        pose(&bridge,t:0.27,yaw:0)
        precondition(!bridge.fit(time:0.27,x:Vector(1,0,0),y:Vector(0,1,0),z:up))
        precondition(!bridge.ready)
    }

    static func checkBiasAndCompass() {
        var bridge = FrameContinuity()
        for i in 0...24_000 {
            pose(&bridge,t:Double(i)/200,yaw:0,rate:0.01)
        }
        precondition(abs(bridge.angle)<0.02)
        pose(&bridge,t:120.005,yaw:0,offset:.pi,rate:0.01)
        checkAngle(bridge.angle,.pi,tolerance:0.02)

        var tracker = HeadingTracker()
        _ = tracker.update(measured:359,turn:0,dt:0,magnetic:true)
        for _ in 0..<3_000 {
            let value = tracker.update(measured:179,turn:0,dt:0.01,magnetic:true)
            precondition(abs(value-359)<1e-8)
        }
        let turned = tracker.update(measured:180,turn:0.4,dt:0.1,magnetic:true)
        precondition(turned>1 && turned<2)
        for _ in 0..<300 { _ = tracker.update(measured:5,turn:0,dt:0.01,magnetic:true) }
        precondition(abs((tracker.degrees ?? 0)-5)<0.05)
    }

    static func checkMap() {
        var bridge = FrameContinuity()
        bridge.begin(at:0,reset:true)
        for i in 0...10 {
            let t = Double(i)/50
            pose(&bridge,t:t,yaw:0)
            image(&bridge,t:t,yaw:0,frame:0.15)
        }
        bridge.gap()
        bridge.begin(at:3,reset:true)
        for i in 0...10 {
            let t = 3+Double(i)/50
            pose(&bridge,t:t,yaw:0,offset:.pi)
            image(&bridge,t:t,yaw:0,frame:0.15)
        }
        precondition(bridge.ready)
        checkAngle(bridge.angle,.pi)
        checkAngle(bridge.cameraYaw,0.15)
        let delta = bridge.pinMatchedMap(savedYaw: -1)
        checkAngle(delta,-1.15)
        checkAngle(bridge.angle,Double.pi+delta)
        precondition(bridge.ready && !bridge.didRestoreHeading)
        for i in 11...22 {
            let t = 3+Double(i)/50
            pose(&bridge,t:t,yaw:0,offset:.pi)
            image(&bridge,t:t,yaw:0,frame:0.153)
            precondition(!bridge.didRestoreHeading)
        }
        checkAngle(bridge.cameraYaw,-1)
        bridge.gap()
        for i in 0...12 {
            let t = 4+Double(i)/50
            pose(&bridge,t:t,yaw:0)
            image(&bridge,t:t,yaw:0,frame:0.15)
        }
        checkAngle(bridge.cameraYaw,-1)
        checkAngle(bridge.angle,-1.15)
        precondition(bridge.ready)
    }

    static func checkSatellite() {
        var binding = WorldBinding()
        func satellite(_ t: Double) -> SatelliteFix {
            SatelliteFix(time:t,latitude:0,longitude:6*t*180/(6378137 * .pi),accuracy:1)
        }
        for i in 0...8 {
            let t = Double(i)
            binding.observe(satellite(t),point:Vector(0,-6*t,0),now:t)
        }
        guard let ref = binding.reference,ref.aligned else { fatalError("No heading") }
        checkAngle(ref.sessionYaw,-Double.pi/2)
        let shift = Vector(20,30,2), angle = 1.7, local = Vector(2,-10,3)
        let rebased = ref.rebased(shift:shift,angle:angle)
        let point = FrameContinuity.rotate(local,by:angle)+shift
        checkAngle(rebased.sessionYaw,ref.sessionYaw+angle)
        guard let old = ref.coordinate(local),let new = rebased.coordinate(point) else { fatalError("No map") }
        precondition(abs(old.latitude-new.latitude)<1e-9 && abs(old.longitude-new.longitude)<1e-9)
        let speed = FrameContinuity.rotate(Vector(3,0,0),by:ref.sessionYaw)
        precondition(length(speed-Vector(0,-3,0))<1e-6)
        var nav = Navigation()
        for i in 0...2 {
            _ = nav.tick(time:Double(i)/100,acceleration:.zero,gravity: -up,quiet:false,
                         vehicle:false,walking:false,gnss:nil,steps:nil,altitude:nil,learn:false,
                         zupt:true,damping:Vector(repeating:1),fix:satellite(Double(i)*0.5),sessionYaw:ref.sessionYaw)
        }
        precondition(nav.position.y<0 && abs(nav.position.x)<1e-5 && nav.distance==0)
    }

    static func main() {
        checkRotationAndResume()
        checkConfidence()
        checkDropouts()
        checkRotationTiming()
        checkTunnel()
        checkBiasAndCompass()
        checkMap()
        checkSatellite()
        print("PASS gyro time offsets, degenerate motion, garage recovery, AR resume, pinned map and GPS axes")
    }
}
