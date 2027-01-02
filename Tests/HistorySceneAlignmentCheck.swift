import Foundation

/// Synthetic metre-scale walking samples only. Exercises the production queue /
/// main-actor handoff, including the same seal/reset sequence as restoreCamera.
@main struct HistorySceneAlignmentCheck {
    typealias V = SIMD3<Double>
    typealias F = SIMD3<Float>
    static func nearly(_ a:V,_ b:V)->Bool { ((a-b)*(a-b)).sum()<0.000001 }
    static func first(_ cloud:CloudSnapshot?) -> V {
        let p=cloud!.points.first!
        return V(Double(p.x),Double(p.y),Double(p.z))
    }
    @MainActor static func eventually(_ f:()->Bool,line:Int = #line) async {
        for _ in 0..<600 {
            if f() {return}
            try? await Task.sleep(for:.milliseconds(5))
        }
        preconditionFailure("display worker timeout at line \(line)")
    }
    @MainActor static func main() async throws {
        let store=SceneStore(), trip=UUID()
        let now=ProcessInfo.processInfo.systemUptime
        let raw=V(3,2,1), next=V(-4,1,0), shift=V(20,-8,2)
        let translation=ReviewRigidFrame(shift:shift,yaw:0)!
        precondition(nearly(translation.apply(raw),V(23,-6,3)))
        precondition(ReviewRigidFrame.matched(shift:shift,yaw:0,savedYaw:nil,sawRelocalizing:true,matchingAnchors:1)==nil)
        precondition(ReviewRigidFrame.matched(shift:shift,yaw:0,savedYaw:0,sawRelocalizing:false,matchingAnchors:1)==nil)
        for anchors in [0,2] {precondition(ReviewRigidFrame.matched(shift:shift,yaw:0,savedYaw:0,sawRelocalizing:true,matchingAnchors:anchors)==nil)}
        let transform=ReviewRigidFrame.matched(shift:shift,yaw:.pi/2,savedYaw:.pi/3,sawRelocalizing:true,matchingAnchors:1)!
        let route=transform.apply(raw)
        precondition(nearly(route,V(18,-5,3)) && raw==V(3,2,1))

        // An unresolved restore can seal for display but cannot move it.
        // Submit while the previous capture is in flight: no new AR frame required.
        store.submitAccepted(stamp:now,now:now){([F(raw)],[])}
        store.sealForReview(); store.reset()
        await eventually { store.displaySnapshot != nil }
        precondition(nearly(first(store.displaySnapshot),raw))
        let unmodified=store.displaySnapshot!
        precondition(unmodified.fullCount==0 && unmodified.reviewFrame==nil)
        store.confirmedFrameChange(archive:trip,anchor:"named local map",frame:transform)
        await eventually { store.displaySnapshot?.reviewFrame != nil }
        precondition(nearly(first(store.displaySnapshot),route) && nearly(first(unmodified),raw))
        let basis=store.displaySnapshot!.reviewFrame, rev=store.displaySnapshot!.revision
        store.confirmedFrameChange(archive:trip,anchor:"named local map",frame:transform)
        precondition(store.displaySnapshot?.revision==rev && nearly(first(store.displaySnapshot),route))
        precondition(store.snapshot==nil && store.cameraDisplaySnapshot==nil && !store.recentDepth)

        // Fresh points already use target axes. The verified historical layer
        // accompanies them in orbit only, and its render basis stays constant.
        store.submitAccepted(stamp:now+0.3,now:now+0.3){([],[F(next)])}
        await eventually {store.displaySnapshot?.points.count==2}
        let orbit=store.displaySnapshot!, camera=store.cameraDisplaySnapshot!
        precondition(orbit.reviewFrame==basis && orbit.fullCount==1 && orbit.compactCount==1)
        precondition(camera.points.count==1 && nearly(first(camera),next))
        precondition(store.snapshot?.points.count==1 && nearly(first(store.snapshot),next))
        precondition(orbit.tiles.flatMap{Array($0.range)}==Array(orbit.points.indices))
        let p=orbit.points.last!
        precondition(nearly(V(Double(p.x),Double(p.y),Double(p.z)),route))
        // A lost camera does not synthesize fresh depth. Neither the worker nor
        // its fallback may leak the sealed layer into a different trip.
        store.sealForReview();store.reset()
        await eventually {store.cameraDisplaySnapshot==nil && store.displaySnapshot?.compactCount==2}
        precondition(store.displaySnapshot?.reviewFrame==basis && store.snapshot==nil)
        store.clearAll()
        var n=0;store.onDisplayChange={n+=1}
        store.submitAccepted(stamp:now+1,now:now+1){([],[])}
        await eventually {n>0}
        precondition(store.displaySnapshot==nil)
        store.submitAccepted(stamp:now+2,now:now+2){([F(raw)],[])}
        store.sealForReview()
        store.confirmedFrameChange(archive:trip,anchor:"legacy without yaw",frame:nil)
        let before=n
        store.submitAccepted(stamp:now+3,now:now+3){([],[])}
        await eventually {n>before}
        precondition(store.displaySnapshot==nil)
        precondition(ReviewRigidFrame(shift:V(.nan,0,0),yaw:0)==nil)
        precondition(ReviewRigidFrame(shift:.zero,yaw:.infinity)==nil)

        // Reopen the same immutable saved inputs twice. ARKit y up, -z forward
        // -> session, then the saved sample-boundary rebase, then the *optional*
        // plot rotation. A single position fix must never invent geographic yaw.
        let plot=ReviewRigidFrame.geographicPlot(aligned:true,sessionYaw:-.pi/2,accuracy:3)!
        for (aligned,yaw,accuracy):(Bool,Double?,Double?) in [
            (false,nil,nil),(false,1,1),(true,.nan,2),(true,1,30),(true,1,-1)] {
            precondition(ReviewRigidFrame.geographicPlot(aligned:aligned,sessionYaw:yaw,accuracy:accuracy)==nil)
        }
        precondition(SavedScenePreview.ordinalFrame(sample:nil,through:3) == .unknown)
        precondition(SavedScenePreview.ordinalFrame(sample:0,through:3) == .unknown)
        precondition(SavedScenePreview.ordinalFrame(sample:3,through:3) == .rebase)
        precondition(SavedScenePreview.ordinalFrame(sample:4,through:3) == .recorded)
        precondition(SavedScenePreview.ordinalFrame(sample:nil,through:nil) == .recorded)
        let encoded=try JSONEncoder().encode([F(4,3,-1)])
        func reopen(_ revision:UInt64,_ frame:ReviewRigidFrame?) throws -> CloudSnapshot {
            let observed=try JSONDecoder().decode([F].self,from:encoded)
            // (4,3,-1) - (1,2,1) = (3,1,-2) in ARKit -> (3,2,1) in app.
            return SavedScenePreview.snapshot(points:observed,anchor:F(1,2,1),origin:.zero,yaw:0,
                revision:revision,plot:frame,rebase:transform.apply)!
        }
        let local=try reopen(7,nil), north=try reopen(8,plot), again=try reopen(9,plot)
        precondition(nearly(first(local),route) && nearly(first(north),V(5,18,3)))
        precondition(nearly(first(north),plot.apply(route)) && first(north)==first(again))
        precondition(north.reviewFrame != again.reviewFrame)
        let oversized=CloudSnapshot(revision:1,points:Array(repeating:SIMD4<Float>(1,2,3,0.3),count:10_001)[...],fullCount:0,span:nil)
        precondition(transform.project(oversized,revision:2)?.points.count==4096)
        precondition(transform.project(camera,revision:2)==nil) // no live-point ingestion

        #if CHECK_ARCHIVE_READ
        try archiveAndGate()
        #endif
        print("PASS historical scene: verified rigid transform, duplicate, interruption, camera isolation, no cross-trip leak, local vs geographic axes, archival preview replay and 4096-point cap.")
    }

    #if CHECK_ARCHIVE_READ
    static func archiveAndGate() throws {
        // Real Codable archive/read model and existing quality gate, not a new matcher.
        let raw=TrackingPoint(id:1,timestamp:1,source:.arkitVIO,x:3,y:2,z:1,speed:0,heading:100,
            stepDisplacement:0,headingChange:0,distanceFromStart:4,bearingFromStart:0,cumulativeError:0,
            instantaneousError:nil,residual:0,accResidual:nil,isZUPTActive:false,slamConfidence:"Normal",
            latitude:nil,longitude:nil,gnssAccuracy:nil,gnssAltitude:nil,barometerAltitude:nil,acceleration:nil,
            rotationRate:nil,bleDevices:nil)
        let change=RouteRebase(lastID:1,shift:V(20,-8,2),yaw:.pi/2)
        let trip=TrackingSession(id:UUID(),metadata:.init(startTime:Date(timeIntervalSince1970:1),
            recordingMode:"test",timeInterval:1,spaceInterval:1,initialLatitude:nil,initialLongitude:nil,
            initialBarometerAlt:nil),points:[raw],totalDistance:4,rebase:change)
        let data=try JSONEncoder().encode(trip)
        for _ in 0...1 {
            let trip=try JSONDecoder().decode(TrackingSession.self,from:data)
            let p=trip.preview(trip.points[0])
            let cloud=SavedScenePreview.snapshot(points:[F(3,1,-2)],anchor:.zero,origin:.zero,yaw:0,revision:1,
                                                   rebase:trip.rebase!.apply)
            precondition(nearly(V(p.x,p.y,p.z),first(cloud)))
            precondition(trip.points[0].x==3 && trip.points[0].y==2 && trip.geoReference==nil)
        }
        var lock=RouteLock()
        func observe(_ t:Double,_ normal:Bool,_ mapped:Bool,_ features:Int,_ name:String)->V? {
            lock.resolve(expected:"saved",observed:name,time:t,launched:1,normal:normal,origin:.zero,
                         camera:V(1,0,0),anchor:.zero,mapped:mapped,age:0.02,features:features)
        }
        for (span,(normal,mapped,features,name)) in [
            (true,true,2,"saved"),(true,false,60,"saved"),(false,true,60,"saved"),(true,true,60,"wrong")
        ].enumerated() {
            for i in 0..<32 {precondition(observe(1+Double(span)+Double(i)/50,normal,mapped,features,name)==nil)}
        }
        var result:V?
        for i in 0...30 {result=observe(6+Double(i)/50,true,true,60,"saved")}
        precondition(result==V(1,0,0))
        print("PASS real TrackingSession reopen/preview leaves raw coordinates unchanged; quality, mapping, lock loss and wrong-anchor checks reject until stable.")
    }
    #endif
}
