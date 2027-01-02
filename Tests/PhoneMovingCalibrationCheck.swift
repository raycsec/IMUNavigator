import Foundation

@main struct PhoneMovingCalibrationCheck {
    typealias XY = SIMD2<Double>
    static func motion(_ c:inout PhoneMovingCalibration,_ t:Double,_ a:XY,
                       vehicle:Bool=false,mounted:Bool=true,mag:Bool=true,gyro:Double=0.1,gap:Bool=false) {
        c.motion(time:t,acceleration:a,heading:mag ? 20.0 : nil,gyro:gyro,
                 vehicle:vehicle,mounted:mounted,walking:!vehicle,discontinuity:gap)
    }
    // A passenger moving before Start, and a walking phone with a full gait
    // harmonic. References arrive 0.4s late and keep their original timestamps.
    static func trip(vehicle:Bool,mag:Bool=true,fixes:Bool=true,mounted:Bool=true) -> PhoneMovingCalibration {
        var c=PhoneMovingCalibration()
        for i in 0...1050 {
            let t=Double(i)/50
            let wave=vehicle ? 0.0 : 0.3*sin(2*Double.pi*2*t)
            let a=XY(0.08+wave,-0.045)
            motion(&c,t,a,vehicle:vehicle,mounted:mounted,mag:mag)
            if fixes && i>=20 && (i-20)%50 == 0 {
                c.reference(stamp:t-0.4,now:t,velocity:XY(0,vehicle ? 7 : 1.5),sigma:0.25)
            }
            if i<450 { precondition(c.bias(at:t) == .zero,"Elapsed IMU time is not independent evidence") }
        }
        return c
    }
    static func main() {
        for vehicle in [false,true] {
            let c=trip(vehicle:vehicle)
            let s=c.status(at:21,enabled:true)
            precondition(s.phase == .aided && s.evidenceSeconds>=9)
            let b=c.bias(at:21)
            precondition(abs(b.x-0.08)<0.004 && abs(b.y+0.045)<0.002)
            precondition(abs(c.stepYaw(at:21)-(vehicle ? 0 : 20*Double.pi/180))<0.01)
            let measured=SIMD3(0.08,-0.045,0.12)
            let corrected=c.compensated(measured,at:21,enabled:true)
            precondition(hypot(corrected.x,corrected.y)<0.005 && corrected.z==measured.z)
            precondition(c.compensated(measured,at:21,enabled:false)==measured)
            if !vehicle {
                let theta=20*Double.pi/180
                let aligned=c.stepDirection(SIMD3(sin(theta),cos(theta),0),at:21)
                precondition(abs(aligned.x)<0.015 && aligned.y>0.99)
            }
            precondition(c.status(at:21,enabled:false).phase == .off)
            precondition(c.bias(at:31) == .zero && c.stepYaw(at:31)==0)
            print("PASS",vehicle ? "mounted passenger" : "walking","late fix; evidence",s.evidenceSeconds,"s; horizontal residual",b)
        }
        precondition(trip(vehicle:true,mounted:false).bias(at:21) == .zero)
        precondition(trip(vehicle:true,fixes:false).bias(at:21) == .zero)
        precondition(trip(vehicle:false,mag:false).stepYaw(at:21)==0)
        // Scalar-only speed, outliers and repeating the same old fix must not
        // silently become calibration evidence, even after a long recording.
        for kind in 0...5 {
            var c=PhoneMovingCalibration()
            for i in 0...1200 {
                let t=Double(i)/50
                motion(&c,t,XY(0.08,-0.04))
                if i%50==0 {
                    let v:XY? = kind==0 ? nil : XY(0,kind==2 ? (i%100==0 ? 1.0 : 3.0) : 1.5)
                    let stamp=kind==3 ? 0 : kind==4 ? t-2 : kind==5 ? t+1 : t
                    c.reference(stamp:stamp,now:t,velocity:v,sigma:kind==1 ? 2 : 0.25)
                }
            }
            precondition(c.status(at:24,enabled:true).phase != .aided && c.bias(at:24) == .zero)
        }
        var lostMag=trip(vehicle:false)
        motion(&lostMag,21.02,XY(0.08,-0.045),mag:false)
        precondition(lostMag.stepYaw(at:21.02)==0)
        var contradictory=trip(vehicle:false)
        motion(&contradictory,21.02,XY(0.08,-0.045))
        contradictory.reference(stamp:21,now:21.02,velocity:XY(2.5,0),sigma:0.25)
        precondition(contradictory.bias(at:21.02) == .zero)
        var c=trip(vehicle:false)
        motion(&c,25,XY(0.08,-0.045),gap:true)
        precondition(c.bias(at:25) == .zero)
        for i in 1...700 {
            let t=25+Double(i)/50;motion(&c,t,XY(0.08,-0.045))
            if i%50==0 {c.reference(stamp:t,now:t,velocity:XY(0,1.5),sigma:0.25)}
        }
        precondition(c.status(at:39,enabled:true).phase == .aided)
        motion(&c,38.9,XY.zero);precondition(c.bias(at:39) == .zero)
        var car=trip(vehicle:true)
        motion(&car,21.02,.zero,vehicle:true,mounted:true,gyro:1.0)
        precondition(car.bias(at:21.02) == .zero)
        // Ground-reference time must align, not form a residual from future
        // acceleration: a short pulse AFTER the last fix is not yet in its window.
        var timed=PhoneMovingCalibration()
        for i in 0...1020 {
            let t=Double(i)/50
            let a=XY(0.08, i>=1000 ? 3.0 : 0)
            motion(&timed,t,a)
            if i>=20 && (i-20)%50==0 {
                timed.reference(stamp:t-0.4,now:t,velocity:XY(0,1.7),sigma:0.24)
            }
        }
        precondition(abs(timed.bias(at:20.4).y)<0.003)
        print("PASS scalar, poor accuracy, contradictory direction, repeat, stale, future, gap/reacquire, clock reversal, mount/turn, magnetic interference and measured-uptime alignment")
    }
}
