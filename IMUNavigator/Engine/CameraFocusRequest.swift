import Foundation

/// Narrow boundary to an already-owned lens. Only the Apple adapter touches hardware.
nonisolated protocol CameraFocusLens: AnyObject,Sendable {
    var identity:ObjectIdentifier { get }
    var selectable:Bool { get }
    var continuous:Bool { get }
    var point:CGPoint { get set }
    func lock() throws
    func unlock()
    func resumeContinuous()
}

nonisolated final class CameraPointFocus: @unchecked Sendable {
    private let queue=DispatchQueue(label:"com.raysec.camera.pointFocus",qos:.userInitiated)
    private let gate=NSLock()
    private var serial:UInt64=0
    private var lease:(device:any CameraFocusLens,original:CGPoint,written:CGPoint)?
    private let authorized:@Sendable ()->Bool
    private let device:@Sendable ()->(any CameraFocusLens)?
    private let now:@Sendable ()->Double
    init(authorized:@escaping @Sendable ()->Bool,device:@escaping @Sendable ()->(any CameraFocusLens)?,
         now:@escaping @Sendable ()->Double={ ProcessInfo.processInfo.systemUptime }) {
        self.authorized=authorized; self.device=device; self.now=now
    }
    private func next()->UInt64 { gate.withLock { serial &+= 1; return serial } }
    private func current(_ id:UInt64)->Bool { gate.withLock { serial == id } }

    func reset(completion:(@MainActor @Sendable (Bool)->Void)?=nil) {
        let id=next()
        queue.async { [self] in
            let ok=restore()
            if let completion { DispatchQueue.main.async { [self] in if current(id) { completion(ok) } } }
        }
    }
    // Queue-owned. Restore only our own last setting, never overwrite another owner.
    private func restore()->Bool {
        guard let saved=lease else { return true }
        let d=saved.device
        guard authorized(),d.selectable else { lease=nil; return false }
        do { try d.lock() } catch { return false }
        defer { d.unlock() }
        guard authorized(),d.selectable,d.continuous,d.point == saved.written else { lease=nil; return false }
        d.point=saved.original; d.resumeContinuous(); lease=nil
        return true
    }
    func request(_ target:CameraFocusTarget,completion:@escaping @MainActor @Sendable (Bool)->Void) {
        let id=next()
        queue.async { [self] in
            func apply()->Bool {
                guard current(id),target.isFresh(now:now()),authorized(),let d=device(),d.selectable else { return false }
                if let lease,lease.device.identity != d.identity { _=restore() }
                do { try d.lock() } catch { return false }
                defer { d.unlock() }
                return gate.withLock {
                    // A rotation, view exit, newer tap or delayed lock supersedes this request.
                    guard serial==id,target.isFresh(now:now()),authorized(),d.selectable,d.continuous else { return false }
                    let was=d.point, p=CGPoint(x:target.sensor.x,y:target.sensor.y)
                    let original=lease.flatMap { $0.device.identity == d.identity && $0.written == was ? $0.original : nil } ?? was
                    d.point=p; d.resumeContinuous()
                    lease=(d,original,d.point)
                    return true // Interest point sent, not a claim that anything is sharp.
                }
            }
            let sent=apply()
            DispatchQueue.main.async { [self] in if current(id) { completion(sent) } }
        }
    }
}
