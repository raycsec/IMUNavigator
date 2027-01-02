import Foundation

/// Horizontal scene-relative velocity from a bounded interval of actual AR
/// translations, never from render counts or remembered clouds. Only the
/// pedestrian-gated path may supply a navigation or model observation.
/// Raw high-confidence LiDAR axial ranges can corroborate translation
/// towards/away from a nearly frontoparallel surface. They share pose/rays with
/// ARKit: this is a constrained consistency correction, not a second GNSS fix.
struct PhoneSceneSpeed {
    typealias V = SIMD3<Double>
    struct Pose {
        let time: Double
        let point: V
        let forward: V   // optical axis in the same metric frame as point
        let range: Double? // central, spatially coherent depth; input frame only
    }
    struct Estimate {
        let time: Double
        let velocity: V
        let depthAssisted: Bool
        var horizontal: Double { hypot(velocity.x,velocity.y) }
        func agrees(groundSpeed: Double?, sigma: Double?) -> Bool {
            // A precise simultaneous Earth-frame fix can veto a local-scene
            // reference; missing/poor GNSS does not invalidate an on-foot pose.
            guard let groundSpeed, let sigma, (0.0...0.65).contains(sigma) else { return true }
            return abs(horizontal-groundSpeed)<0.65+1.5*sigma
        }
    }
    private var first: Pose?
    private var last: Pose?
    private var path = 0.0
    private var stillWindows = 0
    private(set) var estimate: Estimate?
    private static func norm(_ v: V) -> Double { sqrt((v*v).sum()) }

    static func centralRange(_ raw: [Double]) -> Double? {
        let ordered = raw.filter { $0.isFinite && (0.2..<6).contains($0) }.sorted()
        guard ordered.count>=19,
              ordered[ordered.count*9/10]-ordered[ordered.count/10]<0.12 else { return nil }
        return ordered[ordered.count/2]
    }

    func wantsFrame(_ stamp: Double) -> Bool { stamp-(last?.time ?? -.infinity)>=0.08 }

    mutating func observe(_ p: Pose, pedestrian: Bool, tracking: Bool) {
        guard pedestrian, tracking else { self=Self(); return }
        observeWindow(p, displayOnly:false)
    }

    /// Use a separate instance for local HUD observations. Its output never
    /// supplies ground speed, trajectory, model supervision, or a vehicle stop.
    mutating func observeRelative(_ p: Pose) { observeWindow(p,displayOnly:true) }

    private mutating func observeWindow(_ p: Pose, displayOnly: Bool) {
        guard p.time.isFinite, Self.norm(p.point).isFinite,
              abs(Self.norm(p.forward)-1)<0.01 else { self = Self(); return }
        if let last, p.time<=last.time { return }
        if let last, p.time-last.time>0.21 { self = Self() }
        if let last {
            let displacement = Self.norm(p.point-last.point)
            guard displacement < 5*(p.time-last.time)+0.03 else { self = Self(); return }
            path += displacement
        }
        last = p
        guard let a = first else { first = p; return }
        let dt = p.time-a.time
        guard dt>=0.36 else { return }
        let delta = p.point-a.point
        defer { first=p; path=0 }
        if displayOnly {
            // Low net displacement alone could be an out-and-back gesture.
            // Require two consecutive short-path windows; where comparable,
            // independently changing depth contradicts a still visible scene.
            let stableAxis = Self.norm(a.forward-p.forward)<0.055
            let depthConflict = a.range.flatMap { old in p.range.map { abs(old-$0)>0.055 } } ?? false
            if dt<0.65 && path/dt<0.05 && stableAxis && !depthConflict {
                stillWindows=min(2,stillWindows+1)
                estimate=stillWindows==2 ? Estimate(time:p.time,velocity:.zero,depthAssisted:false) : nil
                return
            }
            stillWindows=0
            guard hypot(delta.x,delta.y)/dt>0.08 else { estimate=nil; return }
        }
        guard dt<0.65, Self.norm(delta)>=path*0.80, abs(delta.z)/dt<1.8 else {
            estimate=nil; return
        }
        let axis = a.forward
        let along = (delta*axis).sum()
        let canCheckRange = abs(along)>0.09 && Self.norm(delta-axis*along)<0.10 &&
            Self.norm(axis-p.forward)<0.055
        var translation = delta, aided = false
        if canCheckRange, let old=a.range, let new=p.range {
            let observed = old-new // approach positive
            let residual = observed-along
            guard abs(residual)<0.055+0.18*abs(along) else {
                // Occlusion, changing object or pose/depth conflict. Do not use
                // this window for speed or to validate a velocity predictor.
                estimate=nil; return
            }
            translation += axis*(0.30*residual)
            aided=true
        }
        let velocity=translation/dt
        guard hypot(velocity.x,velocity.y)<4.5 else { estimate=nil; return }
        estimate = Estimate(time:p.time,velocity:velocity,depthAssisted:aided)
    }

    func current(at time: Double) -> Estimate? {
        guard let e=estimate, (0.0..<0.6).contains(time-e.time) else { return nil }
        return e
    }
}

/// Positive *on-foot* movement must be observed before inferring a local stop
/// from subsequent distinct scene windows. Quiet IMU, manually selected mode,
/// stale steps and a still cabin alone are never a witness. This evidence is
/// scene-relative, explicitly estimated and never labeled an absolute stop.
struct FootSceneStopWitness {
    private var previous = -Double.infinity
    private var walkingWindows = 0, stillWindows = 0
    private var lastWalking = -Double.infinity
    private var verified = false

    mutating func evaluate(_ scene:PhoneSceneSpeed.Estimate?, time:Double,
                           footfalls:Bool, quiet:Bool, allowed:Bool) -> Bool {
        guard allowed, let scene, (0.0..<0.6).contains(time-scene.time) else { self=Self(); return false }
        if scene.time != previous {
            if !(0.0...0.65).contains(scene.time-previous) { self=Self() }
            previous=scene.time
            if footfalls && (0.35...3.2).contains(scene.horizontal) {
                walkingWindows+=1; stillWindows=0
                if walkingWindows>=2 { lastWalking=scene.time }
            } else {
                walkingWindows=0
                if scene.horizontal<0.05 && abs(scene.velocity.z)<0.08 && quiet { stillWindows+=1 }
                else { stillWindows=0 }
            }
            verified=stillWindows>=2
        }
        return verified && quiet && !footfalls && time>=lastWalking && time-lastWalking<5
    }
}
