import ARKit
import simd

private nonisolated struct CloudCapture: Sendable {
    let stamp: Double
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

@MainActor
final class SceneStore {
    private nonisolated final class Buffer: @unchecked Sendable {
        var history = SceneHistory() // Accessed only on the serial queue.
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
    var displaySnapshot: CloudSnapshot? { ProcessInfo.processInfo.systemUptime<expires ? currentDisplay : compactFallback }
    var snapshot: CloudSnapshot? { ProcessInfo.processInfo.systemUptime<expires ? current : nil }
    var recentDepth: Bool { snapshot != nil && ProcessInfo.processInfo.systemUptime-lastDepth<1.2 }

    func reset() {
        revision &+= 1
        busy = false
        current = nil
        currentDisplay = nil
        compactFallback = nil
        lastCapture = -.infinity
        lastDepth = -.infinity
        lastRefresh = -.infinity
        transform = nil
        landmarks = LandmarkWindow()
        queue.async { [buffer] in buffer.history = SceneHistory() }
    }

    func configure(_ next: SceneWindow) {
        guard next != window else { return }
        let time = ProcessInfo.processInfo.systemUptime
        if next.slam != window.slam { landmarks.prune(time:time,window:next) }
        if next.cloud<window.cloud || next.slam<window.slam { current = nil; currentDisplay=compactFallback }
        window = next
        rebuild(time:time,capture:nil)
    }

    func refresh(at now: Double) {
        guard !busy, current != nil,now-lastRefresh>=0.55 else { return }
        rebuild(time:now,capture:nil)
    }

    func record(_ frame: ARFrame, origin: SIMD3<Double>, yaw: Double, reduced: Bool) -> Bool {
        let time = frame.timestamp
        guard !busy, time-lastCapture >= (reduced ? 0.5 : 0.25) else { return true }
        let next = SceneTransform(origin:origin,yaw:yaw)
        if let transform, !next.compatible(with:transform) { reset() }
        if transform == nil { transform = next }
        lastCapture = time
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
        let capture = CloudCapture(stamp:time,transform:next,pose:camera.transform,optics:camera.intrinsics,
                                   width:Float(camera.imageResolution.width),height:Float(camera.imageResolution.height),
                                   depth:depth,features:features)
        rebuild(time:ProcessInfo.processInfo.systemUptime,capture:capture)
        return true
    }

    private func rebuild(time: Double, capture: CloudCapture?) {
        lastRefresh = time
        busy = true
        revision &+= 1
        queue.async { [buffer,window,revision,weak self] in
            if let capture {
                // Both sources already exist in this accepted capture; no new
                // sensor requests. The feature points also remain visible while
                // a valid depth frame exists, in the same session axes.
                let depth=capture.depthDisplayPoints()
                if !depth.isEmpty { buffer.history.add(depth,stamp:capture.stamp,now:time,window:window) }
                let features=capture.features.map { capture.transform.session($0.point) }
                if !features.isEmpty { buffer.history.add(features,stamp:capture.stamp,now:time,window:window,landmark:true) }
                if depth.isEmpty && features.isEmpty { buffer.history.advance(to:time,window:window) }
            } else {
                buffer.history.advance(to:time,window:window)
            }
            let cloud = buffer.history.snapshots(revision:revision)
            let expires = buffer.history.expires
            DispatchQueue.main.async { [weak self] in
                guard let self,self.revision == revision else { return }
                self.busy = false
                self.current = cloud.full
                self.currentDisplay = cloud.display
                self.compactFallback = cloud.old
                self.expires = expires
            }
        }
    }
}
