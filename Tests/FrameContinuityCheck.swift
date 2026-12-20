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
        checkMap()
        checkSatellite()
        print("PASS session frames, gyro discontinuity, AR resume, pinned map, overlay and GPS axes")
    }
}
