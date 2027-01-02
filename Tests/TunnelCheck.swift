import Foundation
#if canImport(simd)
import simd
#endif

@main struct TunnelCheck {
    static func sample(_ nav: inout Navigation, _ t: Double, course: Vector? = nil,
                       speed: Double? = nil, stamp: Double = 0, acceleration: Vector = .zero,
                       gyro: Vector = .zero, mounted: Bool = false, manual: Bool = false,
                       foot: Bool = false, gap: Bool = false) {
        _ = nav.tick(time:t,acceleration:acceleration,gravity:Vector(0,0,-1),
                     quiet:length(acceleration)<0.1 && length(gyro)<0.02,vehicle:false,walking:foot,
                     gnss:course,steps:nil,altitude:nil,learn:false,zupt:true,damping:.zero,
                     fixTime:stamp,fixSigma:0.3,groundSpeed:speed,footActivity:foot,manualVehicle:manual,
                     forceGap:gap,vehicleGyro:gyro,vehicleMounted:mounted)
    }

    static func main() {
        for hz in [40,100,200] { verifyBend(hz) }
        verifyOutage()
        verifyScalar()
        verifyStop()
        print("PASS mounted yaw, handheld rotation, tunnel, stationary, scalar, reacquisition, foot and gap")
    }

    static func verifyBend(_ hz: Int) {
        var mount = Navigation(), handheld = Navigation()
        let rate = Double.pi/20
        let step = 1/Double(hz)
        sample(&mount,0)
        sample(&handheld,0)
        sample(&mount,step,course:Vector(10,0,0),stamp:1,mounted:true)
        sample(&handheld,step,course:Vector(10,0,0),stamp:1)
        let origin = mount.position
        for i in 1...(10*hz) {
            let time = Double(i+1)*step
            let angle = Double(i)*step*rate
            let centripetal = Vector(-sin(angle),cos(angle),0)*(10*rate)
            sample(&mount,time,acceleration:centripetal,gyro:Vector(0,0,rate),mounted:true)
            sample(&handheld,time,acceleration:Vector(2,2,1),gyro:Vector(1,0,rate))
        }
        let radius = 10/rate
        precondition(length(mount.position-origin-Vector(radius,radius,0))<0.04)
        precondition(length(mount.velocity-Vector(0,10,0))<0.01)
        precondition(length(handheld.position-origin-Vector(100,0,0))<0.01)
        precondition(handheld.vehicleUncertainty>mount.vehicleUncertainty)
        let angle = mount.vehicleCourse ?? 180
        precondition(min(angle,360-angle)<0.1 && handheld.vehicleCourse==90)
        for i in 1...(6*hz) {
            let time = Double(10*hz+i+1)*step
            sample(&mount,time,acceleration:Vector(0,-2,0),mounted:true)
        }
        precondition(length(mount.velocity)<0.01 && !mount.stopped)
    }

    static func verifyOutage() {
        var nav = Navigation()
        sample(&nav,0)
        sample(&nav,0.01,course:Vector(12,0,0),stamp:1)
        for i in 2..<3000 { sample(&nav,Double(i)/100) }
        precondition(nav.isRiding && !nav.stopped && nav.outageSeconds>29)
        precondition(nav.vehicleUncertainty>0 && abs(nav.distance-360)<0.4)
        for i in 3000..<3100 {
            sample(&nav,Double(i)/100,course:.zero,stamp:30)
            precondition(nav.isRiding && !nav.stopped && nav.reacquiring && nav.velocity.x==12)
        }
        for i in 3100..<3300 {
            sample(&nav,Double(i)/100,course:Vector(0,12,0),stamp:Double(i/100))
            precondition(nav.reacquiring && nav.velocity.x==12)
        }
        sample(&nav,33,course:Vector(0,12,0),stamp:33)
        precondition(!nav.reacquiring && nav.outageSeconds==0 && nav.velocity.y==12)
        sample(&nav,33.01,foot:true)
        precondition(!nav.isRiding && nav.velocity == .zero)
        sample(&nav,33.02,course:Vector(15,0,0),stamp:34)
        let distance = nav.distance
        sample(&nav,110,gap:true)
        sample(&nav,110.01)
        precondition(nav.velocity == .zero && nav.distance==distance && !nav.stopped)
    }

    static func verifyScalar() {
        var nav = Navigation()
        sample(&nav,0)
        sample(&nav,0.01,speed:15,stamp:1)
        for i in 2...6000 { sample(&nav,Double(i)/100) }
        precondition(nav.position == .zero && abs(nav.distance-30)<0.2 && nav.vehicleCourse==nil)
        for i in 6001...9000 { sample(&nav,Double(i)/100) }
        precondition(nav.coastExhausted && !nav.stopped && nav.isRiding)
        precondition(nav.position == .zero && abs(nav.distance-30)<0.2)
    }

    static func verifyStop() {
        var nav = Navigation()
        sample(&nav,0)
        sample(&nav,0.01,course:Vector(8,0,0),stamp:1,manual:true)
        for i in 2..<1000 { sample(&nav,Double(i)/100,manual:true) }
        for i in 1000...1280 {
            sample(&nav,Double(i)/100,course:.zero,stamp:Double(i/100),manual:true)
            if i<1200 { precondition(!nav.stopped && nav.velocity.x==8) }
        }
        precondition(nav.stopped && nav.isRiding && nav.velocity == .zero)
        sample(&nav,12.81)
        precondition(!nav.isRiding)
    }
}
