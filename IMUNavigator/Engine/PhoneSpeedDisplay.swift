import Foundation

/// The display is not an input into the navigation filter. A usable scalar ground
/// speed does not imply a usable position, heading, or ability to resume a route.
struct PhoneSpeedDisplay: Sendable {
    enum Source: String, Sendable {
        case location = "定位测速", stationary = "静止", visual = "视觉测速"
        case steps = "步行估算", model = "模型估算", coast = "惯性推算"
        case waiting = "待测速", stale = "等待更新"

        var estimated: Bool { self == .coast || self == .steps || self == .model || self == .visual }
    }
    struct Reading: Equatable, Sendable {
        let speed: Double?
        let source: Source
        static let waiting = Reading(speed:nil,source:.waiting)
        static let stale = Reading(speed:nil,source:.stale)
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
                               stopped: Bool, visual: Bool, steps: Bool, model: Bool) {
        guard speed.isFinite, speed>=0, speed<130, time.isFinite else { local = nil; return }
        let source: Source?
        if riding {
            // Stillness relative to the passenger's seat cannot prove a ground stop.
            source = anchoredCoast && speed>0.25 ? .coast : nil
        } else if stopped { source = .stationary }
        else if visual { source = .visual }
        else if model { source = .model }
        else if steps { source = .steps }
        else { source = nil }
        local = source.map { Sample(reading:.init(speed:$0 == .stationary ? 0 : speed,source:$0),time:time,validity:1.0) }
    }

    func reading(at now: Double) -> Reading {
        if let location, location.current(now) { return location.reading }
        if let local, local.current(now) { return local.reading }
        return location == nil && local == nil ? .waiting : .stale
    }
}
