import Foundation

/// The display is not an input into the navigation filter. A usable scalar ground
/// speed does not imply a usable position, heading, or ability to resume a route.
struct PhoneSpeedDisplay: Sendable {
    enum Source: String, Sendable {
        case location = "定位测速", stationary = "静止", visual = "视觉测速", depthVisual = "深度辅助视觉测速"
        case steps = "步行估算", model = "模型估算", coast = "惯性推算"
        case relative = "场景相对测速", rideRelative = "乘车场景相对测速"
        case delta = "约 1 秒惯性变化量"
        case waiting = "待测速", stale = "等待更新"

        var frameLabel: String? {
            switch self {
            case .location, .stationary, .coast: return "地速"
            case .relative, .visual, .depthVisual: return "场景相对速度"
            case .rideRelative: return "乘车场景相对速度"
            case .steps, .model: return "步行相对速度估算"
            case .delta: return "相对本段开始 · |Δv|"
            case .waiting, .stale: return nil
            }
        }

        var estimated: Bool { self == .coast || self == .steps || self == .model || self == .visual || self == .depthVisual || self == .relative || self == .rideRelative || self == .delta }
    }
    struct Reading: Equatable, Sendable {
        let speed: Double?
        let source: Source
        static let waiting = Reading(speed:nil,source:.waiting)
        static let stale = Reading(speed:nil,source:.stale)

        /// The state is the value in the speed column. Source availability and
        /// sensor context explain it; neither is a substitute for the state.
        struct MissingMessage: Equatable {
            let state: String
            let reasons: [String]
        }
        func missingMessage(locationEnabled: Bool, locationPermitted: Bool,
                            sensorDetail: String?) -> MissingMessage? {
            guard speed == nil else { return nil }
            let reason = sourceLabel(locationEnabled:locationEnabled, locationPermitted:locationPermitted)
            let details = sensorDetail.flatMap { $0.isEmpty || $0 == reason || $0 == source.rawValue ? nil : $0 }
            return .init(state:source.rawValue, reasons:[reason] + (details.map { [$0] } ?? []))
        }

        // A missing reading is not a stationary sample. Report why the
        // location source cannot help, without hiding valid non-GPS estimates.
        func sourceLabel(locationEnabled: Bool, locationPermitted: Bool) -> String {
            if speed != nil { return source.rawValue }
            if source == .stale { return "读数已过期" }
            if !locationEnabled { return "定位记录已关闭" }
            if !locationPermitted { return "未获定位权限" }
            return "无可靠地速"
        }
    }

    private struct Sample: Sendable {
        let reading: Reading
        let time: Double
        let validity: Double
        func current(_ now: Double) -> Bool { now >= time && now - time < validity }
    }
    private var location: Sample?
    private var local: Sample?
    mutating func forgetLocation() { location = nil; local = nil }
    private var relative: Sample?
    mutating func forgetLocal() { local = nil; relative = nil; forgetDelta() }
    mutating func forgetRelative() { relative=nil }
    mutating func forgetVisual() {
        if local?.reading.source == .visual || local?.reading.source == .depthVisual { local=nil }
        forgetRelative()
    }
    mutating func observeRelative(speed:Double, measured:Double, now:Double, riding:Bool) {
        guard now.isFinite, measured.isFinite, (0.0..<0.6).contains(now-measured),
              speed.isFinite, (0.0..<4.5).contains(speed), measured>(relative?.time ?? -.infinity)
        else { return }
        relative=Sample(reading:.init(speed:speed,source:riding ? .rideRelative : .relative),time:measured,validity:0.6)
    }

    // A change of the handset's horizontal velocity *vector*, not a change
    // of scalar ground speed. Each independent block has its own measured
    // start; nothing is integrated indefinitely or initialized as zero speed.
    enum DeltaState: String {
        case sampling = "等待连续 1 秒惯性采样", uncalibrated = "无有效机身标定，无法估算速度变化"
        case invalid = "姿态或采样不连续", weak = "未检出可靠速度变化，不代表静止"
    }
    private var delta: Sample?
    private var deltaStart: Double?
    private var deltaLast = 0.0
    private var impulse = SIMD2<Double>.zero, lastAcceleration = SIMD2<Double>.zero
    private var lastAttitude = SIMD4<Double>.zero
    private(set) var deltaState = DeltaState.sampling

    mutating func forgetDelta(_ reason:DeltaState = .sampling) {
        deltaStart=nil; delta=nil; impulse = .zero; deltaState=reason
    }
    mutating func observeDelta(time:Double, acceleration a:SIMD2<Double>, attitude q:SIMD4<Double>,
                               gravityNorm:Double, gyro:Double, calibrated:Bool) {
        guard calibrated else { forgetDelta(.uncalibrated);return }
        guard time.isFinite, a.x.isFinite, a.y.isFinite, hypot(a.x,a.y)<4.0,
              (0.97...1.03).contains(gravityNorm), (0.0..<1.2).contains(gyro),
              abs((q*q).sum()-1)<0.01 else { forgetDelta(.invalid);return }
        if deltaStart != nil, time==deltaLast { return } // a replay cannot renew
        if deltaStart != nil {
            let dt=time-deltaLast
            // q and -q represent the same attitude. Reject a frame rebase
            // rather than integrating across incompatible horizontal axes.
            let dq = (q*lastAttitude).sum()<0 ? q+lastAttitude : q-lastAttitude
            let limit=0.015+1.5*dt
            if !(0.0<dt && dt<=0.075 && (dq*dq).sum()<limit*limit) { forgetDelta(.invalid) }
        }
        defer { deltaLast=time; lastAcceleration=a; lastAttitude=q }
        guard let start=deltaStart else { deltaStart=time;return }
        impulse += (a+lastAcceleration)*(0.5*(time-deltaLast))
        guard time-start>=1.0 else { return }
        let change=hypot(impulse.x,impulse.y)
        // Don't present noise, zero acceleration, or orientation-only motion
        // as measured travel. A stationary and a cruising phone can both be quiet.
        if change>0.25 {
            delta=Sample(reading:.init(speed:change,source:.delta),time:time,validity:1.1)
            deltaState = .sampling
        } else { delta=nil; deltaState = .weak }
        impulse = .zero; deltaStart=time
    }

    /// Called with the measurement's original timestamp mapped to system uptime,
    /// never with a refreshed age when an IMU callback reuses an old location.
    mutating func observeLocation(speed: Double, accuracy: Double, time: Double, now: Double) {
        let age = now - time
        guard speed.isFinite, (0..<130).contains(speed), (0..<1.5).contains(accuracy),
              time.isFinite, now.isFinite, (0.0..<2.0).contains(age),
              time > (location?.time ?? -.infinity) else { return }
        let stationary = speed <= 0.25 && accuracy <= 0.65
        // An imprecise near-zero is not evidence that a vehicle stopped.
        guard stationary || speed > accuracy || speed > 1.5 else { return }
        location = Sample(reading:.init(speed:stationary ? 0 : speed,source:stationary ? .stationary : .location),
                          time:time,validity:2)
    }

    mutating func observeLocal(speed: Double, time: Double, riding: Bool, anchoredCoast: Bool,
                               stopped: Bool, visual: Bool, steps: Bool, model: Bool,
                               pedestrian: Bool = true, depthAssisted: Bool = false,
                               coastDeadline: Double? = nil, verifiedSceneStop: Bool = false) {
        guard speed.isFinite, speed>=0, speed<130, time.isFinite else { local = nil; return }
        let source: Source?
        if riding {
            source = anchoredCoast && speed>0.25 ? .coast : nil
        } else if !pedestrian { source = nil }
        else if stopped && verifiedSceneStop && visual { source = .visual }
        else if speed<=0.08 { source = nil } // no local source asserts absolute zero
        else if visual { source = depthAssisted ? .depthVisual : .visual }
        else if model { source = .model }
        else if steps { source = .steps }
        else { source = nil }
        let ttl = source == .coast ? min(1,(coastDeadline ?? (time+1))-time) :
            (visual ? 0.6 : 1.0)
        guard ttl>0 else { local = nil; return }
        local = source.map { Sample(reading:.init(speed:verifiedSceneStop && stopped && visual ? 0 : speed,source:$0),time:time,validity:ttl) }
    }

    private func selected(at now: Double) -> Sample? {
        if let location, location.current(now) { return location }
        if let local, local.current(now) { return local }
        return nil
    }

    private func displaySample(at now:Double) -> Sample? {
        let existing=selected(at:now)
        // Measured/anchored ground and foot-verified visual observations win.
        // A fresh local scene is more direct than model- or step-based pace.
        if let relative, relative.current(now),
           existing == nil || existing?.reading.source == .steps || existing?.reading.source == .model { return relative }
        return existing ?? delta.flatMap { $0.current(now) ? $0 : nil }
    }
    func displayed(at now:Double) -> Reading {
        displaySample(at:now)?.reading ?? (relative != nil || delta != nil ? .stale : reading(at:now))
    }
    func measuredAt(at now: Double) -> Double? { displaySample(at:now)?.time }
    func validUntil(at now: Double) -> Double? { displaySample(at:now).map { $0.time+$0.validity } }

    // Legacy persistence path: an arbitrary local scene is never a ground
    // observation, even when the camera sees a motionless vehicle interior.

    func reading(at now: Double) -> Reading {
        selected(at:now)?.reading ?? (location == nil && local == nil ? .waiting : .stale)
    }
}

/// Called only for actual acquisition ticks. Distance/time cadence controls
/// ordinary rows, not evidence-edge rows: one write on a transition, none for
/// a repeated expiry or held stop. A legacy unmarked point is not evidence.
enum PhoneSpeedArchiveGate {
    private enum State { case unknown, moving, measuredStop, estimatedStop }
    private static func state(_ available:Bool, _ speed:Double?, _ source:String?) -> State {
        guard available, let speed, speed.isFinite else { return .unknown }
        guard speed==0 else { return .moving }
        return source==PhoneSpeedDisplay.Source.stationary.rawValue ? .measuredStop : .estimatedStop
    }
    static func shouldSave(regular:Bool, reading:PhoneSpeedDisplay.Reading,
                           lastAvailable:Bool?, lastSpeed:Double?, lastSource:String?) -> Bool {
        guard !regular, let lastAvailable else { return true }
        return state(lastAvailable,lastSpeed,lastSource) != state(reading.speed != nil,reading.speed,reading.source.rawValue)
    }
}
