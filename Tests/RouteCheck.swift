import Foundation
import simd

@main struct RouteCheck {
    static func main() {
        var route = RouteRecovery()
        let path = (0..<5000).map { Vector(Double($0)/10,0,0) }
        let end = Vector(500,0,0)
        let compact = RouteRecovery.bounded(path,end:end)
        precondition(compact.count<=3072 && compact.first==path.first && compact.last==end)
        var bend = path
        bend[2111].z = 8
        let simplified = RouteRecovery.reduce(bend,limit:120) { $0 }
        precondition(simplified.count==120 && simplified.contains(bend[2111]))
        precondition(simplified.first==path.first && simplified.last==path.last)
        route.begin(compact)
        for i in (0...500).reversed() { route.advance(to:Vector(Double(i),0,0)) }
        precondition(route.target == nil)
        route.begin([.zero,Vector(2,0,3),Vector(2,0,0)])
        route.advance(to:Vector(2,0,0))
        precondition(route.target == Vector(2,0,3))
        let aisle = (0...100).map { Vector(Double($0)/10,0,0) }
        route.begin(aisle)
        route.advance(to:Vector(10,0,0))
        precondition(abs(route.distanceLeft-10)<0.001 && (route.target?.x ?? 10)<7.5)
        route.advance(to:Vector(8,0,0))
        precondition(abs(route.distanceLeft-8)<0.001)
        route.begin(aisle)
        route.advance(to:Vector(10,0,0))
        for i in (0...100).reversed() { route.advance(to:Vector(Double(i)/10,1.1,0)) }
        precondition(route.target==Vector.zero && abs(route.distanceLeft-1.1)<0.001)
        route.advance(to:.zero)
        precondition(route.target==nil)
        for offset in [Vector(0,1.1,3),Vector(0,2.1,0)] {
            route.begin(aisle)
            route.advance(to:Vector(10,0,0))
            for i in (0...100).reversed() { route.advance(to:Vector(Double(i)/10,0,0)+offset) }
            precondition((route.target?.x ?? 0)>8 && route.distanceLeft>15)
        }
        route.begin(aisle)
        route.advance(to:Vector(8.5,0,0))
        route.advance(to:Vector(10,0,0))
        let before = route.target!
        func transform(_ v: Vector) -> Vector { Vector(-v.y+4,v.x+2,v.z+3) }
        route.rebase(transform)
        precondition(route.target==transform(before))
        for i in (0...100).reversed() { route.advance(to:transform(Vector(Double(i)/10,0,0))) }
        precondition(route.target==nil && route.distanceLeft==0)
        route.begin([.zero,Vector(0,0,3),Vector(1,0,3)])
        route.advance(to:.zero)
        precondition(route.target==Vector(1,0,3))
        var lock = RouteLock()
        func align(_ t: Double, _ name: String?, normal: Bool=true) -> Vector? {
            lock.resolve(expected:"end",observed:name,time:t,launched:1,normal:normal,
                         origin:end,camera:Vector(7,2,3),anchor:Vector(6,2,3))
        }
        precondition(align(0,"end")==nil)
        for i in 0..<20 { precondition(align(1+Double(i)/50,"end")==nil) }
        precondition(align(1.4,"other")==nil)
        for i in 0..<20 { precondition(align(1.5+Double(i)/50,"end")==nil) }
        precondition(align(1.91,"end",normal:false)==nil)
        var result: Vector?
        for i in 0...25 { result = align(2+Double(i)/50,"end") }
        precondition(result==Vector(501,0,0) && align(21,"end")==nil)
        var navigation = Navigation()
        navigation.distance = 500
        navigation.relock(result!)
        precondition(navigation.position==result && navigation.distance==500)
        var timeline = LocalTimeline()
        for i in 0...40 { timeline.sample(Vector(Double(i),0,0),at:Double(i)/10) }
        precondition(abs(timeline.location(at:2.25)!.x-22.5)<1e-8)
        timeline.sample(.zero,at:10)
        precondition(timeline.location(at:2.25)==nil && timeline.location(at:9.95)==nil)
        print("PASS endpoint reverse path, corridor offset, rebase, height, anchor identity, interrupted matching, timeout, relock and timestamp alignment")
    }
}
