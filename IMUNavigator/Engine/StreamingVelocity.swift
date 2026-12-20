import Foundation
import CoreML
import simd

nonisolated final class StreamingVelocity: @unchecked Sendable {
    private let queue = DispatchQueue(label:"com.raysec.recurrent",qos:.utility)
    private let runner: VelocityRunner
    private var packet = [Float](repeating:0,count:752)
    private var generation: UUID?
    private var last = -Double.infinity
    private var wasVehicle = false

    init(url: URL? = Bundle.main.url(forResource:"TartanVelocity",withExtension:"mlmodelc"),
         environment: ModelEnvironment = ModelEnvironment()) {
        runner = VelocityRunner(url:url,shape:[1,752],outputCount:518,environment:environment)
    }

    func switchToBackgroundMode(_ active: Bool) { runner.switchToBackgroundMode(active) }

    func reset(reloadModel: Bool = true) {
        runner.invalidate()
        queue.async {
            self.generation = nil
            self.last = -.infinity
            for i in 240..<752 { self.packet[i] = 0 }
            if reloadModel { self.runner.reset() }
        }
    }

    func infer(_ samples: [MLBufferData], vehicle: Bool, token: UUID, background: Bool,
               completion: @escaping @Sendable (Vector?,String) -> Void) {
        let ticket = runner.ticket
        queue.async {
            let start = ProcessInfo.processInfo.systemUptime
            guard self.runner.ticket == ticket else { completion(nil,L("过期窗口")); return }
            guard let tail = samples.last, let first = samples.first,
                  tail.timestamp-first.timestamp<=1.12,
                  MLBufferData.resample(samples,end:tail.timestamp,count:40,into:&self.packet) else {
                completion(nil,L("等待连续窗口")); return
            }
            let elapsed = tail.timestamp-self.last
            let sameSession = self.generation == token
            guard !sameSession || elapsed>0 else { completion(nil,L("过期窗口")); return }
            if !sameSession || self.wasVehicle != vehicle || abs(elapsed-1)>0.12 {
                for i in 240..<752 { self.packet[i] = 0 }
            }
            let (result,status) = self.runner.run(self.packet,background:background,started:start,ticket:ticket)
            guard let y = result else { self.generation = nil; completion(nil,status); return }
            let k = vehicle ? 3 : 0
            let v = Vector(y[k].doubleValue,y[k+1].doubleValue,y[k+2].doubleValue)
            guard length(v)<10 else { self.generation = nil; completion(nil,L("观测异常")); return }
            for i in 0..<512 {
                let value = y[i+6].floatValue
                guard value.isFinite else { self.generation = nil; completion(nil,L("循环状态异常")); return }
                self.packet[240+i] = value
            }
            self.last = tail.timestamp
            self.generation = token
            self.wasVehicle = vehicle
            completion(v,status)
        }
    }
}
