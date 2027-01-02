import Foundation

/// A bounded display cache of real samples. Segment IDs survive thinning: a skipped
/// gap must never turn into a line. The newest endpoint is independent of the thinning stride.
nonisolated struct TripMapTrack<Value: Equatable & Sendable>: Sendable {
    struct Vertex: Sendable {
        let value: Value
        let time: Double
        let quality: Double?
        let ordinal: Int
        let segment: Int
        let clockEpoch: UInt64
        let flags: TripMapFlags
    }
    private let limit: Int
    private var kept: [Vertex] = []
    private(set) var last: Vertex?
    private var next = 0, stride = 1, segment = 0
    private(set) var clockEpoch: UInt64 = 0
    private(set) var interrupted = true
    init(limit: Int = 2048) { self.limit = max(4, limit) }

    mutating func split() { interrupted = true }

    // Only an independently detected clock change (or its persisted marker)
    // permits time reversal. A pause, permission change, gap, or late fix does not.
    mutating func beginClockEpoch(_ id:UInt64) {
        guard id>clockEpoch else { return }
        clockEpoch=id
        split()
    }

    mutating func accept(_ value: Value, time: Double, quality: Double?, flags: TripMapFlags = [], gap: Bool = false, epoch:UInt64? = nil) {
        guard epoch == nil || epoch == clockEpoch else { return }
        guard time.isFinite else { split(); return }
        if gap { split() }
        if let last, last.clockEpoch==clockEpoch {
            if time < last.time || (time == last.time && last.value != value) { split(); return }
            if time - last.time > 12 { split() }
        }
        if interrupted { segment += 1; interrupted = false }
        let duplicate = last.map { $0.segment == segment && $0.value == value } ?? false
        let ordinal = duplicate ? next-1 : next
        let sample = Vertex(value:value,time:time,quality:quality,ordinal:ordinal,segment:segment,clockEpoch:clockEpoch,flags:flags)
        last = sample
        if duplicate { return }
        next += 1
        if ordinal % stride == 0 {
            kept.append(sample)
            if kept.count >= limit {
                stride *= 2
                kept.removeAll { $0.ordinal % stride != 0 }
            }
        }
    }

    func project(_ coordinate:(Value)->SIMD2<Double>?) -> TripMapLayer {
        var runs = [[SIMD2<Double>]](), run = [SIMD2<Double>]()
        var group: Int?
        var tip: TripMapTip?
        func add(_ v: Vertex) {
            guard let p = coordinate(v.value), TripMapLayer.valid(p) else {
                if !run.isEmpty { runs.append(run); run=[] }; group=nil; return
            }
            if group != v.segment && !run.isEmpty { runs.append(run); run=[] }
            group=v.segment
            if run.last != p { run.append(p) }
            tip = TripMapTip(point:p,time:v.time,quality:v.quality,flags:v.flags)
        }
        for sample in kept { add(sample) }
        if let last { add(last) } // stationary duplicates still update the acquisition time/quality
        if !run.isEmpty { runs.append(run) }
        return .init(runs:runs,tip:tip,interrupted:interrupted || tip?.time != last?.time)
    }
}

nonisolated struct TripMapFlags: OptionSet, Equatable, Sendable {
    let rawValue: Int
    static let aligned = Self(rawValue:1)
    static let weak = Self(rawValue:2)
    static let retrospective = Self(rawValue:4)
    static let logClock = Self(rawValue:8)
}

nonisolated struct TripMapTip: Equatable, Sendable {
    let point: SIMD2<Double>
    let time: Double
    let quality: Double?
    let flags: TripMapFlags
}
nonisolated struct TripMapLayer: Equatable, Sendable {
    var runs: [[SIMD2<Double>]] = []
    var tip: TripMapTip?
    var interrupted = true
    static func valid(_ p:SIMD2<Double>) -> Bool {
        (-90...90).contains(p.x) && (-180...180).contains(p.y)
    }
    func isCurrent(at now:Double) -> Bool {
        guard !interrupted, let tip, !tip.flags.contains(.logClock) else { return false }
        return (0..<3).contains(now - tip.time)
    }
}

nonisolated enum TripMapFocus: String, Sendable {
    case overview, system, fused, free

    func center(system:TripMapLayer, fused:TripMapLayer, live:Bool, now:Double) -> SIMD2<Double>? {
        let source:TripMapLayer
        switch self {
        case .system: source = system
        case .fused: source = fused
        default: return nil
        }
        guard !live || source.isCurrent(at:now) else { return nil }
        if live, self == .fused {
            guard let flags=source.tip?.flags, flags.contains(.aligned),
                  !flags.contains(.weak), !flags.contains(.retrospective) else { return nil }
        }
        return source.tip?.point
    }
}

extension TripMapTrack where Value == SIMD2<Double> {
    mutating func observeFix(lat:Double?, lon:Double?, time:Double, accuracy:Double?,
                             logClock:Bool = false, gap:Bool = false, epoch:UInt64? = nil) {
        guard epoch == nil || epoch == clockEpoch else { return }
        guard let lat, let lon, let accuracy, accuracy>0 && accuracy<=10,
              TripMapLayer.valid(.init(lat,lon)) else { split(); return }
        accept(.init(lat,lon),time:time,quality:accuracy,flags:logClock ? .logClock : [],gap:gap,epoch:epoch)
    }
}
