import Foundation
import simd

@main struct RouteCheck {
    static func checkEndpointLock() {
        var gate = RouteLock()
        let origin = Vector(5,8,1)
        let anchor = Vector(20,-4,-2)
        let delta = Vector(0.25,0.4,-0.2)
        func observe(_ t:Double,_ offset:Vector,normal:Bool = true,mapped:Bool = true,
                     age:Double = 0.02,rate:Double = 0.2,features:Int = 60,name:String = "expected") -> Vector? {
            gate.resolve(expected:"expected",observed:name,time:t,launched:1,normal:normal,
                         origin:origin,camera:anchor+offset,anchor:anchor,endpoint:true,
                         mapped:mapped,age:age,rotationSpeed:rate,features:features)
        }
        func reject(_ start:Double,_ sample:(Double) -> Vector?) {
            for i in 0..<30 { precondition(sample(start+Double(i)/50)==nil) }
        }
        reject(1) { observe($0,Vector(2.51,0,0)) }
        reject(2) { observe($0,Vector(0,0,3)) }
        reject(3) { observe($0,delta,mapped:false) }
        reject(4) { observe($0,delta,age:0.3) }
        reject(5) { observe($0,delta,rate:1.7) }
        reject(6) { observe($0,delta,features:19) }
        reject(7) { observe($0,delta,name:"other") }
        for i in 0..<20 { precondition(observe(8+Double(i)/50,delta)==nil) }
        precondition(observe(8.4,delta,normal:false)==nil)
        for i in 0..<20 { precondition(observe(8.42+Double(i)/50,delta)==nil) }
        guard let point = observe(8.84,delta) else { preconditionFailure("Missing stable endpoint") }
        precondition(length(point-origin-delta)<1e-8)
        precondition(observe(20,delta)==nil)
        print("PASS endpoint gate: nearby, floor, mapping, image quality, speed, identity, age and stability")
    }

    static func checkManualPath() {
        let end = Vector(12,-4,7)
        let corner = end+Vector(-0.8,0.6,-0.3)
        let landing = corner+Vector(12,16,0)
        let original = [landing+Vector(0,0,3.5),landing,corner,end]
        let headings: [(Double,Vector)] = [
            (0,Vector(0,1,0)),(90,Vector(1,0,0)),(180,Vector(0,-1,0)),
            (270,Vector(-1,0,0)),(360,Vector(0,1,0))
        ]
        for (heading,axis) in headings {
            let path = RouteRecovery.manualPath(original,facing:heading)!
            precondition(path.count==original.count && path.last==Vector.zero)
            precondition(length(path[2]-axis-Vector(0,0,-0.3))<1e-9)
            for i in 0..<path.count-1 {
                precondition(abs(path[i].z-(original[i].z-end.z))<1e-9)
                precondition(abs(length(path[i+1]-path[i])-length(original[i+1]-original[i]))<1e-9)
            }
            var replay = RouteRecovery()
            replay.begin(path)
            replay.advance(to:.zero)
            precondition(replay.target==path[2])
            replay.advance(to:path[2])
            replay.advance(to:path[1])
            precondition(replay.target==path[0])
            replay.advance(to:path[0])
            precondition(replay.target==nil)
        }

        let sparse = RouteRecovery.manualPath([end+Vector(4,0,0),end],facing:45)!
        precondition(length(sparse[0]-Vector(sqrt(8.0),sqrt(8.0),0))<1e-9)
        let jitter = (0..<100).map { i in end+Vector(0.02*sin(Double(i)),0.015,0.01) }
        let noisy = [end+Vector(0,6,0),end+Vector(0,1.3,0),end] + jitter + [end,end]
        let clean = RouteRecovery.manualPath(noisy,facing:90)!
        precondition(clean.count==3 && length(clean[0]-Vector(6,0,0))<1e-9)
        let samples = (0...60).map { i -> Vector in
            let d = Double(60-i)
            return end+Vector(d/10,0.015*sin(d),0)
        }
        let filtered = RouteRecovery.manualPath(samples,facing:0)!
        precondition(abs(filtered[0].x)<0.1 && filtered[0].y>5.9)
        let dense = (0...6500).map { end+Vector(Double(6500-$0)/10,0,0) }
        let reduced = RouteRecovery.manualPath(dense,facing:0)!
        precondition(reduced.count<=3072 && length(reduced[0]-Vector(0,650,0))<1e-8)
        precondition(reduced.last==Vector.zero)
        var bounded = RouteRecovery()
        bounded.begin(reduced)
        precondition(abs(bounded.distanceLeft-650)<1e-7)

        let invalid: [[Vector]] = [
            [],[end],[end,end,end],jitter+[end],[end+Vector(0.5,0,0),end],
            [end+Vector(8,0,3),end+Vector(0,0,3),end],
            [end+Vector(8,0,0.2),end+Vector(0,0,0.2),end],
            [end+Vector(8,0,0),end+Vector(0,0.1,0),end],
            [end+Vector(8,0,0),end+Vector(0,0.4,0),end],
            [end+Vector(-8,0,0),end+Vector(0.4,0,0),end],
            [Vector(.nan,0,0),corner,end],[corner,Vector(0,.infinity,0)]
        ]
        for points in invalid { precondition(RouteRecovery.manualPath(points,facing:0)==nil) }
        for deg in [Double.nan,.infinity,-1,361] {
            precondition(RouteRecovery.manualPath(original,facing:deg)==nil)
        }
        print("PASS manual path: headings, floors, corners, noise, sparse/dense tracks and invalid inputs")
    }

    static func main() {
        var distances = RouteRecovery()
        distances.begin([.zero,Vector(0,3,0),Vector(4,3,0)])
        distances.advance(to:Vector(4,3,0))
        precondition(distances.distanceLeft == 7 && distances.destination == .zero)
        precondition(length(distances.destination!-Vector(4,3,0)) == 5)
        distances.advance(to:Vector(0,3,0)); distances.advance(to:.zero)
        precondition(distances.destination == nil && distances.distanceLeft == 0)
        var ordered=RouteRecovery()
        let bend=[Vector(3,5,0),Vector(0,5,0),Vector(0,0,0),Vector(3,0,0)]
        ordered.begin(bend);ordered.advance(to:bend[3])
        precondition(ordered.activeSegment?.from==bend[3] && ordered.activeSegment?.to==bend[2])
        ordered.advance(to:bend[0]);precondition(ordered.activeSegment?.to==bend[2])
        checkManualPath()
        checkEndpointLock()
        var route = RouteRecovery()
        let path = (0..<5000).map { Vector(Double($0)/10,0,0) }
        let end = Vector(500,0,0)
        let compact = RouteRecovery.bounded(path,end:end)
        precondition(compact.count<=3072 && compact.first==path.first && compact.last==end)
        var elevatedPath = path
        elevatedPath[2111].z = 8
        let simplified = RouteRecovery.reduce(elevatedPath,limit:120) { $0 }
        precondition(simplified.count==120 && simplified.contains(elevatedPath[2111]))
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
