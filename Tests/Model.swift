import CoreML
import Foundation
import simd

@main struct ModelCheck {
    static func main() async throws {
        let path = URL(fileURLWithPath:"IMUNavigator/RoNIN_Navigation.mlmodel")
        let compiled = try await MLModel.compileModel(at:path)
        let wrapper = RoNINModelWrapper(url:compiled)
        wrapper.switchToBackgroundMode(true)
        for i in 0...200 {
            wrapper.pushData(timestamp:Double(i)/200,acc:simd_double3(0,0,9.80665),gyro:.zero)
        }
        let passed: Bool = await withCheckedContinuation { continuation in
            wrapper.predictVelocity(currentTime:1) { velocity,status in
                print("Core ML smoke",status,velocity as Any)
                continuation.resume(returning:velocity != nil)
            }
        }
        precondition(passed)
        let streamURL = try await MLModel.compileModel(at:URL(fileURLWithPath:"IMUNavigator/TartanVelocity.mlmodel"))
        for vehicle in [false,true] {
            let stream = StreamingVelocity(url:streamURL)
            let token = UUID()
            var last = Vector.zero
            for j in 0..<4 {
                var batch = [MLBufferData]()
                for i in 0..<40 {
                    let t = Double(j)+Double(i)/40
                    let gyro = Vector(0.3*sin(t*8),0.25*cos(t*4),0.01)
                    let force = Vector(2*sin(t*6),1.5*cos(t*5),9.80665+2*cos(t*12))
                    batch.append(MLBufferData(timestamp:t,acc:force,gyro:gyro))
                }
                last = await withCheckedContinuation { continuation in
                    stream.infer(batch,vehicle:vehicle,token:token,background:true) { v,info in
                        guard let v else { fatalError(info) }
                        continuation.resume(returning:v)
                    }
                }
            }
            let expected = vehicle ? Vector(0.770079,-0.065774,-0.001823) : Vector(-0.166791,0.075053,0.440150)
            print("Tartan parity",vehicle,last,length(last-expected))
            precondition(length(last-expected)<0.035)
        }
    }
}
