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
    var positionAid = PositionAid()
    var stopped = false
    var quietTime = 0.0
    var vehicleUntil = -Double.infinity
    var last = -Double.infinity
    var bias = BiasLearner()
    var variance = 0.2
    private var covariance = 0.0
    private var biasVariance = 0.0025
    private var residualBias = Vector.zero
    private var appliedVisual = -Double.infinity
    private var appliedFix = -Double.infinity
    private(set) var isRiding = false
    private(set) var visualReady = false
    private var seedDistance = 0.0
    private var visualTravel = 0.0
    private var speedOnly: Double?
    var reportedSpeed: Double { speedOnly ?? length(velocity) }
    private var pdrActive = false
    var previous: Vector?
    var visualAnchor: Vector?
    var visualTime = -Double.infinity
    var visualVelocity = Vector.zero
    var visualPosition = Vector.zero
    var residual = Vector.zero
    var accelerationResidual = 0.0
    var visualNoise = 0.025
    var usedLearned = false
    var usedVisual = false
    var corrected = Vector.zero

    mutating func relock(_ point: Vector) {
        guard length(point).isFinite else { return }
        disconnect()
        positionAid = PositionAid()
        position = point
        visualPosition = point
        previous = nil
        quietTime = 0
        stopped = false
        pdrActive = false
        speedOnly = nil
    }

    mutating func disconnect() {
        appliedVisual = -.infinity
        visualAnchor = nil
        visualTime = -.infinity
        visualVelocity = .zero
        visualTravel = 0
        visualReady = false
        usedVisual = false
        residual = .zero
        accelerationResidual = 0
    }

    private mutating func seed(_ point: Vector, time: Double) {
        disconnect()
        visualPosition = position
        visualAnchor = point
        visualTime = time
        seedDistance = distance
    }

    @discardableResult
    mutating func observe(_ point: Vector, time: Double, rejectJumps: Bool) -> Bool {
        guard time.isFinite, time > visualTime, time >= last-0.12, length(point).isFinite else { return false }
        let interval = time-visualTime
        guard let anchor = visualAnchor, interval < 0.12 else {
            seed(point,time:time)
            return false
        }
        let delta = point-anchor
        let speed = delta/interval
        let jump = visualReady ? length(speed-visualVelocity) > 4+25*interval : length(speed)>10
        guard length(speed)<=60, !rejectJumps || !jump else {
            seed(point,time:time)
            return false
        }
        if visualReady {
            let old = visualVelocity
            visualVelocity += (speed-old)*(1-exp(-interval/0.09))
            accelerationResidual = length((visualVelocity-old)/interval-corrected)
            visualTravel += length(delta)
        } else {
            visualVelocity = speed
            // The INS may already have covered part of the first camera interval.
            visualTravel = max(0,length(delta)-(distance-seedDistance))
            visualReady = true
        }
        visualAnchor = point
        visualTime = time
        visualPosition += delta
        return true
    }

    private mutating func correct(_ measurement: Vector, noise: Double, learn: Bool) {
        residual = measurement-velocity
        let innovation = variance + noise
        let robust = max(1,length(residual)/(4*sqrt(innovation)))
        let denominator = variance + noise*robust*robust
        let gain = variance/denominator
        velocity += gain*residual
        if learn && robust == 1 {
            residualBias += residual*(covariance/denominator)
            residualBias *= min(1,0.15/max(1e-9,length(residualBias)))
            biasVariance = max(1e-7,biasVariance-covariance*covariance/denominator)
        }
        covariance *= 1-gain
        variance *= 1-gain
    }

    func riding(at time: Double, vehicle: Bool, manualVehicle: Bool, footActivity: Bool, groundSpeed: Double?) -> Bool {
        if manualVehicle { return true }
        if footActivity { return false }
        if vehicle { return true }
        if let speed = groundSpeed, speed.isFinite, speed >= 0 {
            if speed <= 0.25 { return false }
            if speed > 3.5 { return true }
        }
        return time < vehicleUntil
    }

    mutating func tick(time: Double, acceleration: Vector, gravity: Vector, quiet: Bool,
                       vehicle: Bool, walking: Bool, gnss: Vector?, steps: Vector?,
                       altitude: Double?, learn: Bool, zupt: Bool, damping: Vector,
                       fixTime: Double = 0, fixSigma: Double = 0.5, fix: SatelliteFix? = nil, learned: Vector? = nil,
                       groundSpeed: Double? = nil, footActivity: Bool = false, manualVehicle: Bool = false,
                       forceGap: Bool = false) -> Double {
        guard time.isFinite, time > last || (forceGap && time == last), length(acceleration).isFinite else { return 0 }
        let dt = time-last
        last = time
        usedLearned = false
        speedOnly = nil
        guard dt <= 0.2, !forceGap else {
            velocity = .zero
            previous = nil
            positionAid = PositionAid()
            pdrActive = false
            vehicleUntil = -.infinity
            isRiding = false
            variance = 4
            covariance = 0
            quietTime = 0
            stopped = false
            disconnect()
            return 0
        }
        let measured = groundSpeed ?? gnss.map { hypot($0.x,$0.y) }
        let speed = measured.flatMap { $0.isFinite && $0 >= 0 && $0 < 130 ? $0 : nil }
        let riding = self.riding(at:time,vehicle:vehicle,manualVehicle:manualVehicle,
                                 footActivity:footActivity,groundSpeed:speed)
        let newFix = speed != nil && fixTime.isFinite && fixTime>appliedFix
        if !riding || manualVehicle || (speed ?? .infinity)<=0.25 { vehicleUntil = -.infinity }
        else if vehicle || (newFix && (speed ?? 0)>3.5) { vehicleUntil = time+15 }
        if riding != isRiding {
            disconnect()
            isRiding = riding
            variance = riding ? 16 : 1
            covariance = 0
            quietTime = 0
            pdrActive = false
            if !riding {
                velocity = .zero
                previous = nil
            }
        }
        if visualReady && time-visualTime >= 0.12 { disconnect() }
        usedVisual = !riding && visualReady && abs(time-visualTime)<0.12
        let lowSpeed = (speed ?? .infinity)<=0.25 && fixSigma<=0.7
        let moving = (riding && !lowSpeed) || walking || footActivity || steps != nil || (speed ?? 0)>0.6
            || (usedVisual && length(visualVelocity) > 0.10)
        quietTime = quiet && !moving ? quietTime+dt : 0
        stopped = zupt && quietTime >= 0.65
        let target = stopped && quietTime > 1.5 ? acceleration : nil
        corrected = acceleration
        if learn { corrected -= bias.estimate(gravity: gravity,target: target,dt: dt) }
        defer { previous = corrected }
        if let fix {
            let adjustment = positionAid.correction(fix,estimate:position,speed:length(velocity),visual:usedVisual || stopped)
            position += adjustment
        }
        if stopped {
            velocity = .zero
            variance = 0.01
            covariance = 0
            pdrActive = false
            visualPosition = position
            visualTravel = 0
            residual = .zero
            accelerationResidual = 0
            if newFix { appliedFix = fixTime }
            return dt
        }
        if pdrActive && steps == nil && !usedVisual && !riding {
            velocity.x = 0
            velocity.y = 0
        }
        pdrActive = false
        let old = velocity
        let averaged = ((previous ?? corrected)+corrected)*0.5
        velocity += (averaged-(learn ? residualBias : .zero))*dt
        variance += dt*(0.08-2*covariance+dt*biasVariance)
        covariance -= dt*biasVariance
        biasVariance = min(0.01,biasVariance+0.000001*dt)
        if !riding && !usedVisual && speed == nil {
            velocity.x *= pow(max(0.01,damping.x),dt)
            velocity.y *= pow(max(0.01,damping.y),dt)
        }
        velocity.z *= exp(-dt*1.8)
        let hasStep = !usedVisual && !riding && walking && steps != nil
        if newFix { appliedFix = fixTime }
        if usedVisual && visualTime > appliedVisual {
            let first = !appliedVisual.isFinite
            if first {
                variance = max(variance,0.25)
                covariance = 0
            }
            appliedVisual = visualTime
            correct(visualVelocity,noise:max(0.001,visualNoise),learn:learn && !first)
        } else if !usedVisual, !hasStep, let speed {
            let horizontal = hypot(velocity.x,velocity.y)
            if gnss == nil && !lowSpeed { speedOnly = hypot(speed,velocity.z) }
            if newFix {
                var observation: Vector?
                if lowSpeed { observation = Vector(0,0,velocity.z) }
                else if let gnss, gnss.x.isFinite, gnss.y.isFinite {
                    observation = Vector(gnss.x,gnss.y,velocity.z)
                } else if horizontal>0.6 {
                    observation = Vector(velocity.x*speed/horizontal,velocity.y*speed/horizontal,velocity.z)
                }
                if let observation { correct(observation,noise:max(0.04,fixSigma*fixSigma),learn:false) }
            }
        } else if !usedVisual { residual = .zero }
        if !usedVisual && (walking || (riding && length(velocity)<3.5)) && speed == nil && steps == nil,
           let learned, length(learned-velocity)<2.5 {
            let gain = 1-exp(-dt/(riding ? 3 : 0.55))
            velocity.x += (learned.x-velocity.x)*gain
            velocity.y += (learned.y-velocity.y)*gain
            usedLearned = true
        }
        var delta = (old+velocity)*(0.5*dt)
        if usedVisual {
            delta += (visualPosition-position-delta)*(1-exp(-dt*min(9,0.2/visualNoise)))
        } else if walking && !riding, let steps {
            pdrActive = true
            delta.x = steps.x
            delta.y = steps.y
            velocity.x = steps.x/dt
            velocity.y = steps.y/dt
        }
        let travelled = usedVisual ? visualTravel : speedOnly.map { $0*dt } ?? length(delta)
        visualTravel = 0
        if !usedVisual && !riding, let altitude, abs(altitude-position.z) < 8 {
            delta.z += (altitude-position.z)*(1-exp(-dt/3))
        }
        position += delta
        distance += travelled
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

struct HeadingBridge {
    var angle = 0.0
    private var samples = [(Double,simd_quatd)]()
    private var last = -Double.infinity

    mutating func push(time: Double, attitude: simd_quatd) {
        samples.append((time,attitude))
        if samples.count > 48 { samples.removeFirst(16) }
    }

    mutating func fit(time: Double, x: Vector, y: Vector, z: Vector) {
        guard time>last, let sample = samples.min(by:{ abs($0.0-time)<abs($1.0-time) }),
              abs(sample.0-time)<0.035 else { return }
        let basis = simd_double3x3(sample.1)
        var dotSum = 0.0
        var crossSum = 0.0
        for (i,observed) in [x,y,z].enumerated() {
            let column = basis[i]
            dotSum += column.x*observed.y-column.y*observed.x
            crossSum -= column.y*observed.y+column.x*observed.x
        }
        guard hypot(dotSum,crossSum)>1.8 else { return }
        let phase = atan2(crossSum,dotSum)-angle
        let diff = atan2(sin(phase),cos(phase))
        let dt = min(0.05,time-last)
        angle += diff*(last.isFinite ? 1-exp(-dt/0.65) : 1)
        angle = atan2(sin(angle),cos(angle))
        last = time
    }
}

struct Stillness {
    private var energy = 0.0
    mutating func test(_ acceleration: Vector, gyro: Vector, dt: Double, accLimit: Double, gyroLimit: Double) -> Bool {
        let alpha = 1-exp(-min(0.2,dt)/0.14)
        energy += (length_squared(acceleration)-energy)*alpha
        return length(acceleration) < accLimit*9.80665 && length(gyro) < gyroLimit &&
               energy < pow(min(0.17,accLimit*9.80665),2)
    }
}

struct HeadingTracker {
    private(set) var degrees: Double?
    mutating func update(measured: Double, turn: Double, dt: Double, magnetic: Bool) -> Double {
        let value = (measured+360).truncatingRemainder(dividingBy:360)
        guard let last = degrees else { degrees = value; return value }
        guard dt>0,dt<0.2 else { return last }
        let predicted = last+turn*dt*180 / .pi
        let diff = (value-predicted+540).truncatingRemainder(dividingBy:360)-180
        let gain = magnetic ? 1-exp(-dt/0.55) : 0
        let correction = max(-dt*12,min(dt*12,diff*gain))
        let next = (predicted+correction+360).truncatingRemainder(dividingBy:360)
        degrees = next
        return next
    }
}

struct SatelliteFix {
    let time: Double
    let latitude: Double
    let longitude: Double
    let accuracy: Double
}

struct PositionAid {
    private var origin: SatelliteFix?
    private var reference = Vector.zero
    private var last = -Double.infinity
    private var variance = 0.0
    private var rejected = 0

    mutating func correction(_ fix: SatelliteFix, estimate: Vector, speed: Double, visual: Bool) -> Vector {
        guard fix.time > last, fix.accuracy > 0, fix.accuracy <= 20,
              abs(fix.latitude)<=90, abs(fix.longitude)<=180 else { return .zero }
        let dt = fix.time-last
        last = fix.time
        guard let base = origin, !visual, rejected<4 else {
            origin = fix
            reference = estimate
            rejected = 0
            variance = 0
            return .zero
        }
        let rad = Double.pi/180
        let lat = base.latitude*rad
        let lon = (fix.longitude-base.longitude)*rad
        let north = (fix.latitude-base.latitude)*rad*6371000
        let east = atan2(sin(lon),cos(lon))*6371000*cos(lat)
        var error = reference+Vector(east,north,0)-estimate
        error.z = 0
        variance = min(2500,variance+min(dt,60)*(0.25+0.08*speed))
        let noise = base.accuracy*base.accuracy+fix.accuracy*fix.accuracy
        guard length(error)<4*sqrt(variance+noise) else {
            rejected += 1
            return .zero
        }
        rejected = 0
        let gain = variance/(noise+variance)
        variance *= 1-gain
        let limit = min(dt,1)*(speed>4 ? 2.0 : 0.4)
        return error*min(gain,limit/max(0.001,length(error)))
    }
}

struct PressureAid {
    private var anchor: Double?
    private var time = -Double.infinity
    private var previous = 0.0
    private var filtered = 0.0

    mutating func ingest(height: Double, stamp: Double, z: Double, constrained: Bool) {
        guard height.isFinite, stamp>time else { return }
        let dt = stamp-time
        defer { time = stamp; previous = height }
        if constrained || anchor == nil || dt>5 || abs(height-previous)>max(1.5,dt*4) {
            anchor = height-z
            filtered = z
            return
        }
        if let anchor { filtered += (height-anchor-filtered)*(1-exp(-dt/1.2)) }
    }

    func value(at now: Double) -> Double? {
        now>=time && now-time<3 ? filtered : nil
    }
}

struct VelocityGate {
    private var scale = SIMD2<Double>(1,0)
    private var count = 0
    private var validation = [Double]()
    private var lastTeacher = -Double.infinity
    private var blocked = false
    var rmse: Double? { validation.count==12 ? sqrt(validation.reduce(0,+)/12) : nil }
    var ready: Bool { (rmse ?? .infinity)<0.4 && !blocked }

    func valid(at time: Double) -> Bool {
        ready && time>=lastTeacher && time-lastTeacher<45
    }

    private func transform(_ input: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(input.x*scale.x-input.y*scale.y,input.x*scale.y+input.y*scale.x)
    }

    mutating func observe(_ input: SIMD2<Double>, teacher: SIMD2<Double>, time: Double) {
        guard time.isFinite,time>lastTeacher,length(teacher)>0.4, length(teacher)<4 else { return }
        guard length(input)>0.2, length(input)<4 else { blocked = true; return }
        if time-lastTeacher>90 { self = VelocityGate() }
        lastTeacher = time
        let error = teacher-transform(input)
        if count<24 {
            let gradient = SIMD2(dot(input,error),input.x*error.y-input.y*error.x)
            scale += gradient*(0.2/(0.05+length_squared(input)))
            count += 1
            return
        }
        blocked = length(error)>0.8 || length(scale)<0.5 || length(scale)>1.8
        validation.append(length_squared(error))
        if validation.count>12 { validation.removeFirst() }
        if validation.count==12 && !ready { self = VelocityGate() }
    }

    func estimate(_ input: SIMD2<Double>, time: Double) -> Vector? {
        guard valid(at:time) else { return nil }
        let v = transform(input)
        guard length(v)>0.15,length(v)<3.5 else { return nil }
        return Vector(v.x,v.y,0)
    }
}

struct WalkingSelector {
    enum Choice: String { case tartan = "TartanIMU", ronin = "RoNIN", both = "融合", none = "旁路" }
    private var scores = [SIMD2<Double>]()
    private var last = -Double.infinity
    private(set) var choice = Choice.none

    mutating func compare(time: Double, reference: Vector, recurrent: Vector, short: Vector) {
        guard time-last>0.8 else { return }
        if time-last>5 { scores.removeAll() }
        last = time
        let a = hypot(reference.x-recurrent.x,reference.y-recurrent.y)
        let b = hypot(reference.x-short.x,reference.y-short.y)
        scores.append(SIMD2(a*a,b*b))
        if scores.count>12 { scores.removeFirst() }
    }

    mutating func decide(time: Double, recurrent: Vector?, short: Vector?) -> Vector? {
        choice = .none
        if time-last>45 { scores.removeAll() }
        if scores.count>=8 {
            let mse = scores.reduce(.zero,+)/Double(scores.count)
            if min(mse.x,mse.y)>0.16 { return nil }
            if mse.x+0.01 < 0.65*mse.y {
                if recurrent != nil { choice = .tartan }
                return recurrent
            }
            if mse.y+0.01 < 0.65*mse.x {
                if short != nil { choice = .ronin }
                return short
            }
        }
        if let recurrent, let short {
            guard length(recurrent-short)<0.8 else { return nil }
            choice = .both
            return (recurrent+short)*0.5
        }
        if recurrent != nil { choice = .tartan }
        if short != nil { choice = .ronin }
        return recurrent ?? short
    }
}
