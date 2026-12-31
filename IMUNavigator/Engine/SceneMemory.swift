import Foundation
import simd

nonisolated struct CloudSnapshot: Sendable {
    let revision: UInt64
    let points: [SIMD4<Float>]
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

nonisolated struct SceneHistory {
    static let limit = 180_000
    private struct Frame {
        let time: Double
        let points: [SIMD3<Float>]
    }
    private var clock = -Double.infinity
    private var last = -Double.infinity
    private var frames = [Frame]()
    private var size = 0
    private var span = 20.0
    var count: Int { frames.count }
    var expires: Double { (frames.last?.time ?? -.infinity)+span }

    mutating func advance(to now: Double, window: SceneWindow) {
        guard now.isFinite, now>=clock else { return }
        clock = now
        let cutoff = now-min(span,window.cloud)
        span = window.cloud
        var n = 0
        while n<frames.count, frames[n].time<=cutoff {
            size -= frames[n].points.count
            n += 1
        }
        if n>0 { frames.removeFirst(n) }
    }

    mutating func add(_ input: [SIMD3<Float>], stamp: Double, now: Double, window: SceneWindow) {
        guard now.isFinite, now>=clock else { return }
        advance(to:now,window:window)
        guard stamp.isFinite,stamp>=0,stamp<=now,now-stamp<0.5,stamp-last>=0.25 else { return }
        // Bounded exact de-duplication, preserving first-sample order. Points
        // are already mapped into the same session space before this queue.
        var seen = Set<SIMD3<Float>>()
        seen.reserveCapacity(min(768,input.count))
        let valid = input.prefix(768).filter { length_squared($0).isFinite && seen.insert($0).inserted }
        guard !valid.isEmpty else { return }
        last = stamp
        if let prior = frames.last, prior.points == valid {
            // Refresh the last observation, never keep another identical frame.
            frames[frames.count-1] = Frame(time:stamp,points:prior.points)
            return
        }
        frames.append(Frame(time:stamp,points:valid))
        size += valid.count
    }

    func snapshot(revision: UInt64) -> CloudSnapshot? {
        guard size>0 else { return nil }
        let budget = min(size,Self.limit)
        var output = [SIMD4<Float>]()
        output.reserveCapacity(budget)
        var offset = 0
        for frame in frames {
            let brightness = Float(max(0.15,1-0.85*(clock-frame.time)/span))
            let end = offset+frame.points.count
            while output.count<budget {
                let i = output.count*size/budget
                if i>=end { break }
                output.append(SIMD4(frame.points[i-offset],brightness))
            }
            offset = end
        }
        return CloudSnapshot(revision:revision,points:output)
    }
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
