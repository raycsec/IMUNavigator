import CoreML
import Foundation
import simd

nonisolated struct MLBufferData: Sendable {
    let timestamp: TimeInterval
    let acc: simd_double3
    let gyro: simd_double3

    var valid: Bool {
        timestamp.isFinite && length(acc)<1_000 && length(gyro)<1_000
    }

    static func resample(_ samples: [MLBufferData], end: Double, count: Int, into values: inout [Float]) -> Bool {
        guard let first = samples.first, let last = samples.last,
              count > 0, values.count >= 6*count, end.isFinite,
              abs(last.timestamp-end)<0.0001, end-first.timestamp >= 1-1/Double(count)-1e-6,
              samples.count>=32, samples.allSatisfy({ $0.valid }) else { return false }
        for i in 1..<samples.count {
            let dt = samples[i].timestamp-samples[i-1].timestamp
            guard dt>0, dt<=0.08 else { return false }
        }
        var cursor = 0
        for i in 0..<count {
            let t = end-Double(count-1-i)/Double(count)
            while cursor+1<samples.count && samples[cursor].timestamp<t { cursor += 1 }
            let left = samples[max(0,cursor-1)]
            let right = samples[cursor]
            let w = min(1,max(0,(t-left.timestamp)/max(1e-9,right.timestamp-left.timestamp)))
            let rate = left.gyro+(right.gyro-left.gyro)*w
            let force = left.acc+(right.acc-left.acc)*w
            for axis in 0..<3 {
                values[axis*count+i] = Float(rate[axis])
                values[(axis+3)*count+i] = Float(force[axis])
            }
        }
        return true
    }
}

nonisolated struct ModelEnvironment: Sendable {
    var policy: @Sendable () -> MLComputeUnits = {
        switch UserDefaults.standard.string(forKey:"modelBackend") {
        case "cpu": return .cpuOnly
        case "auto": return .all
        default: return .cpuAndNeuralEngine
        }
    }
    var hot: @Sendable () -> Bool = {
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }
    var load: @Sendable (URL, MLModelConfiguration) throws -> MLModel = {
        try MLModel(contentsOf:$0,configuration:$1)
    }
}

// Use the actual closure-provided strides rather than assuming a model's row
// layout. Skipping size-one dimensions is valid regardless of their stride.
nonisolated enum VelocityTensor {
    static func dense(_ shape: [Int], _ strides: [Int], count: Int) -> Bool {
        guard shape.count == strides.count, !shape.isEmpty else { return false }
        var expected = 1
        for i in shape.indices.reversed() {
            guard shape[i] > 0, shape[i] == 1 || strides[i] == expected else { return false }
            let (next, overflow) = expected.multipliedReportingOverflow(by:shape[i])
            guard !overflow else { return false }
            expected = next
        }
        return expected == count
    }

    private static func coordinates(_ index: Int, shape: [Int]) -> [NSNumber] {
        var offset = index
        var result = Array(repeating:NSNumber(value:0),count:shape.count)
        for i in shape.indices.reversed() {
            result[i] = NSNumber(value:offset % shape[i])
            offset /= shape[i]
        }
        return result
    }

    // Ordinary FP32 buffers get a single copy. Older double-input models
    // convert in a contiguous loop rather than allocating one NSNumber per value.
    static func fill(_ array: MLMultiArray, shape:[Int], values:[Float]) -> Bool {
        guard array.count == values.count, values.count > 0 else { return false }
        let filled: Bool = array.withUnsafeMutableBytes { bytes,strides in
            guard dense(shape,strides,count:values.count) else { return false }
            if array.dataType == .float32 && bytes.count / MemoryLayout<Float>.stride >= values.count {
                values.withUnsafeBytes { bytes.copyMemory(from:$0) }
                return true
            }
            if array.dataType == .double && bytes.count / MemoryLayout<Double>.stride >= values.count {
                let output = bytes.bindMemory(to:Double.self)
                for i in values.indices { output[i] = Double(values[i]) }
                return true
            }
            return false
        }
        if !filled {
            for i in values.indices { array[coordinates(i,shape:shape)] = NSNumber(value:values[i]) }
        }
        return true
    }

    // y[6...] is a 512-element recurrent state. Check finiteness as before;
    // the caller invalidates the entire state if one element is invalid.
    static func recurrentState(_ array: MLMultiArray, into packet: inout [Float]) -> Bool {
        guard array.count == 518, packet.count == 752 else { return false }
        let dims = array.shape.map { $0.intValue }
        if array.dataType == .float32 || array.dataType == .double {
            let result: Bool? = array.withUnsafeBytes { bytes in
                guard dense(dims,array.strides.map { $0.intValue },count:518) else { return nil }
                if array.dataType == .float32 {
                    let source = bytes.bindMemory(to:Float.self)
                    guard source.count >= 518 else { return nil }
                    for j in 0..<512 {
                        let value = source[j+6]
                        guard value.isFinite else { return false }
                        packet[j+240] = value
                    }
                } else {
                    let source = bytes.bindMemory(to:Double.self)
                    guard source.count >= 518 else { return nil }
                    for j in 0..<512 {
                        let value = Float(source[j+6])
                        guard value.isFinite else { return false }
                        packet[j+240] = value
                    }
                }
                return true
            }
            if let result { return result }
        }
        for j in 0..<512 {
            let value = array[coordinates(j+6,shape:dims)].floatValue
            guard value.isFinite else { return false }
            packet[j+240] = value
        }
        return true
    }
}

// Each runner is owned by a single model queue.
nonisolated final class VelocityRunner {
    private enum Admission: Error { case thermal }
    private let environment: ModelEnvironment
    private let url: URL?
    private let shape: [Int]
    private let outputCount: Int
    private var model: MLModel?
    private var tensor: MLMultiArray?
    private var provider: MLDictionaryFeatureProvider?
    private var output = ""
    private var policy: MLComputeUnits?
    private var loadedUnits: MLComputeUnits?
    private var cpuFallback = false
    private var retryAfter = -Double.infinity
    private let control = NSLock()
    private var inBackground = false
    private var revision: UInt64 = 0

    init(url: URL?, shape: [Int], outputCount: Int, environment: ModelEnvironment) {
        self.url = url
        self.shape = shape
        self.outputCount = outputCount
        self.environment = environment
    }

    func switchToBackgroundMode(_ active: Bool) {
        control.withLock {
            if inBackground != active { revision &+= 1 }
            inBackground = active
        }
    }

    var ticket: UInt64 { control.withLock { revision } }

    func invalidate() { control.withLock { revision &+= 1 } }

    private func releaseModel() {
        loadedUnits = nil
        model = nil
        tensor = nil
        provider = nil
    }

    func reset() {
        releaseModel()
        policy = nil
        cpuFallback = false
        retryAfter = -.infinity
    }

    private func predict(_ values: [Float], units: MLComputeUnits, ticket: UInt64) throws -> MLMultiArray {
        guard ticket == self.ticket else { throw CancellationError() }
        if model == nil {
            let config = MLModelConfiguration()
            config.computeUnits = units
            guard let url else { throw CocoaError(.fileNoSuchFile) }
            let net = try environment.load(url,config)
            guard ticket == self.ticket else { throw CancellationError() }
            let description = net.modelDescription
            guard description.inputDescriptionsByName.count==1, description.outputDescriptionsByName.count==1,
                  let entry = description.inputDescriptionsByName.first,
                  let spec = entry.value.multiArrayConstraint,
                  spec.shape.map({ $0.intValue }) == shape,
                  spec.dataType == .float32 || spec.dataType == .double,
                  let result = description.outputDescriptionsByName.keys.first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let buffer = try MLMultiArray(shape:spec.shape,dataType:spec.dataType)
            tensor = buffer
            provider = try MLDictionaryFeatureProvider(dictionary:[entry.key:buffer])
            output = result
            model = net
            loadedUnits = units
        }
        guard let model, let tensor, let provider,
              VelocityTensor.fill(tensor,shape:shape,values:values) else { throw CocoaError(.fileReadCorruptFile) }
        guard control.withLock({ ticket == revision && (!inBackground || units == .cpuOnly) }) else {
            throw CancellationError()
        }
        // Model compilation/loading can take appreciable time; recheck before
        // launching work and never misinterpret thermal refusal as an ANE failure.
        guard !environment.hot() else { throw Admission.thermal }
        let prediction = try model.prediction(from:provider)
        guard ticket == self.ticket else { throw CancellationError() }
        guard let y = prediction.featureValue(for:output)?.multiArrayValue,y.count==outputCount else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return y
    }

    func run(_ values: [Float], background: Bool, started: TimeInterval, ticket: UInt64) -> (MLMultiArray?, String) {
        let state = control.withLock { (revision,inBackground) }
        guard ticket == state.0 else { return (nil,L("过期窗口")) }
        let requested: MLComputeUnits = background || state.1 ? .cpuOnly : environment.policy()
        guard !environment.hot() else { return (nil,L("温控暂停")) }
        if requested != policy {
            // A foreground CPU fallback is already strictly CPU-only. Reuse its
            // single model/tensor/provider when a legal background callback arrives.
            // Never reuse a model configured with broader compute units in background.
            if loadedUnits != requested { releaseModel() }
            policy = requested
            cpuFallback = false
            retryAfter = -.infinity
        }
        guard started>=retryAfter else { return (nil,L("等待重试")) }
        var units = cpuFallback ? MLComputeUnits.cpuOnly : requested
        while true {
            do {
                let result = try predict(values,units:units,ticket:ticket)
                let ms = (ProcessInfo.processInfo.systemUptime-started)*1000
                let name = cpuFallback ? L("CPU 回退") : units == .cpuOnly ? "CPU" : units == .all ? L("自动分配") : L("允许 ANE / CPU")
                return (result,name+String(format:" · %.2f ms",ms))
            } catch Admission.thermal {
                return (nil,L("温控暂停"))
            } catch {
                guard ticket == self.ticket, !(error is CancellationError) else { return (nil,L("过期窗口")) }
                releaseModel()
                if units == .cpuOnly {
                    retryAfter = ProcessInfo.processInfo.systemUptime+5
                    return (nil,L("推理失败 · 惯导接管"))
                }
                units = .cpuOnly
                cpuFallback = true
            }
        }
    }
}

nonisolated final class RoNINModelWrapper: @unchecked Sendable {
    static let shared = RoNINModelWrapper()
    private let queue = DispatchQueue(label:"com.raysec.inference",qos:.userInitiated)
    private let runner: VelocityRunner
    private var buffer = [MLBufferData]()
    private var features = [Float](repeating:0,count:1200)

    init(url: URL? = Bundle.main.url(forResource:"RoNIN_Navigation",withExtension:"mlmodelc"),
         environment: ModelEnvironment = ModelEnvironment()) {
        runner = VelocityRunner(url:url,shape:[1,6,200],outputCount:2,environment:environment)
    }

    func switchToBackgroundMode(_ active: Bool) { runner.switchToBackgroundMode(active) }

    func resetWindow(reloadModel: Bool = false) {
        runner.invalidate()
        queue.async {
            self.buffer.removeAll(keepingCapacity:true)
            if reloadModel { self.runner.reset() }
        }
    }

    func pushData(timestamp: Double, acc: simd_double3, gyro: simd_double3) {
        queue.async {
            let sample = MLBufferData(timestamp:timestamp,acc:acc,gyro:gyro)
            guard sample.valid else { self.buffer.removeAll(keepingCapacity:true); return }
            if let last = self.buffer.last {
                guard timestamp>last.timestamp else { return }
                if timestamp-last.timestamp>0.08 { self.buffer.removeAll(keepingCapacity:true) }
            }
            self.buffer.append(sample)
            if self.buffer.count>320 { self.buffer.removeFirst(64) }
        }
    }

    func predictVelocity(currentTime: Double, samples: [MLBufferData]? = nil,
                         completion: @escaping (simd_double2?,String) -> Void) {
        let ticket = runner.ticket
        queue.async {
            let start = ProcessInfo.processInfo.systemUptime
            guard self.runner.ticket == ticket else { completion(nil,L("过期窗口")); return }
            guard MLBufferData.resample(samples ?? self.buffer,end:currentTime,count:200,into:&self.features) else {
                completion(nil,L("等待连续窗口")); return
            }
            let (output,status) = self.runner.run(self.features,background:false,started:start,ticket:ticket)
            guard let y = output else { completion(nil,status); return }
            let v = simd_double2(y[0].doubleValue,y[1].doubleValue)
            guard length(v).isFinite,length(v)<12 else { completion(nil,L("异常速度")); return }
            completion(v,status)
        }
    }
}
