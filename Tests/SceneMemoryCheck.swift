import Foundation
#if canImport(simd)
import simd
#else
private func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    let d = a-b
    return (d*d).sum().squareRoot()
}
#endif

@main struct SceneMemoryCheck {
    static func main() {
        let short = SceneWindow(slam:5,cloud:1)
        let long = SceneWindow(slam:500,cloud:121)
        precondition(short.slam==10 && short.cloud==10 && long.slam==120 && long.cloud==120)
        precondition(SceneWindow(slam:.nan,cloud:.infinity)==SceneWindow())
        let transform = SceneTransform(origin:SIMD3(7,4,-1),yaw:.pi/2)
        precondition(distance(transform.session(SIMD3(2,4,-3)),SIMD3(4,6,3))<0.0001)
        precondition(!transform.compatible(with:SceneTransform(origin:.zero,yaw:0)))
        var h = SceneHistory()
        for index in 0..<640 {
            let t = Double(index)/4
            let points = [SIMD3<Float>](repeating:SIMD3(Float(index),0,0),count:800)
            h.add(points,stamp:t,now:t,window:long)
        }
        let first = h.snapshot(revision:15)!
        precondition(h.count==480 && first.points.count==480 && first.revision==15)
        precondition(first.points.first!.x==160 && first.points.last!.x==639)
        precondition(first.points.first!.w<0.16 && first.points.last!.w==1)
        h.advance(to:160,window:short)
        precondition(h.count==39)
        h.advance(to:161,window:long)
        precondition(h.count==35)
        h.advance(to:280,window:long)
        precondition(h.snapshot(revision:16)==nil)
        h.add([.zero],stamp:281,now:280,window:long)
        h.add([.zero],stamp:50,now:281,window:long)
        h.add([SIMD3(.nan,1,1)],stamp:281,now:281,window:long)
        precondition(h.count==0)
        let distinct = (0..<768).map { SIMD3<Float>(Float($0),0,0) }
        for i in 0..<40 { h.add(distinct,stamp:Double(i)/4+300,now:Double(i)/4+300,window:long) }
        precondition(h.count==1 && h.snapshot(revision:17)?.points.count==768)
        for i in 0..<480 {
            let pts = distinct.map { $0 + SIMD3(0,Float(i+1),0) }
            let t = 320.0 + Double(i)/4
            h.add(pts,stamp:t,now:t,window:long)
        }
        precondition(h.snapshot(revision:18)?.points.count==180000)
        var map = LandmarkWindow()
        func features(_ offset: Float) -> [LandmarkWindow.Feature] {
            (0..<88).map { LandmarkWindow.Feature(id:UInt64($0),point:SIMD3(offset,Float($0),0)) }
        }
        precondition(map.consistent(features(0),time:1,window:short))
        precondition(!map.consistent(features(1),time:10,window:short))
        precondition(map.consistent(features(1),time:12,window:long))
        map.prune(time:23,window:short)
        precondition(map.count==0)
        print("PASS scene memory: independent expiry, shrink, gaps, reversed frames, 180k budget and landmark conflicts")
    }
}
