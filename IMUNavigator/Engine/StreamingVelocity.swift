import Foundation
import CoreML
import simd

nonisolated final class StreamingVelocity: @unchecked Sendable {
    private let queue = DispatchQueue(label:"com.raysec.recurrent",qos:.utility)
    private var model: MLModel?
    private var units: MLComputeUnits?
    private var state = [Float](repeating:0,count:512)
    private var failed = false
    private var generation = UUID()
    private var last = -Double.infinity
    private let url: URL?

    init(url: URL? = Bundle.main.url(forResource:"TartanVelocity",withExtension:"mlmodelc")) {
        self.url = url
    }

    func reset() {
        queue.async {
            self.last = -.infinity
            self.failed = false
            self.model = nil
        }
    }

    func infer(_ samples: [MLBufferData], vehicle: Bool, token: UUID, background: Bool,
               completion: @escaping @Sendable (Vector?,String) -> Void) {
        queue.async {
            guard let url = self.url, let tail = samples.last, let first = samples.first,
                  tail.timestamp-first.timestamp>=0.97, !self.failed else {
                completion(nil,"等待窗口")
                return
            }
            let policy = UserDefaults.standard.string(forKey:"modelBackend") ?? "ane"
            let requested: MLComputeUnits = background || policy=="cpu" ? .cpuOnly : policy=="auto" ? .all : .cpuAndNeuralEngine
            do {
                if self.model == nil || self.units != requested {
                    let config = MLModelConfiguration()
                    config.computeUnits = requested
                    self.model = try MLModel(contentsOf:url,configuration:config)
                    self.units = requested
                }
                guard let model = self.model else { completion(nil,"模型不可用"); return }
                let elapsed = tail.timestamp-self.last
                if self.generation != token || abs(elapsed-1)>0.12 {
                    self.state = Array(repeating:0,count:512)
                }
                self.last = tail.timestamp
                self.generation = token
                let start = ProcessInfo.processInfo.systemUptime
                let input = try MLMultiArray(shape:[1,752],dataType:.float32)
                var values = [Float](repeating:0,count:240)
                var cursor = 0
                for i in 0..<40 {
                    let t = tail.timestamp-Double(39-i)/40
                    while cursor+1<samples.count && samples[cursor].timestamp<t { cursor += 1 }
                    let left = samples[max(0,cursor-1)]
                    let right = samples[cursor]
                    let w = min(1,max(0,(t-left.timestamp)/max(1e-6,right.timestamp-left.timestamp)))
                    let rate = left.gyro+(right.gyro-left.gyro)*w
                    let force = left.acc+(right.acc-left.acc)*w
                    for axis in 0..<3 {
                        values[axis*40+i] = Float(rate[axis])
                        values[(axis+3)*40+i] = Float(force[axis])
                    }
                }
                values.append(contentsOf:self.state)
                input.withUnsafeMutableBytes { bytes,_ in values.withUnsafeBytes { bytes.copyMemory(from:$0) } }
                let features = try MLDictionaryFeatureProvider(dictionary:["packet":input])
                let output = try model.prediction(from:features)
                guard let y = output.featureValue(for:"readout")?.multiArrayValue,y.count==518 else {
                    completion(nil,"输出结构不符"); return
                }
                let k = vehicle ? 3 : 0
                let v = Vector(y[k].doubleValue,y[k+1].doubleValue,y[k+2].doubleValue)
                let memory = (6..<518).map { y[$0].floatValue }
                guard memory.allSatisfy({ $0.isFinite }), length(v)<10 else {
                    self.last = -.infinity
                    completion(nil,"观测异常")
                    return
                }
                self.state = memory
                completion(v,String(format:"%.2f ms",(ProcessInfo.processInfo.systemUptime-start)*1000))
            } catch {
                self.failed = true
                completion(nil,"不可用 · 已隔离")
            }
        }
    }
}
