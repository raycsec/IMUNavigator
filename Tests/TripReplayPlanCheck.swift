import Foundation
@main struct TripReplayPlanCheck {
    static func main() {
        for visible in [false,true] {
            for foreground in [false,true] {
                for restored in [false,true] {
                    let allowed = TripReplayExit.keepPlayer(restored:restored,foreground:foreground,attached:visible)
                    precondition(allowed == (visible && foreground && restored))
                }
            }
        }
        typealias S = TripReplayPlan.Sample
        precondition(TripReplayPlan([]) == nil)
        precondition(TripReplayPlan([S(p:.zero,breakBefore:false),S(p:.zero,breakBefore:false)]) == nil)
        precondition(TripReplayPlan([S(p:.zero,breakBefore:false),S(p:SIMD3(10,0,0),breakBefore:true)]) == nil)
        var route = [S]()
        for i in 0..<12000 {
            let x = Double(i)
            let y = sin(x*0.02)*500.0
            let point = SIMD3<Double>(x,y,Double(i%37))
            route.append(S(p:point,breakBefore:i==1111))
        }
        let p = TripReplayPlan(route)!
        precondition(p.path.count<=801 && p.path.first?.breakBefore==true)
        precondition(p.path.dropFirst().filter(\.breakBefore).count==1)
        precondition((6...18).contains(p.seconds))
        precondition(p.lastIndex(frame:0)==0 && p.lastIndex(frame:p.frames)==p.path.count-1)
        for point in p.path {
            precondition((0..<Double(TripReplayPlan.width)).contains(point.xy.x) && (0..<Double(TripReplayPlan.height)).contains(point.xy.y))
        }
        print("PASS finite route illustration: gaps, projection bounds, endpoints, zero movement and 12,000-sample budget")
    }
}
