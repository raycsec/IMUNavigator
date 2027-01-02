import Foundation

/// Runs the production serial store (including its main-actor delivery) without
/// AR hardware. Inject only already-accepted session-space positions at ingress.
@main struct SceneResumeCheck {
    @MainActor static func eventually(line: Int = #line, _ condition: () -> Bool) async {
        for _ in 0..<1000 {
            if condition() { return }
            try? await Task.sleep(for:.milliseconds(5))
        }
        preconditionFailure("timed out waiting for the display worker at line \(line)")
    }

    @MainActor static func main() async {
        let store = SceneStore()
        var notifications = 0
        store.onDisplayChange = { notifications += 1 }
        let now = ProcessInfo.processInfo.systemUptime
        let depth = (0..<700).map { SIMD3<Float>(Float($0),2,1) }
        let feature = SIMD3<Float>(-2,-4,0)
        store.submitAccepted(stamp:now,now:now) { (depth,[feature]) }
        await eventually { store.displaySnapshot?.fullCount == 701 }
        store.sealForReview()
        store.reset() // resume can reset AR tracking before the seal worker finishes
        await eventually { store.displaySnapshot?.compactCount == 33 }
        let old = store.displaySnapshot!
        precondition(old.fullCount == 0 && store.cameraDisplaySnapshot == nil && store.snapshot == nil && !store.recentDepth)
        let actual = Set(old.points.map { SIMD3($0.x,$0.y,$0.z) })
        precondition(actual.isSubset(of:Set(depth+[feature])) && actual.contains(feature))
        // No motion tick or new capture to republish the sealed snapshot.
        store.reset()
        precondition(store.displaySnapshot?.revision == old.revision && notifications >= 2)
        // A fresh segment remains separate; never combine unrelated AR axes.
        let other = SIMD3<Float>(750,7,2)
        store.submitAccepted(stamp:now+0.1,now:now+0.1) { ([other],[]) }
        await eventually { store.cameraDisplaySnapshot?.fullCount == 1 }
        precondition(store.displaySnapshot?.points.count == 1 && store.displaySnapshot?.points.first?.x == other.x)

        // Camera interrupted with an earlier accepted capture still on the worker.
        store.clearAll()
        store.submitAccepted(stamp:now,now:now) { (depth,[]) }
        store.sealForReview()
        await eventually { store.displaySnapshot?.compactCount == 32 }
        precondition(store.cameraDisplaySnapshot == nil)
        // Neither pending capture nor in-flight seal can leak into a new trip.
        store.submitAccepted(stamp:now,now:now) { ([other],[]) }
        store.sealForReview()
        store.clearAll()
        store.submitAccepted(stamp:now,now:now) { ([],[]) }
        let before = notifications
        await eventually { notifications > before }
        precondition(store.displaySnapshot == nil && store.cameraDisplaySnapshot == nil)
        // A foreground wake after *both* full-fidelity windows expire must still
        // retain the real depth and landmark geometry, with no new input.
        store.clearAll()
        let past = max(0,now-300) // The CI host itself may have just booted.
        store.submitAccepted(stamp:past,now:past) { ([other],[feature]) }
        let started = notifications
        await eventually { notifications > started }
        if now-past > 120 { precondition(store.snapshot == nil) }
        store.refresh(at:past+300)
        await eventually { store.displaySnapshot?.compactCount == 2 }

        let aligned = SavedScenePreview.snapshot(points:[SIMD3(4,5,6),SIMD3(.nan,1,2)],
                      anchor:SIMD3(3,3,3),origin:SIMD3(10,20,30),yaw:.pi/2,revision:1)
        let q = aligned!.points.first!
        precondition(aligned?.compactCount == 1 && abs(q.x-13)<0.001 && abs(q.y-21)<0.001 && abs(q.z-32)<0.001)
        let sparse = SavedScenePreview.snapshot(points:Array(repeating:.zero,count:10_000),anchor:.zero,
                       origin:.zero,yaw:0,revision:1,rebase:{ $0+SIMD3(5,2,1) })
        precondition(sparse?.points.count == SavedScenePreview.limit && sparse?.points.first?.x == 5)
        precondition(SavedScenePreview.snapshot(points:[],anchor:.zero,origin:.zero,yaw:0,revision:1) == nil)
        print("PASS 701 observed -> 33 compact; no new capture, no live-depth replay, no cross-map blend or cross-trip leak; expired depth+SLAM wake; bounded anchored history.")
    }
}
