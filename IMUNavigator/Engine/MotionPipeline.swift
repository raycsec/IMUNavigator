import Foundation
import CoreMotion
import simd

nonisolated struct MotionSample: Sendable {
    let timestamp: Double
    let heading: Double
    let yaw: Double
    let magnetic: Bool
    let rotation: simd_quatd
    let device: Vector
    let gyro: Vector
    let gravity: Vector
    let earth: Vector
    let globalGyro: Vector
    let specificForce: Vector
    let bodyForce: Vector

    init?(_ data: CMDeviceMotion) {
        let q = data.attitude.quaternion
        let a = data.userAcceleration
        let g = data.rotationRate
        let down = data.gravity
        timestamp = data.timestamp
        heading = data.heading
        yaw = data.attitude.yaw
        magnetic = data.magneticField.accuracy != .uncalibrated
        rotation = simd_quatd(ix:q.x,iy:q.y,iz:q.z,r:q.w)
        device = Vector(a.x,a.y,a.z)
        gyro = Vector(g.x,g.y,g.z)
        gravity = Vector(down.x,down.y,down.z)
        let world = rotation.act(device)
        let rate = rotation.act(gyro)
        earth = Vector(-world.y,world.x,world.z)*9.80665
        globalGyro = Vector(-rate.y,rate.x,rate.z)
        specificForce = Vector(0,0,9.80665)-earth
        bodyForce = -(device+gravity)*9.80665
        guard timestamp.isFinite,heading.isFinite,yaw.isFinite,length(earth).isFinite,
              length(globalGyro).isFinite,length(gravity).isFinite else { return nil }
    }
}

nonisolated final class MotionPipeline: @unchecked Sendable {
    let input = OperationQueue()
    private let worker = DispatchQueue(label:"com.raysec.motion",qos:.userInitiated)
    private var pending = [MotionSample]()
    private var scheduled = false

    init() {
        input.maxConcurrentOperationCount = 1
        input.qualityOfService = .userInitiated
        input.underlyingQueue = worker
    }

    func start(_ manager: CMMotionManager, frame: CMAttitudeReferenceFrame,
               ready: @escaping @MainActor @Sendable () -> Void) {
        manager.startDeviceMotionUpdates(using:frame,to:input) { [weak self] data,_ in
            guard let self, let data, let sample = MotionSample(data) else { return }
            if self.pending.count>=2048 { self.pending.removeFirst(256) }
            self.pending.append(sample)
            guard !self.scheduled else { return }
            self.scheduled = true
            DispatchQueue.main.asyncAfter(deadline:.now()+0.012) { ready() }
        }
    }

    func drain() -> [MotionSample] {
        worker.sync {
            scheduled = false
            let batch = pending
            pending = []
            return batch
        }
    }
}
