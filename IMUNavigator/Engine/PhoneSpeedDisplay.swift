import Foundation

/// The display is not an input into the navigation filter. A usable scalar ground
/// speed does not imply a usable position, heading, or ability to resume a route.
struct PhoneSpeedDisplay: Sendable {
    enum Source: String, Sendable {
        case location = "定位测速", stationary = "静止", visual = "视觉测速", depthVisual = "深度辅助视觉测速"
        case steps = "步行估算", model = "模型估算", coast = "惯性推算"
        case waiting = "待测速", stale = "等待更新"

        var estimated: Bool { self == .coast || self == .steps || self == .model || self == .visual || self == .depthVisual }
    }
    struct Reading: Equatable, Sendable {
        let speed: Double?
        let source: Source
        static let waiting = Reading(speed:nil,source:.waiting)
        static let stale = Reading(speed:nil,source:.stale)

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
    mutating func forgetLocal() { local = nil }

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

    func measuredAt(at now: Double) -> Double? { selected(at:now)?.time }
    func validUntil(at now: Double) -> Double? { selected(at:now).map { $0.time+$0.validity } }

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
