import Foundation

@main
struct PlotCheck {
    static func main() {
        typealias XY = SIMD2<Double>
        let route = [XY(-7,104),XY(22,300),XY(-28,402),XY(0,0)]
        for size in [XY(280,185),XY(380,440),XY(706,165)] {
            for degrees in [0.0,90,180,245,359,-180,-359] {
                var t = PlotTransform.fit(route,size:size,angle:degrees * .pi/180)
                for p in route {
                    let s = t.project(p,size:size)
                    precondition(s.x>=26 && s.y>=25 && s.x<=size.x-26 && s.y<=size.y-25)
                }
                t.pan = XY(18,-71)
                t.scale *= 3.1
                for p in route {
                    let error = t.unproject(t.project(p,size:size),size:size)-p
                    precondition(hypot(error.x,error.y)<1e-8)
                }
                precondition((28...73).contains(t.ruler*t.scale))
            }
        }
        let empty = PlotTransform.fit([],size:.zero,angle:0)
        precondition(empty.scale.isFinite && empty.ruler>0)
        print("PASS rotated plot bounds, ruler, hit testing and small screens")
    }
}
