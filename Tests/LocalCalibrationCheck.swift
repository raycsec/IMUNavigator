import Foundation
import simd

@main struct LocalCalibrationCheck {
    static func main() {
        typealias V = SIMD3<Double>
        var fit = QuietCalibration()
        let q = simd_quatd(angle:0,axis:V(0,0,1))
        func add(_ t:Double,_ rate:Double = 0) -> DeviceBias? {
            fit.add(time:t,earth:V(0,0.08,0),gyro:V(0,0,rate),gravity:V(0,0,-1),attitude:q)
        }
        for i in 0...180 { precondition(add(Double(i)*0.02)==nil) }
        precondition(add(3.62,1)==nil && fit.progress==0)
        for i in 182...412 { precondition(add(Double(i)*0.02)==nil) }
        precondition(add(10)==nil && fit.progress==0)
        for i in 1...249 { precondition(add(10+Double(i)*0.02)==nil) }
        let bias = add(15)!
        let turn = simd_quatd(angle:Double.pi/2,axis:V(0,0,1))
        precondition(length(bias.earth(turn)-V(-0.08,0,0))<1e-9)
        var course = WalkingAlignment()
        for i in 0...120 {
            let t = Double(i)/30
            course.observe(time:t,point:V(0,t,0),heading:90,rate:0,walking:true)
        }
        precondition(abs(course.angle-Double.pi/2)<0.01 && course.confidence>0.95)
        let corrected = course.correction(at:5)
        for i in 121...135 {
            let t = Double(i)/30
            course.observe(time:t,point:V(0,8-t,0),heading:90,rate:0,walking:true)
        }
        precondition(abs(course.correction(at:6)-corrected)<0.02)
        course.interrupt()
        precondition(course.correction(at:8)>1.5 && course.correction(at:120)==0)
        for i in 0...14 {
            let t = 120+Double(i)/30
            course.observe(time:t,point:V(t,0,0),heading:90,rate:0,walking:true)
        }
        precondition(course.correction(at:121)==0)
        var reverse = WalkingAlignment()
        for i in 0...90 {
            let t = Double(i)/30
            reverse.observe(time:t,point:V(0,-t,0),heading:i%2==0 ? 1 : 359,rate:0,walking:true)
        }
        precondition(abs(abs(reverse.angle)-Double.pi)<0.02)
        print("PASS body bias, disturbed calibration, pose change, circular walking offset and expiry")
    }
}
