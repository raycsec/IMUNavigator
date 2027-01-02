import Foundation

nonisolated struct NavigationReadout: Codable, Hashable, Sendable {
    enum Phase: String, Codable, Sendable {
        case starting, inertial, fusion, searching, matching, riding, still, shaking, interrupted, storage, ended, uncertain, coasting

        var label: String {
            switch self {
            case .starting: "准备中"
            case .inertial: "惯性导航"
            case .fusion: "视觉融合"
            case .searching: "重定位中"
            case .matching: "方向对齐中"
            case .riding: "乘车"
            case .still: "静止"
            case .shaking: "晃动过大"
            case .interrupted: "采样恢复中"
            case .storage: "写入失败"
            case .ended: "记录结束"
            case .coasting: "惯性推算"
            case .uncertain: "正在定位"
            }
        }

        var warning: Bool { self == .interrupted || self == .storage || self == .shaking || self == .uncertain || self == .coasting }
    }

    struct Leg: Codable, Hashable, Sendable {
        let distance: Double
        let climb: Double
        let turn: Double?

        init?(delta: SIMD3<Double>?, localHeading: Double?) {
            guard let d = delta else { return nil }
            let horizontal = hypot(d.x,d.y)
            let range = hypot(horizontal,d.z)
            guard range.isFinite else { return nil }
            distance = range
            climb = d.z
            if let h = localHeading, h.isFinite, horizontal>0.25 {
                let azimuth = atan2(d.x,d.y)-h * .pi/180
                turn = atan2(sin(azimuth),cos(azimuth))*180 / .pi
            } else { turn = nil }
        }

        var instruction: String {
            guard let turn else {
                if abs(climb)>0.5 { return L(climb>0 ? "向上" : "向下") }
                return L("靠近目标")
            }
            if abs(turn)>160 { return L("向后") }
            if abs(turn)<12 { return L("向前") }
            return LF(turn>0 ? "右转 %d°" : "左转 %d°",Int32(abs(turn).rounded()))
        }
    }

    let phase: Phase
    let started: Date
    let background: Bool
    let distance: Double
    let speed: Double
    let height: Double
    let heading: Double?
    let leg: Leg?
    let transit: Bool
    let source: String
    var heightUncertain: Bool? = nil
    var speedAvailable: Bool? = nil // Optional for already-running activities.
    var speedEstimated: Bool? = nil
    var cameraFeed: CameraFeed? = nil

    // Optional so the extension can still decode activities started before this build.
    var speedValidUntil: Date? = nil
    var speedExpired: Bool? = nil
    var speedMeasuredAt: Date? = nil
    var motionValidUntil: Date? = nil
    var speedFrameLabel: String? = nil // optional for already-running activities

    var speedMissingReason: String? = nil

    var carriesSpeed: Bool {
        speedAvailable == true && phase != .ended && phase != .storage && speedExpired != true &&
        speed.isFinite && speed >= 0
    }

    /// ActivityKit has a single snapshot-wide staleDate. Set it to the earliest
    /// still-relevant deadline. With fresh GNSS alone the scalar remains useful;
    /// motion/pose are independently hidden in the widget. Never extend a sample.
    func snapshotDeadline(at wall: Date) -> Date? {
        guard phase != .ended && phase != .storage else { return nil }
        let motion = motionValidUntil ?? wall
        guard carriesSpeed, let end = speedValidUntil else { return motion }
        if motion <= wall { return end }
        return min(end,motion)
    }

    /// ActivityKit snapshots are not a continuously running speedometer. Render
    /// numeric observations as the last reading, never as proof the user is still
    /// moving (or stopped). The deadline stays tied to the original measurement.
    func speedText(at date: Date, stale: Bool) -> String {
        if phase == .ended || phase == .storage { return "—" }
        if speedExpired == true || speedValidUntil.map({ date >= $0 }) == true { return L(speedMissingReason ?? "等待更新") }
        let legacyReady = phase != .starting && phase != .interrupted && phase != .searching && phase != .uncertain
        guard speedAvailable ?? legacyReady else { return L(speedMissingReason ?? "待测速") }
        // A stale navigation snapshot doesn't mean we previously had a speed.
        // Only report expiry for an observation, not for a never-observed speed.
        if stale { return L("等待更新") }
        guard speed >= 0,
              let digits = Self.decimal(transit ? speed*3.6 : speed) else { return L("待测速") }
        return (speedEstimated == true ? "≈" : "") + digits + (transit ? " km/h" : " m/s")
    }

    enum CameraFeed: String, Codable, Hashable, Sendable {
        case idle, paused, interrupted, waiting, receiving, receivedLocalPair
        static func state(recording: Bool, foreground: Bool, camera: Bool, interrupted: Bool,
                          lastFrame: Double, now: Double) -> Self {
            guard recording else { return .idle }
            guard foreground else { return .paused }
            guard camera else { return .idle }
            if interrupted { return .interrupted }
            let age = now-lastFrame
            return lastFrame.isFinite && lastFrame>0 && (0.0..<1.0).contains(age) ? .receiving : .waiting
        }
        var titleKey: String {
            switch self {
            case .idle: "相机未在采集"
            case .paused: "相机已暂停，未采集新帧"
            case .interrupted: "相机采集中断，未采集新帧"
            case .waiting: "等待新的相机帧"
            case .receiving: "前台已收到相机帧"
            case .receivedLocalPair: "上次收到同步图像与局部深度，无配准位姿"
            }
        }
    }


    static func normalized(_ angle: Double) -> Double {
        (angle.truncatingRemainder(dividingBy:360)+360).truncatingRemainder(dividingBy:360)
    }

    var cardinal: String {
        guard let heading,heading.isFinite else { return "—" }
        let names = ["北","东北","东","东南","南","西南","西","西北"]
        return L(names[Int((Self.normalized(heading)+22.5)/45)%8])
    }

    var degrees: String {
        guard let heading,heading.isFinite else { return "—" }
        return "\(Int(Self.normalized(heading).rounded())%360)°"
    }

    /// iOS delivers the stale mark on its own schedule. The deadline is tied
    /// to the last actual motion observation, not to opening/closing a view.
    static func staleDate(wall: Date, uptime: Double, lastSample: Double) -> Date {
        guard uptime.isFinite, lastSample.isFinite, lastSample > 0, uptime >= lastSample else { return wall }
        let age = uptime-lastSample
        return wall.addingTimeInterval(max(0,18-age))
    }

    /// Formatting is presentation only; never change recorded values or
    /// navigation integration to hide a negative zero or a missing sample.
    static func decimal(_ value: Double?, signed: Bool = false) -> String? {
        guard let value,value.isFinite else { return nil }
        let shown = abs(value) < 0.05 ? 0.0 : value
        return String(format:signed && shown != 0 ? "%+.1f" : "%.1f",shown)
    }

    static func smallDistance(_ d: Double) -> String {
        guard d.isFinite, d >= 0 else { return "—" }
        return d<1000 ? String(format:"%.0fm",d) : String(format:"%.0fk",d/1000)
    }

    static func range(_ d: Double, compact: Bool = false) -> String {
        guard d.isFinite,d>=0 else { return "—" }
        let spacer = compact ? "" : " "
        if d>=1000 { return String(format:compact ? "%.1f" : "%.2f",d/1000)+spacer+"km" }
        return String(format:d<10 ? "%.1f" : "%.0f",d)+spacer+"m"
    }
}

nonisolated struct ActivityCadence {
    private var last: NavigationReadout?
    private var time = -Double.infinity

    mutating func accept(_ next: NavigationReadout, at now: Double, wall: Date = Date(), force: Bool = false) -> Bool {
        guard now.isFinite else { return false }
        let dt = now-time
        if let last, !force, dt<5 {
            // Invalidation (including permission loss), storage failure and end
            // bypass debounce: an old numeric value must not outlive withdrawal.
            let withdrawal = last.carriesSpeed && !next.carriesSpeed
            let terminal = next.phase != last.phase && (next.phase == .ended || next.phase == .storage)
            // Equal scalar doesn't imply equal evidence. Renew only an actually
            // newer observation with a later original deadline; repeated IMU ticks
            // reusing one GNSS sample cannot keep that measurement alive. A 1 Hz
            // ground fix renews each second. Fast local observations are coalesced.
            var renew = false
            if next.carriesSpeed, last.carriesSpeed,
               let old = last.speedMeasuredAt, let new = next.speedMeasuredAt,
               let oldEnd = last.speedValidUntil, let newEnd = next.speedValidUntil,
               new.timeIntervalSince(old) > 0.005, newEnd.timeIntervalSince(oldEnd) > 0.005 {
                let pace = min(0.90,max(0.45,oldEnd.timeIntervalSince(old)*0.45))
                renew = (dt >= pace && new.timeIntervalSince(old) >= pace-0.04) || wall >= oldEnd
            }
            let firstObservation = !last.carriesSpeed && next.carriesSpeed
            let frameChanged = last.carriesSpeed && next.carriesSpeed && last.speedFrameLabel != next.speedFrameLabel
            let priority = withdrawal || terminal || renew || firstObservation || frameChanged
            guard priority || dt>=1 else { return false }
            let mode = next.phase != last.phase || next.background != last.background || next.cameraFeed != last.cameraFeed ||
                next.heightUncertain != last.heightUncertain || next.speedAvailable != last.speedAvailable ||
                next.speedEstimated != last.speedEstimated || next.speedExpired != last.speedExpired || next.speedMissingReason != last.speedMissingReason ||
                (next.leg == nil) != (last.leg == nil)
            let current: Double = next.leg?.turn ?? next.heading ?? 0.0
            let previous: Double = last.leg?.turn ?? last.heading ?? 0.0
            let turn = abs(NavigationReadout.normalized(current-previous+180.0)-180.0)
            let from: Double = last.leg?.distance ?? last.distance
            let to: Double = next.leg?.distance ?? next.distance
            let move = abs(to-from)
            guard priority || mode || turn>=15 || move>=(next.transit ? 12 : 2) || abs(next.speed-last.speed)>=1 else { return false }
        }
        time = now
        last = next
        return true
    }
}
