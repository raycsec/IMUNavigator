import Foundation
import simd

nonisolated struct DeviceBias: Codable, Sendable {
    let body: SIMD3<Double>
    let reference: SIMD3<Double>

    func earth(_ attitude: simd_quatd) -> SIMD3<Double> {
        let v = attitude.act(body)
        return SIMD3(-v.y,v.x,v.z)
    }

    static func read(_ reference: SIMD3<Double>) -> Self? {
        guard let data = UserDefaults.standard.data(forKey:"deviceBiasV2"),
              let value = try? JSONDecoder().decode(Self.self,from:data),
              value.reference == reference, length(value.body)<0.5 else { return nil }
        return value
    }
}

nonisolated struct QuietCalibration {
    typealias V = SIMD3<Double>
    private var start = -Double.infinity
    private var last = -Double.infinity
    private var down = V.zero
    private var mean = V.zero
    private var sum = 0.0
    private var samples = 0
    private(set) var progress = 0.0

    mutating func add(time: Double, earth: V, gyro: V, gravity: V, attitude: simd_quatd) -> DeviceBias? {
        guard time.isFinite, length(earth)<0.5, length(gyro)<0.10, abs(length(gravity)-1)<0.03,
              abs(length_squared(attitude.vector)-1)<0.01 else { self = Self(); return nil }
        if time<=last || time-last>0.12 || length(gravity-down)>0.035 {
            self = Self()
            down = gravity
            start = time
        }
        last = time
        let v = attitude.inverse.act(V(earth.y,-earth.x,earth.z))
        samples += 1
        let diff = v-mean
        mean += diff/Double(samples)
        sum += dot(diff,v-mean)
        if samples>=25 && sum>Double(samples-1)*0.0081 {
            self = Self()
            return nil
        }
        progress = min(1,(time-start)/5)
        guard progress>=1, samples>=150 else { return nil }
        let projected = attitude.act(mean)
        return DeviceBias(body:mean,reference:V(-projected.y,projected.x,projected.z))
    }
}

nonisolated struct WalkingAlignment {
    typealias XY = SIMD2<Double>
    private struct Window {
        let start: Double
        let first: XY
        var last: XY
        var length = 0.0
        var direction = XY.zero
        var count = 0
    }
    private var segment: Window?
    private var last = -Double.infinity
    private var recent = [XY]()
    private var lastFit = -Double.infinity
    private var lastWindow = -Double.infinity
    private(set) var angle = 0.0
    private(set) var confidence = 0.0

    mutating func interrupt() {
        segment = nil
        last = -.infinity
        recent.removeAll(keepingCapacity:true)
    }

    func correction(at time: Double) -> Double {
        guard time>=lastFit, time-lastFit<=90, confidence>=0.55 else { return 0 }
        return angle
    }

    mutating func observe(time: Double, point: SIMD3<Double>, heading: Double, rate: Double, walking: Bool) {
        guard time.isFinite,time>last else { return }
        guard walking,heading.isFinite,length(point).isFinite,rate<1.4 else { interrupt(); return }
        let p = XY(point.x,point.y)
        if time-last>0.16 { interrupt() }
        last = time
        var w = segment ?? Window(start:time,first:p,last:p)
        let step = length(p-w.last)
        if step>0.6 { interrupt(); return }
        let radians = heading * .pi/180
        w.length += step
        w.last = p
        w.direction += XY(sin(radians),cos(radians))
        w.count += 1
        segment = w
        let dt = time-w.start
        guard dt>=0.38 else { return }
        segment = Window(start:time,first:p,last:p)
        let chord = p-w.first
        let distance = length(chord)
        guard distance>0.24,distance/dt<3.6,distance>0.88*w.length,
              length(w.direction)>0.97*Double(w.count) else { return }
        let forward = normalize(w.direction)
        let course = chord/distance
        let matched = XY(dot(forward,course),forward.x*course.y-forward.y*course.x)
        if time-lastWindow>4 { recent.removeAll(keepingCapacity:true) }
        if time-lastFit>90 { confidence = 0 }
        lastWindow = time
        recent.append(matched)
        if recent.count>7 { recent.removeFirst() }
        guard recent.count>=3 else { return }
        // Circular consensus discards isolated reversals without averaging through zero.
        var best = XY.zero, score = 0
        for pivot in recent {
            var total = XY.zero, count = 0
            for candidate in recent where dot(pivot,candidate)>0.93969262 {
                total += candidate
                count += 1
            }
            if count>=score { best = total; score = count }
        }
        guard score>=3, score*3>=recent.count*2 else { confidence *= 0.9; return }
        lastFit = time
        let fit = atan2(best.y,best.x)
        let innovation = atan2(sin(fit-angle),cos(fit-angle))
        if confidence<0.55 || (abs(innovation)>0.8 && score>=5) { angle = fit }
        else { angle += max(-0.10,min(0.10,innovation*0.35)) }
        angle = atan2(sin(angle),cos(angle))
        confidence = length(best)/Double(recent.count)
    }
}
