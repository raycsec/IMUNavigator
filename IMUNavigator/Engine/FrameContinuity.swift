import Foundation
import simd

nonisolated struct FrameContinuity {
    private struct Pose {
        let time: Double
        let attitude: simd_quatd
        let rate: Vector
        var session: simd_quatd
    }

    private static let up = Vector(0,0,1)
    private var poses = [Pose]()
    private var start = -Double.infinity
    private var lastFrame = -Double.infinity
    private var missedPair = false
    private var shortDrift = 0.0
    private var pinned = false
    private var priorYaw: Double?
    private var beforeGap: simd_quatd?
    private var possibleShift: (yaw: Double, time: Double)?
    private var axes: Int?
    private var first = 0.0
    private var count = 0
    private var sum = SIMD2<Double>.zero
    private(set) var ready = false
    private(set) var didRestoreHeading = false
    private(set) var angle = 0.0
    private(set) var cameraYaw = 0.0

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
        start = time
        lastFrame = -.infinity
        missedPair = false
        didRestoreHeading = false
        ready = false
        count = 0
        if reset { pinned = false; cameraYaw = 0 }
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
        if let last = poses.last { beforeGap = last.session }
        possibleShift = nil
        shortDrift = 0
        missedPair = false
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
        guard time.isFinite, length(gyro).isFinite, abs(length_squared(attitude.vector)-1)<0.02 else { return }
        let raw = attitude.normalized
        if let previous = poses.last {
            let dt = time-previous.time
            guard dt>0 else { return }
            if dt>0.1 { gap() }
            else {
                // Compare the observed attitude to the rotation actually measured by the gyro.
                let predicted = previous.attitude * Self.increment((previous.rate+gyro)*0.5,dt)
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
        poses.append(Pose(time:time,attitude:raw,rate:gyro,session:aligned))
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

    // A tilted sample disambiguates the image-plane axes without assuming a UI orientation.
    private mutating func alignment(device: simd_double3x3, x: Vector, y: Vector, z: Vector) -> Double? {
        guard abs(length_squared(x)-1)<0.01, abs(length_squared(y)-1)<0.01,
              abs(length_squared(z)-1)<0.01, dot(cross(x,y),z)>0.995 else { return nil }
        let candidates = [(x,y),(y,-x),(-x,-y),(-y,x)]
        let (a,b,c) = device.columns
        let vertical = Vector(a.z,b.z,c.z)
        if axes == nil {
            guard hypot(c.x,c.y)>0.25 else { return nil }
            var best = 0.995
            for (i,pair) in candidates.enumerated() {
                let score = dot(vertical,Vector(pair.0.z,pair.1.z,z.z))
                if score>best { axes = i; best = score }
            }
        }
        guard let axes else { return nil }
        let (u,v) = candidates[axes]
        guard dot(vertical,Vector(u.z,v.z,z.z))>0.995 else { return nil }
        let cosine = u.x*a.x+u.y*a.y+v.x*b.x+v.y*b.y+z.x*c.x+z.y*c.y
        let sine = u.x*a.y-u.y*a.x+v.x*b.y-v.y*b.x+z.x*c.y-z.y*c.x
        return atan2(sine,cosine)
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
        guard time.isFinite, time>=start, time>lastFrame else { return false }
        let dt = time-lastFrame
        lastFrame = time
        guard let device = matched(time) else {
            if ready && !missedPair && dt<=0.075 {
                missedPair = true
                return false
            }
            count = 0
            ready = false
            return false
        }
        missedPair = false
        guard device.rate<2.8, let yaw = alignment(device:device.basis,x:x,y:y,z:z) else {
            count = 0
            ready = false
            return false
        }
        let difference = Self.wrap(cameraYaw-yaw)
        if ready && dt<=0.12 && abs(difference)<0.18 {
            adjustMotion(difference*(1-exp(-min(0.05,dt)/0.9)))
            return true
        }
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
        if pinned {
            let correction = Self.wrap(cameraYaw-estimate)
            adjustMotion(correction)
            didRestoreHeading = abs(correction)>0.18
        } else if let shift = possibleShift, let prior = priorYaw, time-shift.time<8,
                  abs(Self.wrap(estimate-prior-shift.yaw))<0.25 {
            // A large, unobserved CM yaw jump disagrees with a stable visual bearing.
            adjustMotion(-shift.yaw)
            cameraYaw = Self.wrap(estimate-shift.yaw)
            didRestoreHeading = true
        } else { cameraYaw = estimate }
        possibleShift = nil
        ready = true
        count = 0
        return true
    }
}
