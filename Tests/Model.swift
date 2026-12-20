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
    }
}
