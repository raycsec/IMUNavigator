import Foundation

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
        print("PASS measured geometry, offsets, scale mismatch, negative paths and round-trip")
    }
}
