import Foundation
import simd

@MainActor
final class VelocityFusion {
    private let clock: () -> Double
    private var shortStart: Double?
    private let shortModel: RoNINModelWrapper
    private let sequenceModel: StreamingVelocity
    private var shortGate = VelocityGate()
    private var sequenceGate = VelocityGate()
    private var selector = WalkingSelector()
    private var history = VisualHistory()
    private var window = [MLBufferData]()
    private var windowRotation: simd_quatd?
    private var lastFix = -Double.infinity
    private var generation = UUID()
    private var platform: Bool?
    private var lastTime = -Double.infinity
    private var lastTurn = -Double.infinity
    private var lastShortRequest = -Double.infinity
    private var sequenceBusy = false
    private var shortBusy = false
    private var shortEstimate: (Double,Vector)?
    private var sequenceEstimate: (Double,Vector)?
    private var background = false
    private(set) var shortStatus = L("等待步行")
    private(set) var sequenceStatus = L("等待运动")
    private(set) var shortVelocity = SIMD2<Double>.zero
    private(set) var shortCount = 0
    private(set) var sequenceCount = 0
    private(set) var choice = "旁路"

    init(short: RoNINModelWrapper = .shared, sequence: StreamingVelocity = StreamingVelocity(),
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        shortModel = short
        sequenceModel = sequence
    }

    func changeBackend() {
        reset(calibration:false,reloadModels:true)
        if !shortGate.ready { shortGate = VelocityGate() }
        if !sequenceGate.ready { sequenceGate = VelocityGate() }
        selector = WalkingSelector()
    }

    func reset(calibration: Bool, reloadModels: Bool = false) {
        generation = UUID()
        shortBusy = false
        sequenceBusy = false
        shortEstimate = nil
        sequenceEstimate = nil
        shortVelocity = .zero
        lastShortRequest = -.infinity
        lastTurn = -.infinity
        lastTime = -.infinity
        window.removeAll(keepingCapacity:true)
        windowRotation = nil
        history.reset()
        shortStart = nil
        shortModel.resetWindow(reloadModel:reloadModels)
        sequenceModel.reset(reloadModel:reloadModels)
        choice = "旁路"
        shortStatus = L("等待步行窗口")
        sequenceStatus = L("等待惯导窗口")
        if calibration {
            platform = nil
            lastFix = -.infinity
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
        if let point { history.record(time:time,point:point) }
        else { history.reset() }
    }

    private func accepts(_ stamp: PredictionStamp, _ ttl: Double) -> Bool {
        stamp.valid(generation:generation,sensor:lastTime,uptime:clock(),ttl:ttl)
            && stamp.time>lastTurn
    }

    func summary(applied: Bool) -> String {
        let a = sequenceGate.rmse.map { String(format:"%.2f",$0) } ?? "—"
        let b = shortGate.rmse.map { String(format:"%.2f",$0) } ?? "—"
        return (applied ? L(choice) : L("旁路"))+" · "+a+" / "+b+" m/s"
    }

    func tick(time: Double, rotation: simd_quatd, force: Vector, gyro: Vector,
              specific: Vector, globalRate: Vector, walking: Bool, riding: Bool,
              fix: GroundObservation?, visual: Bool, hot: Bool, yaw: Double) -> Vector? {
        if let previous = platform, previous != riding { reset(calibration:true) }
        platform = riding
        if !walking && !riding || hot {
            if lastTime.isFinite { reset(calibration:false) }
            if hot { shortStatus = L("温控暂停"); sequenceStatus = shortStatus }
            return nil
        }
        if lastTime.isFinite && time-lastTime>0.08 { reset(calibration:time-lastTime>0.2) }
        lastTime = time
        let rotationRate = length(gyro)
        if rotationRate>1.6 || length(specific-Vector(0,0,MotionAxes.g))>12 {
            lastTurn = time
            shortEstimate = nil
            sequenceEstimate = nil
        }
        let stamp = PredictionStamp(generation:generation,time:time)
        let stable = time-lastTurn>=1
        let turn = simd_quatd(angle:yaw,axis:Vector(0,0,1))
        let mayTrain = !riding && visual && !background
        let fresh = clock()-time<0.25
        if !riding && (mayTrain || shortGate.valid(at:time)) {
            if shortStart == nil { shortStart = time }
            shortModel.pushData(timestamp:time,acc:specific,gyro:globalRate)
            if time-(shortStart ?? time)>=0.995 && fresh && stable && !shortBusy && time-lastShortRequest>=0.2 {
                lastShortRequest = time
                shortBusy = true
                let reference = mayTrain ? history.velocity(ending:time) : nil
                shortModel.predictVelocity(currentTime:time) { [weak self] value,info in
                    DispatchQueue.main.async {
                        guard let self, self.generation==stamp.generation else { return }
                        self.shortBusy = false
                        guard self.accepts(stamp,0.35) else { return }
                        self.shortEstimate = nil
                        self.shortStatus = info
                        guard let value else { return }
                        self.shortCount += 1
                        let world = turn.act(Vector(value.x,value.y,0))
                        let v = SIMD2(world.x,world.y)
                        self.shortVelocity = v
                        if let reference { self.shortGate.observe(v,teacher:SIMD2(reference.x,reference.y),time:time) }
                        if let estimate = self.shortGate.estimate(v,time:time) { self.shortEstimate = (time,estimate) }
                    }
                }
            }
        }
        if window.isEmpty { windowRotation = rotation }
        if let start = windowRotation, abs(simd_dot(start.vector,rotation.vector))<cos(0.35) {
            lastTurn = time
            sequenceEstimate = nil
        }
        window.append(MLBufferData(timestamp:time,acc:force,gyro:gyro))
        if let first = window.first, time-first.timestamp>=0.995 {
            let samples = window
            window = Array(samples.suffix(1))
            let attitude = simd_slerp(windowRotation ?? rotation,rotation,0.5)
            windowRotation = rotation
            let useFix = riding && (fix?.time ?? -.infinity)>lastFix
            let reference = riding ? (useFix ? fix?.velocity : nil) : (mayTrain ? history.velocity(ending:time) : nil)
            if !sequenceBusy && fresh && stable && time-lastTurn>=1 &&
               (reference != nil || sequenceGate.valid(at:time)) {
                if useFix, let fix { lastFix = fix.time }
                sequenceBusy = true
                sequenceModel.infer(samples,vehicle:riding,token:generation,background:background) { [weak self] vector,info in
                    DispatchQueue.main.async {
                        guard let self,self.generation==stamp.generation else { return }
                        self.sequenceBusy = false
                        guard self.accepts(stamp,0.5) else { return }
                        self.sequenceStatus = (riding ? L("车载 ") : L("行人 "))+info
                        self.sequenceEstimate = nil
                        guard let vector else { return }
                        self.sequenceCount += 1
                        let world = turn.act(MotionAxes.enu(vector,attitude:attitude))
                        let v = SIMD2(world.x,world.y)
                        if let reference { self.sequenceGate.observe(v,teacher:SIMD2(reference.x,reference.y),time:time) }
                        if let estimate = self.sequenceGate.estimate(v,time:time) { self.sequenceEstimate = (time,estimate) }
                    }
                }
            }
        }
        guard fresh, time-lastTurn>=1,rotationRate<0.9 else { return nil }
        if let (t,_) = sequenceEstimate, time-t>1.25 || !sequenceGate.valid(at:time) { sequenceEstimate = nil }
        if let (t,_) = shortEstimate, time-t>0.35 || !shortGate.valid(at:time) { shortEstimate = nil }
        if riding {
            choice = sequenceEstimate == nil ? "旁路" : "TartanIMU"
            return sequenceEstimate?.1
        }
        if mayTrain, let (a,recurrent) = sequenceEstimate, let (b,short) = shortEstimate,
           abs(a-b)<0.12,time-a<0.25,let reference = history.velocity(ending:min(a,b)) {
            selector.compare(time:a,reference:reference,recurrent:recurrent,short:short)
        }
        let estimate = selector.decide(time:time,recurrent:sequenceEstimate?.1,short:shortEstimate?.1)
        choice = selector.choice.rawValue
        return estimate
    }
}
