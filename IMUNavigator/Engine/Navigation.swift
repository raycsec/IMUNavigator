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

private struct VehicleTrack {
    private struct Sample {
        let stamp: Double
        let time: Double
        let speed: Double
        let course: Vector?
        let count: Int
    }

    private var pending: Sample?
    private var anchor = -Double.infinity
    private var disturbedUntil = -Double.infinity
    private var direction: Vector?
    private(set) var age = 0.0
    private(set) var uncertainty = 0.0
    private(set) var exhausted = false
    private(set) var scalar: Double?
    var reacquiring: Bool { pending != nil }

    func needsValidation(at time: Double) -> Bool {
        anchor.isFinite && time-anchor>3.5
    }

    func consistent(stamp: Double, speed: Double, course: Vector?) -> Int {
        guard let p = pending else { return 1 }
        let dt = stamp-p.stamp
        guard dt>=0.25, dt<=3, abs(speed-p.speed)<=1.2+4*dt else { return 1 }
        if let a = course, let b = p.course, length(a-b)>2+7*dt { return 1 }
        return p.count+1
    }

    mutating func validate(time: Double, stamp: Double, speed: Double, course: Vector?) -> Bool {
        guard needsValidation(at:time) else { return true }
        if let p = pending, stamp-p.stamp<0.25 { return false }
        let count = consistent(stamp:stamp,speed:speed,course:course)
        pending = Sample(stamp:stamp,time:time,speed:speed,course:course,count:count)
        return count>=3
    }

    mutating func accepted(time: Double, scalar: Double?) {
        anchor = time
        self.scalar = scalar
        pending = nil
        exhausted = false
        age = 0
        uncertainty = 0
    }

    mutating func gap() {
        exhausted = true
        scalar = nil
        pending = nil
        direction = nil
    }

    mutating func update(time: Double, dt: Double, mounted: Bool, speed: Double, sigma: Double) {
        if !anchor.isFinite { anchor = time }
        age = max(0,time-anchor)
        if let p = pending, time-p.time>3.5 { pending = nil }
        if age>1 {
            let drift = (mounted ? 0.035 : 0.09)*age
            let heading = min(1,(mounted ? 0.004 : 0.025)*age)
            uncertainty += dt*min(130,hypot(sigma,hypot(drift,speed*heading)))
        }
        // A stationary IMU cannot distinguish cruise from a stop.
        if age>(mounted ? 120 : 60) { exhausted = true; scalar = nil; direction = nil }
    }

    mutating func propagate(_ old: Vector, acceleration: Vector, gyro: Vector?, gravity: Vector,
                            time: Double, dt: Double, mounted: Bool) -> Vector {
        if exhausted || scalar != nil { return .zero }
        let speed = hypot(old.x,old.y)
        let rate = gyro ?? .zero
        let g = length(gravity)
        let yaw = g>0.8 && g<1.2 ? -dot(gravity,rate)/g : 0
        let tilt = sqrt(max(0,length_squared(rate)-yaw*yaw))
        let validMount = mounted && gyro != nil && g>0.8 && g<1.2
        let rotating = validMount ? tilt>0.35 || abs(yaw)>0.8 || abs(yaw)*speed>8 : length(rate)>0.35
        if rotating || !length(rate).isFinite || length(acceleration)>(validMount ? 11 : 5) {
            disturbedUntil = time+0.35
        }
        if time<disturbedUntil { return Vector(old.x,old.y,0) }
        let planar = Vector(acceleration.x,acceleration.y,0)
        if speed>=0.4 { direction = Vector(old.x/speed,old.y/speed,0) }
        guard let forward = direction else {
            let inc = length(planar)>0.10 ? planar*dt : .zero
            return Vector(old.x,old.y,0)+inc
        }
        let angle = validMount && abs(yaw)>0.002 ? yaw*dt : 0
        let normal = Vector(-forward.y,forward.x,0)
        let along = dot(planar,forward+normal*(angle*0.5))
        let limit = validMount ? 7.0 : 3.0
        let drive = abs(along)>(validMount ? 0.04 : 0.12) ? min(limit,max(-limit,along)) : 0
        let next = min(130,max(0,speed+drive*dt))
        let heading = forward*cos(angle)+normal*sin(angle)
        direction = heading
        return heading*next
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
    private var track = VehicleTrack()
    var outageSeconds: Double { track.age>=2 ? track.age : 0 }
    var coastExhausted: Bool { track.exhausted }
    var vehicleUncertainty: Double { track.uncertainty }
    var reacquiring: Bool { track.reacquiring }
    private(set) var isRiding = false
    private(set) var visualReady = false
    private var seedDistance = 0.0
    private var visualTravel = 0.0
    private var speedOnly: Double?
    var reportedSpeed: Double { speedOnly ?? length(velocity) }
    var vehicleCourse: Double? {
        guard isRiding,!track.exhausted,!track.reacquiring,track.scalar == nil,
              hypot(velocity.x,velocity.y)>0.65 else { return nil }
        return (atan2(velocity.x,velocity.y)*180 / .pi+360).truncatingRemainder(dividingBy:360)
    }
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

    mutating func resetCalibration() {
        previous = nil
        quietTime = 0
        residualBias = .zero
        bias = BiasLearner()
        covariance = 0
        biasVariance = 0.0025
    }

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

    func riding(at time: Double, vehicle: Bool, manualVehicle: Bool, footActivity: Bool,
                groundSpeed: Double?, fixTime: Double? = nil, fixSigma: Double = 0.5) -> Bool {
        if manualVehicle { return true }
        if footActivity { return false }
        if vehicle { return true }
        if let speed = groundSpeed, speed>=0, speed<130 {
            if speed<=0.25 && fixSigma<=0.7 {
                if isRiding && track.needsValidation(at:time) {
                    guard let stamp = fixTime, stamp>appliedFix,
                          track.consistent(stamp:stamp,speed:speed,course:nil)>=3 else { return true }
                }
                return false
            }
            if speed > 3.5 { return true }
        }
        return time < vehicleUntil
    }

    mutating func tick(time: Double, acceleration: Vector, gravity: Vector, quiet: Bool,
                       vehicle: Bool, walking: Bool, gnss: Vector?, steps: Vector?,
                       altitude: Double?, learn: Bool, zupt: Bool, damping: Vector,
                       fixTime: Double = 0, fixSigma: Double = 0.5, fix: SatelliteFix? = nil, learned: Vector? = nil,
                       groundSpeed: Double? = nil, footActivity: Bool = false, manualVehicle: Bool = false,
                       forceGap: Bool = false, sessionYaw: Double = 0,
                       vehicleGyro: Vector? = nil, vehicleMounted: Bool = false,
                       pressureMotion: Bool = false, resolvedVehicle: Bool? = nil) -> Double {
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
            if isRiding { track.gap() }
            variance = 4
            covariance = 0
            quietTime = 0
            stopped = false
            disconnect()
            return 0
        }
        let measured = groundSpeed ?? gnss.map { hypot($0.x,$0.y) }
        var speed = measured.flatMap { $0>=0 && $0<130 && fixTime.isFinite && fixTime>=appliedFix ? $0 : nil }
        let course = gnss.flatMap { $0.x.isFinite && $0.y.isFinite && hypot($0.x,$0.y)<130 ? Vector($0.x,$0.y,0) : nil }
        let returning = isRiding && track.needsValidation(at:time) && (resolvedVehicle ?? (!footActivity || manualVehicle))
        if returning, let value = speed {
            if fixTime<=appliedFix || !track.validate(time:time,stamp:fixTime,speed:value,course:course) {
                speed = nil
            }
        }
        let newFix = speed != nil && fixTime>appliedFix
        let lowSpeed = (speed ?? .infinity)<=0.25 && fixSigma<=0.7
        if returning && newFix { track.accepted(time:time,scalar:nil) }
        let riding = resolvedVehicle ?? self.riding(at:time,vehicle:vehicle,manualVehicle:manualVehicle,
                                 footActivity:footActivity,groundSpeed:speed,fixTime:fixTime,fixSigma:fixSigma)
        if !riding || manualVehicle || lowSpeed { vehicleUntil = -.infinity }
        else if newFix && (speed ?? 0)>3.5 { vehicleUntil = .infinity }
        else if vehicle || newFix { vehicleUntil = max(vehicleUntil,time+15) }
        let entering = riding && !isRiding
        if riding != isRiding {
            disconnect()
            isRiding = riding
            variance = riding ? 16 : 1
            covariance = 0
            quietTime = 0
            pdrActive = false
            track = VehicleTrack()
            velocity = .zero
            previous = entering ? .zero : nil
        }
        if riding {
            if newFix {
                let unlocated = course == nil && !lowSpeed && (hypot(velocity.x,velocity.y)<0.6 || track.exhausted)
                track.accepted(time:time,scalar:unlocated ? speed : nil)
            }
            track.update(time:time,dt:dt,mounted:vehicleMounted,speed:track.scalar ?? length(velocity),sigma:sqrt(variance))
            speedOnly = track.scalar
            if track.exhausted { velocity = .zero }
        }
        if visualReady && time-visualTime >= 0.12 { disconnect() }
        usedVisual = !riding && visualReady && abs(time-visualTime)<0.12
        let moving = (riding && !lowSpeed) || walking || footActivity || steps != nil || (speed ?? 0)>0.6
            || (usedVisual && length(visualVelocity) > 0.10)
        quietTime = quiet && !moving ? quietTime+dt : 0
        stopped = zupt && quietTime >= 0.65
        let target = stopped && quietTime > 1.5 ? acceleration : nil
        corrected = acceleration
        if learn { corrected -= bias.estimate(gravity: gravity,target: target,dt: dt) }
        defer { previous = corrected }
        if let fix, !returning || newFix {
            let adjustment = positionAid.correction(fix,estimate:position,speed:length(velocity),
                                                    visual:usedVisual || stopped,sessionYaw:sessionYaw)
            position += adjustment
        }
        // The cabin can be stationary in camera space while its height changes.
        if pressureMotion, !riding, let altitude, abs(altitude-position.z)<16,
           !usedVisual || abs(visualVelocity.z)<0.12 {
            let dz = (altitude-position.z)*(1-exp(-dt/0.45))
            let shift = max(-5*dt,min(5*dt,dz))
            position.z += shift
            if visualAnchor != nil { visualPosition.z += shift }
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
        let drive = averaged-(learn ? residualBias : .zero)
        if riding {
            velocity = track.propagate(old,acceleration:drive,gyro:vehicleGyro,gravity:gravity,
                                       time:time,dt:dt,mounted:vehicleMounted)
        } else { velocity += drive*dt }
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
            if course == nil && !lowSpeed { speedOnly = hypot(speed,velocity.z) }
            if newFix {
                var observation: Vector?
                if lowSpeed { observation = Vector(0,0,velocity.z) }
                else if let course {
                    observation = Vector(course.x,course.y,velocity.z)
                } else if horizontal>0.6 {
                    observation = Vector(velocity.x*speed/horizontal,velocity.y*speed/horizontal,velocity.z)
                }
                if let observation {
                    let noise = max(0.04,fixSigma*fixSigma)
                    if riding && (entering || returning || lowSpeed || horizontal<0.6) {
                        velocity = observation
                        variance = noise
                        covariance = 0
                    } else { correct(observation,noise:noise,learn:false) }
                }
            }
        } else if !usedVisual { residual = .zero }
        if !usedVisual && !track.exhausted && track.scalar == nil &&
           (walking || (riding && length(velocity)<3.5)) && speed == nil && steps == nil,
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
        if !usedVisual && !riding && !pressureMotion, let altitude, abs(altitude-position.z) < 8 {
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
    private var disturbed = false

    mutating func update(measured: Double, turn: Double, dt: Double, magnetic: Bool) -> Double {
        guard measured.isFinite,turn.isFinite else { return degrees ?? 0 }
        let value = (measured.truncatingRemainder(dividingBy:360)+360).truncatingRemainder(dividingBy:360)
        guard let last = degrees else { degrees = value; return value }
        guard dt>0,dt<0.2 else { return last }
        let predicted = last+(turn*dt*180 / .pi).truncatingRemainder(dividingBy:360)
        let diff = (value-predicted+900).truncatingRemainder(dividingBy:360)-180
        if magnetic { disturbed = abs(diff) > (disturbed ? 12 : 25) }
        let gain = magnetic && !disturbed ? 1-exp(-dt/0.55) : 0
        let correction = max(-dt*12,min(dt*12,diff*gain))
        let next = (predicted+correction+720).truncatingRemainder(dividingBy:360)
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

    mutating func correction(_ fix: SatelliteFix, estimate: Vector, speed: Double, visual: Bool,
                             sessionYaw: Double = 0) -> Vector {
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
        let c = cos(sessionYaw), s = sin(sessionYaw)
        let displacement = Vector(c*east-s*north,s*east+c*north,0)
        var error = reference+displacement-estimate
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
    private var anchor = 0.0
    private var time = -Double.infinity
    private var previous = 0.0
    private var previousZ = 0.0
    private var filtered = 0.0
    private var rise = 0.0
    private var duration = 0.0
    private var intervals = 0
    private var settleUntil = -Double.infinity
    private var inVehicle = false
    private(set) var uncertain = false
    var sustained: Bool { time.isFinite && time<settleUntil }

    mutating func interrupt(duration: Double) {
        guard duration.isFinite, duration>5 else { return }
        self = PressureAid()
        uncertain = true
    }

    mutating func ingest(height: Double, stamp: Double, z: Double, constrained: Bool, riding: Bool = false) {
        guard height.isFinite, stamp.isFinite, z.isFinite, stamp>time else { return }
        let dt = stamp-time
        let change = height-previous
        defer { time = stamp; previous = height; previousZ = z; inVehicle = riding }
        if dt>5 || riding || inVehicle || abs(change)>max(1.5,dt*4) {
            if time.isFinite && dt>5 { uncertain = true }
            anchor = height-z
            filtered = z
            rise = 0
            settleUntil = -.infinity
            return
        }
        if abs(change)>max(0.02,0.15*dt) {
            if change*rise<=0 {
                anchor = previous-previousZ
                rise = 0
                duration = 0
                intervals = 0
                settleUntil = -.infinity
            }
            rise += change
            duration += dt
            intervals += 1
            let residual = height-anchor-z
            let missing = residual*rise>0 && abs(residual)>max(0.5,0.4*abs(rise))
            if intervals>=2 && duration>=1.2 && abs(rise)>0.75 && (sustained || missing) {
                settleUntil = stamp+2.5
            }
        } else if stamp>=settleUntil { rise = 0 }
        if stamp<settleUntil {
            filtered = height-anchor
        } else if constrained {
            if rise == 0 { anchor = height-z }
            filtered = z
        } else {
            filtered += (height-anchor-filtered)*(1-exp(-dt/1.2))
        }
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
