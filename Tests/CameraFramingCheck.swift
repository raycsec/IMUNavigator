import Foundation

@main struct CameraFramingCheck {
    typealias P=SIMD2<Double>
    static func near(_ v:P,_ expected:P) { precondition(abs(v.x-expected.x)<1e-7 && abs(v.y-expected.y)<1e-7,"\(v) != \(expected)") }
    static func main() {
        let source=P(1280,960),target=P(0.8,0.2)
        func verify(_ t:CameraFraming,_ size:P,_ expected:P,_ x:P,_ y:P) {
            let focus=CameraFocusTarget(tap:target*size,viewport:size,framing:t,stamp:4,now:4.05)!
            near(focus.sensor,expected)
            near(t.apply(expected),target)
            let px=t.ciPixels(source:source,drawable:size*2)!
            near(px.apply(P(expected.x,1-expected.y)*source),P(target.x,1-target.y)*size*2)
            let axes=t.localAxes(view:size)!
            near(axes.x,x);near(axes.y,y)
            // Reusing the last frame after the phone rotates/queue stalls must not apply a lens request.
            precondition(!focus.isFresh(now:4.31) && !focus.isFresh(now:3.99) && !focus.isFresh(now:.nan))
            precondition(CameraFocusTarget(tap:target*size,viewport:size,framing:t,stamp:4,now:5)==nil)
        }
        let wide=P(800,400),tall=P(200,400)
        verify(CameraFraming(a:1,b:0,c:0,d:1.5,tx:0,ty: -0.25)!,wide,P(0.8,0.3),P(1,0),P(0,1))
        verify(CameraFraming(a:-1,b:0,c:0,d:-1.5,tx:1,ty:1.25)!,wide,P(0.2,0.7),P(-1,0),P(0,-1))
        verify(CameraFraming(a:0,b:1,c:-1.5,d:0,tx:1.25,ty:0)!,tall,P(0.2,0.3),P(0,-1),P(1,0))
        verify(CameraFraming(a:0,b:-1,c:1.5,d:0,tx:-0.25,ty:1)!,tall,P(0.8,0.7),P(0,1),P(-1,0))
        // Optional mirror and asymmetric crops come from the supplied frame, never added again by us.
        verify(CameraFraming(a:0,b:1,c:1.5,d:0,tx:-0.25,ty:0)!,tall,P(0.2,0.7),P(0,-1),P(-1,0))
        verify(CameraFraming(a:2,b:0,c:0,d:1.25,tx: -0.3,ty: -0.1)!,wide,P(0.55,0.24),P(1,0),P(0,1))
        let id=CameraFraming(a:1,b:0,c:0,d:1,tx:0,ty:0)!
        for bad in [P(-1,0),P(0,2),P(.nan,0),P(1,1)] { precondition(id.sensor(at:bad)==nil) }
        precondition(CameraFraming(a:1,b:2,c:1,d:2,tx:0,ty:0)==nil)
        precondition(CameraFraming(a:1,b:0,c:0,d:1,tx:.infinity,ty:0)==nil)
        precondition(id.ciPixels(source:.zero,drawable:wide)==nil && id.localAxes(view:.zero)==nil)
        precondition(CameraFocusTarget(tap:.zero,viewport:P(.infinity,3),framing:id,stamp:0,now:0)==nil)
        print("PASS camera framing: 4 orientations, flipped/asymmetric crops, independent off-center sensor+CI+cloud basis, invalid geometry and stale taps")
    }
}
