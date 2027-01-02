import Foundation

/// Same production admission function as the live Metal surface (no synthetic camera frames
/// substituted in the app). Confidence texture, geometry and real device checks remain separate.
@main struct DepthImmediateFrameCheck {
    static func main() {
        typealias D = DepthDisplayPolicy
        for normal in [false,true] { for motion in [false,true] { for passenger in [false,true] {
            for rapid in [false,true] { for pose in [false,true] {
                func classify(_ age: Double, _ depth: Bool) -> D.Mode {
                    D.select(age:age,normal:normal,motionLimited:motion,passenger:passenger,
                             rapid:rapid,validPose:pose,hasDepthFrame:depth)
                }
                for invalid in [Double.nan, -.infinity, .infinity, -0.01, 0.30, 3] {
                    precondition(classify(invalid,true) == .hidden)
                }
                for age in [0,0.299] {
                    let mode = classify(age,true)
                    let stable = normal && !motion && !passenger && !rapid && pose
                    precondition(mode == (stable ? .registered : .currentFrame))
                }
                if !normal && !motion { precondition(classify(0.01,false) == .hidden) }
            }}
        }}}
        precondition(D.usableLens(fx:100,fy:100,cx:32,cy:24))
        for invalid in [Float.nan,.infinity,0,-1] {
            precondition(!D.usableLens(fx:invalid,fy:100,cx:32,cy:24))
            precondition(!D.usableLens(fx:100,fy:invalid,cx:32,cy:24))
        }
        precondition(!D.usableLens(fx:100,fy:100,cx:.nan,cy:24))
        precondition(!D.usableLens(fx:100,fy:100,cx:32,cy:.infinity))
        print("PASS fresh depth without world tracking; confidence gates, freshness and camera-local lens validation")
    }
}
