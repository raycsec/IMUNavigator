#if DEBUG && os(iOS)
import ARKit
import UIKit
import simd

/// Explicit hardware QA only. Use an existing AR frame; do not retain it,
/// inspect its image, create a session, read the route, or save coordinates.
/// ARCamera.projectPoint is independent of our Core Image/POI conversion.
enum CameraFrameDeviceCheck {
    static func agreesWithCamera(_ frame:ARFrame)->Bool {
        let camera=frame.camera,kInverse=camera.intrinsics.inverse,size=camera.imageResolution
        let views:[(UIInterfaceOrientation,CGSize)] = [(.landscapeLeft,.init(width:660,height:280)),
            (.landscapeRight,.init(width:660,height:280)),(.portrait,.init(width:310,height:512)),
            (.portraitUpsideDown,.init(width:310,height:512))]
        for (orientation,viewport) in views {
            let v=SIMD2<Double>(viewport.width,viewport.height)
            guard let transform=CameraFraming(frame.displayTransform(for:orientation,viewportSize:viewport)),
                  let axes=transform.localAxes(view:v) else { return false }
            func project(_ local:SIMD3<Float>)->SIMD2<Double> {
                let p=camera.transform*SIMD4(local,1)
                let q=camera.projectPoint(SIMD3(p.x,p.y,p.z),orientation:orientation,viewportSize:viewport)
                return SIMD2(q.x,q.y)
            }
            for uv in [SIMD2(0.22,0.62),SIMD2(0.76,0.29),SIMD2(0.51,0.48)] {
                guard let pick=CameraFocusTarget(tap:uv*v,viewport:v,framing:transform,stamp:frame.timestamp,now:frame.timestamp) else { return false }
                let ray=kInverse*SIMD3(Float(pick.sensor.x*size.width),Float(pick.sensor.y*size.height),1)
                let local=SIMD3(ray.x,-ray.y,-ray.z), center=project(local), error=center-uv*v
                guard hypot(error.x,error.y)<1.5 else { return false }
                // A native camera-space +X/+Y offset must be seen on the same
                // side of the screen as in the oriented one-frame depth inset.
                for (delta,expected) in [(SIMD3<Float>(0.08,0,0),axes.x),(SIMD3<Float>(0,0.08,0),axes.y)] {
                    let diff=project(local+delta)-center, n=hypot(diff.x,diff.y)
                    guard n>1,(diff.x*expected.x-diff.y*expected.y)/n>0.999 else { return false }
                }
            }
        }
        return true
    }
}
#endif
