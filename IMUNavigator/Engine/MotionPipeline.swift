import Foundation
import CoreMotion
import simd
import os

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
}

extension MotionSample {
    nonisolated init?(_ data: CMDeviceMotion) {
        let q = data.attitude.quaternion
        let a = data.userAcceleration
        let g = data.rotationRate
        let down = data.gravity
        timestamp = data.timestamp
        heading = data.heading
        yaw = data.attitude.yaw
        let field = data.magneticField
        let magnitude = length(Vector(field.field.x,field.field.y,field.field.z))
        magnetic = (field.accuracy == .high || field.accuracy == .medium) && (18...75).contains(magnitude)
        rotation = simd_quatd(ix:q.x,iy:q.y,iz:q.z,r:q.w)
        device = Vector(a.x,a.y,a.z)
        gyro = Vector(g.x,g.y,g.z)
        gravity = Vector(down.x,down.y,down.z)
        let forces = MotionAxes.force(user:device,gravity:gravity,attitude:rotation)
        bodyForce = forces.0
        specificForce = forces.1
        earth = forces.2
        globalGyro = MotionAxes.enu(gyro,attitude:rotation)
        guard timestamp.isFinite,heading.isFinite,yaw.isFinite,length(earth).isFinite,
              length(globalGyro).isFinite,length(gravity).isFinite else { return nil }
    }
}

nonisolated final class MotionPipeline: @unchecked Sendable {
    let input = OperationQueue()
    private let worker = DispatchQueue(label:"com.raysec.motion",qos:.userInitiated)
    private struct Inbox: Sendable {
        var samples: [MotionSample] = []
        var scheduled = false
        var generation = 0
        var dropped = 0
    }
    private let inbox = OSAllocatedUnfairLock(initialState:Inbox())

    init() {
        input.maxConcurrentOperationCount = 1
        input.qualityOfService = .userInitiated
        input.underlyingQueue = worker
    }

    func start(_ manager: CMMotionManager, frame: CMAttitudeReferenceFrame,
               ready: @escaping @MainActor @Sendable () -> Void) {
        let generation = inbox.withLock { $0.generation }
        manager.startDeviceMotionUpdates(using:frame,to:input) { [weak self] data,_ in
            guard let self, let data, let sample = MotionSample(data) else { return }
            let wake = self.inbox.withLock { box -> Bool in
                guard box.generation==generation else { return false }
                if box.samples.count>=2048 {
                    box.samples.removeFirst(256)
                    box.dropped += 256
                }
                box.samples.append(sample)
                if box.scheduled { return false }
                box.scheduled = true
                return true
            }
            if wake { DispatchQueue.main.asyncAfter(deadline:.now()+0.012) { ready() } }
        }
    }

    func stop(_ manager: CMMotionManager) {
        manager.stopDeviceMotionUpdates()
        inbox.withLock { box in
            box = Inbox(generation:box.generation+1)
        }
    }

    func drain() -> (samples:[MotionSample],dropped:Int) {
        inbox.withLock { box in
            defer { box.scheduled = false; box.samples = []; box.dropped = 0 }
            return (box.samples,box.dropped)
        }
    }
}
