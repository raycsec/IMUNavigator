import Foundation
@main enum TripAutoDisplayCheck {
    typealias A=TripAutomaticReturn
    static func main() {
        let p=SIMD3<Double>(2,0,0),x=UUID(),y=UUID()
        let catalog=A.maps(endpoint:true,slots:[2,0,2,8],preferred:.waypoint(2))
        precondition(catalog == [.waypoint(2),.endpoint,.waypoint(0)])
        var pass=A.Search(catalog)
        precondition(pass.current == .waypoint(2) && pass.finish() == .scan(.endpoint))
        precondition(pass.finish(point:p,index:15) == .scan(.waypoint(0)))
        precondition(pass.finish() == .scan(.endpoint))
        precondition(pass.finish(point:p,index:15) == .accept && pass.current==nil)
        for (end,index) in [(p,18),(p+SIMD3(1,0,0),15)] {
            var conflict=A.Search([.endpoint,.waypoint(0)])
            precondition(conflict.finish(point:p,index:15) == .scan(.waypoint(0)))
            precondition(conflict.finish(point:end,index:index) == .unavailable)
        }
        var vanished=A.Search([.endpoint,.waypoint(0)])
        precondition(vanished.finish(point:p,index:15) == .scan(.waypoint(0)) && vanished.finish() == .scan(.endpoint))
        precondition(vanished.finish() == .unavailable)
        var single=A.Search([.endpoint]),empty=A.Search([])
        precondition(single.finish(point:p,index:0) == .accept && empty.finish() == .unavailable)
        let points: [SIMD3<Float>] = (0..<35).map { (i: Int) -> SIMD3<Float> in
            let column = i % 7 - 3, row = i / 7 - 2
            let x: Float = Float(column) / 3 + 0.0001
            let y: Float = Float(row) / 3 + 0.01
            return SIMD3<Float>(x,y,2)
        }
        func ids(_ n:Int,_ start:Int=0)->[UInt64] { (start..<(start+n)).map { UInt64($0) } }
        let support=HistorySceneSupport(points,identifiers:ids(35))
        func visible(_ cloud:[SIMD3<Float>],_ list:[UInt64],eye:SIMD3<Float> = .zero)->Bool {
            support.supports(cloud,identifiers:list,eye:eye,right:SIMD3(1,0,0),up:SIMD3(0,1,0),forward:SIMD3(0,0,1))
        }
        let jitter=points.enumerated().map { $0.element+SIMD3($0.offset.isMultiple(of:2) ? -0.0002 : 0,0,0) }
        precondition(!visible(points,ids(35)) && !visible(jitter,ids(35)) && !visible(jitter,ids(35,100)))
        let distinct: [SIMD3<Float>] = points.prefix(8).map { $0+SIMD3<Float>(0,0,0.8) }
        let combined: [SIMD3<Float>] = points + distinct
        precondition(!visible(combined,ids(35)+ids(8)) && !visible(combined,ids(35)+Array(repeating:90,count:8)))
        let clustered=(0..<8).map { SIMD3<Float>(Float($0%2)*0.002,Float($0/2)*0.002,2.8) }
        precondition(!visible(points+clustered,ids(43)) && !visible(combined,ids(41)))
        precondition(visible(combined,ids(43)) && !visible(combined,ids(43),eye:SIMD3(10,0,0)))
        precondition(!visible(distinct,ids(8,100)) && !visible(Array(repeating:points[0],count:100),ids(100)))
        precondition(!HistorySceneSupport.textured(width:640,height:480) { _,_ in 30 })
        precondition(HistorySceneSupport.textured(width:640,height:480) { x,y in UInt8((x+y)%256) &* 9 })
        let end=SIMD3<Double>(3,0,0)
        precondition(A.onLeg(SIMD3(1.6,0.4,0.2),from:.zero,to:end))
        for off in [SIMD3<Double>(1.6,5,0),SIMD3(1.6,0,3),SIMD3(9,0,0)] { precondition(!A.onLeg(off,from:.zero,to:end)) }
        func fresh(_ now:Double,_ t:Double,_ fg:Bool=true,_ cam:Bool=true,_ walk:Bool=true)->Bool {
            A.freshMap(now:now,frame:t,foreground:fg,camera:cam,walkingAllowed:walk)
        }
        precondition(fresh(1.1,1) && !fresh(1.4,1) && !fresh(1,1.2) && !fresh(.nan,1) && !fresh(1,.infinity))
        precondition(!fresh(1.1,1,false) && !fresh(1.1,1,true,false) && !fresh(1.1,1,true,true,false))
        precondition(A.display(request:x,accepted:x,returning:true,fresh:true,searching:false) == .found)
        precondition(A.display(request:x,accepted:x,returning:false,fresh:true,searching:false) == .notFound)
        precondition(A.display(request:x,accepted:x,returning:true,fresh:false,searching:false) == .notFound)
        precondition(A.display(request:x,accepted:x,returning:true,fresh:true,searching:true) == .notFound)
        precondition(A.display(request:x,accepted:y,returning:true,fresh:true,searching:false) == .notFound)
        precondition(A.display(request:x,accepted:nil,returning:false,fresh:false,searching:true) == .waiting)
        precondition(A.display(request:nil,accepted:nil,returning:true,fresh:true,searching:false) == nil)
        print("PASS synthetic historical search, verification, archive echo/ID/jitter, fresh camera texture, ordered corridor and stale receipt")
    }
}
