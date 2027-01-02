import Foundation

@main struct ActivityCheck {
    static func main() throws {
        typealias Snapshot = NavigationReadout
        func make(_ angle:Double, _ next:SIMD3<Double>? = nil, _ background:Bool = false) -> Snapshot {
            Snapshot(phase:.fusion,started:.distantPast,background:background,distance:250.6,speed:1.5,
                     height:5,heading:angle,leg:Snapshot.Leg(delta:next,localHeading:angle),transit:false,source:"VIO")
        }
        let north = make(359.9), east = make(90), south = make(180)
        precondition(north.cardinal=="北" && north.degrees=="0°" && east.cardinal=="东" && south.cardinal=="南")
        let right = make(350,SIMD3(2,2,2)), left = make(90,SIMD3(0,3,4))
        precondition(right.leg?.instruction=="右转 55°" && left.leg?.instruction=="左转 90°")
        precondition(left.leg?.distance==5 && make(0,SIMD3(0,0,-2)).leg?.instruction=="向下")
        var throttle = ActivityCadence()
        precondition(throttle.accept(north,at:0))
        precondition(!throttle.accept(make(2),at:1.2))
        precondition(throttle.accept(east,at:1.3))
        precondition(!throttle.accept(left,at:1.4))
        precondition(throttle.accept(left,at:2.4))
        precondition(throttle.accept(make(90,nil,true),at:2.5,force:true))
        try assertRenewals()
        let bytes = try JSONEncoder().encode(left)
        let decoded = try JSONDecoder().decode(Snapshot.self,from:bytes)
        precondition(bytes.count<1024 && left==decoded)
        var approximate = left
        approximate.heightUncertain = true
        let afterGap = try JSONDecoder().decode(Snapshot.self,from:JSONEncoder().encode(approximate))
        precondition(afterGap.heightUncertain == true && decoded.heightUncertain == nil)
        typealias Feed = Snapshot.CameraFeed
        for now in [10.0,10.4,10.99] {
            precondition(Feed.state(recording:true,foreground:true,camera:true,interrupted:false,lastFrame:10,now:now) == .receiving)
            precondition(Feed.state(recording:true,foreground:true,camera:true,interrupted:true,lastFrame:10,now:now) == .interrupted)
            precondition(Feed.state(recording:true,foreground:false,camera:true,interrupted:false,lastFrame:10,now:now) == .paused)
        }
        precondition(Feed.state(recording:false,foreground:true,camera:false,interrupted:false,lastFrame:10,now:10) == .idle)
        for t in [8.0,11.0,Double.nan,Double.infinity] {
            precondition(Feed.state(recording:true,foreground:true,camera:true,interrupted:false,lastFrame:10,now:t) == .waiting)
        }
        let now=Date(timeIntervalSince1970:10_000)
        var latest = north
        latest.speedAvailable = true
        latest.speedValidUntil = now.addingTimeInterval(1)
        precondition(latest.speedText(at:now,stale:false) == "1.5 m/s")
        precondition(latest.speedText(at:now.addingTimeInterval(1),stale:false) == "等待更新")
        precondition(latest.speedText(at:now,stale:true) == "等待更新")
        latest.speedEstimated = true
        precondition(latest.speedText(at:now,stale:false) == "≈1.5 m/s")
        latest.speedAvailable = false
        latest.speedValidUntil = nil
        precondition(latest.speedText(at:now,stale:false) == "待测速")
        precondition(latest.speedText(at:now,stale:true) == "待测速")
        latest.speedExpired = true
        precondition(latest.speedText(at:now,stale:false) == "等待更新")
        let ended = Snapshot(phase:.ended,started:now,background:false,distance:0,speed:0,height:0,
                             heading:nil,leg:nil,transit:true,source:"INS",speedAvailable:true)
        precondition(ended.speedText(at:now,stale:false) == "—") // including legacy encoded zero at finish
        let stop = Snapshot(phase:.still,started:now,background:false,distance:0,speed:0,height:0,
                            heading:nil,leg:nil,transit:true,source:"GNSS",speedAvailable:true)
        precondition(stop.speedText(at:now,stale:false) == "0.0 km/h")
        precondition(decoded.speedValidUntil == nil && decoded.speedExpired == nil && decoded.speedText(at:now,stale:false) == "1.5 m/s")
        let expired = try JSONDecoder().decode(Snapshot.self,from:JSONEncoder().encode(latest))
        precondition(expired.speedText(at:now,stale:false) == "等待更新")
        print("PASS shared widget speed: fresh, expired, estimated, missing, confirmed zero, stopped recording and legacy state")
        precondition(Snapshot.staleDate(wall:now,uptime:120,lastSample:115) == now.addingTimeInterval(13))
        precondition(Snapshot.staleDate(wall:now.addingTimeInterval(3),uptime:123,lastSample:115) == now.addingTimeInterval(13))
        precondition(Snapshot.staleDate(wall:now,uptime:120,lastSample:20) == now)
        precondition(Snapshot.staleDate(wall:now,uptime:120,lastSample:121) == now)
        precondition(Snapshot.staleDate(wall:now,uptime:120,lastSample:.nan) == now)
        precondition(Snapshot.decimal(-0.01,signed:true) == "0.0" && Snapshot.decimal(-0.14) == "-0.1")
        precondition(Snapshot.decimal(Double.infinity) == nil && Snapshot.decimal(nil) == nil)
        precondition(Snapshot.smallDistance(.infinity) == "—" && Snapshot.smallDistance(-1) == "—")
        print("PASS stale deadline preserved across lifecycle updates, bounded display and negative zero")
        print("PASS live activity state, cardinal, return legs, height and update cadence")
    }
    static func assertRenewals() throws {
        let origin = Date(timeIntervalSince1970:50_000)
        func wall(_ t:Double) -> Date { origin.addingTimeInterval(t) }
        func make(_ t:Double, _ value: Double? = 0, phase:NavigationReadout.Phase = .riding,
                  ttl:Double = 2) -> NavigationReadout {
            NavigationReadout(phase:phase,started:origin,background:false,distance:0,speed:value ?? 0,
                height:0,heading:nil,leg:nil,transit:true,source:"GNSS",speedAvailable:value != nil,
                speedEstimated:false,speedValidUntil:value.map { _ in wall(t+ttl) },speedExpired:false,
                speedMeasuredAt:value.map { _ in wall(t) },motionValidUntil:wall(18))
        }
        var gate = ActivityCadence()
        for i in 0...12 {
            let t=Double(i), reading=make(t)
            precondition(gate.accept(reading,at:t,wall:wall(t))) // new 1 Hz stop measurements, unchanged zero
            precondition(!gate.accept(reading,at:t+0.75,wall:wall(t+0.75))) // callback replay
            precondition(reading.snapshotDeadline(at:wall(t)) == wall(t+2))
        }
        let last = make(12)
        precondition(last.speedText(at:wall(13.99),stale:false) == "0.0 km/h")
        precondition(last.speedText(at:wall(14),stale:false) == "等待更新")
        let decoded=try JSONDecoder().decode(NavigationReadout.self,from:JSONEncoder().encode(last))
        precondition(decoded.speedMeasuredAt == wall(12) && decoded.speedValidUntil == wall(14))
        let missing=make(12,nil)
        precondition(gate.accept(missing,at:12.01,wall:wall(12.01))) // withdrawal ignores 1 s gate
        precondition(missing.speedText(at:wall(12.01),stale:false) == "待测速" && missing.speedMeasuredAt == nil)
        precondition(gate.accept(make(12.02),at:12.02,wall:wall(12.02))) // genuinely new permission/observation
        let error=make(12.03,7,phase:.storage)
        precondition(gate.accept(error,at:12.03,wall:wall(12.03)))
        precondition(!error.carriesSpeed && error.speedText(at:wall(12.04),stale:false) == "—")
        precondition(error.snapshotDeadline(at:wall(12.04)) == nil)
        var localGate=ActivityCadence(), count=0
        for i in 0...100 {
            let t=Double(i)/100
            if localGate.accept(make(t,1,phase:.fusion,ttl:0.6),at:t,wall:wall(t)) { count += 1 }
        }
        precondition(count == 3) // not a 100 Hz widget pipeline
        var noPose=make(2); noPose.motionValidUntil=wall(1)
        precondition(noPose.snapshotDeadline(at:wall(2)) == wall(4))
        var shortPose=make(2); shortPose.motionValidUntil=wall(2.5)
        precondition(shortPose.snapshotDeadline(at:wall(2)) == wall(2.5))
        var reason=make(24,nil)
        reason.speedMissingReason="无有效机身标定，无法估算速度变化"
        precondition(!reason.carriesSpeed && reason.speedText(at:wall(24),stale:false)==reason.speedMissingReason)
        var cabin = make(25), earth = make(25.01)
        cabin.speedFrameLabel="乘车场景相对速度"; earth.speedFrameLabel="地速"
        var frames = ActivityCadence()
        precondition(frames.accept(cabin,at:25,wall:wall(25)))
        // A numerically identical zero changes reference, so bypass debounce.
        precondition(frames.accept(earth,at:25.01,wall:wall(25.01)))
        let restored = try JSONDecoder().decode(NavigationReadout.self,from:JSONEncoder().encode(cabin))
        precondition(restored.speedFrameLabel==cabin.speedFrameLabel && restored.speedText(at:wall(27),stale:false)=="等待更新")
        print("PASS 1 Hz same-speed renewal, original observation time, hard deadline, instant withdrawal and storage failure, bounded local cadence")
    }
}
