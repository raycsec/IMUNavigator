import CoreML
import Foundation
import simd

private final class PolicyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var selection = MLComputeUnits.cpuAndNeuralEngine
    var requested: MLComputeUnits {
        get { lock.withLock { selection } }
        set { lock.withLock { selection = newValue } }
    }
    private let firstLoad: DispatchSemaphore?
    private var loads = [MLComputeUnits]()
    var attempted: [MLComputeUnits] { lock.withLock { loads } }
    private var hotValue = false
    private var rejectValue = false
    var hot: Bool {
        get { lock.withLock { hotValue } }
        set { lock.withLock { hotValue = newValue } }
    }
    var rejectCPU: Bool {
        get { lock.withLock { rejectValue } }
        set { lock.withLock { rejectValue = newValue } }
    }

    init(firstLoad: DispatchSemaphore? = nil) { self.firstLoad = firstLoad }

    var environment: ModelEnvironment {
        ModelEnvironment(policy:{ self.requested }, hot:{ self.hot }, load:{ url,config in
            let first = self.lock.withLock {
                self.loads.append(config.computeUnits)
                return self.loads.count==1
            }
            if first, let gate = self.firstLoad, gate.wait(timeout:.now()+15) != .success {
                fatalError("Backend switch failed to release the model queue")
            }
            guard config.computeUnits == .cpuOnly, !self.rejectCPU else { throw CocoaError(.fileReadUnknown) }
            return try MLModel(contentsOf:url,configuration:config)
        })
    }
}

@main struct ModelCheck {
    private static func window(_ second: Int, at offset: Int? = nil) -> [MLBufferData] {
        var batch = [MLBufferData]()
        for i in 0..<40 {
            let t = Double(second)+Double(i)/40
            let stamp = Double(offset ?? second)+Double(i)/40
            let gyro = Vector(0.3*sin(t*8),0.25*cos(t*4),0.01)
            let force = Vector(2*sin(t*6),1.5*cos(t*5),9.80665+2*cos(t*12))
            batch.append(MLBufferData(timestamp:stamp,acc:force,gyro:gyro))
        }
        return batch
    }

    private static func run(_ stream: StreamingVelocity, _ samples: [MLBufferData], token: UUID, vehicle: Bool = false, background: Bool = true) async -> Vector? {
        await withCheckedContinuation { c in
            stream.infer(samples,vehicle:vehicle,token:token,background:background) { v,status in
                if v == nil { print("Tartan guarded",status) }
                c.resume(returning:v)
            }
        }
    }

    private static func ronin(_ wrapper: RoNINModelWrapper, at time: Double) async -> SIMD2<Double>? {
        await withCheckedContinuation { c in
            wrapper.predictVelocity(currentTime:time) { velocity,status in
                print("RoNIN",status,velocity as Any)
                c.resume(returning:velocity)
            }
        }
    }

    private static func checkResampling() {
        var sampled = [Float](repeating:0,count:240)
        let reference = window(0)
        precondition(MLBufferData.resample(reference,end:0.975,count:40,into:&sampled))
        for i in 0..<40 {
            for axis in 0..<3 {
                precondition(abs(Double(sampled[axis*40+i])-reference[i].gyro[axis])<1e-5)
                precondition(abs(Double(sampled[(axis+3)*40+i])-reference[i].acc[axis])<1e-5)
            }
        }
        var malformed = reference
        malformed.swapAt(5,6)
        precondition(!MLBufferData.resample(malformed,end:0.975,count:40,into:&sampled))
        malformed = reference
        malformed.removeSubrange(10...14)
        precondition(!MLBufferData.resample(malformed,end:0.975,count:40,into:&sampled))
        malformed = reference
        malformed[4] = MLBufferData(timestamp:0.1,acc:Vector(.nan,0,0),gyro:.zero)
        precondition(!MLBufferData.resample(malformed,end:0.975,count:40,into:&sampled))
    }

    @MainActor
    private static func backendSwitch(shortURL: URL, sequenceURL: URL) async throws {
        let gate = DispatchSemaphore(value:0)
        let short = PolicyProbe(firstLoad:gate), sequence = PolicyProbe(firstLoad:gate)
        let wrapper = RoNINModelWrapper(url:shortURL,environment:short.environment)
        let stream = StreamingVelocity(url:sequenceURL,environment:sequence.environment)
        var time = 0.0
        let engine = VelocityFusion(short:wrapper,sequence:stream,clock:{ time })
        let attitude = simd_quatd(angle:0,axis:Vector(0,0,1))
        let force = Vector(0,0,9.80665)
        func feed(_ range: ClosedRange<Int>) {
            for i in range {
                time = Double(i)/200
                if i%4==0 { engine.visual(time:time,point:Vector(time,0,0)) }
                let out = engine.tick(time:time,rotation:attitude,force:force,gyro:.zero,specific:force,
                                      globalRate:.zero,walking:true,riding:false,fix:nil,visual:true,hot:false,yaw:0)
                precondition(out == nil)
            }
        }
        feed(0...200)
        for _ in 0..<200 where short.attempted.isEmpty || sequence.attempted.isEmpty {
            try await Task.sleep(for:.milliseconds(15))
        }
        precondition(short.attempted == [.cpuAndNeuralEngine] && sequence.attempted == [.cpuAndNeuralEngine])
        short.requested = .cpuOnly
        sequence.requested = .cpuOnly
        engine.changeBackend()
        gate.signal()
        gate.signal()
        feed(201...300)
        let stale = await ronin(wrapper,at:time)
        precondition(stale == nil && engine.shortCount==0 && engine.sequenceCount==0)
        precondition(short.attempted.count==1 && sequence.attempted.count==1)
        feed(301...401)
        for _ in 0..<200 where engine.shortCount<1 || engine.sequenceCount<1 {
            try await Task.sleep(for:.milliseconds(30))
        }
        precondition(engine.shortCount==1 && engine.sequenceCount==1)
        precondition(short.attempted == [.cpuAndNeuralEngine,.cpuOnly] && sequence.attempted == short.attempted)
        feed(402...602)
        engine.setBackground(true)
        short.requested = .all
        sequence.requested = .all
        engine.changeBackend()
        for i in 0...200 { wrapper.pushData(timestamp:Double(i)/200,acc:force,gyro:.zero) }
        let cpuShort = await ronin(wrapper,at:1)
        let cpuSequence = await run(stream,window(0),token:UUID(),background:false)
        precondition(cpuShort != nil && cpuSequence != nil)
        precondition(short.attempted == [.cpuAndNeuralEngine,.cpuOnly,.cpuOnly] && sequence.attempted == short.attempted)
        precondition(engine.shortCount==1 && engine.sequenceCount==1)
        engine.setBackground(false)
        for i in 0...200 { wrapper.pushData(timestamp:Double(i)/200,acc:force,gyro:.zero) }
        let autoShort = await ronin(wrapper,at:1)
        let autoSequence = await run(stream,window(0),token:UUID(),background:false)
        precondition(autoShort != nil && autoSequence != nil)
        precondition(Array(short.attempted.suffix(2)) == [.all,.cpuOnly] && sequence.attempted == short.attempted)
        print("PASS in-flight backend changes, window reset, background CPU, restored foreground policy")
    }

    @MainActor
    private static func integration(shortURL: URL, sequenceURL: URL) async throws {
        let cpu = ModelEnvironment(policy:{ .cpuOnly },hot:{ false })
        var time = 0.0
        let engine = VelocityFusion(short:RoNINModelWrapper(url:shortURL,environment:cpu),
                                    sequence:StreamingVelocity(url:sequenceURL,environment:cpu),clock:{ time })
        let attitude = simd_quatd(angle:0,axis:Vector(0,0,1))
        let force = Vector(0,0,9.80665)
        func window(_ start: Double, vehicle: Bool, hot: Bool) {
            for i in 0...200 {
                time = start+Double(i)/200
                if i%4==0 { engine.visual(time:time,point:Vector(time,0,0)) }
                let fix = vehicle ? GroundObservation(time:time,speed:2,velocity:Vector(2,0,0),sigma:0.3) : nil
                let output = engine.tick(time:time,rotation:attitude,force:force,gyro:.zero,
                    specific:force,globalRate:.zero,walking:!vehicle,riding:vehicle,fix:fix,
                    visual:!vehicle,hot:hot,yaw:0)
                precondition(output == nil)
            }
        }
        window(0,vehicle:false,hot:false)
        engine.setBackground(true)
        try await Task.sleep(for:.milliseconds(100))
        precondition(engine.sequenceCount==0 && engine.shortCount==0)
        engine.setBackground(false)
        window(2,vehicle:false,hot:false)
        for _ in 0..<100 where engine.sequenceCount<1 || engine.shortCount<1 { try await Task.sleep(for:.milliseconds(30)) }
        precondition(engine.shortCount==1 && engine.sequenceCount==1)
        engine.setBackground(true)
        window(4,vehicle:true,hot:false)
        for _ in 0..<100 where engine.sequenceCount<2 { try await Task.sleep(for:.milliseconds(30)) }
        precondition(engine.sequenceCount==2 && engine.shortCount==1)
        window(6,vehicle:false,hot:true)
        precondition(engine.choice=="旁路" && engine.sequenceCount==2 && engine.shortCount==1)
        print("PASS end-to-end Core ML dispatch, background stale rejection and vehicle routing")
    }


    @MainActor
    private static func motionModes(shortURL: URL, sequenceURL: URL) async throws {
        let cpu = ModelEnvironment(policy:{ .cpuOnly },hot:{ false })
        var time = 0.0
        let fusion = VelocityFusion(short:RoNINModelWrapper(url:shortURL,environment:cpu),
                                    sequence:StreamingVelocity(url:sequenceURL,environment:cpu),clock:{ time })
        let attitude = simd_quatd(angle:0,axis:Vector(0,0,1))
        let force = Vector(0,0,MotionAxes.g)
        func feed(walking: Bool = false, riding: Bool = false, camera: Bool = false,
                  diagnostic: Bool = false, hz: Int = 100, moving: Bool = false, quietIMU: Bool = false) {
            fusion.reset(calibration:true)
            for i in 0...hz {
                time = Double(i)/Double(hz)
                if camera && i%2==0 {
                    fusion.visual(time:time,point:Vector(moving ? 1.2*time : 0,0,0))
                }
                let active = force+Vector(moving && !quietIMU ? sin(time*13) : 0,0,0)
                let value = fusion.tick(time:time,rotation:attitude,force:active,gyro:.zero,specific:active,
                    globalRate:.zero,walking:walking,riding:riding,fix:nil,visual:camera,
                    hot:false,yaw:0,diagnostics:diagnostic)
                precondition(value == nil && fusion.choice=="旁路")
            }
        }
        func expect(_ short: Int, _ sequence: Int) async throws {
            for _ in 0..<200 where fusion.shortCount<short || fusion.sequenceCount<sequence {
                try await Task.sleep(for:.milliseconds(25))
            }
            precondition(fusion.shortCount==short && fusion.sequenceCount==sequence)
        }
        feed(camera:true,moving:true)
        try await expect(1,1)
        precondition(fusion.shortPrediction != nil && fusion.sequencePrediction != nil)
        precondition(fusion.shortReason==L("校准与验证中") && fusion.sequenceReason==L("校准与验证中"))
        feed(walking:true)
        try await expect(2,2)
        precondition(fusion.shortReason==L("等待可靠参考速度") && fusion.sequenceReason==L("等待可靠参考速度"))
        feed(riding:true)
        try await expect(2,3)
        precondition(fusion.shortPrediction==nil && fusion.sequencePrediction != nil)
        precondition(fusion.shortReason==L("车载使用 TartanIMU"))
        feed(diagnostic:true,hz:50)
        try await expect(3,4)
        precondition(fusion.shortPrediction != nil && fusion.sequencePrediction != nil)
        precondition(fusion.shortReason==L("仅诊断，不参与融合") && fusion.sequenceReason==L("仅诊断，不参与融合"))
        time += 2
        precondition(fusion.shortPrediction==nil && fusion.sequencePrediction==nil)
        feed(camera:true)
        precondition(fusion.shortReason==L("静止待机") && fusion.sequenceReason==L("静止待机"))
        fusion.setBackground(true)
        feed(diagnostic:true)
        precondition(fusion.shortReason==L("后台等待有效校准") && fusion.sequenceReason==L("后台等待有效校准"))
        try await Task.sleep(for:.milliseconds(100))
        try await expect(3,4)
        fusion.setBackground(false)
        feed(diagnostic:true)
        try await expect(4,5)
        fusion.reset(calibration:true)
        for i in 0...100 {
            time = Double(i)/100
            let motion = (i/20).isMultiple(of:2)
            fusion.visual(time:time,point:motion ? Vector(time,0,0) : nil)
            let value = fusion.tick(time:time,rotation:attitude,force:force,gyro:.zero,specific:force,
                globalRate:.zero,walking:motion,riding:false,fix:nil,visual:motion,hot:false,yaw:0,diagnostics:true)
            precondition(value == nil && fusion.choice=="旁路")
        }
        try await expect(5,6)
        precondition(fusion.shortReason==L("仅诊断，不参与融合") && fusion.sequenceReason==L("仅诊断，不参与融合"))
        feed(camera:true,moving:true,quietIMU:true)
        try await expect(6,7)
        precondition(fusion.shortPrediction != nil && fusion.sequencePrediction != nil)
        precondition(fusion.shortReason==L("等待可靠参考速度") && fusion.sequenceReason==L("等待可靠参考速度"))
        print("PASS 100 Hz visual motion without activity, unlabelled walking, vehicle, 50 Hz preview and idle background")
    }

    private static func verifyCalibration() {
        let v = SIMD2<Double>(1.1,0)
        var gate = SpeedCalibration()
        for i in 0...4 { gate.observe(v,teacher:v,time:Double(i)) }
        precondition(gate.fitted && !gate.ready)
        for i in 1...30 { gate.observe(v,teacher:v,time:4+Double(i)/100) }
        precondition(gate.estimate(v,time:4.31)==nil)
        for i in 5...8 { gate.observe(v,teacher:v,time:Double(i)) }
        guard let calibrated = gate.estimate(v,time:8) else { fatalError("missing independent validation") }
        precondition(gate.estimate(v,time:16,vehicle:true)==nil && gate.estimate(v,time:53)==nil)
        gate.observe(-v,teacher:v,time:9)
        precondition(!gate.ready)
        gate.observe(v,teacher:v,time:10)
        precondition(gate.ready)
        var rejected = SpeedCalibration()
        for i in 0...16 { rejected.observe(-v,teacher:v,time:Double(i)) }
        precondition(!rejected.ready)
        let good = Vector(1.1,0,0)
        func decide(_ a: VelocityCandidate?, _ b: VelocityCandidate?, reference: Vector? = nil,
                    car: Bool = false) -> VelocityConsensus? {
            VelocityConsensus.decide(time:8.1,recurrent:a,short:b,reference:reference,vehicle:car)
        }
        let other = VelocityCandidate(velocity:Vector(1.25,0,0),time:8,quality:0.75,rmse:0.21)
        let opposite = VelocityCandidate(velocity:-good,time:8,quality:0.85,rmse:0.12)
        let stale = VelocityCandidate(velocity:good,time:2,quality:1,rmse:0.1)
        let fast = VelocityCandidate(velocity:Vector(4,0,0),time:8,quality:1,rmse:0.1)
        guard let pair = decide(calibrated,other,reference:good) else { fatalError("rejected agreeing pair") }
        precondition(pair.choice=="融合" && pair.velocity.x>1.1 && pair.velocity.x<1.175)
        precondition(pair.confidence>0 && pair.confidence<=1)
        precondition(decide(calibrated,nil)?.choice=="TartanIMU" && decide(stale,other)?.choice=="RoNIN")
        precondition(decide(calibrated,opposite)==nil && decide(calibrated,opposite,reference:good)?.choice=="TartanIMU")
        precondition(decide(calibrated,other,reference:.zero)==nil && decide(nil,other,car:true)==nil)
        precondition(decide(fast,nil,car:true)==nil && decide(calibrated,nil,car:true)!.confidence<0.5)
        print("PASS held-out validation, outlier recovery, weighted pair, single fallback, car and stale rejection")
    }

    @MainActor
    private static func calibratedInference(shortURL: URL, sequenceURL: URL, recurrent: Bool) async throws {
        let cpu = ModelEnvironment(policy:{ .cpuOnly },hot:{ false })
        var time = 0.0
        let engine = VelocityFusion(short:RoNINModelWrapper(url:shortURL,environment:cpu),
                                    sequence:StreamingVelocity(url:sequenceURL,environment:cpu),clock:{ time })
        let attitude = simd_quatd(angle:0,axis:Vector(0,0,1))
        let target = recurrent ? "TartanIMU" : "RoNIN"
        let speed = recurrent ? 0.8 : 1.0
        var nav = Navigation()
        var verified = false, stepAided = false, inertial = false
        // Periodic signals exercise the deployed networks and fusion path, not field accuracy.
        for i in 0...1850 {
            time = Double(i)/100
            let a = time*2*Double.pi
            let vision = i<1600
            let still = i>=1700
            if vision && i%2==0 {
                let point = Vector(-speed*time,0,0)
                engine.visual(time:time,point:point)
                nav.observe(point,time:time,rejectJumps:true)
            }
            if i==1600 { engine.visual(time:time,point:nil); nav.disconnect() }
            let x = recurrent ? sin(2*a) : 3*sin(2*a)
            let y = recurrent ? -cos(2*a) : 0
            let z = MotionAxes.g+(recurrent ? 1.0 : 2.0)*cos(2*a)
            let force = still ? Vector(0,0,MotionAxes.g) : Vector(y,-x,z)
            let gyro = recurrent && !still ? Vector(0.35*sin(2*a+4.7),0.6*cos(a),0.35*cos(a+4.7)) : .zero
            let candidate = engine.tick(time:time,rotation:attitude,force:force,gyro:gyro,
                specific:MotionAxes.enu(force,attitude:attitude),globalRate:MotionAxes.enu(gyro,attitude:attitude),
                walking:!vision && !still,riding:false,fix:nil,visual:vision,hot:false,yaw:0,diagnostics:still)
            let step: Vector? = (1600..<1650).contains(i) ? Vector(-speed/100,0,0) : nil
            _ = nav.tick(time:time,acceleration:still ? .zero : Vector(x,y,z-MotionAxes.g),
                         gravity:Vector(0,0,-1),quiet:still,vehicle:false,walking:!vision && !still,
                         gnss:nil,steps:step,altitude:nil,learn:false,zupt:true,damping:Vector(repeating:0.5),
                         learned:candidate,learnedConfidence:engine.confidence)
            if i<500 || i>=1800 { precondition(candidate==nil && engine.confidence==0 && !nav.usedLearned) }
            if let candidate, nav.usedLearned, engine.choice==target || engine.choice=="融合" {
                engine.recordAdoption()
                let a = engine.shortEvidence, b = engine.sequenceEvidence
                engine.recordAdoption() // same window on another IMU tick must not double count
                precondition(a == engine.shortEvidence && b == engine.sequenceEvidence)
                precondition(engine.confidence>0 && engine.confidence<=1)
                precondition(length(candidate-Vector(-speed,0,0))<0.55)
                if vision && nav.usedVisual { verified = true }
                else if step != nil { stepAided = true }
                else if !still { inertial = true }
            }
            if engine.inFlight {
                for _ in 0..<1200 where engine.inFlight { try await Task.sleep(for:.milliseconds(4)) }
                precondition(!engine.inFlight)
            }
        }
        let receipt = recurrent ? engine.sequenceEvidence : engine.shortEvidence
        precondition(receipt.adopted>0 && receipt.adopted<=receipt.eligible && receipt.eligible<=receipt.fresh &&
                     receipt.fresh<=receipt.emitted && receipt.backgroundAdopted==0)
        precondition(verified && stepAided && inertial && nav.stopped,"missing calibrated \(target) output")
        print("PASS Core ML -> held-out validation -> applied to VIO, PDR and INS",target)
    }

    @MainActor private static func fallbackTeacher(shortURL:URL,sequenceURL:URL) async throws {
        let policy = ModelEnvironment(policy:{ .cpuOnly },hot:{ false })
        var t = 0.0
        let engine = VelocityFusion(short:RoNINModelWrapper(url:shortURL,environment:policy),
            sequence:StreamingVelocity(url:sequenceURL,environment:policy),clock:{ t })
        let q = simd_quatd(angle:0,axis:Vector(0,0,1)), g = Vector(0,0,MotionAxes.g)
        func feed(_ range:ClosedRange<Int>) {
            for i in range {
                t = Double(i)/100
                let fix = i >= 95 ? GroundObservation(time:42,speed:1.2,velocity:Vector(1.2,0,0),sigma:0.2) : nil
                let candidate = engine.tick(time:t,rotation:q,force:g,gyro:.zero,specific:g,
                    globalRate:.zero,walking:true,riding:false,fix:fix,visual:true,hot:false,yaw:0)
                precondition(candidate == nil)
            }
        }
        func waitForOutput() async throws {
            for _ in 0..<400 where engine.inFlight { try await Task.sleep(for:.milliseconds(10)) }
            precondition(!engine.inFlight)
        }
        feed(0...100)
        try await waitForOutput()
        precondition(engine.shortCount == 1 && engine.sequenceCount == 1)
        precondition(engine.shortReason == L("校准与验证中") && engine.sequenceReason == L("校准与验证中"))
        feed(101...122)
        try await waitForOutput()
        precondition(engine.shortCount == 2 && engine.shortReason == L("等待可靠参考速度"))
        print("PASS missing visual teacher uses one fresh independent ground observation, never counts the same one twice")
    }

    // Same seeded inputs, real bundled models, actual host. A macOS result is
    // not an iPhone measurement. The compute-unit field is policy, not execution proof.
    private static func benchmarkPhoneModels(shortURL:URL, sequenceURL:URL) async throws {
        let windows = (0..<9).map { n in (0...200).map { i -> MLBufferData in
            let t = Double(n) + Double(i)/200, a = t*6.28
            return MLBufferData(timestamp:t,acc:Vector(sin(a),cos(a),9.8),gyro:Vector(0,0,0.1))
        } }
        func line(_ model:String,_ policy:String,_ times:[Double],_ actual:String) {
            let ordered = times.dropFirst().sorted()
            print("MODEL_HOST_MS",model,policy,"cold",times[0],"warm_p50",(ordered[3]+ordered[4])/2,
                  "warm_max",ordered[7],"n",ordered.count,"last_policy_and_ms",actual)
        }
        for units in [MLComputeUnits.cpuOnly,.cpuAndNeuralEngine] {
            let tag = units == .cpuOnly ? "CPU" : "CPU_ANE_ALLOWED"
            let e = ModelEnvironment(policy:{ units },hot:{ false })
            let short = RoNINModelWrapper(url:shortURL,environment:e)
            let seq = StreamingVelocity(url:sequenceURL,environment:e)
            let token = UUID()
            var a=[Double](), b=[Double](), shortStatus="", seqStatus=""
            for n in windows.indices {
                let samples=windows[n]
                var start = ProcessInfo.processInfo.systemUptime
                let (v,status): (SIMD2<Double>?,String) = await withCheckedContinuation { c in
                    short.predictVelocity(currentTime:Double(n+1),samples:samples) { c.resume(returning:($0,$1)) }
                }
                a.append((ProcessInfo.processInfo.systemUptime-start)*1000)
                shortStatus=status
                precondition(v != nil && length(v!).isFinite)
                start = ProcessInfo.processInfo.systemUptime
                let (w,info): (Vector?,String) = await withCheckedContinuation { c in
                    seq.infer(samples,vehicle:false,token:token,background:false) { c.resume(returning:($0,$1)) }
                }
                b.append((ProcessInfo.processInfo.systemUptime-start)*1000)
                seqStatus=info
                precondition(w != nil && length(w!).isFinite)
            }
            line("RoNIN",tag,a,shortStatus)
            line("Tartan",tag,b,seqStatus)
        }
    }

    // Actual Core ML model loads and predictions with an injected lifecycle;
    // this is not a claim that macOS/Simulator reproduced iPhone lock-screen timing.
    @MainActor private static func phoneExecutionBoundary(shortURL:URL,sequenceURL:URL) async throws {
        for flag in 0..<32 {
            let next = PhoneModelContext.background(recording:flag&1 != 0,enabled:flag&2 != 0,
                requestedLocation:flag&4 != 0,authorized:flag&8 != 0,hasLocationSession:flag&16 != 0)
            precondition(next == (flag==31 ? .backgroundCPU : .noBackgroundOpportunity))
        }
        let gate = DispatchSemaphore(value:0)
        let short = PolicyProbe(firstLoad:gate), seq = PolicyProbe(firstLoad:gate)
        short.requested = .cpuOnly
        seq.requested = .cpuOnly
        var t = 0.0
        let e = VelocityFusion(short:RoNINModelWrapper(url:shortURL,environment:short.environment),
                               sequence:StreamingVelocity(url:sequenceURL,environment:seq.environment),clock:{ t })
        let identity=simd_quatd(angle:0,axis:Vector(0,0,1)), g=Vector(0,0,MotionAxes.g)
        func feed(_ start:Int,_ stop:Int,hot:Bool = false) {
            for i in start...stop {
                t = Double(i)/100
                let fix = GroundObservation(time:t,speed:1,velocity:Vector(1,0,0),sigma:0.2)
                _ = e.tick(time:t,rotation:identity,force:g,gyro:.zero,specific:g,globalRate:.zero,
                           walking:true,riding:false,fix:fix,visual:false,hot:hot,yaw:0)
            }
        }
        func settle() async throws {
            for _ in 0..<500 where e.inFlight { try await Task.sleep(for:.milliseconds(10)) }
            precondition(!e.inFlight)
        }
        e.setContext(.backgroundCPU)
        feed(0,100)
        for _ in 0..<500 where short.attempted.isEmpty || seq.attempted.isEmpty {
            try await Task.sleep(for:.milliseconds(10))
        }
        precondition(short.attempted == [.cpuOnly] && seq.attempted == [.cpuOnly])
        e.setContext(.noBackgroundOpportunity) // revoke before the worker loads return
        gate.signal(); gate.signal()
        feed(101,250)
        precondition(!e.inFlight && e.shortEvidence.emitted == 0 && e.sequenceEvidence.emitted == 0)
        e.setContext(.inactive)
        feed(251,355)
        precondition(short.attempted == [.cpuOnly] && seq.attempted == [.cpuOnly])
        e.setContext(.backgroundCPU)
        feed(356,457)
        try await settle()
        for receipt in [e.shortEvidence,e.sequenceEvidence] {
            precondition(receipt.emitted==1 && receipt.fresh==1 && receipt.backgroundEmitted==1)
            precondition(receipt.eligible==0 && receipt.adopted==0 && receipt.backgroundAdopted==0)
        }
        let loads = short.attempted
        feed(458,578,hot:true)
        precondition(e.shortReason==L("温控暂停"))
        e.setContext(.foreground)
        feed(579,680)
        try await settle()
        precondition(short.attempted == loads && seq.attempted == loads)
        precondition(e.shortEvidence.emitted == 2 && e.sequenceEvidence.emitted == 2)
        precondition(e.shortEvidence.backgroundEmitted == 1 && e.sequenceEvidence.backgroundEmitted == 1)
        e.resetEvidence()
        precondition(e.shortEvidence == PhoneModelEvidence() && e.sequenceEvidence == PhoneModelEvidence())

        // Heat arrives DURING a real model load, after the initial dispatch check.
        // This is not a compute failure and must not trigger another backend load.
        let temperature = PolicyProbe()
        temperature.requested = .cpuOnly
        let ordinary = temperature.environment
        let heating = ModelEnvironment(policy:ordinary.policy,hot:ordinary.hot,load:{ url,config in
            let result = try ordinary.load(url,config)
            temperature.hot = true
            return result
        })
        let heated = RoNINModelWrapper(url:shortURL,environment:heating)
        for i in 0...200 { heated.pushData(timestamp:Double(i)/200,acc:g,gyro:.zero) }
        let withheld = await ronin(heated,at:1)
        precondition(withheld == nil && temperature.attempted == [.cpuOnly])
        temperature.hot = false
        let cooled = await ronin(heated,at:1)
        precondition(cooled != nil && temperature.attempted == [.cpuOnly])
        print("PASS heat during real model loading blocks work until cooled without reloading")
        print("PASS 32 opportunity combinations, late load rejected on revoke, no inactive work, bounded CPU resume, heat, fresh versus used receipts")
    }

    private static func checkTensorTransfer() throws {
        let values = (0..<518).map { Float($0)/16 }
        let dims = [1,518]
        precondition(VelocityTensor.dense([1,6,200],[0,200,1],count:1200))
        precondition(!VelocityTensor.dense([1,6,200],[1300,201,1],count:1200))
        for type: MLMultiArrayDataType in [.float32,.double] {
            let tensor = try MLMultiArray(shape:[1,518],dataType:type)
            precondition(VelocityTensor.fill(tensor,shape:dims,values:values))
            var packet = Array(repeating:Float(-1),count:752)
            precondition(VelocityTensor.recurrentState(tensor,into:&packet))
            precondition(Array(packet.suffix(512)) == Array(values.suffix(512)) && packet[239] == -1)
            tensor[517] = NSNumber(value:Float.nan)
            precondition(!VelocityTensor.recurrentState(tensor,into:&packet))
        }
        // Deliberately non-contiguous rows exercise coordinate-based fallback.
        if #available(macOS 15.0, iOS 18.0, *) {
            let strided = MLMultiArray(shape:[2,259],dataType:.float32,strides:[261,1])
            precondition(VelocityTensor.fill(strided,shape:[2,259],values:values))
            var packet = Array(repeating:Float(-1),count:752)
            precondition(VelocityTensor.recurrentState(strided,into:&packet))
            precondition(Array(packet.suffix(512)) == Array(values.suffix(512)))
        }
        print("PASS dense float/double, strided coordinate copy and recurrent finite checks")
    }

    static func main() async throws {
        try checkTensorTransfer()
        verifyCalibration()
        checkResampling()
        let path = URL(fileURLWithPath:"IMUNavigator/RoNIN_Navigation.mlmodel")
        let compiled = try await MLModel.compileModel(at:path)
        let probe = PolicyProbe()
        let wrapper = RoNINModelWrapper(url:compiled,environment:probe.environment)
        for i in 0...200 {
            wrapper.pushData(timestamp:Double(i)/200,acc:simd_double3(0,0,9.80665),gyro:.zero)
        }
        let stale = await ronin(wrapper,at:2)
        precondition(stale == nil && probe.attempted.isEmpty)
        guard let stationary = await ronin(wrapper,at:1) else { fatalError("RoNIN fallback failed") }
        precondition(length(stationary)<0.2 && probe.attempted == [.cpuAndNeuralEngine,.cpuOnly])
        wrapper.switchToBackgroundMode(true)
        let background = await ronin(wrapper,at:1)
        precondition(background != nil && length(background!-stationary)<0.001)
        precondition(probe.attempted == [.cpuAndNeuralEngine,.cpuOnly],
                     "A strict CPU fallback must be reused in a CPU-only background callback")
        wrapper.pushData(timestamp:1.3,acc:.zero,gyro:.zero)
        let gap = await ronin(wrapper,at:1.3)
        precondition(gap == nil)
        let streamURL = try await MLModel.compileModel(at:URL(fileURLWithPath:"IMUNavigator/TartanVelocity.mlmodel"))
        for vehicle in [false,true] {
            let stream = StreamingVelocity(url:streamURL,environment:PolicyProbe().environment)
            let token = UUID()
            let expected: [Vector] = vehicle ? [
                Vector(-0.142497,0.142627,-0.002430), Vector(-0.090965,0.071747,-0.005663),
                Vector(-0.259857,0.018522,-0.016555), Vector(0.770079,-0.065774,-0.001823)
            ] : [
                Vector(-0.006942,-0.002459,0.079728), Vector(-0.007625,0.001838,0.461937),
                Vector(-0.001675,-0.010962,0.346862), Vector(-0.166791,0.075053,0.440150)
            ]
            var first = Vector.zero
            for j in 0..<4 {
                guard let result = await run(stream,window(j),token:token,vehicle:vehicle) else {
                    fatalError("Tartan model failed")
                }
                let error = length(result-expected[j])
                print("Tartan parity",vehicle,j,result,error)
                precondition(error<0.035)
                if j==0 { first = result }
            }
            let reordered = await run(stream,window(1),token:token,vehicle:vehicle)
            precondition(reordered == nil)
            guard let reset = await run(stream,window(0,at:8),token:token,vehicle:vehicle) else { fatalError() }
            precondition(length(first-reset)<0.0001)
            _ = await run(stream,window(1,at:9),token:token,vehicle:!vehicle)
            guard let switched = await run(stream,window(0,at:10),token:token,vehicle:vehicle) else { fatalError() }
            precondition(length(first-switched)<0.0001)
            let next = UUID()
            guard let newSession = await run(stream,window(0),token:next,vehicle:vehicle) else { fatalError() }
            precondition(length(first-newSession)<0.0001)
            stream.reset()
            guard let cold = await run(stream,window(0,at:1),token:next,vehicle:vehicle) else { fatalError() }
            precondition(length(first-cold)<0.0001)
        }

        let policy = PolicyProbe()
        let stream = StreamingVelocity(url:streamURL,environment:policy.environment)
        let token = UUID()
        policy.hot = true
        let paused = await run(stream,window(0),token:token,background:false)
        precondition(paused == nil && policy.attempted.isEmpty)
        policy.hot = false
        policy.rejectCPU = true
        let failed = await run(stream,window(1),token:token,background:false)
        precondition(failed == nil && policy.attempted == [.cpuAndNeuralEngine,.cpuOnly])
        policy.requested = .all
        policy.rejectCPU = false
        let resumed = await run(stream,window(2),token:token,background:false)
        precondition(resumed != nil && policy.attempted == [.cpuAndNeuralEngine,.cpuOnly,.all,.cpuOnly])
        try await phoneExecutionBoundary(shortURL:compiled,sequenceURL:streamURL)
        try await benchmarkPhoneModels(shortURL:compiled,sequenceURL:streamURL)
        try await fallbackTeacher(shortURL:compiled,sequenceURL:streamURL)
        try await backendSwitch(shortURL:compiled,sequenceURL:streamURL)
        try await integration(shortURL:compiled,sequenceURL:streamURL)
        try await motionModes(shortURL:compiled,sequenceURL:streamURL)
        for recurrent in [false,true] {
            try await calibratedInference(shortURL:compiled,sequenceURL:streamURL,recurrent:recurrent)
        }
        print("PASS model fallback, temperature, session and platform reset")
    }
}
