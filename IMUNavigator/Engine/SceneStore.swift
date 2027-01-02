import Foundation
#if os(iOS) && canImport(ARKit)
import ARKit
import simd

private nonisolated struct CloudCapture: Sendable {
    let transform: SceneTransform
    let pose: simd_float4x4
    let optics: simd_float3x3
    let width: Float
    let height: Float
    let depth: DepthBuffers?
    let features: [LandmarkWindow.Feature]

    func depthDisplayPoints() -> [SIMD3<Float>] {
        var points = [SIMD3<Float>]()
        points.reserveCapacity(768)
        if let depth, optics[0].x>0, optics[1].y>0 {
            depth.inspect { read in
                for y in 0..<24 {
                    let v = (Double(y)+0.5)/24
                    let rayY = (optics[2].y-Float(v)*height)/optics[1].y
                    for x in 0..<32 {
                        let u = (Double(x)+0.5)/32
                        guard let d = read(u,v) else { continue }
                        let rayX = (Float(u)*width-optics[2].x)/optics[0].x
                        let p = pose * SIMD4<Float>(rayX*d,rayY*d,-d,1)
                        points.append(transform.session(SIMD3(p.x,p.y,p.z)))
                    }
                }
            }
        }
        return points
    }
}

#endif

@MainActor
final class SceneStore {
    private nonisolated final class Buffer: @unchecked Sendable {
        var history = SceneHistory() // Accessed only on the serial queue.
        var previous: CloudSnapshot? // unaligned sealed camera segment
        var aligned: CloudSnapshot?  // bounded, display only, in the new trip axes
    }
    private let queue = DispatchQueue(label:"com.raysec.scene.memory",qos:.utility)
    private let buffer = Buffer()
    private(set) var window = SceneWindow.saved()
    private var landmarks = LandmarkWindow()
    private var transform: SceneTransform?
    private var lastCapture = -Double.infinity
    private var lastDepth = -Double.infinity
    private var lastRefresh = -Double.infinity
    private var expires = -Double.infinity
    private var revision: UInt64 = 0
    private var busy = false
    private var current: CloudSnapshot?
    private var currentDisplay: CloudSnapshot?
    private var compactFallback: CloudSnapshot?
    private var orbitDisplay: CloudSnapshot?
    private var orbitFallback: CloudSnapshot?
    private struct MatchID: Equatable { let archive: UUID; let anchor: String }
    private var applied: MatchID?
    // An immutable display-only snapshot of the *previous* camera segment.
    // Never feed this to depth registration, tracking, capture or localization.
    private var review: CloudSnapshot?
    private var tripGeneration: UInt64 = 0
    var onDisplayChange: (() -> Void)?
    var cameraDisplaySnapshot: CloudSnapshot? { ProcessInfo.processInfo.systemUptime<expires ? currentDisplay : compactFallback }
    var displaySnapshot: CloudSnapshot? {
        (ProcessInfo.processInfo.systemUptime<expires ? orbitDisplay : orbitFallback) ?? review
    }
    var snapshot: CloudSnapshot? { ProcessInfo.processInfo.systemUptime<expires ? current : nil }
    var recentDepth: Bool { snapshot != nil && ProcessInfo.processInfo.systemUptime-lastDepth<1.2 }

    /// A different journey or a confirmed change of the journey coordinate frame.
    func clearAll() {
        tripGeneration &+= 1
        review = nil
        applied = nil
        reset()
        queue.async { [buffer] in buffer.previous=nil; buffer.aligned=nil }
    }

    /// Call only after the engine accepts a saved named world-map match AND
    /// applies this exact rigid frame change to the pre-match route. Unknown
    /// legacy yaw must not authorize an overlay in a different coordinate frame.
    func confirmedFrameChange(archive: UUID, anchor: String, frame: ReviewRigidFrame?) {
        guard !anchor.isEmpty, let frame else { clearAll(); return }
        let id=MatchID(archive:archive,anchor:anchor)
        guard id != applied else { return }
        applied=id
        tripGeneration &+= 1
        let trip=tripGeneration
        review=nil // don't draw old coordinates against the newly rebased route
        invalidateCamera()
        queue.async { [buffer,revision,weak self] in
            let original=buffer.history.seal(revision:revision) ?? buffer.previous
            buffer.history=SceneHistory(); buffer.previous=nil
            // Never compose a prior overlay into a later independent change.
            let aligned=original.flatMap { frame.project($0,revision:revision) }
            buffer.aligned=aligned
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tripGeneration==trip else { return }
                self.review=aligned
                self.onDisplayChange?()
            }
        }
    }

    /// Release camera-frame buffers and live registration immediately. Finish
    /// any accepted capture on its existing serial queue before sealing it.
    /// The old display can be restored with zero new motion or camera samples.
    func sealForReview() {
        guard lastCapture.isFinite || currentDisplay != nil else { return }
        let trip = tripGeneration
        invalidateCamera()
        queue.async { [buffer,revision,weak self] in
            let sealed = buffer.history.seal(revision:revision)
            buffer.history = SceneHistory()
            if let sealed { buffer.previous=sealed }
            let layer=CloudSnapshot.displaying(sealed,with:buffer.aligned,revision:revision)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tripGeneration == trip, let layer else { return }
                self.review = layer
                self.onDisplayChange?()
            }
        }
    }

    func reset() {
        invalidateCamera()
        queue.async { [buffer] in buffer.history = SceneHistory() }
    }

    private func invalidateCamera() {
        revision &+= 1
        busy = false
        current = nil
        currentDisplay = nil
        compactFallback = nil
        orbitDisplay = nil; orbitFallback = nil
        lastCapture = -.infinity
        lastDepth = -.infinity
        lastRefresh = -.infinity
        transform = nil
        landmarks = LandmarkWindow()
        expires = -.infinity
    }

    func configure(_ next: SceneWindow) {
        guard next != window else { return }
        let time = ProcessInfo.processInfo.systemUptime
        if next.slam != window.slam { landmarks.prune(time:time,window:next) }
        if next.cloud<window.cloud || next.slam<window.slam { current = nil; currentDisplay=compactFallback; orbitDisplay=orbitFallback }
        window = next
        rebuild(time:time,capture:nil)
    }

    func refresh(at now: Double) {
        guard !busy, current != nil,now-lastRefresh>=0.55 else { return }
        rebuild(time:now,capture:nil)
    }

    #if os(iOS) && canImport(ARKit)
    func record(_ frame: ARFrame, origin: SIMD3<Double>, yaw: Double, reduced: Bool) -> Bool {
        let time = frame.timestamp
        guard !busy, time-lastCapture >= (reduced ? 0.5 : 0.25) else { return true }
        let next = SceneTransform(origin:origin,yaw:yaw)
        if let transform, !next.compatible(with:transform) { reset() }
        if transform == nil { transform = next }
        let camera = frame.camera
        let p = camera.transform.columns.3
        let center = SIMD3(p.x,p.y,p.z)
        var features = [LandmarkWindow.Feature]()
        features.reserveCapacity(128)
        if let cloud = frame.rawFeaturePoints {
            let points = cloud.points, ids = cloud.identifiers
            let n = min(128,points.count,ids.count)
            for i in 0..<n {
                let index = i*min(points.count,ids.count)/n
                let point = points[index]
                if distance_squared(point,center)<100 {
                    features.append(.init(id:ids[index],point:point))
                }
            }
        }
        guard landmarks.consistent(features,time:time,window:window) else {
            reset()
            return false
        }
        let depth = DepthBuffers(frame)
        if depth != nil { lastDepth = time }
        let capture = CloudCapture(transform:next,pose:camera.transform,optics:camera.intrinsics,
                                   width:Float(camera.imageResolution.width),height:Float(camera.imageResolution.height),
                                   depth:depth,features:features)
        submitAccepted(stamp:time,now:ProcessInfo.processInfo.systemUptime) {
            (capture.depthDisplayPoints(),capture.features.map { capture.transform.session($0.point) })
        }
        return true
    }

    #endif

    typealias Positions = (depth: [SIMD3<Float>], features: [SIMD3<Float>])

    // Inputs are already in session axes and passed admission checks in record().
    // Conversion still happens on the worker and never requests another frame.
    func submitAccepted(stamp: Double, now: Double, points: @escaping @Sendable () -> Positions) {
        lastCapture = stamp
        rebuild(time:now,stamp:stamp,capture:points)
    }

    private func rebuild(time: Double, stamp: Double = 0, capture: (@Sendable () -> Positions)?) {
        lastRefresh = time
        busy = true
        revision &+= 1
        queue.async { [buffer,window,revision,weak self] in
            if let capture {
                // Both sources already exist in this accepted capture; no new
                // sensor requests. The feature points also remain visible while
                // a valid depth frame exists, in the same session axes.
                let (depth,features) = capture()
                if !depth.isEmpty { buffer.history.add(depth,stamp:stamp,now:time,window:window) }
                if !features.isEmpty { buffer.history.add(features,stamp:stamp,now:time,window:window,landmark:true) }
                if depth.isEmpty && features.isEmpty { buffer.history.advance(to:time,window:window) }
            } else {
                buffer.history.advance(to:time,window:window)
            }
            let cloud = buffer.history.snapshots(revision:revision)
            let expires = buffer.history.expires
            let aligned=buffer.aligned
            let orbit=CloudSnapshot.displaying(cloud.display,with:aligned,revision:revision)
            // Expired full-resolution observations may never be shown on wake.
            let fallback = cloud.display?.fullCount == 0 ? orbit :
                CloudSnapshot.displaying(cloud.old,with:aligned,revision:revision)
            if cloud.display != nil { buffer.previous=nil }
            DispatchQueue.main.async { [weak self] in
                guard let self,self.revision == revision else { return }
                self.busy = false
                self.current = cloud.full
                self.currentDisplay = cloud.display
                self.compactFallback = cloud.old
                self.orbitDisplay=orbit; self.orbitFallback=fallback
                self.expires = expires
                if cloud.display != nil { self.review = aligned } // Unverified segments stay separate.
                self.onDisplayChange?()
            }
        }
    }
}
