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
}
