import Foundation

@main struct PhoneDisplayCheck {
    typealias V = SIMD3<Double>
    typealias P = SIMD2<Double>
    static func check(_ x:Double,_ y:Double) { precondition(abs(x-y) < 1e-7) }
    static func screen(_ u:Double,_ v:Double,_ z:Double)->V { V(u*z,v*z,z) }
    static func main() {
        // Both ends of a perfectly visible line are outside the image. b129's point culler draws nothing.
        let a = screen(-0.2,0.3,2),b = screen(1.4,0.3,6)
        let cross = PhoneViewport.clip(a,b)!
        check(cross.start.x,0); check(cross.end.x,1)
        check(cross.start.y,0.3); check(cross.end.y,0.3)
        let backward = PhoneViewport.clip(b,a)!
        check(backward.start.x,cross.end.x); check(backward.end.x,cross.start.x)
        check(cross.depth(at:0),cross.a.z);check(cross.depth(at:1),cross.b.z)
        check(cross.depth(at:0.5),2/(1/cross.a.z+1/cross.b.z))
        for plane in 0..<4 {
            let outside = [P(-1,0.5),P(2,0.5),P(0.5,-1),P(0.5,2)][plane]
            let w = PhoneViewport.clip(screen(0.5,0.5,3),screen(outside.x,outside.y,3))!
            check([w.end.x,w.end.x,w.end.y,w.end.y][plane],plane%2 == 0 ? 0 : 1)
        }
        check(PhoneViewport.clip(screen(0.5,0.5,-2),screen(0.5,0.5,2))!.a.z,PhoneViewport.near)
        check(PhoneViewport.clip(screen(0.5,0.5,2),screen(0.5,0.5,200))!.b.z,PhoneViewport.far)
        precondition(PhoneViewport.clip(a,V(.nan,0,1)) == nil)
        precondition(PhoneViewport.clip(screen(0.5,0.5,-1),screen(0.6,0.3,-3)) == nil)
        precondition(PhoneViewport.clip(screen(0.1,1.8,5),screen(0.1,2.8,5)) == nil)

        // Source-specific map overlays are exercised in TripMapLayersCheck.
        let visual = (0...15).map { t in (Double(t)/10,V(Double(t)/10+7,4,0)) }
        let blind = (0...15).map { t in (Double(t)/10+0.23,V(0,Double(t)/10+20,0)) }
        let cmp = PhoneAlignmentComparison(visual,blind,yaw: -.pi/2,mirrorX:false,mirrorY:false)!
        check(cmp.duration,1.27);check(cmp.visualTravel,1.27);check(cmp.inertialTravel,1.27)
        check(cmp.visual.last!.x,cmp.inertial.last!.x);check(cmp.inertial.last!.y,0)
        precondition(PhoneAlignmentComparison([],blind,yaw:0,mirrorX:false,mirrorY:false) == nil)
        precondition(PhoneAlignmentComparison(visual,[(3,V.zero),(3.5,V.zero)],yaw:0,mirrorX:false,mirrorY:false) == nil)
        precondition(PhoneAlignmentComparison(visual,[(0,V.zero),(1.5,V.zero)],yaw:0,mirrorX:false,mirrorY:false) == nil)
        print("PASS: homogeneous clip edges/near/far, occlusion depths, paired alignment/gaps")
    }
}
