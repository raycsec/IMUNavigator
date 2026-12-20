import Foundation
import simd

private nonisolated struct RotationTiming {
    private struct Pair {
        let time: Double
        let camera: simd_quatd
        let gyro: simd_quatd
        let rate: Vector
    }

    private var previous: Pair?
    private var samples = [(slope:Vector,error:Vector)]()
    private(set) var offset = 0.0
    private(set) var confidence = 0.0

    mutating func observe(time: Double, camera: simd_quatd, gyro: simd_quatd, rate: Vector) {
        let last = previous
        previous = Pair(time:time,camera:camera,gyro:gyro,rate:rate)
        guard let last else { return }
        let dt = time-last.time
        guard dt>=0.035, dt<=0.105 else {
            confidence = 0
            samples.removeAll(keepingCapacity:true)
            return
        }
        // Right-trivialized derivative of the relative rotation under a common time shift.
        let delta = last.gyro.inverse * gyro
        let residual = delta.inverse * (last.camera.inverse * camera)
        let slope = (rate-delta.inverse.act(last.rate))/dt
        let error = residual.imag * ((residual.real<0 ? -2.0 : 2.0)/dt)
        guard length(slope)<55, length(error)<1.5 else { confidence = 0; return }
        samples.append((slope,error))
        guard samples.count>=20 else { return }
        solve()
        previous = nil
        samples.removeAll(keepingCapacity:true)
    }

    private mutating func solve() {
        confidence = 0
        var shift = 0.0, bias = Vector.zero, excitation = 0.0
        for _ in 0..<3 {
            var x = Vector.zero, y = Vector.zero
            var xx = 0.0, xy = 0.0, total = 0.0
            for (slope,error) in samples {
                let residual = error-bias-slope*shift
                let weight = 1/(1+length_squared(residual)/0.01)
                x += slope*weight
                y += error*weight
                xx += dot(slope,slope)*weight
                xy += dot(slope,error)*weight
                total += weight
            }
            guard total>3 else { return }
            let spread = xx-dot(x,x)/total
            excitation = sqrt(max(0,spread/total))
            guard excitation>1.8 else { return }
            shift = (xy-dot(x,y)/total)/spread
            bias = (y-x*shift)/total
        }
        guard abs(offset+shift)<=0.024, length(bias)<0.08 else { return }
        var inliers = 0.0, cost = 0.0
        for (slope,error) in samples {
            let residual = length_squared(error-bias-slope*shift)
            if residual<0.01 {
                inliers += 1
                cost += residual
            }
        }
        guard inliers>=16 else { return }
        let uncertainty = sqrt(cost)/inliers/excitation
        guard uncertainty<0.003 else { return }
        confidence = (inliers/Double(samples.count))*min(1,excitation/5)*(1-uncertainty/0.003)
        guard confidence>0.25 else { confidence = 0; return }
        offset += min(0.006,max(-0.006,0.7*shift))
    }
}

nonisolated struct FrameContinuity {
    private struct Pose {
        let time: Double
        let attitude: simd_quatd
        let rate: Vector
        let integrated: simd_quatd
        var session: simd_quatd
    }

    private static let up = Vector(0,0,1)
    private var poses = [Pose]()
    private var start = -Double.infinity
    private var lastFrame = -Double.infinity
    private var missedPair = false
    private var timing = RotationTiming()
    private var pending: (time: Double, camera: simd_quatd)?
    private var shortDrift = 0.0
    private var pinned = false
    private var retainedWorld = false
    private var priorYaw: Double?
    private var beforeGap: simd_quatd?
    private var possibleShift: (yaw: Double, time: Double)?
    private var axes: Int?
    private var candidateAxes: Int?
    private var votes = 0
    private var first = 0.0
    private var count = 0
    private var sum = SIMD2<Double>.zero
    private(set) var ready = false
    private(set) var didRestoreHeading = false
    private(set) var angle = 0.0
    private(set) var cameraYaw = 0.0
    private(set) var yawResidual: Double?
    var timeOffset: Double { timing.offset }
    var timeConfidence: Double { timing.confidence }

    static func rotate(_ p: Vector, by yaw: Double) -> Vector {
        let c = cos(yaw), s = sin(yaw)
        return Vector(c*p.x-s*p.y,s*p.x+c*p.y,p.z)
    }

    private static func wrap(_ yaw: Double) -> Double { atan2(sin(yaw),cos(yaw)) }

    func cameraToSession(_ p: Vector) -> Vector { Self.rotate(p,by:cameraYaw) }

    func heading(_ degrees: Double) -> Double {
        let corrected = degrees-angle*180 / .pi
        return (corrected.truncatingRemainder(dividingBy:360)+360).truncatingRemainder(dividingBy:360)
    }

    mutating func begin(at time: Double, reset: Bool) {
        if ready { priorYaw = cameraYaw }
        retainedWorld = !reset && (ready || retainedWorld)
        start = time
        lastFrame = -.infinity
        resetTiming()
        missedPair = false
        didRestoreHeading = false
        ready = false
        count = 0
        votes = 0
        if reset { pinned = false; cameraYaw = 0 }
    }

    private mutating func resetTiming() {
        pending = nil
        timing = RotationTiming()
        yawResidual = nil
    }

    mutating func pinMatchedMap(savedYaw: Double) -> Double {
        guard ready,savedYaw.isFinite else { return 0 }
        let delta = Self.wrap(savedYaw-cameraYaw)
        adjustMotion(delta)
        cameraYaw = Self.wrap(savedYaw)
        priorYaw = cameraYaw
        pinned = true
        shortDrift = 0
        didRestoreHeading = false
        return delta
    }

    mutating func gap() {
        if ready { priorYaw = cameraYaw }
        retainedWorld = ready || retainedWorld
        if let last = poses.last { beforeGap = last.session }
        possibleShift = nil
        shortDrift = 0
        missedPair = false
        votes = 0
        resetTiming()
        poses.removeAll(keepingCapacity:true)
        ready = false
        count = 0
    }

    private static func increment(_ rate: Vector, _ dt: Double) -> simd_quatd {
        let speed = length(rate)
        guard speed>1e-9 else { return simd_quatd(ix:0,iy:0,iz:0,r:1) }
        return simd_quatd(angle:dt*speed,axis:rate/speed)
    }

    mutating func push(time: Double, attitude: simd_quatd, gyro: Vector) {
        guard time.isFinite, length_squared(gyro)<625, abs(length_squared(attitude.vector)-1)<0.02 else { return }
        let raw = attitude.normalized
        var integrated = simd_quatd(ix:0,iy:0,iz:0,r:1)
        if let previous = poses.last {
            let dt = time-previous.time
            guard dt>0 else { return }
            if dt>0.1 { gap() }
            else {
                // Compare the observed attitude to the rotation actually measured by the gyro.
                let increment = Self.increment((previous.rate+gyro)*0.5,dt)
                integrated = (previous.integrated * increment).normalized
                if dt>0.035 || length_squared(gyro)>7.84 || (pending != nil && time-lastFrame>0.35) {
                    resetTiming()
                }
                let predicted = previous.attitude * increment
                let difference = predicted * raw.inverse
                if hypot(difference.imag.x,difference.imag.y)<0.05 {
                    let correction = Self.wrap(2*atan2(difference.imag.z,difference.real))
                    if abs(correction)>0.10 {
                        angle = Self.wrap(angle+correction)
                        shortDrift = 0
                    } else {
                        // A persistent gyro bias must not rotate the session indefinitely.
                        let prior = shortDrift
                        let updated = prior*exp(-dt/1.5)+correction
                        shortDrift = max(-0.08,min(0.08,updated))
                        angle = Self.wrap(angle+shortDrift-prior)
                    }
                }
            }
        }
        let aligned = simd_quatd(angle:angle + .pi/2,axis:Self.up) * raw
        if let previous = beforeGap {
            let shift = aligned * previous.inverse
            let phase = Self.wrap(2*atan2(shift.imag.z,shift.real))
            if hypot(shift.imag.x,shift.imag.y)<0.06 && abs(phase)>2.1 { possibleShift = (phase,time) }
            beforeGap = nil
        }
        poses.append(Pose(time:time,attitude:raw,rate:gyro,integrated:integrated,session:aligned))
        if poses.count>80 { poses.removeFirst(16) }
    }

    private func matched(_ time: Double) -> (basis: simd_double3x3, rate: Double)? {
        guard let i = poses.lastIndex(where:{ $0.time<=time }) else { return nil }
        let before = poses[i]
        let dt = time-before.time
        guard dt<=0.035 else { return nil }
        if i+1<poses.count {
            let after = poses[i+1], span = after.time-before.time
            guard span<0.055 else { return nil }
            let basis = simd_double3x3(simd_slerp(before.session,after.session,dt/span))
            return (basis,max(length(before.rate),length(after.rate)))
        }
        return (simd_double3x3(before.session * Self.increment(before.rate,dt)),length(before.rate))
    }

    private mutating func calibrate(time: Double, camera: simd_quatd) {
        guard let prior = pending else { pending = (time,camera); return }
        guard time-prior.time>=0.045 else { return }
        pending = (time,camera)
        // Wait for both endpoints instead of training on extrapolated gyro samples.
        let t = prior.time+timing.offset
        guard let i = poses.lastIndex(where:{ $0.time<=t }), i+1<poses.count else { return }
        let a = poses[i], b = poses[i+1]
        let f = (t-a.time)/(b.time-a.time)
        let q = simd_slerp(a.integrated,b.integrated,f)
        timing.observe(time:prior.time,camera:prior.camera,gyro:q,rate:a.rate+(b.rate-a.rate)*f)
    }

    // A tilted sample disambiguates the image-plane axes without assuming a UI orientation.
    private mutating func alignment(device: simd_double3x3, x: Vector, y: Vector, z: Vector)
        -> (yaw: Double, camera: simd_quatd)? {
        guard abs(length_squared(x)-1)<0.01, abs(length_squared(y)-1)<0.01,
              abs(length_squared(z)-1)<0.01, dot(cross(x,y),z)>0.995,
              abs(dot(x,y))<0.005, abs(dot(y,z))<0.005, abs(dot(z,x))<0.005 else { return nil }
        let candidates = [(x,y),(y,-x),(-x,-y),(-y,x)]
        let (a,b,c) = device.columns
        let vertical = Vector(a.z,b.z,c.z)
        if axes == nil {
            guard hypot(c.x,c.y)>0.25 else { return nil }
            var winner: Int?
            var best = 0.995
            for (i,pair) in candidates.enumerated() {
                let score = dot(vertical,Vector(pair.0.z,pair.1.z,z.z))
                if score>best { winner = i; best = score }
            }
            guard let winner else { votes = 0; return nil }
            votes = candidateAxes == winner ? votes+1 : 1
            candidateAxes = winner
            guard votes>=3 else { return nil }
            axes = winner
        }
        guard let axes else { return nil }
        let (u,v) = candidates[axes]
        guard dot(vertical,Vector(u.z,v.z,z.z))>0.995 else { return nil }
        let cosine = u.x*a.x+u.y*a.y+v.x*b.x+v.y*b.y+z.x*c.x+z.y*c.y
        let sine = u.x*a.y-u.y*a.x+v.x*b.y-v.y*b.x+z.x*c.y-z.y*c.x
        let camera = simd_quatd(simd_double3x3(columns:(u,v,z))).normalized
        return (atan2(sine,cosine),camera)
    }

    private mutating func adjustMotion(_ radians: Double) {
        guard abs(radians)>1e-7 else { return }
        angle = Self.wrap(angle+radians)
        let rotation = simd_quatd(angle:radians,axis:Self.up)
        for i in poses.indices { poses[i].session = rotation * poses[i].session }
    }

    @discardableResult
    mutating func fit(time: Double, x: Vector, y: Vector, z: Vector) -> Bool {
        didRestoreHeading = false
        yawResidual = nil
        guard time.isFinite, time>=start, time>lastFrame else { return false }
        let dt = time-lastFrame
        lastFrame = time
        if dt>0.12 { resetTiming() }
        guard let device = matched(time+timeOffset) else {
            if ready && !missedPair && dt<=0.075 {
                missedPair = true
                return false
            }
            count = 0
            ready = false
            resetTiming()
            return false
        }
        guard device.rate<2.8, let measurement = alignment(device:device.basis,x:x,y:y,z:z) else {
            count = 0
            ready = false
            resetTiming()
            return false
        }
        let yaw = measurement.yaw
        let difference = Self.wrap(cameraYaw-yaw)
        if ready || pinned || retainedWorld { yawResidual = difference }
        if ready && dt<=0.075 && abs(difference)>=0.18 && !missedPair {
            missedPair = true
            return false
        }
        missedPair = false
        if ready && dt<=0.12 && abs(difference)<0.18 {
            let weight = 1/(1+difference*difference/0.0036)
            adjustMotion(difference*weight*(1-exp(-min(0.05,dt)/0.9)))
            calibrate(time:time,camera:measurement.camera)
            return true
        }
        if ready { resetTiming() }
        ready = false
        if count==0 || dt>0.1 || abs(Self.wrap(yaw-atan2(sum.y,sum.x)))>0.055 {
            first = time
            count = 0
            sum = .zero
        }
        count += 1
        sum += SIMD2(cos(yaw),sin(yaw))
        guard count>=6, time-first>=0.09 else { return false }
        let estimate = atan2(sum.y,sum.x)
        if pinned || retainedWorld {
            let correction = Self.wrap(cameraYaw-estimate)
            adjustMotion(correction)
            didRestoreHeading = abs(correction)>0.18
        } else if let shift = possibleShift, let prior = priorYaw, time-shift.time<8,
                  abs(Self.wrap(estimate-prior-shift.yaw))<0.12 {
            // A large, unobserved CM yaw jump disagrees with a stable visual bearing.
            adjustMotion(-shift.yaw)
            cameraYaw = Self.wrap(estimate-shift.yaw)
            didRestoreHeading = true
        } else { cameraYaw = estimate }
        possibleShift = nil
        retainedWorld = false
        ready = true
        count = 0
        return true
    }
}
