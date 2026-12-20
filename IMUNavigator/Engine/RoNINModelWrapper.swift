import Foundation
import CoreML
import simd

nonisolated struct MLBufferData {
    let timestamp: TimeInterval
    let acc: simd_double3
    let gyro: simd_double3
}

nonisolated final class RoNINModelWrapper: @unchecked Sendable {
    static let shared = RoNINModelWrapper()
    private let queue = DispatchQueue(label:"com.raysec.inference",qos:.userInitiated)
    private var model: MLModel?
    private var tensor: MLMultiArray?
    private var input = ""
    private var output = ""
    private var backend = ""
    private var failed = false
    private var background = false
    private var buffer = [MLBufferData]()
    private var features = [Float](repeating:0,count:1200)
    private let url: URL?

    init(url: URL? = Bundle.main.url(forResource:"RoNIN_Navigation",withExtension:"mlmodelc")) {
        self.url = url
    }

    func switchToBackgroundMode(_ active: Bool) {
        queue.async {
            guard self.background != active else { return }
            self.background = active
            self.clearModel()
        }
    }

    func resetPolicy() { queue.async { self.clearModel() } }
    func resetWindow() { queue.async { self.buffer.removeAll(keepingCapacity:true) } }

    private func clearModel() {
        model = nil
        tensor = nil
        failed = false
    }

    private func load(cpu: Bool = false) -> Bool {
        guard let url, !failed else { return false }
        let config = MLModelConfiguration()
        let policy = UserDefaults.standard.string(forKey:"modelBackend") ?? "ane"
        if cpu || background || policy == "cpu" {
            config.computeUnits = .cpuOnly
            backend = "CPU"
        } else if policy == "auto" {
            config.computeUnits = .all
            backend = "Auto"
        } else {
            config.computeUnits = .cpuAndNeuralEngine
            backend = "ANE + CPU"
        }
        do {
            let network = try MLModel(contentsOf:url,configuration:config)
            guard let entry = network.modelDescription.inputDescriptionsByName.first,
                  let spec = entry.value.multiArrayConstraint,
                  spec.shape.map({ $0.intValue }) == [1,6,200],
                  let result = network.modelDescription.outputDescriptionsByName.keys.first else {
                failed = true
                return false
            }
            tensor = try MLMultiArray(shape:spec.shape,dataType:spec.dataType)
            input = entry.key
            output = result
            model = network
            return true
        } catch {
            if config.computeUnits != .cpuOnly { return load(cpu:true) }
            failed = true
            return false
        }
    }

    func pushData(timestamp: Double, acc: simd_double3, gyro: simd_double3) {
        queue.async {
            if let last = self.buffer.last {
                guard timestamp>last.timestamp else { return }
                if timestamp-last.timestamp>0.08 { self.buffer.removeAll(keepingCapacity:true) }
            }
            self.buffer.append(MLBufferData(timestamp:timestamp,acc:acc,gyro:gyro))
            if self.buffer.count>320 { self.buffer.removeFirst(64) }
        }
    }

    private func fill(_ array: MLMultiArray, end: Double) {
        var index = 0
        for i in 0..<200 {
            let t = end-Double(199-i)/200
            while index+1<buffer.count && buffer[index].timestamp<t { index += 1 }
            let a = buffer[max(0,index-1)]
            let b = buffer[index]
            let w = max(0,min(1,(t-a.timestamp)/max(1e-9,b.timestamp-a.timestamp)))
            let gyro = a.gyro+(b.gyro-a.gyro)*w
            let acc = a.acc+(b.acc-a.acc)*w
            for axis in 0..<3 {
                features[axis*200+i] = Float(gyro[axis])
                features[(axis+3)*200+i] = Float(acc[axis])
            }
        }
        if array.dataType == .float32 && array.strides.map({$0.intValue}) == [1200,200,1] {
            array.withUnsafeMutableBytes { bytes,_ in
                features.withUnsafeBytes { source in bytes.copyMemory(from:source) }
            }
        } else {
            for i in features.indices { array[i] = NSNumber(value:features[i]) }
        }
    }

    func predictVelocity(currentTime: Double, completion: @escaping (simd_double2?,String) -> Void) {
        queue.async {
            guard let first = self.buffer.first, currentTime-first.timestamp>=0.995,
                  self.buffer.count>=40 else { completion(nil,"采集首秒窗口"); return }
            guard self.model != nil || self.load(), let model = self.model, let tensor = self.tensor else {
                completion(nil,"模型不可用"); return
            }
            let start = ProcessInfo.processInfo.systemUptime
            self.fill(tensor,end:currentTime)
            do {
                let provider = try MLDictionaryFeatureProvider(dictionary:[self.input:tensor])
                let prediction = try model.prediction(from:provider)
                guard let y = prediction.featureValue(for:self.output)?.multiArrayValue,y.count>=2 else {
                    completion(nil,"输出结构不匹配"); return
                }
                let v = simd_double2(y[0].doubleValue,y[1].doubleValue)
                guard length(v).isFinite,length(v)<12 else { completion(nil,"异常速度"); return }
                let latency = (ProcessInfo.processInfo.systemUptime-start)*1000
                completion(v,self.backend+String(format:" · %.2f ms",latency))
            } catch {
                let retry = self.backend != "CPU"
                self.clearModel()
                if retry { _ = self.load(cpu:true) } else { self.failed = true }
                completion(nil,"推理失败 · 惯导接管")
            }
        }
    }
}
