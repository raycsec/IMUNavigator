import Foundation

@main struct CameraFocusRequestCheck {
    // Synthetic lens boundary. Never starts a camera or opens the user's data.
    nonisolated final class Lens:CameraFocusLens,@unchecked Sendable {
        var authorized=true,available=true,selectable=true,continuous=true,fail=false
        var stamp=9.0,events=[String]()
        var point=CGPoint(x:0.38,y:0.59) { didSet { events.append("point") } }
        var identity:ObjectIdentifier { ObjectIdentifier(self) }
        var onLock:(()->Void)?
        func lock() throws { events.append("lock");onLock?();if fail { throw CocoaError(.fileLocking) } }
        func unlock() { events.append("unlock") }
        func resumeContinuous() { events.append("mode") }
    }
    static func main() async {
        var ui=FocusSelectionState()
        let p=CGPoint(x:74,y:109),q=CGPoint(x:22,y:33)
        precondition(ui.begin(p) == nil && ui.marker == nil)
        ui.arm()
        let old=ui.begin(p)!,new=ui.begin(q)!
        precondition(!ui.finish(old,accepted:true) && ui.marker == nil)
        precondition(ui.finish(new,accepted:false) && ui.phase == .unavailable && ui.marker == nil)
        let uiRetry=ui.begin(q)!
        precondition(ui.finish(uiRetry,accepted:true) && ui.marker==q)
        let reset=ui.clear()
        precondition(!ui.finish(uiRetry,accepted:true) && ui.phase == .idle && ui.marker == nil)
        ui.arm(); ui.restoreFailed(reset)
        precondition(ui.phase == .armed)
        let secondReset=ui.clear(); ui.restoreFailed(secondReset)
        precondition(ui.phase == .restoreFailed && !ui.armed && ui.marker == nil)
        print("PASS camera focus presentation: opt-in tap, absent lens, marker only on accepted request, stale callback ignored")
        let d=Lens(),worker=CameraPointFocus(authorized:{d.authorized},device:{d.available ? d : nil},now:{d.stamp})
        let transform=CameraFraming(a:0,b:1,c:-1.5,d:0,tx:1.25,ty:0)!, original=d.point
        func target(_ x:Double)->CameraFocusTarget { CameraFocusTarget(tap:.init(x,80),viewport:.init(200,400),framing:transform,stamp:9,now:9.01)! }
        func submit(_ p:CameraFocusTarget) async ->Bool { await withCheckedContinuation { c in worker.request(p) { c.resume(returning:$0) } } }
        func clear() async ->Bool { await withCheckedContinuation { c in worker.reset { c.resume(returning:$0) } } }
        let a=target(160),b=target(100)
        for reason in 0..<6 {
            d.available=reason != 0;d.authorized=reason != 1;d.selectable=reason != 2;d.continuous=reason != 3;d.fail=reason == 4
            d.onLock = reason==5 ? { d.stamp=9.7 } : nil
            let applied=await submit(a);precondition(!applied && d.point==original && !d.events.contains("point"))
        }
        d.events=[];d.onLock=nil;d.stamp=9;d.fail=false
        let first=await submit(a);precondition(first && d.events==["lock","point","mode","unlock"])
        precondition(abs(d.point.x-0.2)<1e-8 && abs(d.point.y-0.3)<1e-8)
        let second=await submit(b);precondition(second && abs(d.point.y-0.5)<1e-8)
        let restored=await clear();precondition(restored && d.point==original)
        let third=await submit(b);precondition(third)
        d.point=CGPoint(x:0.9,y:0.9) // ARKit or another device policy superseded us.
        let owned=await clear();precondition(!owned && d.point==CGPoint(x:0.9,y:0.9))
        let fourth=await submit(a);precondition(fourth)
        d.fail=true;let cannotRestore=await clear();precondition(!cannotRestore)
        d.fail=false;let retry=await clear();precondition(retry && d.point==CGPoint(x:0.9,y:0.9))
        // Reset while the hardware lock is pending. The old interest point and its
        // completion must both be suppressed, even if the frame is still fresh.
        d.events=[]
        await withCheckedContinuation { (done:CheckedContinuation<Void,Never>) in
            d.onLock={ worker.reset { _ in done.resume() } }
            worker.request(a) { _ in fatalError("stale focus callback after surface invalidation") }
        }
        precondition(d.events==["lock","unlock"] && d.point==CGPoint(x:0.9,y:0.9))
        print("PASS focus request entry: hardware/permission/AF/lock/time failures, interest before continuous focus, repeated taps, ownership-aware reset, superseded work")
    }
}
