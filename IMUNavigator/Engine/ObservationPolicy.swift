import Foundation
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

struct GroundObservation {
    let time: Double
    let speed: Double
    let velocity: Vector?
    let sigma: Double

    static func accept(time: Double, speed: Double, sigma: Double, course: Double, accuracy: Double,
                       previous: GroundObservation?) -> GroundObservation? {
        guard time.isFinite, speed>=0, speed<130, sigma>=0, sigma<1.5 else { return nil }
        if let previous {
            let dt = time-previous.time
            guard dt>0 else { return nil }
            if dt < 3, abs(speed-previous.speed)>10*dt+3*max(0.3,sigma+previous.sigma) { return nil }
        }
        var vector: Vector?
        if speed<=0.25 && sigma<=0.65 {
            vector = .zero
        } else if course>=0, course<360, accuracy>=0, accuracy<35 {
            let angle = course * .pi/180
            vector = Vector(sin(angle),cos(angle),0)*speed
        }
        let angular = (vector != nil && speed>0.25) ? speed*sin(max(0,accuracy) * .pi/180) : 0
        return GroundObservation(time:time,speed:speed,velocity:vector,sigma:hypot(sigma,angular))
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
