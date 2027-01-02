import Foundation

/// A per-trip, camera-free walking/passenger aid. Corrections describe horizontal
/// phone acceleration and the *step direction*, not a full IMU or compass calibration.
/// An unsigned speed, an unlabeled model prediction, or a quiet cabin cannot teach it.
struct PhoneMovingCalibration {
    typealias XY = SIMD2<Double>
    enum Phase: String { case off, waiting, collecting, aided, interrupted }
    enum Reason: String { case reference, mount, motion, quality, direction, inconsistent, gap }
    struct Status: Equatable {
        var reason: Reason
        var phase: Phase
        var evidenceSeconds: Int
        var intervals: Int
    }
    private struct Frame {
        var time = 0.0
        var impulse = XY.zero
        var pointing = XY.zero
        var headingTime = 0.0
    }
    private struct Fix {
        let time: Double
        let velocity: XY
        let first: Frame
    }
    // ~6 s of 20 Hz trapezoidal integral checkpoints. High-rate motion never
    // shifts an array. The bounded lookup is performed only on a distinct fix.
    private var ring = Array(repeating: Frame(), count: 144)
    private var next = 0, count = 0
    private var live = Frame()
    private var lastAcceleration = XY.zero, lastPointing = XY.zero
    private var lastHeadingValid = false
    private var courseBasis: XY?
    private var previous: Fix?
    private var lastFix = -Double.infinity
    private var lastAccepted = -Double.infinity
    private var riding: Bool?
    private var fit = XY.zero, courseMean = XY.zero
    private var meanSquareError=0.0
    private var reason: Reason = .reference
    private var seconds = 0.0, courseSeconds = 0.0
    private var windows = 0
    private var interrupted = false

    private static func norm(_ v: XY) -> Double { hypot(v.x,v.y) }

    mutating func reset() {
        next = 0; count = 0; live = Frame(); previous = nil
        lastAcceleration = .zero; lastPointing = .zero; lastHeadingValid = false
        lastFix = -.infinity; lastAccepted = -.infinity; riding = nil
        fit = .zero; courseMean = .zero; seconds = 0; courseSeconds = 0
        windows = 0; interrupted = true; meanSquareError=0; courseBasis=nil; reason = .gap
    }
    private mutating func reject(_ why:Reason,stamp:Double) {
        reset(); reason=why; lastFix=stamp
    }
    private mutating func append(_ f:Frame) {
        ring[next] = f; next = (next+1)%ring.count; count = min(count+1,ring.count)
    }
    private func at(_ t:Double) -> Frame? {
        var later = live
        for i in 0..<count {
            let older = ring[(next+ring.count-1-i)%ring.count]
            if t >= older.time {
                if t == older.time { return older }
                guard t <= later.time, later.time > older.time, later.time-older.time <= 0.22 else { return nil }
                let k = (t-older.time)/(later.time-older.time)
                return Frame(time:t,impulse:older.impulse+(later.impulse-older.impulse)*k,
                             pointing:older.pointing+(later.pointing-older.pointing)*k,
                             headingTime:older.headingTime+(later.headingTime-older.headingTime)*k)
            }
            later = older
        }
        return nil
    }
    /// Time is Core Motion uptime. Acceleration and the eventual reference
    /// velocity must both be expressed in the same horizontal session frame.
    mutating func motion(time:Double,acceleration:XY,heading:Double?,gyro:Double,
                         vehicle:Bool,mounted:Bool,walking:Bool,discontinuity:Bool) {
        guard time.isFinite, acceleration.x.isFinite, acceleration.y.isFinite, gyro.isFinite else { reset(); return }
        if (discontinuity && count>0) || (count>0 && (time<=live.time || time-live.time>0.2)) ||
            (riding != nil && riding != vehicle) { reset() }
        riding = vehicle
        // A hand moving around inside a vehicle supplies no reliable mounting
        // constraint. Walking may oscillate: integrate across several seconds.
        guard vehicle ? (mounted && gyro<0.35) : (walking && gyro<2.4),
              Self.norm(acceleration)<(vehicle ? 4.0 : 12.0) else {
            if count>0 { reset() }; reason = vehicle && !mounted ? .mount : .motion; return
        }
        if lastAccepted.isFinite && time-lastAccepted>10 { reset(); riding=vehicle; reason = .reference }
        if reason == .motion || reason == .mount { reason = .reference }
        let valid = heading?.isFinite == true
        let h = (heading ?? 0) * .pi/180
        let dir = valid ? XY(sin(h),cos(h)) : .zero
        if count>0 {
            let dt = time-live.time
            live.impulse += (lastAcceleration+acceleration)*(0.5*dt)
            if valid && lastHeadingValid {
                live.pointing += (lastPointing+dir)*(0.5*dt); live.headingTime += dt
            }
        }
        live.time=time; lastAcceleration=acceleration; lastPointing=dir; lastHeadingValid=valid
        if count==0 || time-ring[(next+ring.count-1)%ring.count].time >= 0.049 { append(live) }
    }
    /// Call only for a reference already accepted by the production GNSS
    /// quality gate. Its original measured uptime, not callback time, is used.
    mutating func reference(stamp:Double,now:Double,velocity:XY?,sigma:Double) {
        guard now.isFinite, stamp.isFinite, stamp>lastFix, stamp<=now, now-stamp<=1.5 else { return }
        lastFix=stamp
        // A supported ground-speed sample can still be unsuitable as a
        // calibration teacher. Retire the old fit rather than calling it active.
        guard count>0 else { return }
        guard let v=velocity, v.x.isFinite, v.y.isFinite else {
            reject(.direction,stamp:stamp); return
        }
        guard sigma.isFinite, (0...0.65).contains(sigma), Self.norm(v)>=0.65,
              Self.norm(v)<(riding==true ? 65 : 5.5) else { reject(.quality,stamp:stamp); return }
        guard let f=at(stamp) else { previous=nil; reason = .reference; return }
        let fix=Fix(time:stamp,velocity:v,first:f)
        guard let old=previous else { previous=fix; return }
        let dt=stamp-old.time
        // Only compare approximately straight, steady travel. Discard the
        // entire window on a change; a loop or turn may share its endpoints.
        let dv=v-old.velocity
        guard dt<=5.5, Self.norm(dv)<=max(0.40,0.07*Self.norm(v)) else { reject(.inconsistent,stamp:stamp); return }
        guard dt>=3 else { return }
        previous=fix
        // If the magnetic frame is disturbed, different horizontal frames
        // cannot be subtracted. Only an essentially constant velocity supplies
        // the frame-independent fact that mean horizontal acceleration is zero.
        let hasDirection = f.headingTime-old.first.headingTime >= 0.95*dt
        guard hasDirection || Self.norm(dv)<0.08 else { reject(.direction,stamp:stamp); return }
        let residual=(f.impulse-old.first.impulse-(hasDirection ? dv : .zero))/dt
        guard Self.norm(residual)<=0.32, windows==0 || Self.norm(residual-fit)<=0.22 else {
            reject(.inconsistent,stamp:stamp); return
        }
        let gain = dt/(min(seconds,24)+dt)
        let innovation=residual-fit
        meanSquareError = (1-gain)*(meanSquareError+gain*(innovation*innovation).sum())
        fit += innovation*gain
        fit *= min(1,0.15/max(1e-9,Self.norm(fit)))
        seconds=min(90,seconds+dt); windows=min(1000,windows+1)
        lastAccepted=stamp; interrupted=false; reason = .reference
        let facing=f.pointing-old.first.pointing,magneticTime=f.headingTime-old.first.headingTime
        if riding==false && magneticTime>0.95*dt && Self.norm(facing)>0.95*dt {
            let d=facing/Self.norm(facing), course=v/Self.norm(v)
            let pair=XY((d*course).sum(),d.x*course.y-d.y*course.x)
            courseBasis=d
            if courseSeconds>0 && (courseMean*pair).sum()<0.92 { courseMean = .zero; courseSeconds=0 }
            courseMean += (pair-courseMean)*(dt/(min(courseSeconds,24)+dt))
            courseSeconds=min(90,courseSeconds+dt)
        } else { courseSeconds=0; courseMean = .zero; courseBasis=nil }
    }
    private func trusted(_ t:Double) -> Bool {
        windows>=3 && seconds>=9 && meanSquareError<=0.08*0.08 && t>=lastAccepted && t-lastAccepted<=6
    }
    func bias(at t:Double) -> XY { trusted(t) ? fit : .zero }
    func stepYaw(at t:Double) -> Double {
        guard trusted(t),riding==false,lastHeadingValid,courseSeconds>=9,
              Self.norm(courseMean)>0.95,let courseBasis,(courseBasis*lastPointing).sum()>0.92 else { return 0 }
        return atan2(courseMean.y,courseMean.x)
    }
    func compensated(_ a:SIMD3<Double>,at t:Double,enabled:Bool) -> SIMD3<Double> {
        guard enabled else { return a }
        let b=bias(at:t)
        return a-SIMD3(b.x,b.y,0)
    }
    func stepDirection(_ direction:SIMD3<Double>,at t:Double) -> SIMD3<Double> {
        let a=stepYaw(at:t)
        return SIMD3(direction.x*cos(a)-direction.y*sin(a),direction.x*sin(a)+direction.y*cos(a),direction.z)
    }
    func status(at t:Double,enabled:Bool) -> Status {
        let phase: Phase = !enabled ? .off : trusted(t) ? .aided :
            (lastAccepted.isFinite && t-lastAccepted>6 || interrupted) ? .interrupted :
            windows>0 ? .collecting : .waiting
        return Status(reason:reason,phase:phase,evidenceSeconds:Int(seconds.rounded(.down)),intervals:windows)
    }
}
