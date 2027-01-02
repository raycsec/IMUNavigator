import Foundation

/// Only a delivered, timestamped, calibrated pair warrants .receiving.
/// Even that state means camera-local measurement, not registration or SLAM.
nonisolated enum TripRGBDCaptureState: String, Sendable {
    case unsupported, unauthorized, unprepared, starting, awaitingFrames, receiving, interrupted, cameraInUse, backgroundUnavailable, noCompatibleFormat, failed, stopped
}

nonisolated struct TripRGBDObservation: Sendable {
    /// Original exposure/output timestamps converted from the capture session clock to the host clock.
    let colorTime: Double, depthTime: Double
    let validDepthSamples: Int
    /// Median positive optical-axis depth, in metres; not travelled distance or a velocity correction.
    let medianRange: Float?
}

/// Prevent a delayed configuration from starting an idle camera behind another app.
/// A running session is always subject to native support/enable flags and interruptions.
nonisolated final class TripRGBDStartPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false, startOpen = true, started = false, previewOpen = false
    // Separate from measurement permission. The AVKit didStart receipt and
    // explicit opt-in are required before retaining any preview pixel buffer.
    var permitsPreview: Bool { lock.withLock { !cancelled && started && previewOpen } }
    func setPreviewEnabled(_ value:Bool) {lock.withLock {previewOpen=value && !cancelled}}
    var canConfigure: Bool { lock.withLock { !cancelled && startOpen } }
    var valid: Bool { lock.withLock { !cancelled } }
    /// Returns true if an unstarted native configuration now needs immediate disposal.
    @discardableResult func enteredBackground()->Bool {
        lock.withLock {let pending = !cancelled && startOpen;startOpen=false;return pending}
    }
    func cancel() { lock.withLock { cancelled = true; startOpen = false } }
    func takeStart() -> Bool {
        lock.withLock {
            guard !cancelled && startOpen else { return false }
            startOpen = false; started = true
            return true
        }
    }
}

/// The synchronizer can report a collection containing dropped/invalid samples.
/// Separate minimum clocks also reject a fresh colour record paired with repeated depth.
nonisolated struct TripRGBDPairs {
    let began: Double
    private(set) var color = -Double.infinity, depth = -Double.infinity
    mutating func accept(color t: Double, depth z: Double, now: Double) -> Bool {
        guard began.isFinite, now.isFinite, t.isFinite, z.isFinite,
              t >= began, z >= began, t > color, z > depth,
              (0...0.25).contains(now-t), (0...0.25).contains(now-z), abs(t-z)<=0.035 else {return false}
        color=t; depth=z
        return true
    }
}

/// Fixed, bounded grid of footprint samples in an unfiltered metric map. Never infer
/// a depth for missing/invalid pixels; no lens unprojection or world pose is implied.
nonisolated enum TripRGBDMetrics {
    static func read(_ bytes:UnsafeRawBufferPointer, width:Int, height:Int, rowBytes:Int) -> (Int,Float?)? {
        guard let base=bytes.baseAddress,width>0,height>0,width<=8192,height<=8192,
              rowBytes>=width*4, rowBytes<=bytes.count/height else {return nil}
        let nx=min(8,width),ny=min(6,height)
        var hits=[Float]();hits.reserveCapacity(nx*ny)
        for j in 0..<ny { for i in 0..<nx {
            let x=(2*i+1)*width/(2*nx), y=(2*j+1)*height/(2*ny)
            let d=base.loadUnaligned(fromByteOffset:y*rowBytes+x*4,as:Float.self)
            if d.isFinite && (0.2...6.0).contains(d) {hits.append(d)}
        }}
        guard !hits.isEmpty else {return (0,nil)}
        hits.sort();let n=hits.count
        return (n,(hits[(n-1)/2]+hits[n/2])*0.5)
    }
}

/// Coalesces deliveries across queues, even when the main actor or the session
/// queue stalls. Stores at most one tiny numeric record and no capture buffers.
nonisolated final class TripRGBDMailbox: @unchecked Sendable {
    private let lock=NSLock()
    private var latest:TripRGBDObservation?
    func offer(_ observation:TripRGBDObservation)->Bool {
        lock.withLock {let schedule = latest == nil;latest=observation;return schedule}
    }
    func take()->TripRGBDObservation? {
        lock.withLock {let result=latest;latest=nil;return result}
    }
}
