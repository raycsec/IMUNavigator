import Foundation
#if canImport(simd)
import simd

nonisolated enum MotionAxes {
    static let g = 9.80665

    static func enu(_ vector: Vector, attitude: simd_quatd) -> Vector {
        let v = attitude.act(vector)
        return Vector(-v.y,v.x,v.z)
    }

    static func force(user: Vector, gravity: Vector, attitude: simd_quatd) -> (Vector,Vector,Vector) {
        let body = -(user+gravity)*g
        let world = enu(body,attitude:attitude)
        return (body,world,world-Vector(0,0,g))
    }
}

#endif

struct GroundClock {
    private var offset: Double?
    /// If the wall epoch changes, wall-stamp deduplication and any prior
    /// GNSS calibration must be reset. Independent AR/IMU time is unaffected.
    mutating func refresh(wall: Double, uptime: Double) -> Bool {
        let next = wall-uptime
        guard let offset else { self.offset=next; return false }
        guard abs(next-offset)>0.25 else { return false }
        self.offset=next
        return true
    }
    static func measured(stamp: Double, wall: Double, uptime: Double, notBefore: Double) -> Double? {
        let age=wall-stamp, t=uptime-age
        return (0.0..<2.0).contains(age) && t.isFinite && t>=notBefore ? t : nil
    }
}

struct GroundObservation {
    let time: Double
    let speed: Double
    let velocity: Vector?
    let sigma: Double // horizontal vector uncertainty, including course error
    var scalarSigma: Double? = nil
    var measuredUptime: Double? = nil
    var speedSigma: Double { scalarSigma ?? sigma }

    static func accept(time: Double, speed: Double, sigma: Double, course: Double, accuracy: Double,
                       previous: GroundObservation?, measuredUptime: Double? = nil) -> GroundObservation? {
        guard time.isFinite, speed>=0, speed<130, sigma>=0, sigma<1.5,
              (speed<=0.25 && sigma<=0.65) || speed>max(0.25,sigma) else { return nil }
        if let previous {
            let dt = time-previous.time
            guard dt>0 else { return nil }
            if dt < 3, abs(speed-previous.speed)>10*dt+3*max(0.3,sigma+previous.speedSigma) { return nil }
        }
        var vector: Vector?
        if speed<=0.25 && sigma<=0.65 {
            vector = .zero
        } else if course>=0, course<360, accuracy>=0, accuracy<35 {
            let angle = course * .pi/180
            vector = Vector(sin(angle),cos(angle),0)*speed
        }
        let angular = (vector != nil && speed>0.25) ? speed*sin(max(0,accuracy) * .pi/180) : 0
        return GroundObservation(time:time,speed:speed,velocity:vector,sigma:hypot(sigma,angular),
                                 scalarSigma:sigma,measuredUptime:measuredUptime)
    }

    func current(at stamp: Double) -> Bool { stamp>=time && stamp-time<2 }
}

struct VisualHistory {
    private var frames = [(Double,Vector)]()

    mutating func reset() { frames.removeAll(keepingCapacity:true) }

    mutating func record(time: Double, point: Vector) {
        if let last = frames.last {
            guard time>last.0 else { return }
            if time-last.0>0.12 { reset() }
        }
        frames.append((time,point))
        if frames.count>240 { frames.removeFirst(40) }
    }

    func velocity(ending time: Double) -> Vector? {
        guard let end = frames.last(where:{ $0.0<=time }),time-end.0<0.10,
              let start = frames.min(by:{ abs($0.0-(end.0-1))<abs($1.0-(end.0-1)) }) else { return nil }
        let dt = end.0-start.0
        guard abs(dt-1)<0.06 else { return nil }
        return (end.1-start.1)/dt
    }
}

struct PredictionStamp {
    let generation: UUID
    let time: Double

    func valid(generation current: UUID, sensor: Double, uptime: Double, ttl: Double) -> Bool {
        generation==current && sensor>=time && sensor-time<=ttl && uptime-time<=ttl && uptime>=time-0.025
    }
}

struct VelocityCandidate {
    let velocity: Vector
    let time: Double
    let quality: Double
    let rmse: Double
}

struct SpeedCalibration {
    private typealias XY = SIMD2<Double>
    private var pairs = [(Double,XY,XY)]()
    private var scale: XY?
    private var fitEnd = -Double.infinity
    private var lastSample = -Double.infinity
    private var validated = -Double.infinity
    private var errors = [Double]()
    private var failures = 0
    private var typical = 0.0

    var fitted: Bool { scale != nil }
    var rmse: Double? { errors.count>=4 ? sqrt(errors.reduce(0,+)/Double(errors.count)) : nil }
    var ready: Bool { failures==0 && (rmse ?? .infinity)<0.4 }

    func valid(at time: Double, vehicle: Bool = false) -> Bool {
        ready && time>=validated && time-validated<(vehicle ? 8 : 45)
    }

    private func apply(_ s: XY, _ v: XY) -> XY {
        XY(s.x*v.x-s.y*v.y,s.x*v.y+s.y*v.x)
    }

    private mutating func fit() {
        guard pairs.count>=5, let first = pairs.first, lastSample-first.0>=2 else { return }
        var s = XY(1,0)
        for _ in 0..<3 {
            var sum = XY(0.05,0), total = 0.05
            for (_,x,y) in pairs {
                let w = 0.4/max(0.4,length(y-apply(s,x)))
                sum += XY(dot(x,y),x.x*y.y-x.y*y.x)*w
                total += length_squared(x)*w
            }
            s = sum/total
        }
        guard length(s)>=0.55, length(s)<=1.75, abs(atan2(s.y,s.x))<=0.85 else { return }
        let inliers = pairs.filter { length($0.2-apply(s,$0.1))<0.45 }
        guard inliers.count>=4, inliers.count*4>=3*pairs.count else { return }
        scale = s
        typical = inliers.reduce(0.0) { $0+length($1.2) }/Double(inliers.count)
        fitEnd = lastSample
        pairs.removeAll(keepingCapacity:true)
    }

    mutating func observe(_ input: SIMD2<Double>, teacher: SIMD2<Double>, time: Double) {
        let speed = length(teacher)
        guard time.isFinite, time-lastSample>=0.45, speed>0.4, speed<3.5 else { return }
        if time-lastSample>45 { self = Self() }
        let norm = length(input)
        if let scale {
            // Only future, non-overlapping reference windows validate the frozen fit.
            guard time-max(lastSample,fitEnd)>=0.99 else { return }
            lastSample = time
            let error = length(apply(scale,input)-teacher)
            guard norm>0.2, norm<4, error<0.8 else {
                failures += 1
                if failures>=3 { self = Self() }
                return
            }
            errors.append(error*error)
            if errors.count>12 { errors.removeFirst() }
            failures = 0
            if let rmse, rmse>=0.4 { self = Self(); return }
            validated = time
        } else {
            guard norm>0.2, norm<4, dot(input,teacher)>0.5*norm*speed,
                  speed>0.45*norm, speed<2*norm else { return }
            lastSample = time
            pairs.append((time,input,teacher))
            if pairs.count>9 { pairs.removeFirst() }
            fit()
        }
    }

    func estimate(_ input: SIMD2<Double>, time: Double, vehicle: Bool = false) -> VelocityCandidate? {
        guard valid(at:time,vehicle:vehicle), let scale, let rmse, length(input)<4 else { return nil }
        let v = apply(scale,input)
        let speed = length(v)
        guard speed>0.2, speed<min(3.5,typical*1.8+0.3) else { return nil }
        let age = (time-validated)/(vehicle ? 8 : 45)
        let support = min(1,0.6+0.05*Double(errors.count))
        let quality = support*(1-age)/(1+pow(rmse/0.32,2))
        return VelocityCandidate(velocity:Vector(v.x,v.y,0),time:time,quality:quality,rmse:rmse)
    }
}

struct VelocityConsensus {
    let velocity: Vector
    let confidence: Double
    let choice: String

    static func decide(time: Double, recurrent: VelocityCandidate?, short: VelocityCandidate?,
                       reference: Vector?, vehicle: Bool) -> Self? {
        func score(_ c: VelocityCandidate, ttl: Double) -> Double {
            let age = time-c.time
            let speed = length(c.velocity)
            guard age>=0, age<ttl, speed>0.2, speed<3.5, c.rmse<0.4 else { return 0 }
            var quality = c.quality*(1-0.6*age/ttl)
            if let reference {
                let d = length(c.velocity-reference)
                let limit = min(0.82,0.38+2*c.rmse+0.12*speed)
                guard length(reference)>0.25, dot(reference,c.velocity)>0.65*speed*length(reference),
                      d<limit else { return 0 }
                quality *= 1-0.55*pow(d/limit,2)
            }
            return quality>=0.15 ? min(1,quality) : 0
        }
        let a = recurrent.map { score($0,ttl:1.25) } ?? 0
        let b = vehicle ? 0 : short.map { score($0,ttl:0.55) } ?? 0
        if let recurrent, let short, a>0, b>0 {
            let difference = length(recurrent.velocity-short.velocity)
            guard difference<0.8, dot(recurrent.velocity,short.velocity)>0 else { return nil }
            let wa = a/(0.04+recurrent.rmse*recurrent.rmse)
            let wb = b/(0.04+short.rmse*short.rmse)
            let v = (recurrent.velocity*wa+short.velocity*wb)/(wa+wb)
            let quality = (a*wa+b*wb)/(wa+wb)*(1-0.5*difference)
            return Self(velocity:v,confidence:quality,choice:"融合")
        }
        if let recurrent, a>0 {
            return Self(velocity:recurrent.velocity,confidence:vehicle ? 0.5*a : a,choice:"TartanIMU")
        }
        if let short, b>0 { return Self(velocity:short.velocity,confidence:b,choice:"RoNIN") }
        return nil
    }
}

struct StepLedger {
    private(set) var end = Date.distantPast
    private var previous = 0.0
    private var boundary = Date.distantPast
    private var enabled = false

    mutating func begin(at start: Date) {
        self = StepLedger()
        end = start
        boundary = start
        enabled = true
    }

    mutating func setEnabled(_ value: Bool, at time: Date) {
        if enabled != value {
            boundary = max(time,boundary)
            enabled = value
        }
    }

    mutating func consume(total: Double, until time: Date) -> Double {
        guard time>end,total.isFinite,total>=0 else { return 0 }
        let elapsed = time.timeIntervalSince(end)
        let delta = total-previous
        defer { previous = total; end = time }
        guard enabled,delta>0,delta<=5*elapsed+1.5 else { return 0 }
        let unseen = max(0,time.timeIntervalSince(max(end,boundary)))
        return min(1,unseen/elapsed)*delta
    }
}

struct SessionClock {
    private var offset: Double
    private var pendingShift: Double = 0

    init(uptime: Double, wall: Date) { offset = wall.timeIntervalSince1970-uptime }

    mutating func refresh(uptime: Double, wall: Date) {
        let current = wall.timeIntervalSince1970-uptime
        if abs(current-offset)>0.2 {
            pendingShift = max(0,current-offset)
            offset = current
        }
    }

    mutating func observe(_ stamp: Double) -> (Date,Double) {
        defer { pendingShift = 0 }
        return (Date(timeIntervalSince1970:stamp+offset),pendingShift)
    }
}
