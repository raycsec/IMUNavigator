import Foundation
import simd

nonisolated struct ScanWindow {
    typealias Position = SIMD3<Float>
    private var stamps = [Double](repeating:-.infinity,count:12)
    private var anchor: Position?
    private var clock = -Double.infinity
    private var latestFrame = -Double.infinity
    private var latestSample = -Double.infinity
    private var mapped = false
    private var stableStart = Double.infinity
    private var stableFrames = 0
    private(set) var seconds = 20.0
    private(set) var count = 0

    var progress: Double {
        let ready = mapped && clock-latestSample<0.5
        return min(ready ? 1 : 0.85,Double(count)/10)
    }

    var nextExpiry: Double? {
        guard count>0 else { return nil }
        var next = progress>0.85 ? latestSample+0.5 : Double.infinity
        for stamp in stamps where stamp.isFinite { next = min(next,stamp+seconds) }
        return next
    }

    private mutating func clearCoverage() {
        for i in stamps.indices { stamps[i] = -.infinity }
        count = 0
        mapped = false
        stableFrames = 0
        anchor = nil
        latestSample = -.infinity
    }

    mutating func reset() {
        clearCoverage()
        latestFrame = -.infinity
        clock = -.infinity
    }

    mutating func advance(to now:Double,seconds duration:Double? = nil) {
        guard now.isFinite,now>=clock else { return }
        clock = now
        let next = duration.flatMap { $0.isFinite ? min(120,max(10,$0)) : nil } ?? seconds
        // Expire against the old duration before extending a paused window.
        let span = min(seconds,next)
        seconds = next
        guard count>0 else { return }
        for i in stamps.indices where stamps[i].isFinite && stamps[i]+span<=now {
            stamps[i] = -.infinity
            count -= 1
        }
        if count==0 { clearCoverage() }
    }

    private func fresh(_ time:Double,at now:Double) -> Bool {
        now.isFinite && now>=clock && time>=0 && time<=now && now-time<0.25
    }

    mutating func observe(time:Double,now:Double,seconds:Double,position:Position,
                          direction:Position,stable:Bool,mapped:Bool,relocalizing:Bool = false) {
        advance(to:now,seconds:seconds)
        guard fresh(time,at:now),time>latestFrame else { return }
        latestFrame = time
        if relocalizing { clearCoverage(); return }
        guard stable,length_squared(position).isFinite else { stableFrames = 0; return }
        if let anchor,length_squared(position-anchor)>4 { clearCoverage() }
        guard length_squared(direction).isFinite,hypot(direction.x,direction.z)>0.45 else {
            stableFrames = 0
            return
        }
        if anchor==nil { anchor = position }
        let azimuth = atan2(Double(direction.x),Double(direction.z)) + .pi
        let sector = Int(floor(azimuth*6 / .pi)) % stamps.count
        if !stamps[sector].isFinite { count += 1 }
        stamps[sector] = time
        if time-latestSample>0.15 || !mapped { stableFrames = 0 }
        if mapped {
            if stableFrames==0 { stableStart = time }
            stableFrames = min(12,stableFrames+1)
        }
        latestSample = time
        self.mapped = mapped
    }

    mutating func canSave(time:Double,now:Double,position:Position,stable:Bool,mapped:Bool,
                          automatic:Bool = false,features:Int = 0) -> Bool {
        advance(to:now)
        guard fresh(time,at:now),time>=latestFrame,time-latestSample<0.5,
              stable,mapped,let anchor,length_squared(anchor-position)<=4 else { return false }
        if !automatic { return progress>=1 }
        return self.mapped && features>=40 && stableFrames>=12 &&
               latestSample-stableStart>=0.6 && now-latestSample<0.25
    }
}
