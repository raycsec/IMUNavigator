import Foundation
#if canImport(simd)
import simd
#else
// The store and its lifecycle regressions also run on a Swift-only host.
private func length_squared<T: SIMDScalar & FloatingPoint>(_ p: SIMD3<T>) -> T { (p*p).sum() }
private func distance_squared(_ p: SIMD3<Float>, _ q: SIMD3<Float>) -> Float { length_squared(p-q) }
private func simd_min(_ p: SIMD3<Float>, _ q: SIMD3<Float>) -> SIMD3<Float> { p.replacing(with:q,where:q .< p) }
private func simd_max(_ p: SIMD3<Float>, _ q: SIMD3<Float>) -> SIMD3<Float> { p.replacing(with:q,where:q .> p) }
#endif

nonisolated struct CloudSnapshot: Sendable {
    let revision: UInt64
    let reviewFrame: UInt64? // coordinate-basis identity, not a per-camera-frame tick
    let points: ArraySlice<SIMD4<Float>>
    let fullCount: Int
    let retainedSpan: Double?
    let tiles: [DisplayPointTile]
    var compactCount: Int { points.count-fullCount }
    init(revision: UInt64, points: [SIMD4<Float>]) {
        self.init(revision:revision, points:points[...], fullCount:points.count, span:nil)
    }
    init(revision: UInt64, points: ArraySlice<SIMD4<Float>>, fullCount:Int, span:Double?, tiles:[DisplayPointTile]? = nil, reviewFrame:UInt64? = nil) {
        self.revision=revision; self.reviewFrame=reviewFrame; self.points=points; self.fullCount=fullCount; self.retainedSpan=span
        self.tiles = tiles ?? DisplayPointTile.index(points)
    }
}

/// A rigid display transform in the app's session axes (x/y horizontal, z up).
/// Never estimates a pose; its inputs come from an already accepted frame change.
nonisolated struct ReviewRigidFrame: Hashable, Sendable {
    let shift: SIMD3<Double>
    let yaw: Double
    private let c: Double
    private let s: Double

    init?(shift: SIMD3<Double>, yaw: Double) {
        guard length_squared(shift).isFinite, yaw.isFinite else { return nil }
        self.shift=shift; self.yaw=yaw; c=cos(yaw); s=sin(yaw)
    }
    func apply(_ p: SIMD3<Double>) -> SIMD3<Double> {
        shift + SIMD3(c*p.x-s*p.y,s*p.x+c*p.y,p.z)
    }

    /// Additional admission for a display overlay, *after* RouteLock accepts the
    /// map. Plain normal tracking (or an old checkpoint with no saved heading)
    /// cannot by itself prove the old and new world frames are the same place.
    static func matched(shift:SIMD3<Double>, yaw:Double, savedYaw:Double?,
                        sawRelocalizing:Bool, matchingAnchors:Int) -> Self? {
        guard sawRelocalizing, matchingAnchors==1, savedYaw?.isFinite == true else { return nil }
        return Self(shift:shift,yaw:yaw)
    }

    /// GeoReference.sessionYaw maps geographic axes *into* the session. For an
    /// east/north plot, invert that angle. A position-only fix supplies no yaw.
    static func geographicPlot(aligned: Bool, sessionYaw: Double?, accuracy: Double?) -> Self? {
        guard aligned, let sessionYaw, let accuracy, accuracy.isFinite,
              accuracy>0, accuracy<=15 else { return nil }
        return Self(shift:.zero,yaw:-sessionYaw)
    }

    /// Only already sealed view representatives cross the verified boundary;
    /// no depth/registration source or unbounded cloud is retained.
    func project(_ source: CloudSnapshot, revision: UInt64) -> CloudSnapshot? {
        guard source.fullCount == 0 else { return nil }
        let pts=source.points, n=min(SavedScenePreview.limit,pts.count)
        var out=[SIMD4<Float>](); out.reserveCapacity(n)
        for i in 0..<n {
            let p=pts[pts.startIndex+i*pts.count/n]
            let q=SIMD3<Float>(apply(SIMD3(Double(p.x),Double(p.y),Double(p.z))))
            if length_squared(q).isFinite { out.append(SIMD4(q,p.w)) }
        }
        return out.isEmpty ? nil : CloudSnapshot(revision:revision,points:out[...],fullCount:0,span:source.retainedSpan,reviewFrame:revision)
    }
}

extension CloudSnapshot {
    /// Work-queue only; fast no-copy path for ordinary trips. Reuse both inputs'
    /// tile bounds, adjusting slice offsets instead of spatially indexing again.
    static func displaying(_ recent: Self?, with aligned: Self?, revision: UInt64) -> Self? {
        guard let aligned else { return recent }
        guard let recent else { return aligned }
        let a=recent.points, b=aligned.points
        var points=[SIMD4<Float>](); points.reserveCapacity(a.count+b.count)
        points.append(contentsOf:a); points.append(contentsOf:b)
        func shifted(_ tiles:[DisplayPointTile], by offset:Int) -> [DisplayPointTile] {
            tiles.map { DisplayPointTile(range:($0.range.lowerBound+offset)..<($0.range.upperBound+offset),lo:$0.lo,hi:$0.hi) }
        }
        let tiles=shifted(recent.tiles,by:-a.startIndex)+shifted(aligned.tiles,by:a.count-b.startIndex)
        // Segments can have an unknown time gap; don't claim a continuous span.
        return Self(revision:revision,points:points[...],fullCount:recent.fullCount,span:nil,tiles:tiles,reviewFrame:aligned.reviewFrame)
    }
}

/// A read-only range into one immutable published display snapshot. Blocks need
/// no duplicate position storage. The orbit renderer can skip offscreen ranges
/// before reading individual points.
nonisolated struct DisplayPointTile: Sendable {
    let range: Range<Int>
    let lo: SIMD3<Float>
    let hi: SIMD3<Float>
    static func index(_ p: ArraySlice<SIMD4<Float>>) -> [Self] {
        var result = [Self]()
        result.reserveCapacity((p.count+127)/128)
        for i in stride(from:p.startIndex,to:p.endIndex,by:128) {
            let range=i..<min(i+128,p.endIndex)
            var lo=SIMD3<Float>(repeating:.infinity), hi = -lo
            for k in range {
                let v=p[k], q=SIMD3(v.x,v.y,v.z)
                guard q.x.isFinite, q.y.isFinite, q.z.isFinite else { continue }
                lo=simd_min(lo,q); hi=simd_max(hi,q)
            }
            if lo.x.isFinite { result.append(Self(range:range,lo:lo,hi:hi)) }
        }
        return result
    }
}

/// For rendering only. Bounded age tiers keep representatives of older
/// already-presented points in the same session coordinate system. Never
/// supplied to scene registration, tracking or persistent storage.
private nonisolated struct CompactDisplayHistory {
    struct Observation {
        let point: SIMD3<Float>
        let time: Double
    }
    struct Block { let level: Int; let samples: [Observation] }
    var blocks = [Block]()
    static let perBlock = 32
    static func representatives<T>(_ input: [T]) -> [T] {
        guard input.count>perBlock else { return input }
        return (0..<perBlock).map { input[$0*(input.count-1)/(perBlock-1)] }
    }
    mutating func retain(_ input:[SIMD3<Float>], time:Double) {
        blocks.append(Block(level:0,samples: Self.representatives(input).map { Observation(point:$0,time:time) }))
        var depth=0
        // Blocks remain chronological; pairs are adjacent and never reordered.
        while let i=blocks.firstIndex(where:{$0.level==depth}), i+4 < blocks.count, blocks[i+4].level==depth {
            let merged=Self.representatives(blocks[i].samples + blocks[i+1].samples)
            blocks.replaceSubrange(i...i+1,with:[Block(level:depth+1,samples:merged)])
            depth += 1
        }
    }
}

nonisolated struct SceneWindow: Equatable, Sendable {
    let slam: Double
    let cloud: Double
    init(slam: Double = 20, cloud: Double = 20) {
        func bounded(_ value: Double) -> Double { value.isFinite ? min(120,max(10,value.rounded())) : 20 }
        self.slam = bounded(slam)
        self.cloud = bounded(cloud)
    }

    static func saved() -> Self {
        let defaults = UserDefaults.standard
        return Self(slam:defaults.object(forKey:"slamMemorySeconds") as? Double ?? 20,
                    cloud:defaults.object(forKey:"cloudMemorySeconds") as? Double ?? 20)
    }
}

nonisolated struct SceneTransform: Sendable {
    let origin: SIMD3<Float>
    private let c: Float
    private let s: Float
    init(origin: SIMD3<Double>, yaw: Double) {
        self.origin = SIMD3<Float>(origin)
        c = Float(cos(yaw))
        s = Float(sin(yaw))
    }
    func session(_ p: SIMD3<Float>) -> SIMD3<Float> {
        origin + SIMD3(c*p.x+s*p.z,s*p.x-c*p.z,p.y)
    }
    func compatible(with other: Self) -> Bool {
        c*other.c+s*other.s>0.996 && distance_squared(origin,other.origin)<0.36
    }
}

/// Read-only review of a single already-saved, named map anchor. No estimate
/// from a route shape, file size, camera position today or neighboring trip.
nonisolated enum SavedScenePreview {
    static let limit = 4096
    enum OrdinalFrame { case recorded, rebase, unknown }
    static func ordinalFrame(sample: Int?, through: Int?) -> OrdinalFrame {
        guard let through else { return .recorded }
        guard through>=0, let sample, sample>0 else { return .unknown }
        return sample<=through ? .rebase : .recorded
    }
    static func snapshot(points: [SIMD3<Float>], anchor: SIMD3<Float>, origin: SIMD3<Double>,
                         yaw: Double, revision: UInt64, plot: ReviewRigidFrame? = nil, rebase: ((SIMD3<Double>) -> SIMD3<Double>)? = nil) -> CloudSnapshot? {
        guard !points.isEmpty, length_squared(anchor).isFinite, length_squared(origin).isFinite, yaw.isFinite else { return nil }
        let transform = SceneTransform(origin:origin,yaw:yaw)
        let n = min(limit,points.count)
        var chosen = [SIMD4<Float>]()
        chosen.reserveCapacity(n)
        for i in 0..<n {
            let observed = points[i*points.count/n]
            let aligned = transform.session(observed-anchor)
            let session = rebase?(SIMD3<Double>(aligned)) ?? SIMD3<Double>(aligned)
            let result = SIMD3<Float>(plot?.apply(session) ?? session)
            if length_squared(result).isFinite { chosen.append(SIMD4(result,0.45)) }
        }
        guard !chosen.isEmpty else { return nil }
        return CloudSnapshot(revision:revision,points:chosen[...],fullCount:0,span:nil,reviewFrame:revision)
    }
}

nonisolated struct SceneHistory {
    static let limit = 180_000
    private struct Frame {
        let time: Double
        let points: [SIMD3<Float>]
        let landmark:Bool
    }
    private var clock = -Double.infinity
    private var last = -Double.infinity
    private var lastSLAM = -Double.infinity
    private var frames = [Frame]()
    private var size = 0
    private var span = 20.0
    private var slamSpan = 20.0
    private var displayHistory = CompactDisplayHistory()
    private var displayFeatures = CompactDisplayHistory()
    var count: Int { frames.count }
    var expires: Double {
        max((frames.last(where:{!$0.landmark})?.time ?? -.infinity)+span,
            (frames.last(where:{$0.landmark})?.time ?? -.infinity)+slamSpan)
    }

    mutating func advance(to now: Double, window: SceneWindow) {
        guard now.isFinite, now>=clock else { return }
        clock = now
        let cutoff = now-min(span,window.cloud), featureCutoff = now-min(slamSpan,window.slam)
        span = window.cloud; slamSpan=window.slam
        // The two source windows expire independently. Move only already
        // observed render points into the summaries; shares no estimator state.
        var write=0
        for read in frames.indices {
            let frame=frames[read]
            if frame.time <= (frame.landmark ? featureCutoff : cutoff) {
                if frame.landmark { displayFeatures.retain(frame.points,time:frame.time) }
                else { displayHistory.retain(frame.points,time:frame.time) }
                size-=frame.points.count
            } else {
                if write != read { frames[write]=frame }
                write+=1
            }
        }
        if write<frames.count { frames.removeLast(frames.count-write) }
    }

    mutating func add(_ input: [SIMD3<Float>], stamp: Double, now: Double, window: SceneWindow, landmark:Bool=false) {
        guard now.isFinite, now>=clock else { return }
        advance(to:now,window:window)
        guard stamp.isFinite,stamp>=0,stamp<=now,now-stamp<0.5,stamp-(landmark ? lastSLAM : last)>=0.25 else { return }
        var seen = Set<SIMD3<Float>>()
        seen.reserveCapacity(min(768,input.count))
        let valid = input.prefix(768).filter { length_squared($0).isFinite && seen.insert($0).inserted }
        guard !valid.isEmpty else { return }
        if landmark { lastSLAM=stamp } else { last=stamp }
        if let i=frames.lastIndex(where:{$0.landmark==landmark}),frames[i].points==valid {
            frames[i]=Frame(time:stamp,points:frames[i].points,landmark:landmark)
            return
        }
        frames.append(Frame(time:stamp,points:valid,landmark:landmark))
        size += valid.count
    }

    /// Seal only previously observed, session-coordinate representatives. The
    /// source frames are released, not replayed as new AR/depth observations.
    mutating func seal(revision: UInt64) -> CloudSnapshot? {
        for frame in frames {
            if frame.landmark { displayFeatures.retain(frame.points,time:frame.time) }
            else { displayHistory.retain(frame.points,time:frame.time) }
        }
        frames.removeAll()
        size = 0
        return snapshots(revision:revision).old
    }

    // Separate *views* over the same immutable storage: the old API reports
    // only the full fidelity window; the unified renderer includes the compact
    // representatives. The raw slice never includes expired observations.
    func snapshots(revision: UInt64) -> (full:CloudSnapshot?, display:CloudSnapshot?, old:CloudSnapshot?) {
        guard size>0 || !displayHistory.blocks.isEmpty || !displayFeatures.blocks.isEmpty else { return (nil,nil,nil) }
        let budget=min(size,Self.limit)
        var oldKeys = Set<SIMD3<Float>>()
        let blocks = displayHistory.blocks + displayFeatures.blocks
        for b in blocks { for s in b.samples { oldKeys.insert(s.point) } }
        var output=[SIMD4<Float>]()
        output.reserveCapacity(budget + oldKeys.count)
        var offset=0
        for frame in frames {
            let brightness=Float(max(0.15,1-0.85*(clock-frame.time)/(frame.landmark ? slamSpan : span)))
            let end=offset+frame.points.count
            while output.count<budget {
                let i=output.count*size/budget
                if i>=end { break }
                let p=frame.points[i-offset]
                if !oldKeys.isEmpty { oldKeys.remove(p) }
                output.append(SIMD4(p,brightness))
            }
            offset=end
        }
        // Preserve chronological order and prefer identical recent geometry.
        var oldest:Double?, newest:Double?
        for b in blocks { for s in b.samples where oldKeys.remove(s.point) != nil {
            oldest=min(oldest ?? s.time,s.time); newest=max(newest ?? s.time,s.time)
            output.append(SIMD4(s.point,0.20))
        }}
        let firstFull=frames.lazy.map(\.time).min(), lastFull=frames.lazy.map(\.time).max()
        let fullSpan=firstFull.flatMap { first in lastFull.map { $0-first } }
        let full=budget>0 ? CloudSnapshot(revision:revision,points:output[..<budget],fullCount:budget,span:fullSpan) : nil
        guard output.count>budget, let oldest, let newest else { return (full,full,nil) }
        // The compact-only fallback stays small and zero-based. A suspended
        // app must not show an expired raw frame when the view wakes first.
        let summary=Array(output[budget...])
        let old=CloudSnapshot(revision:revision,points:summary[...],fullCount:0,span:newest-oldest)
        guard budget>0 else { return (nil,old,old) }
        var tiles=full?.tiles ?? []
        tiles.reserveCapacity(tiles.count+old.tiles.count)
        tiles += old.tiles.map { DisplayPointTile(range:($0.range.lowerBound+budget)..<($0.range.upperBound+budget),lo:$0.lo,hi:$0.hi) }
        return (full,CloudSnapshot(revision:revision,points:output[...],fullCount:budget,
                                   span:max(newest,lastFull ?? newest)-min(oldest,firstFull ?? oldest),tiles:tiles),old)
    }
    func snapshot(revision:UInt64) -> CloudSnapshot? { snapshots(revision:revision).full }
}

nonisolated struct LandmarkWindow {
    struct Feature: Sendable {
        let id: UInt64
        let point: SIMD3<Float>
    }
    private struct Entry {
        let time: Double
        let point: SIMD3<Float>
    }
    private var landmarks = [UInt64:Entry]()
    private var span = 20.0
    private var last = -Double.infinity
    private var lastPrune = -Double.infinity
    var count: Int { landmarks.count }

    mutating func prune(time: Double, window: SceneWindow) {
        let cutoff = time-min(span,window.slam)
        span = window.slam
        landmarks = landmarks.filter { $0.value.time>cutoff }
        lastPrune = time
    }

    mutating func consistent(_ points: [Feature], time: Double, window: SceneWindow) -> Bool {
        guard time.isFinite,time>last else { return false }
        if time-lastPrune>=2 || span != window.slam { prune(time:time,window:window) }
        last = time
        var common = 0, conflict = 0
        for feature in points.prefix(128) where length_squared(feature.point).isFinite {
            if let old = landmarks[feature.id], time-old.time<span {
                common += 1
                if distance_squared(old.point,feature.point)>0.36 { conflict += 1 }
            }
        }
        guard common<12 || conflict*3<common*2 else { return false }
        for feature in points.prefix(128) where length_squared(feature.point).isFinite {
            if landmarks.count<8192 || landmarks[feature.id] != nil {
                landmarks[feature.id] = Entry(time:time,point:feature.point)
            }
        }
        return true
    }
}
