import Foundation
import simd

@main struct Handoff {
    static func main() {
        let level = simd_quatd(angle:0,axis:Vector(0,0,1))
        let tilt = simd_quatd(angle:1.2,axis:normalize(Vector(1,0.2,0.1)))
        for pose in [level,tilt] {
            let down = pose.inverse.act(Vector(0,0,-1))
            let acceleration = pose.inverse.act(Vector(0,1,0))/MotionAxes.g
            let (body,world,linear) = MotionAxes.force(user:acceleration,gravity:down,attitude:pose)
            precondition(length(linear-Vector(1,0,0))<1e-8)
            precondition(length(world-MotionAxes.enu(body,attitude:pose))<1e-8)
            precondition(length(MotionAxes.force(user:.zero,gravity:down,attitude:pose).2)<1e-8)
        }
        var history = VisualHistory()
        for i in 0...60 {
            let t = Double(i)/60
            history.record(time:t,point:Vector(t*t,0,0))
        }
        precondition(history.velocity(ending:1)?.x==1)
        history.record(time:1.5,point:Vector(90,0,0))
        precondition(history.velocity(ending:1.5)==nil)
        let token = UUID()
        let stamp = PredictionStamp(generation:token,time:1)
        precondition(stamp.valid(generation:token,sensor:1.1,uptime:1.15,ttl:0.3))
        precondition(!stamp.valid(generation:UUID(),sensor:1.1,uptime:1.15,ttl:0.3))
        precondition(!stamp.valid(generation:token,sensor:1.1,uptime:2,ttl:0.3))
        let origin = Date(timeIntervalSince1970:500)
        var ledger = StepLedger()
        ledger.begin(at:origin)
        ledger.setEnabled(false,at:origin)
        precondition(ledger.consume(total:2,until:origin+1)==0)
        ledger.setEnabled(true,at:origin+1.5)
        precondition(ledger.consume(total:4,until:origin+2)==1)
        precondition(ledger.consume(total:5,until:origin+1)==0)
        precondition(ledger.consume(total:5,until:origin+3)==1)
        ledger.begin(at:origin+10)
        precondition(ledger.consume(total:18,until:origin+9)==0)
        precondition(ledger.consume(total:1,until:origin+11)==1)
        var clock = SessionClock(uptime:10,wall:origin)
        clock.refresh(uptime:11,wall:origin+61)
        let (date,shift) = clock.observe(11.01)
        precondition(abs(date.timeIntervalSince(origin)-61.01)<1e-5 && shift==60)
        precondition(clock.observe(11.02).1==0)
        let moving = GroundObservation.accept(time:1,speed:6,sigma:0.15,course:90,accuracy:2,previous:nil)!
        precondition(abs(moving.velocity!.x-6)<1e-6)
        precondition(!moving.current(at:0.9) && !moving.current(at:3))
        precondition(GroundObservation.accept(time:2,speed:64,sigma:0.1,course:0,accuracy:1,previous:moving)==nil)
        let stopped = GroundObservation.accept(time:2,speed:0.1,sigma:0.1,course:-1,accuracy:-1,previous:moving)
        precondition(stopped?.velocity == Vector.zero)
        let hidden = GroundObservation.accept(time:3,speed:8,sigma:0.1,course:-1,accuracy:-1,previous:stopped)
        precondition(hidden?.velocity == nil && hidden?.speed==8)
        print("PASS motion axes, clock resume, step boundaries, GNSS, visual window and stale callbacks")
    }
}
