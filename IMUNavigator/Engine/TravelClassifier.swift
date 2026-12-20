import Foundation

nonisolated enum TravelMode: String, CaseIterable {
    case automatic, pedestrian, vehicle
}

nonisolated enum TravelState {
    case pending, stationary, walking, running, cycling, riding
}

nonisolated struct TravelClassifier {
    private var riding = false
    private var last = -Double.infinity
    private var autoStart: Double?
    private var footStart: Double?
    private var parkedStart: Double?
    private var pedalStart: Double?
    private var lastFix = -Double.infinity
    private var observed = -Double.infinity
    private var observedSpeed = 0.0
    private var previousFast = -Double.infinity

    mutating func reset() { self = Self() }

    mutating func forgetLocation() {
        previousFast = -.infinity
        lastFix = -.infinity
        observed = -.infinity
        observedSpeed = 0
        parkedStart = nil
    }

    mutating func update(time: Double, automotive: Bool, pedestrian: Bool, stationary: Bool,
                         cycling: Bool, speed: Double?, stamp: Double?, sigma: Double, steps: Bool) -> Bool {
        guard time.isFinite, time>last else { return riding }
        if time-last>3 {
            autoStart = nil
            footStart = nil
            parkedStart = nil
            pedalStart = nil
            previousFast = -.infinity
        }
        last = time
        var fast = false
        if let speed,let stamp,stamp.isFinite,stamp>lastFix,speed>=0,speed<130,sigma>=0,sigma<=1.25 {
            let elapsed = stamp-lastFix
            if elapsed>=0.25 {
                let consecutive = stamp-previousFast<=3 && time-observed<=3 && abs(speed-observedSpeed)<=3+5*elapsed
                lastFix = stamp
                observed = time
                observedSpeed = speed
                if speed>5 && !cycling && !pedestrian && !steps {
                    fast = consecutive || (speed>=10 && sigma<=0.7)
                    previousFast = stamp
                } else { previousFast = -.infinity }
            }
        }
        let recent = time-observed<2.5
        let movingFast = recent && observedSpeed>=8
        let stopped = recent && observedSpeed<=0.35
        let onFoot = (pedestrian || (steps && !automotive)) && !movingFast && !cycling
        let inVehicle = automotive && !cycling && !onFoot && !(stationary && stopped)
        autoStart = inVehicle ? autoStart ?? time : nil
        footStart = onFoot ? footStart ?? time : nil
        parkedStart = stationary && stopped ? parkedStart ?? time : nil
        pedalStart = cycling ? pedalStart ?? time : nil

        if riding {
            let exited = onFoot && ((steps && pedestrian) || time-(footStart ?? time)>=2)
            if exited || time-(parkedStart ?? time)>=35 || time-(pedalStart ?? time)>=1.5 {
                riding = false
                autoStart = nil
                previousFast = -.infinity
            }
        } else if fast || time-(autoStart ?? time)>=1.5 {
            riding = true
        }
        return riding
    }
}

nonisolated struct StepEvidence {
    private var total = 0
    private var stamp = -Double.infinity
    private var until = -Double.infinity
    private var sequence = 0

    mutating func observe(total count: Int, at time: Double) {
        guard time.isFinite,time>stamp,count>=total else { return }
        let dt = time-stamp
        let n = count-total
        if dt>2.5 || Double(n)>dt*5+1 { sequence = 0 }
        if n>0 && dt<=2.5 && Double(n)<=dt*5+1 {
            sequence = min(3,sequence+n)
            if sequence>=3 { until = time+1.8 }
        } else if n==0 && time>until { sequence = 0 }
        total = count
        stamp = time
    }

    func walking(at time: Double) -> Bool { time>=stamp && time<=until }
}
