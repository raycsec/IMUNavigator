import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct NativeHitTargetCheck {
    static func main() {
        let owner = CGRect(x:0,y:0,width:402,height:874)
        let button = CGRect(x:36,y:351.7,width:330,height:44)
        let target = NativeHitTarget(window:owner,control:button)!
        let copy = NativeHitTarget(record:target.record)!
        precondition(copy.window == owner && copy.control == button)
        precondition(abs(copy.center.x-201) < 0.001 && abs(copy.center.y-373.7) < 0.001)
        for bad in ["", "0;0;402;874;36;350;330", "0;0;402;874;36;350;330;44;0",
                    "0;0;402;874;;350;330;44", "0;0;402;874;nan;350;330;44",
                    "0;0;402;874;36;350;inf;44", "0;0;402;874;36;350;-100;44",
                    "0;0;402;874;-1;350;330;44", "0;0;402;874;36;842;330;44",
                    "0;0;134;291.3;12;117;84;6.8", "0;0;402;874;36;351.7;253.3;20.3"] {
            precondition(NativeHitTarget(record:bad) == nil,bad)
        }
        let landscape = NativeHitTarget(window:CGRect(x:20,y:5,width:850,height:390),
                                        control:CGRect(x:32,y:15,width:44,height:44))!
        precondition(landscape.center == CGPoint(x:54,y:37))
        // b432's failed drag was at 21% of the screen. Its native Keep.json
        // row in the same PID was at y=542, not at the logged drag's y≈184.
        let closed = CGRect(x:32,y:517.3,width:286,height:49.7)
        let next = CGRect(x:32,y:599.3,width:286,height:49.7)
        let open = CGRect(x:32,y:599.3,width:224,height:49.7)
        for body in [closed,next,open] {
            let pair = NativeHitTarget(window:owner,control:body)!.archiveSwipe!
            precondition(body.contains(pair.from) && body.contains(pair.to))
            precondition(pair.from.y == body.midY && pair.to.y == body.midY)
            precondition(pair.from.x - pair.to.x > 130)
        }
        precondition(!closed.contains(CGPoint(x:owner.width*0.87,y:owner.height*0.21)))
        precondition(NativeHitTarget(window:owner,control:CGRect(x:10,y:50,width:140,height:50))!.archiveSwipe == nil)
        print("PASS measured geometry, offsets, scale mismatch, negative paths and round-trip")
    }
}
