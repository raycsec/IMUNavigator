// Exclusive camera handoff. A view/scene changing phase is not proof that the
// user got a system PiP window, or that the OS delivered any camera samples.
nonisolated struct TripCaptureHandoff {
    enum Phase: Equatable { case idle, requested, trying, releasing }
    private(set) var phase: Phase = .idle
    private(set) var generation: UInt64 = 0
    private(set) var confirmed = false

    mutating func willStart() {
        guard phase == .idle else {return}
        generation &+= 1; confirmed=false; phase = .requested
    }
    mutating func didStart() { if phase == .requested || phase == .trying {confirmed=true} }
    mutating func acquire(permitted:Bool, inBackground:Bool, arPaused:Bool) -> UInt64? {
        guard phase == .requested else {return nil}
        // startRunning may never bootstrap from an already-background app.
        guard permitted, !inBackground else {phase = .idle;confirmed=false;return nil}
        guard arPaused else {return nil}
        phase = .trying
        return generation
    }
    func accepts(_ ticket:UInt64) -> Bool { phase == .trying && ticket == generation }
    func acceptsMeasurement(_ ticket:UInt64) -> Bool { accepts(ticket) && confirmed }
    // Return one fence the native serial session must acknowledge before AR can
    // resume. Immediately stop accepting data, even if a late callback arrives.
    mutating func release() -> UInt64? {
        guard phase != .releasing else {return nil}
        confirmed=false
        guard phase == .trying else {phase = .idle;return nil}
        generation &+= 1;phase = .releasing
        return generation
    }
    mutating func released(_ fence:UInt64) -> Bool {
        guard generation==fence,phase == .releasing else {return false}
        phase = .idle;return true
    }
}

nonisolated struct TripCameraReceipt {
    enum Source:String { case none, arScene, avLocal }
    enum Stream:String { case rgb, depth, pose }
    private(set) var source:Source = .none
    private(set) var rgb:Double?, depth:Double?, pose:Double?
    private(set) var rgbCount:UInt64=0, depthCount:UInt64=0, poseCount:UInt64=0
    private(set) var validDepthSamples:Int?
    private(set) var localMedianMeters:Float?
    mutating func begin(_ source:Source) {
        self.source=source;rgb=nil;depth=nil;pose=nil;validDepthSamples=nil;localMedianMeters=nil
    }
    // No NSDate conversion, interpolation or synthetic timestamps. The caller
    // supplies 'now' on the *same* monotonic timebase as the relevant samples.
    static func fresh(_ time:Double?,now:Double,limit:Double) -> Bool {
        guard let time,time.isFinite,now.isFinite,time>0,now>=time else {return false}
        return now-time<=limit
    }
    @discardableResult mutating func acceptAR(time:Double,now:Double,hasRGB:Bool,hasDepth:Bool)->Bool {
        guard source == .arScene,hasRGB,Self.fresh(time,now:now,limit:0.25),time>(rgb ?? -.infinity) else {return false}
        rgb=time;rgbCount &+= 1
        // Don't combine a previous frame's depth/registered pose with a new
        // image that lacked them. 'Registered' refers to this exact frame.
        pose=nil
        if hasDepth {depth=time;depthCount &+= 1} else {depth=nil}
        return true
    }
    mutating func registeredARPose(time:Double) {
        guard source == .arScene,rgb == time,time>(pose ?? -.infinity) else {return}
        pose=time;poseCount &+= 1
    }
    @discardableResult mutating func acceptAV(color:Double,depth time:Double,valid:Int,range:Float?,now:Double)->Bool {
        guard source == .avLocal,valid>=0,Self.fresh(color,now:now,limit:0.35),
              Self.fresh(time,now:now,limit:0.35),abs(time-color)<=0.045,
              color>(rgb ?? -.infinity),time>(depth ?? -.infinity) else {return false}
        rgb=color;depth=time;rgbCount &+= 1;depthCount &+= 1;validDepthSamples=valid
        localMedianMeters=(valid>0 && range?.isFinite==true && (range ?? 0)>0) ? range : nil
        return true // A synchronized camera-local pair provides NO world pose.
    }
}
