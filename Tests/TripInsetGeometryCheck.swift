import Foundation

/// Construct packets through the same PiP entry point used by TripMediaFeed,
/// not an independent imitation of the route's geometry.
@main enum TripInsetGeometryCheck {
    static func main() {
        typealias P=TripPiPFrame.Point
        let p=[P(p:.zero,gap:true),P(p:SIMD3(3,1,2),gap:false),P(p:SIMD3(14,2,0),gap:true),
               P(p:SIMD3(15,3,1),gap:false)]
        let cloud=[SIMD3<Double>(2,0,1),SIMD3(4,2,0)]
        let f=TripPiPFrame(path:p,cloud:cloud,caption:"",clock:"12:01:02",cloudWeights:[0.2,0.7])
        let packet=TripInsetPacket(f)
        let connected=RouteMesh.build(p.map(\.p),inset:true)
        let sides=6
        precondition(packet.mesh.center==connected.center && packet.mesh.scale==connected.scale)
        precondition(packet.mesh.faces.count==2*sides*6*4 && connected.faces.count==3*sides*6*4)
        precondition(packet.mesh.start==connected.start && packet.mesh.end==connected.end)
        precondition(packet.points.count==2 && packet.points.map(\.w)==[0.2,0.7])
        let solo=TripInsetPacket(.init(path:[],cloud:[SIMD3(30,20,10)],caption:"",clock:""))
        precondition(solo.path.isEmpty && !solo.mesh.hasRoute && solo.mesh.faces.isEmpty)
        precondition(solo.mesh.center==SIMD3(30,20,10))
        let bad=TripInsetPacket(.init(path:[P(p:.zero,gap:true),P(p:SIMD3(.nan,0,0),gap:false),P(p:SIMD3(3,0,0),gap:false)],cloud:[],caption:"",clock:""))
        precondition(bad.path.count==2 && bad.path[1].gap && bad.mesh.faces.isEmpty)
        let many=Array(repeating:SIMD3<Double>(1,1,1),count:6000)
        let bound=TripInsetPacket(.init(path:p,cloud:many,caption:"",clock:"",canvasWidth:5000))
        precondition(bound.points.count==1600 && bound.width==1428 && bound.height==840)
        var small=f;small.canvasWidth=320
        let min=TripInsetPacket(small)
        precondition(min.width==476 && min.height==280 && min.viewport.visible(min.viewport.local(min.mesh.start)))
        precondition(TripPiPPixels.width(for:180)==640 && TripPiPPixels.width(for:641)==960)
        let expected=[(640,476,280),(960,714,420),(1280,952,560),(1600,1190,700),(1920,1428,840)]
        for (w,pw,ph) in expected {
            var candidate=f;candidate.canvasWidth=w
            let px=TripInsetPacket(candidate)
            precondition(px.width==pw && px.height==ph && px.width*640==476*w && px.height*640==280*w)
            precondition(TripPiPPixels.routeBudget(w)<=640 && TripPiPPixels.cloudBudget(w)<=1600)
        }
        precondition(TripPiPPixels.width(for:Int.max)==1920 && f.canvasWidth==1280)
        let invalid=RouteMesh.build(Array(repeating:SIMD3<Double>(1,2,3),count:900),inset:true,boundedBreaks:[200])
        precondition(invalid.faces.isEmpty && !invalid.hasRoute)
        // Padding is bright but the actual pixels are uniform: not a rendered scene.
        var buffer=Data(repeating:0,count:32*8)
        for y in 0..<8 {for i in 16..<32 {buffer[y*32+i]=255}}
        precondition(!TripScenePlate(width:4,height:8,stride:32,bytes:buffer).hasSceneContrast)
        buffer[2*32+4]=220;buffer[2*32+5]=200
        precondition(TripScenePlate(width:4,height:8,stride:32,bytes:buffer).hasSceneContrast)
        print("PASS original inset shared mesh fit, endpoints, segment break/no bridging, filtered invalid frame, weight retention, cloud-only/no invented route, five exact source sizes, native viewport scale and allocation budgets")
    }
}
