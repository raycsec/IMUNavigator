import Foundation
import simd

typealias Vector = SIMD3<Double>

struct BiasLearner {
    private let hidden = (1...12).map { i in
        Vector(sin(Double(i)), cos(Double(i)*2), sin(Double(i)*3))
    }
    private var weights = Array(repeating: Vector.zero, count: 13)
    mutating func estimate(gravity: Vector, target: Vector?, dt: Double) -> Vector {
        var features = SIMD16<Double>.zero
        features[0] = 1
        var prediction = Vector.zero
        for i in hidden.indices { features[i+1] = tanh(dot(hidden[i],gravity)) }
        var norm = 0.1
        for i in weights.indices {
            norm += features[i]*features[i]
            prediction += weights[i]*features[i]
        }
        if let target, length(target) < 0.35 {
            let gradient = (target-prediction) * ((1-exp(-dt/4))/norm)
            for i in weights.indices { weights[i] += gradient*features[i] }
        }
        return prediction * min(1, 0.25/max(1e-9,length(prediction)))
    }
}

struct Navigation {
    var position = Vector.zero
    var velocity = Vector.zero
    var distance = 0.0
    var stopped = false
    var quietTime = 0.0
    var vehicleUntil = -Double.infinity
    var last = -Double.infinity
    var bias = BiasLearner()
    var variance = 0.2
    var previous: Vector?
    var visualAnchor: Vector?
    var visualTime = -Double.infinity
    var visualVelocity = Vector.zero
    var visualPosition = Vector.zero
    var residual = Vector.zero
    var accelerationResidual = 0.0
    var usedVisual = false
    var corrected = Vector.zero

    mutating func relock(_ point: Vector) {
        disconnect()
        position = point
        visualPosition = point
        previous = nil
    }

    mutating func disconnect() {
        visualAnchor = nil
        visualTime = -.infinity
        usedVisual = false
        residual = .zero
        accelerationResidual = 0
    }

    mutating func observe(_ point: Vector, time: Double, rejectJumps: Bool) {
        guard time > visualTime, length(point).isFinite else { return }
        let interval = time-visualTime
        defer { visualTime = time; visualAnchor = point }
        guard let anchor = visualAnchor, interval < 0.18 else {
            visualPosition = position
            visualVelocity = velocity
            return
        }
        let delta = point-anchor
        let speed = delta/interval
        if length(speed) > 60 || (rejectJumps && length(speed-visualVelocity) > 4+25*interval) {
            visualPosition = position
            visualVelocity = velocity
            return
        }
        let old = visualVelocity
        visualVelocity += (speed-old)*(1-exp(-interval/0.09))
        accelerationResidual = length((visualVelocity-old)/interval-corrected)
        visualPosition += delta
    }

    mutating func tick(time: Double, acceleration: Vector, gravity: Vector, quiet: Bool,
                       vehicle: Bool, walking: Bool, gnss: Vector?, steps: Vector?,
                       altitude: Double?, learn: Bool, zupt: Bool, damping: Vector) -> Double {
        guard time > last, time.isFinite, length(acceleration).isFinite else { return 0 }
        let dt = time-last
        last = time
        guard dt <= 0.2 else {
            velocity = .zero
            previous = nil
            quietTime = 0
            stopped = false
            disconnect()
            return 0
        }
        if vehicle || (gnss.map { length($0) > 3.5 } ?? false) { vehicleUntil = time+15 }
        let riding = time < vehicleUntil
        usedVisual = !riding && abs(time-visualTime) < 0.12 && visualAnchor != nil
        let moving = riding || walking || steps != nil || (gnss.map { length($0) > 0.6 } ?? false)
            || (usedVisual && length(visualVelocity) > 0.10)
        quietTime = quiet && !moving ? quietTime+dt : 0
        stopped = zupt && quietTime >= 0.65
        let target = stopped && quietTime > 1.5 ? acceleration : nil
        corrected = acceleration
        if learn { corrected -= bias.estimate(gravity: gravity,target: target,dt: dt) }
        defer { previous = corrected }
        if stopped {
            velocity = .zero
            variance = 0.01
            visualPosition = position
            return dt
        }
        let old = velocity
        velocity += ((previous ?? corrected)+corrected)*(0.5*dt)
        variance += 0.08*dt
        if !riding && !usedVisual {
            velocity.x *= pow(max(0.01,damping.x),dt)
            velocity.y *= pow(max(0.01,damping.y),dt)
        }
        velocity.z *= exp(-dt*1.8)
        if let measurement = usedVisual ? visualVelocity : gnss {
            residual = measurement-velocity
            let noise = usedVisual ? 0.004 : 0.18
            let gain = variance/(variance+noise/dt)
            velocity += residual*gain
            variance *= 1-gain
        } else { residual = .zero }
        var delta = (old+velocity)*(0.5*dt)
        if usedVisual {
            delta += (visualPosition-position-delta)*(1-exp(-dt*8))
        } else if walking && !riding, let steps {
            delta.x = steps.x
            delta.y = steps.y
            velocity.x = steps.x/dt
            velocity.y = steps.y/dt
        }
        if !usedVisual, let altitude, abs(altitude-position.z) < 8 {
            delta.z += (altitude-position.z)*(1-exp(-dt/3))
        }
        position += delta
        distance += length(delta)
        return dt
    }
}

struct LockGate {
    private var start = 0.0
    private var last = -Double.infinity
    private var previous = Vector.zero
    private var count = 0

    mutating func accept(_ delta: Vector, time: Double) -> Bool {
        let dt = time-last
        guard dt > 0, length(delta).isFinite else { return false }
        if dt > 0.15 || length(delta-previous)>0.05+dt*2 {
            start = time
            count = 0
        }
        last = time
        previous = delta
        count += 1
        return count >= 10 && time-start >= 0.4
    }
}
