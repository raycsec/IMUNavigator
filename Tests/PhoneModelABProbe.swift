import CoreML
import CryptoKit
import Foundation
import simd

// Common ABI fixture for both unmodified production wrapper revisions.
typealias Vector = SIMD3<Double>

private final class LoadTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [String] = []
    func load(_ url: URL, _ config: MLModelConfiguration) throws -> MLModel {
        lock.withLock { attempts.append(config.computeUnits == .cpuOnly ? "CPU" : "CPU_ANE_ALLOWED") }
        return try MLModel(contentsOf:url, configuration:config)
    }
    var snapshot: [String] { lock.withLock { attempts } }
}

private struct Sample: Encodable {
    let window: Int
    let milliseconds: Double
    let velocity: [Double]
    let explicitCPUFallback: Bool
}
private struct Report: Encodable {
    let model: String, policy: String, inputSHA256: String
    let thermalBefore: Int, thermalAfter: Int
    let loads: [String], samples: [Sample]
}
private struct ProbeError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

@main struct PhoneModelABProbe {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, ["ronin","tartan-walk","tartan-ride"].contains(args[1]),
              ["CPU","CPU_ANE_ALLOWED"].contains(args[2]), let count = Int(args[4]), (3...65).contains(count)
        else { throw ProbeError("expected model, policy, compiled-model directory and window count") }
        let name = args[1], policy = args[2], url = URL(fileURLWithPath:args[3])
        let units: MLComputeUnits = policy == "CPU" ? .cpuOnly : .cpuAndNeuralEngine
        let trace = LoadTrace()
        let env = ModelEnvironment(policy:{ units },load:{ try trace.load($0,$1) })
        // Compile happens outside this process. A new wrapper loads its actual
        // model on its first request. Do not call this a fresh OS disk/ANE cache.
        let short = name == "ronin" ? RoNINModelWrapper(url:url,environment:env) : nil
        let seq = name != "ronin" ? StreamingVelocity(url:url,environment:env) : nil
        let token = UUID()
        var hash = SHA256(), fixture = [[MLBufferData]]()
        for n in 0..<count {
            var samples = [MLBufferData](), bytes = Data()
            samples.reserveCapacity(201)
            for j in 0...200 {
                let t = Double(n) + Double(j)/200, a = t * (2 * Double.pi)
                let acc = Vector(sin(2*a),cos(a),9.80665+0.35*sin(2.1*a))
                let gyro = Vector(0.2*cos(a),0.1*sin(1.9*a),0.12)
                samples.append(.init(timestamp:t,acc:acc,gyro:gyro))
                for x in [t,acc.x,acc.y,acc.z,gyro.x,gyro.y,gyro.z] {
                    var bit = x.bitPattern.littleEndian
                    withUnsafeBytes(of:&bit) { bytes.append(contentsOf:$0) }
                }
            }
            hash.update(data:bytes)
            fixture.append(samples)
        }
        let before = ProcessInfo.processInfo.thermalState.rawValue
        var rows = [Sample]()
        for n in fixture.indices {
            let samples = fixture[n]
            let start = DispatchTime.now().uptimeNanoseconds
            // Keep the measured section identical: wrapper enqueue, resampling,
            // provider/tensor setup, actual prediction, state copy, callback.
            let (v,status): ([Double]?,String) = await withCheckedContinuation { c in
                if let short {
                    short.predictVelocity(currentTime:Double(n+1),samples:samples) { x,s in
                        c.resume(returning:(x.map { [$0.x,$0.y] },s))
                    }
                } else if let seq {
                    seq.infer(samples,vehicle:name == "tartan-ride",token:token,background:false) { x,s in
                        c.resume(returning:(x.map { [$0.x,$0.y,$0.z] },s))
                    }
                } else { c.resume(returning:(nil,"no model")) }
            }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
            guard let v, v.allSatisfy({ $0.isFinite }) else {
                throw ProbeError("No measured output for \(name) \(policy) at window \(n): \(status)")
            }
            rows.append(Sample(window:n,milliseconds:elapsed,velocity:v,
                               explicitCPUFallback:policy != "CPU" && trace.snapshot.last == "CPU"))
        }
        let report = Report(model:name,policy:policy,inputSHA256:hash.finalize().map { String(format:"%02x",$0) }.joined(),
                            thermalBefore:before,thermalAfter:ProcessInfo.processInfo.thermalState.rawValue,
                            loads:trace.snapshot,samples:rows)
        FileHandle.standardOutput.write(try JSONEncoder().encode(report))
    }
}
