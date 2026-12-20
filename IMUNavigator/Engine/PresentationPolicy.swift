import Foundation
import Observation

nonisolated struct PresentationPolicy {
    struct Output: OptionSet {
        let rawValue: Int
        static let stage = Self(rawValue:1)
        static let readings = Self(rawValue:2)
        static let signal = Self(rawValue:4)
    }

    private var stage = -Double.infinity
    private var readings = -Double.infinity
    private var signal = -Double.infinity

    mutating func due(_ time: Double, visible: Bool, recording: Bool, limited: Bool) -> Output {
        guard visible, time.isFinite else { return [] }
        var due: Output = []
        if recording && time-stage >= (limited ? 0.195 : 0.095) {
            stage = time
            due.insert(.stage)
        }
        if recording && time-readings >= (limited ? 0.38 : 0.19) {
            readings = time
            due.insert(.readings)
        }
        if time-signal >= (recording ? 0.38 : 0.95) {
            signal = time
            due.insert(.signal)
        }
        return due
    }
}

@Observable final class NavigationPresentation {
    private(set) var stage: UInt64 = 0
    private(set) var readings: UInt64 = 0
    private(set) var signal: UInt64 = 0
    private(set) var hasPath = false
    private(set) var hasMap = false
    private(set) var riding = false

    func update(_ output: PresentationPolicy.Output, path: Bool, map: Bool, riding: Bool = false) {
        if !output.isEmpty && self.riding != riding { self.riding = riding }
        if output.contains(.stage) {
            if hasPath != path { hasPath = path }
            if hasMap != map { hasMap = map }
            stage &+= 1
        }
        if output.contains(.readings) { readings &+= 1 }
        if output.contains(.signal) { signal &+= 1 }
    }
}
