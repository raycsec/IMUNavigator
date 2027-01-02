import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// ARFrame's normalized image (top-left, unrotated) → view (top-left) transform.
/// The same frame geometry drives pixels and overlays. Never assume a centered crop,
/// mirror, full-screen viewport, or an optical focus point.
nonisolated struct CameraFraming: Sendable {
    typealias Point = SIMD2<Double>
    let a,b,c,d,tx,ty: Double

    init?(a:Double,b:Double,c:Double,d:Double,tx:Double,ty:Double) {
        let det = a*d-b*c
        guard a.isFinite,b.isFinite,c.isFinite,d.isFinite,tx.isFinite,ty.isFinite,
              det.isFinite,abs(det)>1e-10 else { return nil }
        self.a=a; self.b=b; self.c=c; self.d=d; self.tx=tx; self.ty=ty
    }

    func apply(_ p:Point)->Point { Point(a*p.x+c*p.y+tx,b*p.x+d*p.y+ty) }

    /// Used only on visible points when sampling the raw depth image.
    func sensor(at p:Point)->Point? {
        guard p.x>=0,p.y>=0,p.x<=1,p.y<=1 else { return nil }
        let x=p.x-tx, y=p.y-ty, det=a*d-b*c
        let q=Point((d*x-c*y)/det,(a*y-b*x)/det)
        return q.x>=0 && q.y>=0 && q.x<1 && q.y<1 ? q : nil
    }

    /// Convert this normalized transform to Core Image pixel coordinates (Y up)
    /// at both ends. Bounds are the actual Metal drawable, not the device screen.
    func ciPixels(source:Point,drawable:Point)->CameraFraming? {
        guard source.x>0,source.y>0,drawable.x>0,drawable.y>0 else { return nil }
        return CameraFraming(a:a*drawable.x/source.x,b: -b*drawable.y/source.x,
            c: -c*drawable.x/source.y,d:d*drawable.y/source.y,
            tx:(tx+c)*drawable.x,ty:(1-d-ty)*drawable.y)
    }

    /// Basis for a local-only cloud: rotate camera-space XY into the view's XY
    /// without carrying over the preview's crop, scale, or the AR world's pose.
    func localAxes(view:Point)->(x:Point,y:Point)? {
        guard view.x>0,view.y>0 else { return nil }
        let x=Point(a*view.x,-b*view.y),y=Point(-c*view.x,d*view.y)
        let lx=hypot(x.x,x.y),ly=hypot(y.x,y.y)
        guard lx.isFinite,ly.isFinite,lx>0,ly>0 else { return nil }
        return (x/lx,y/ly)
    }

    #if canImport(CoreGraphics)
    init?(_ t:CGAffineTransform) { self.init(a:t.a,b:t.b,c:t.c,d:t.d,tx:t.tx,ty:t.ty) }
    var affine:CGAffineTransform { CGAffineTransform(a:a,b:b,c:c,d:d,tx:tx,ty:ty) }
    #endif
}

/// A point selected on the *presented*, not merely captured, AR frame. No frame,
/// image, or user location is retained here. Orientation/size changes invalidate it.
nonisolated struct CameraFocusTarget: Sendable {
    let sensor:CameraFraming.Point
    let stamp:Double
    func isFresh(now:Double)->Bool { now>=stamp && now-stamp<0.30 }
    init?(tap:CameraFraming.Point,viewport:CameraFraming.Point,framing:CameraFraming,stamp:Double,now:Double) {
        guard viewport.x.isFinite,viewport.y.isFinite,viewport.x>0,viewport.y>0,
              let sensor=framing.sensor(at:tap/viewport) else { return nil }
        self.sensor=sensor; self.stamp=stamp
        guard isFresh(now:now) else { return nil }
    }
}
