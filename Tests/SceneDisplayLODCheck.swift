import Foundation
import simd

@main struct SceneDisplayLODCheck {
    static func view(_ distance:Float,width:Int=640,height:Int=360, x:Float=0)->OrbitViewport {
        .init(eye:SIMD3(x,0,distance),right:SIMD3(1,0,0),up:SIMD3(0,1,0),back:SIMD3(0,0,1),
              tanX:0.8,tanY:0.45,width:width,height:height)
    }
    static func main() {
        var history=SceneHistory()
        let window=SceneWindow(slam:10,cloud:10), repeatPoint=SIMD3<Float>(1,0,0)
        for t in 0..<120 {
            history.add([repeatPoint,SIMD3(Float(t+10),0,0)],stamp:Double(t),now:Double(t),window:window)
        }
        let src=history.snapshots(revision:1), full=src.full!, all=src.display!
        precondition(all.retainedSpan==119 && full.retainedSpan==9 && all.compactCount>0 && all.fullCount==full.points.count)
        let fresh=Set(full.points.map { SIMD3($0.x,$0.y,$0.z) })
        let old=Set(all.points.dropFirst(all.fullCount).map { SIMD3($0.x,$0.y,$0.z) })
        precondition(fresh.isDisjoint(with:old) && old.count==all.compactCount)
        history.advance(to:140,window:window)
        let aged=history.snapshots(revision:2)
        precondition(aged.full==nil && aged.display?.compactCount==aged.display?.points.count && aged.display?.retainedSpan==119)
        history=SceneHistory()
        precondition(history.snapshots(revision:3).display==nil)

        let split=SceneWindow(slam:10,cloud:20)
        history.add([SIMD3(3,3,3)],stamp:0,now:0,window:split)
        history.add([SIMD3(7,7,7)],stamp:0,now:0,window:split,landmark:true)
        history.advance(to:12,window:split)
        let two=history.snapshots(revision:4)
        precondition(two.full?.points.count==1 && two.display?.points.count==2 && two.display?.compactCount==1)
        precondition(two.full?.points.first?.x==3 && two.old?.points.first?.x==7)
        var samples=[SIMD4<Float>](); samples.reserveCapacity(128*128*8)
        for block in 0..<8 {
            for z in 0..<128 { for x in 0..<128 {
                samples.append(SIMD4(Float(x)/127*2-1+Float(block)*20,0,Float(z)/127*2-1,1))
            }}
        }
        let snapshot=CloudSnapshot(revision:20,points:samples)
        let near=view(2.5), far=view(18)
        let pick:(OrbitViewport)->SceneDisplayLOD.Result = { v in
            SceneDisplayLOD.select(snapshot,center:.zero,scale:1,view:v,limit:12_000)
        }
        let a=pick(near), b=pick(far), away=pick(view(2.5,x:400))
        precondition(a.indices.count>b.indices.count && !b.indices.isEmpty && away.indices.isEmpty && away.visitedPoints==0)
        precondition(a.visibleTiles<snapshot.tiles.count && a.visitedPoints<samples.count/4)
        for i in a.indices {
            let p=samples[i], n=SIMD3<Float>(p.x,p.z,-p.y)
            precondition(near.visible(near.local(n)))
        }
        precondition(Set(a.indices).count==a.indices.count && a.indices.count<=12000 && snapshot.points.elementsEqual(samples))
        let crossing=near.clip(SIMD3(-10,0,0),SIMD3(10,0,0))!
        precondition(crossing.0>0 && crossing.1<1 && crossing.1>crossing.0)
        precondition(near.clip(SIMD3(100,1,0),SIMD3(101,0,0))==nil)
        let route=(0..<4000).map { i in SIMD3<Double>(Double(i)/1000,0,0.003*sin(Double(i)*0.02)) }
        let overview=RouteMesh.build(route,inset:false)
        let narrow=RouteMesh.build(route,inset:false,viewport:view(0.3,x:0.35))
        let empty=RouteMesh.build(route,inset:false,viewport:view(0.3,x:10))
        precondition(!narrow.faces.isEmpty && narrow.faces.count<overview.faces.count && empty.faces.isEmpty)
        precondition(narrow.center==overview.center && narrow.scale==overview.scale && narrow.end==overview.end)
        let t=ProcessInfo.processInfo.systemUptime
        var count=0
        for i in 0..<80 { count+=pick(view(2.5,x:Float(i)*0.004)).indices.count }
        let dt=ProcessInfo.processInfo.systemUptime-t
        print("PASS input=\(samples.count), near=\(a.indices.count), far=\(b.indices.count), visited=\(a.visitedPoints), offscreen=\(away.indices.count), source unchanged.")
        print("80 visible-slice preparations wall_ms=\(dt*1000) selected=\(count); selected position bytes \(a.indices.count*16), original bytes \(samples.count*16); GPU frame time not measured.")
    }
}
