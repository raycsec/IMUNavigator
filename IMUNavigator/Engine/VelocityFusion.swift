import Foundation
import simd

@MainActor
final class VelocityFusion {
    private enum Mode { case idle, diagnostic, navigation }
    private enum Reason: String {
        case idle = "静止待机", collecting = "等待连续窗口", pending = "推理中", failed = "等待有效输出"
        case stale = "过期窗口", delayed = "采样延迟", hot = "温控暂停", turning = "姿态变化过快"
        case vehicle = "车载使用 TartanIMU", background = "后台等待有效校准", diagnostic = "仅诊断，不参与融合"
        case reference = "等待可靠参考速度", calibrating = "校准与验证中", ready = "已验证，按需辅助"
    }
    private struct Output {
        var status: String?
        var reason = Reason.collecting
        var busy = false
        var raw: (Double,SIMD2<Double>)?
        var estimate: (Double,Vector)?
        var count = 0
        var lastFix = -Double.infinity

        mutating func clear(_ reason: Reason) {
            self.reason = reason
            status = nil
            raw = nil
            estimate = nil
        }
    }

    private let clock: () -> Double
    private let shortModel: RoNINModelWrapper
    private let sequenceModel: StreamingVelocity
    private var shortGate = VelocityGate()
    private var sequenceGate = VelocityGate()
    private var selector = WalkingSelector()
    private var history = VisualHistory()
    private var segment: (Double,Vector)?
    private var visualMotion = -Double.infinity
    private var inertialMotion = -Double.infinity
    private var excitation = 0.0
    private var groundStamp = -Double.infinity
    private var groundArrival = -Double.infinity
    private var shortWindow = [MLBufferData]()
    private var window = [MLBufferData]()
    private var windowRotation: simd_quatd?
    private var generation = UUID()
    private var diagnosticGeneration = UUID()
    private var lastDiagnostic = -Double.infinity
    private var lastWalking = -Double.infinity
    private var platform: Bool?
    private var lastTime = -Double.infinity
    private var lastTurn = -Double.infinity
    private var lastShortRequest = -Double.infinity
    private var background = false
    private var mode = Mode.idle
    private var short = Output()
    private var sequence = Output()
    private(set) var choice = "旁路"

    var shortStatus: String { short.status ?? L(short.reason.rawValue) }
    var sequenceStatus: String { sequence.status ?? L(sequence.reason.rawValue) }
    var shortReason: String { L(short.reason.rawValue) }
    var sequenceReason: String { L(sequence.reason.rawValue) }
    var shortCount: Int { short.count }
    var sequenceCount: Int { sequence.count }
    var shortPrediction: SIMD2<Double>? { prediction(short) }
    var sequencePrediction: SIMD2<Double>? { prediction(sequence) }
    var shortVelocity: SIMD2<Double> { shortPrediction ?? .zero }

    init(short: RoNINModelWrapper = .shared, sequence: StreamingVelocity = StreamingVelocity(),
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        shortModel = short
        sequenceModel = sequence
    }

    private func prediction(_ output: Output) -> SIMD2<Double>? {
        guard let (stamp,v) = output.raw, max(lastTime,clock())-stamp<=1.5 else { return nil }
        return v
    }

    func changeBackend() {
        reset(calibration:false,reloadModels:true)
        if !shortGate.ready { shortGate = VelocityGate() }
        if !sequenceGate.ready { sequenceGate = VelocityGate() }
        selector = WalkingSelector()
    }

    private func clearWindows(reload: Bool = false) {
        generation = UUID()
        diagnosticGeneration = UUID()
        lastDiagnostic = -.infinity
        short.busy = false
        sequence.busy = false
        short.clear(.collecting)
        sequence.clear(.collecting)
        lastShortRequest = -.infinity
        shortWindow.removeAll(keepingCapacity:true)
        window.removeAll(keepingCapacity:true)
        windowRotation = nil
        shortModel.resetWindow(reloadModel:reload)
        sequenceModel.reset(reloadModel:reload)
        choice = "旁路"
    }

    func reset(calibration: Bool, reloadModels: Bool = false) {
        clearWindows(reload:reloadModels)
        mode = .idle
        lastTurn = -.infinity
        lastTime = -.infinity
        inertialMotion = -.infinity
        lastWalking = -.infinity
        excitation = 0
        visual(time:0,point:nil)
        if calibration {
            platform = nil
            short.lastFix = -.infinity
            sequence.lastFix = -.infinity
            groundStamp = -.infinity
            groundArrival = -.infinity
            shortGate = VelocityGate()
            sequenceGate = VelocityGate()
            selector = WalkingSelector()
        }
    }

    func setBackground(_ value: Bool) {
        shortModel.switchToBackgroundMode(value)
        sequenceModel.switchToBackgroundMode(value)
        if value != background { reset(calibration:false) }
        background = value
    }

    func visual(time: Double, point: Vector?) {
        guard let point, time.isFinite, length(point).isFinite else {
            history.reset()
            segment = nil
            visualMotion = -.infinity
            return
        }
        history.record(time:time,point:point)
        if let (start,p) = segment {
            let dt = time-start
            guard dt>=0.18 else { return }
            let speed = hypot(point.x-p.x,point.y-p.y)/dt
            if dt<=0.35 && speed>0.28 && speed<4 { visualMotion = time }
        }
        segment = (time,point)
    }

    func summary(applied: Bool) -> String {
        let a = sequenceGate.rmse.map { String(format:"%.2f",$0) } ?? "—"
        let b = shortGate.rmse.map { String(format:"%.2f",$0) } ?? "—"
        return (applied ? L(choice) : L("旁路"))+" · "+a+" / "+b+" m/s"
    }

    private func complete(_ value: SIMD2<Double>?, sequence recurrent: Bool, info: String,
                          stamp: PredictionStamp, reference: SIMD2<Double>?) {
        guard generation == stamp.generation else { return }
        var output = recurrent ? sequence : short
        defer { if recurrent { sequence = output } else { short = output } }
        output.busy = false
        output.clear(.failed)
        output.status = info
        guard let value, length(value).isFinite else { return }
        output.count += 1
        guard stamp.valid(generation:generation,sensor:lastTime,uptime:clock(),ttl:recurrent ? 0.5 : 0.35) else {
            output.reason = .stale
            return
        }
        output.raw = (stamp.time,value)
        guard mode == .navigation && stamp.time-lastDiagnostic>=1 else { output.reason = .diagnostic; return }
        guard stamp.time-lastTurn>=1 else { output.reason = .turning; return }
        var gate = recurrent ? sequenceGate : shortGate
        if let reference {
            gate.observe(value,teacher:reference,time:stamp.time)
            if recurrent { sequenceGate = gate } else { shortGate = gate }
        }
        output.reason = reference == nil ? .reference : .calibrating
        if let estimate = gate.estimate(value,time:stamp.time) {
            output.estimate = (stamp.time,estimate)
            output.reason = .ready
        }
    }

    private func teacher(time: Double, visual: Bool, fix: GroundObservation?, prior: Double) -> SIMD2<Double>? {
        guard mode == .navigation, time-lastDiagnostic>=1, time-lastTurn>=1 else { return nil }
        if visual && !background {
            guard time-inertialMotion<0.6, let v = history.velocity(ending:time) else { return nil }
            let xy = SIMD2(v.x,v.y)
            return length(xy)>0.4 && length(xy)<4 ? xy : nil
        }
        guard let fix, fix.time>prior, time-groundArrival<=1, fix.sigma<=0.6,
              fix.speed>0.45, fix.speed<3.8, let velocity = fix.velocity else { return nil }
        return SIMD2(velocity.x,velocity.y)
    }

    func tick(time: Double, rotation: simd_quatd, force: Vector, gyro: Vector,
              specific: Vector, globalRate: Vector, walking: Bool, riding: Bool,
              fix: GroundObservation?, visual: Bool, hot: Bool, yaw: Double,
              diagnostics: Bool = false) -> Vector? {
        guard time.isFinite, time>lastTime else { return nil }
        choice = "旁路"
        if let previous = platform, previous != riding { reset(calibration:true) }
        platform = riding
        if hot {
            if lastTime.isFinite { reset(calibration:false) }
            short.clear(.hot)
            sequence.clear(.hot)
            return nil
        }
        let dt = time-lastTime
        if lastTime.isFinite && dt>0.08 { reset(calibration:dt>0.2) }
        lastTime = time
        let rate = length(gyro)
        let linear = length(specific-Vector(0,0,MotionAxes.g))
        if rate>1.6 || linear>12 {
            lastTurn = time
            short.estimate = nil
            sequence.estimate = nil
        }
        excitation = min(0.3,max(0,excitation+min(dt,0.04)*(linear>0.28 && linear<12 ? 1 : -0.7)))
        if excitation>=0.12 { inertialMotion = time }
        if walking { lastWalking = time }
        if let fix, fix.time>groundStamp { groundStamp = fix.time; groundArrival = time }
        let moving = time-inertialMotion<0.5
        let cameraMotion = visual && !background && time-visualMotion<0.45
        let active = riding ? (fix?.speed ?? 1)>0.25 : time-lastWalking<0.5 || cameraMotion || moving
        let preview = diagnostics && !background && (!active || (!riding && !moving && !cameraMotion))
        let next: Mode = preview ? .diagnostic : active ? .navigation : .idle
        if next != mode {
            if next == .idle { clearWindows() }
            if mode == .idle {
                short.clear(.collecting)
                sequence.clear(.collecting)
            }
            mode = next
        }
        if preview {
            lastDiagnostic = time
            short.estimate = nil
            sequence.estimate = nil
            if short.raw != nil { short.reason = .diagnostic }
            if sequence.raw != nil { sequence.reason = .diagnostic }
        }
        let diagnosticWindow = time-lastDiagnostic<1
        let groundTeacher = fix?.velocity != nil && (fix?.sigma ?? 1)<=0.6 && (fix?.speed ?? 0)>0.45 && (fix?.speed ?? 4)<3.8
        let allowShort = !riding && (!background || shortGate.valid(at:time) || groundTeacher)
        let allowSequence = !background || sequenceGate.valid(at:time) || groundTeacher
        if riding { short.clear(.vehicle) }
        if !allowShort && !riding { short.clear(.background) }
        if !allowSequence { sequence.clear(.background) }
        guard allowShort || allowSequence else { return nil }
        if mode == .idle {
            if !riding { short.clear(.idle) }
            sequence.clear(.idle)
            if background || !visual { return nil }
        }
        let lag = clock()-time
        let fresh = lag >= -0.025 && lag<0.25
        let stamp = PredictionStamp(generation:generation,time:time)
        let turn = simd_quatd(angle:yaw,axis:Vector(0,0,1))
        let useVisual = !riding && visual && !background
        if allowShort {
            if let tail = shortWindow.last, time-tail.timestamp>0.08 { shortWindow.removeAll(keepingCapacity:true) }
            shortWindow.append(MLBufferData(timestamp:time,acc:specific,gyro:globalRate))
            if shortWindow.count>320 { shortWindow.removeFirst(64) }
            let calibrated = shortGate.valid(at:time)
            let cadence = diagnosticWindow ? 1.0 : ((background || (!calibrated && !useVisual)) ? 0.5 : 0.2)
            let supervised = groundTeacher && groundStamp>short.lastFix && time-groundArrival<=1 && time-lastTurn>=1
            if mode != .idle, fresh, !short.busy, !background || supervised || calibrated, time-lastShortRequest>=cadence,
               let first = shortWindow.first, time-first.timestamp>=0.995 {
                lastShortRequest = time
                let ref = teacher(time:time,visual:useVisual,fix:fix,prior:short.lastFix)
                if ref != nil, !useVisual, let fix { short.lastFix = fix.time }
                short.busy = true
                if short.raw == nil { short.reason = .pending }
                shortModel.predictVelocity(currentTime:time,samples:shortWindow) { [weak self] value,info in
                    DispatchQueue.main.async {
                        let world = value.map { turn.act(Vector($0.x,$0.y,0)) }
                        self?.complete(world.map { SIMD2($0.x,$0.y) },sequence:false,info:info,stamp:stamp,reference:ref)
                    }
                }
            }
        }
        if allowSequence {
            if let tail = window.last, time-tail.timestamp>0.08 { window.removeAll(keepingCapacity:true) }
            if window.isEmpty { windowRotation = rotation }
            if let start = windowRotation, abs(simd_dot(start.vector,rotation.vector))<cos(0.35) {
                lastTurn = time
                short.estimate = nil
                sequence.estimate = nil
            }
            window.append(MLBufferData(timestamp:time,acc:force,gyro:gyro))
            if let first = window.first, time-first.timestamp>=0.995 {
                let samples = window
                window = Array(samples.suffix(1))
                let attitude = simd_slerp(windowRotation ?? rotation,rotation,0.5)
                windowRotation = rotation
                let supervised = groundTeacher && groundStamp>sequence.lastFix && time-groundArrival<=1 && time-lastTurn>=1
                if mode != .idle && fresh && !sequence.busy && (!background || supervised || sequenceGate.valid(at:time)) {
                    let ref = teacher(time:time,visual:useVisual,fix:fix,prior:sequence.lastFix)
                    if ref != nil, !useVisual, let fix { sequence.lastFix = fix.time }
                    sequence.busy = true
                    if sequence.raw == nil { sequence.reason = .pending }
                    let token = diagnosticWindow ? diagnosticGeneration : generation
                    sequenceModel.infer(samples,vehicle:riding,token:token,background:background) { [weak self] vector,info in
                        DispatchQueue.main.async {
                            let world = vector.map { turn.act(MotionAxes.enu($0,attitude:attitude)) }
                            let label = (riding ? L("车载 ") : L("行人 "))+info
                            self?.complete(world.map { SIMD2($0.x,$0.y) },sequence:true,info:label,stamp:stamp,reference:ref)
                        }
                    }
                }
            }
        }
        if !fresh {
            if allowShort { short.clear(.delayed) }
            if allowSequence { sequence.clear(.delayed) }
            return nil
        }
        guard mode == .navigation, !diagnosticWindow, time-lastTurn>=1, rate<0.9, moving else { return nil }
        if let (t,_) = sequence.estimate, time-t>1.25 || !sequenceGate.valid(at:time) { sequence.estimate = nil }
        if let (t,_) = short.estimate, time-t>0.35 || !shortGate.valid(at:time) { short.estimate = nil }
        if riding {
            choice = sequence.estimate == nil ? "旁路" : "TartanIMU"
            return sequence.estimate?.1
        }
        guard walking else { return nil }
        if useVisual, let (a,recurrent) = sequence.estimate, let (b,quick) = short.estimate,
           abs(a-b)<0.12,time-a<0.25,let reference = history.velocity(ending:min(a,b)) {
            selector.compare(time:a,reference:reference,recurrent:recurrent,short:quick)
        }
        let estimate = selector.decide(time:time,recurrent:sequence.estimate?.1,short:short.estimate?.1)
        choice = selector.choice.rawValue
        return estimate
    }
}
