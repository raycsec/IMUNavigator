import Foundation
@main enum TripCaptureHandoffCheck {
    static func main() {
        var h=TripCaptureHandoff(),r=TripCameraReceipt()
        precondition(h.acquire(permitted:true,inBackground:false,arPaused:true)==nil)
        h.willStart()
        precondition(h.acquire(permitted:true,inBackground:false,arPaused:false)==nil)
        precondition(h.acquire(permitted:true,inBackground:true,arPaused:true)==nil)
        precondition(h.phase == .idle)
        h.willStart()
        precondition(h.acquire(permitted:false,inBackground:false,arPaused:true)==nil)
        h.willStart()
        let first=h.acquire(permitted:true,inBackground:false,arPaused:true)!
        precondition(h.accepts(first) && !h.acceptsMeasurement(first))
        h.didStart();precondition(h.acceptsMeasurement(first))
        let stop=h.release()!;precondition(!h.acceptsMeasurement(first))
        h.willStart();precondition(h.phase == .releasing && h.release()==nil && !h.released(stop+1))
        precondition(h.released(stop));h.willStart()
        let next=h.acquire(permitted:true,inBackground:false,arPaused:true)!
        precondition(first != next && !h.accepts(first))
        // Cross-clock values/old photo timestamps must never be accepted.
        r.begin(.arScene)
        precondition(!r.acceptAR(time:100,now:1000,hasRGB:true,hasDepth:true))
        precondition(r.acceptAR(time:101,now:101.04,hasRGB:true,hasDepth:true))
        precondition(!r.acceptAR(time:101,now:101.10,hasRGB:true,hasDepth:true))
        r.registeredARPose(time:100.99);precondition(r.pose==nil)
        r.registeredARPose(time:101);precondition(r.pose==101)
        precondition(r.acceptAR(time:101.1,now:101.2,hasRGB:true,hasDepth:false))
        precondition(r.depth==nil && r.pose==nil)
        r.registeredARPose(time:101);precondition(r.pose==nil)
        r.begin(.avLocal);precondition(r.pose==nil && r.rgb==nil && r.depth==nil)
        precondition(!r.acceptAV(color:102,depth:101.90,valid:32,range:1,now:102.01))
        precondition(!r.acceptAV(color:102.01,depth:102,valid:32,range:1,now:102))
        precondition(r.acceptAV(color:102,depth:102.001,valid:32,range:1.12,now:102.02))
        precondition(!r.acceptAV(color:102,depth:102.001,valid:32,range:1.12,now:102.04))
        precondition(r.localMedianMeters==1.12 && r.validDepthSamples==32)
        r.registeredARPose(time:102);precondition(r.pose==nil)
        precondition(r.acceptAV(color:103,depth:103.01,valid:0,range:.nan,now:103.04))
        precondition(r.localMedianMeters==nil && !TripCameraReceipt.fresh(r.rgb,now:107,limit:1))
        r.begin(.none);precondition(r.rgb==nil && r.depth==nil && r.pose==nil)
        precondition(r.rgbCount==4 && r.depthCount==3 && r.poseCount==1)
        print("PASS RGB-D handoff: requires actual PiP callback, foreground handoff, exclusive camera release, invalid callback fencing, same-frame pose, synchronized nonduplicate monotonic pair, no stale or synthesized pose.")
    }
}
