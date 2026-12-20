import CoreGraphics
import Foundation

@main
struct PlotGeometryCheck {
    typealias V = SIMD3<Double>
    typealias XY = SIMD2<Double>
    typealias Sample = PlotGeometry.Sample

    static func main() {
        let size = XY(375,210)
        let past = [V(-20,8,-4),V(-11,4,12)]
        let route = [Sample(V(-8,6,2)),Sample(V(-4,3,2)),Sample(V(2,1,2),gap:true),Sample(V(8,-3,2))]
        for degrees in stride(from:-180,through:180,by:15) {
            let angle = Double(degrees) * .pi/180
            let g = PlotGeometry(route:route,past:past,size:size,angle:angle,manualScale:nil,low:0,high:5)
            precondition(g.low == -4 && g.high == 12)
            precondition(g.start == XY(-20,8) && g.end == XY(8,-3))
            precondition(g.history != nil && g.layers.count == 1)
            var vertices = [CGPoint]()
            var moves = 0
            g.layers[0].path.applyWithBlock { element in
                let e = element.pointee
                if e.type == .moveToPoint { moves += 1 }
                vertices.append(e.points[0])
            }
            precondition(moves == 2 && vertices.count == 4,"gap was bridged")
            var view = g.fit
            view.angle += 0.8
            view.pan = XY(25,-7)
            view.scale *= 2.6
            for (i,p) in vertices.enumerated() {
                let xy = XY(route[i].point.x,route[i].point.y)
                let source = XY(p.x,p.y)
                let offset = PlotTransform.rotate(source,view.angle)*(view.scale/g.scale)
                let projected = view.project(g.fit.center,size:size)+offset
                let diff = projected-view.project(xy,size:size)
                precondition(abs(diff.x)+abs(diff.y)<1e-6)
                precondition(g.nearest(view.unproject(projected,size:size)) == i)
            }
        }
        let dense = (0..<4096).map { Sample(V(Double($0)*0.0001,0,0)) }
        let g = PlotGeometry(route:dense,past:[],size:size,angle:0,manualScale:1,low:0,high:0)
        var count = 0
        g.layers.first?.path.applyWithBlock { _ in count += 1 }
        precondition(count == 2 && g.nearest(XY(0.1032,0)) == 1032)
        let expanded = PlotGeometry(route:dense,past:[],size:size,angle:0,manualScale:12000,low:0,high:0)
        count = 0
        expanded.layers.first?.path.applyWithBlock { _ in count += 1 }
        precondition(count == dense.count)
        let empty = PlotGeometry(route:[],past:[],size:size,angle:0,manualScale:nil,low:0,high:0)
        precondition(empty.end == nil && empty.nearest(.zero) == nil && empty.layers.isEmpty)
        print("PASS plot LOD · gaps · gestures · nearest · 4096 samples")
    }
}
