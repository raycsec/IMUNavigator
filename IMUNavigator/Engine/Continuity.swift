import Foundation
import CoreLocation
import CoreMotion
import UIKit

final class Continuity {
    private var session: CLBackgroundActivitySession?
    private let history = CMPedometer()
    private let backup = DispatchQueue(label:"com.raysec.recorder",qos:.utility)
    private var token = UUID()
    private var coveredUntil = Date.distantPast
    private var lastQuery = Date.distantPast

    func begin(_ id: UUID, allowed: Bool) {
        token = id
        lastQuery = .distantPast
        if allowed { session = CLBackgroundActivitySession() }
    }

    func finish() {
        session?.invalidate()
        session = nil
        token = UUID()
    }

    func background() {
        guard UserDefaults.standard.bool(forKey:"accelerometerBackup"),
              CMSensorRecorder.isAccelerometerRecordingAvailable(),coveredUntil < Date() else { return }
        coveredUntil = Date().addingTimeInterval(1800)
        backup.async { CMSensorRecorder().recordAccelerometer(forDuration:1800) }
        Diagnostics.shared.event("backup.armed",["duration_s":"1800"])
    }



    func recover(from: Date, to: Date, riding: Bool, distance: @escaping (Double) -> Void) {
        let start = max(from,lastQuery)
        let duration = to.timeIntervalSince(start)
        guard duration>=1,duration<43200 else { return }
        lastQuery = to
        let id = token
        if !riding && CMPedometer.isDistanceAvailable() {
            history.queryPedometerData(from:start,to:to) { [weak self] data,_ in
                let meters = data?.distance?.doubleValue ?? 0
                let steps = data?.numberOfSteps.intValue ?? 0
                DispatchQueue.main.async {
                    guard let self,self.token == id else { return }
                    let valid = steps>0 && meters>0 && meters<=duration*5
                    Diagnostics.shared.event("recovery.pedometer",["seconds":String(duration),"steps":String(steps),"meters":String(meters),"accepted":String(valid)])
                    if valid { distance(meters) }
                }
            }
        }
        guard coveredUntil>start, UserDefaults.standard.bool(forKey:"accelerometerBackup") else { return }
        let end = min(to,coveredUntil)
        backup.async {
            guard let list = CMSensorRecorder().accelerometerData(from:start,to:end) else {
                Diagnostics.shared.event("recovery.acceleration.unavailable",["record":id.uuidString])
                return
            }
            var count = 0
            var energy = 0.0
            var peak = 0.0
            var iterator = NSFastEnumerationIterator(list)
            while let sample = iterator.next() as? CMRecordedAccelerometerData {
                let a = sample.acceleration
                let norm = abs(sqrt(a.x*a.x+a.y*a.y+a.z*a.z)-1)*9.80665
                energy += norm*norm
                peak = max(peak,norm)
                count += 1
            }
            Diagnostics.shared.event("recovery.acceleration",["record":id.uuidString,"samples":String(count),"peak":String(peak),"rms":String(sqrt(energy/Double(max(count,1))))])
        }
    }
}
