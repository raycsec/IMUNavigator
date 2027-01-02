import Foundation

// Used for both the live engine display cache and the archive loader before it decimates
// SQLite previews. The old geometric prefix can include a return plan: never draw it as
// observations. New estimates freeze their coordinates at acquisition, not at final fit.
nonisolated struct TripMapArchive: Sendable {
    enum Estimate: Equatable, Sendable {
        case recorded(SIMD2<Double>)
        case legacy(SIMD3<Double>,Int)
    }
    private var fixes = TripMapTrack<SIMD2<Double>>()
    private var estimates = TripMapTrack<Estimate>()

    private(set) var clockEpoch:UInt64 = 0
    // Called by the live engine only after wall-minus-monotonic time changes.
    mutating func beginClockEpoch() {
        guard clockEpoch<UInt64.max else { return }
        adopt(clockEpoch+1)
    }
    private mutating func adopt(_ id:UInt64) {
        guard id>clockEpoch else { return }
        clockEpoch=id
        fixes.beginClockEpoch(id); estimates.beginClockEpoch(id)
    }

    mutating func split() { fixes.split(); estimates.split() }

    mutating func observeFix(lat:Double?, lon:Double?, time:Double, accuracy:Double?,
                             logClock:Bool = false, gap:Bool = false) {
        fixes.observeFix(lat:lat,lon:lon,time:time,accuracy:accuracy,logClock:logClock,gap:gap,epoch:clockEpoch)
    }
    mutating func observeEstimate(_ p:TrackingPoint) {
        guard (p.mapStamp?.clockEpoch ?? 0) == clockEpoch else { return }
        if let s=p.mapStamp {
            guard let coord=s.fused, TripMapLayer.valid(coord) else { estimates.split(); return }
            var flags:TripMapFlags = s.aligned ? [.aligned] : []
            if s.weak { flags.insert(.weak) }
            estimates.accept(.recorded(coord),time:p.timestamp,quality:s.fitAccuracy,flags:flags,gap:p.startsNewSegment,epoch:s.clockEpoch ?? 0)
        } else if p.x.isFinite,p.y.isFinite,p.z.isFinite {
            estimates.accept(.legacy(.init(p.x,p.y,p.z),p.id),time:p.timestamp,quality:nil,
                             flags:.retrospective,gap:p.startsNewSegment,epoch:0)
        } else { estimates.split() }
    }
    mutating func observeSaved(_ p:TrackingPoint) {
        // File/log order, not wall-clock sort order; each saved point carries
        // its epoch so a reset survives sparse recording and SQLite thinning.
        let id = p.mapStamp?.clockEpoch ?? 0
        guard id>=clockEpoch else { return }
        adopt(id)
        observeFix(lat:p.mapStamp?.systemUsable == false ? nil : p.latitude,lon:p.longitude,time:p.mapStamp?.fixTime ?? p.timestamp,accuracy:p.gnssAccuracy,
                   logClock:p.mapStamp?.fixTime == nil,gap:p.startsNewSegment)
        observeEstimate(p)
    }
    func snapshot(reference:GeoReference? = nil, rebase:RouteRebase? = nil) -> TripMapSnapshot {
        let system = fixes.project { $0 }
        var fused = estimates.project { v in
            switch v {
            case .recorded(let coord): return coord
            case .legacy(let local,let id):
                let p = rebase.map { id <= $0.lastID ? $0.apply(local) : local } ?? local
                guard let c=reference?.coordinate(p) else { return nil }
                return SIMD2(c.latitude,c.longitude)
            }
        }
        if let t=fused.tip,t.flags.contains(.retrospective), let reference {
            var flags=t.flags
            if reference.aligned { flags.insert(.aligned) }
            fused.tip = .init(point:t.point,time:t.time,quality:reference.accuracy,flags:flags)
        }
        return .init(system:system,fused:fused)
    }
}

nonisolated struct TripMapSnapshot: Sendable, Equatable {
    var system = TripMapLayer()
    var fused = TripMapLayer()
    var empty:Bool { system.tip == nil && fused.tip == nil }
}
