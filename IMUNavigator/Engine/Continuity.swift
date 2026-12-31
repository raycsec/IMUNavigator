import Foundation
import CoreLocation
import CoreMotion
import UIKit

private final class RecoveryBatch {
    let id: UUID
    var lastQuery = Date.distantPast
    private var pending = [UUID:CMPedometer]()
    private var completion: ((Double) -> Void)?
    private var extra = 0.0

    init(_ id: UUID) { self.id = id }

    func query(from start: Date, to end: Date, distance: @escaping (Double) -> Void) {
        let request = UUID()
        let reader = CMPedometer()
        let duration = end.timeIntervalSince(start)
        pending[request] = reader
        reader.queryPedometerData(from:start,to:end) { [weak self] data,_ in
            let meters = data?.distance?.doubleValue ?? 0
            let steps = data?.numberOfSteps.intValue ?? 0
            DispatchQueue.main.async {
                guard let self, self.pending.removeValue(forKey:request) != nil else { return }
                let valid = steps>0 && meters>0 && meters<=duration*5
                let finalizing = self.completion != nil
                Diagnostics.shared.event("recovery.pedometer",[
                    "record":self.id.uuidString, "seconds":String(duration),
                    "steps":String(steps), "meters":String(meters),
                    "accepted":String(valid), "finalizing":String(finalizing)
                ])
                if valid {
                    if finalizing { self.extra += meters }
                    else { distance(meters) }
                }
                if self.pending.isEmpty { self.complete() }
            }
        }
    }

    func finish(_ done: @escaping (Double) -> Void) {
        completion = done
        guard !pending.isEmpty else { complete(); return }
        // Keep this batch alive independently of the next recording.
        DispatchQueue.main.asyncAfter(deadline:.now()+3) { [self] in
            guard completion != nil else { return }
            Diagnostics.shared.event("recovery.timeout",[
                "record":id.uuidString,"pending":String(pending.count)
            ],sync:true)
            pending.removeAll()
            complete()
        }
    }

    private func complete() {
        guard let done = completion else { return }
        completion = nil
        done(extra)
    }
}

final class Continuity {
    private var session: CLBackgroundActivitySession?
    var hasLocationSession: Bool { session != nil } // Held, not a promise of execution.
    private var batch: RecoveryBatch?
    private let backup = DispatchQueue(label:"com.raysec.recorder",qos:.utility)
    private var coveredUntil = Date.distantPast

    func begin(_ id: UUID, allowed: Bool) {
        batch = RecoveryBatch(id)
        setBackgroundEnabled(allowed)
    }

    func setBackgroundEnabled(_ enabled: Bool) {
        if enabled && batch != nil {
            if session == nil { session = CLBackgroundActivitySession() }
        } else {
            session?.invalidate()
            session = nil
        }
    }

    func finish(completion: @escaping (Double) -> Void) {
        setBackgroundEnabled(false)
        let finishing = batch
        batch = nil
        guard let finishing else { completion(0); return }
        finishing.finish(completion)
    }

    func background() {
        guard UserDefaults.standard.bool(forKey:"accelerometerBackup"),
              CMSensorRecorder.isAccelerometerRecordingAvailable(),coveredUntil < Date() else { return }
        coveredUntil = Date().addingTimeInterval(1800)
        backup.async { CMSensorRecorder().recordAccelerometer(forDuration:1800) }
        Diagnostics.shared.event("backup.armed",["duration_s":"1800"])
    }

    func recover(from: Date, to: Date, riding: Bool, distance: @escaping (Double) -> Void) {
        guard let batch else { return }
        let start = max(from,batch.lastQuery)
        let duration = to.timeIntervalSince(start)
        guard duration>=1,duration<43200 else { return }
        batch.lastQuery = to
        let id = batch.id
        if !riding && CMPedometer.isDistanceAvailable() {
            batch.query(from:start,to:to,distance:distance)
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
