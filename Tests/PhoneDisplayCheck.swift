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

        // The map must pass original Apple coordinates through once, including in the PRC,
        // and must not fabricate a connection across a missing or unreliable observation.
        func fix(_ t:Double,_ x:Double?,_ y:Double?,_ acc:Double? = 2,_ gap:Bool=false)->PhoneMapFix {
            PhoneMapFix(time:t,lat:x,lon:y,accuracy:acc,gap:gap)
        }
        for requested in [false,true] {
            precondition(PhoneMapSource.resolve(hasFixes:false,hasFit:false,preferEstimate:requested) == .waiting)
            precondition(PhoneMapSource.resolve(hasFixes:true,hasFit:false,preferEstimate:requested) == .measured)
            precondition(PhoneMapSource.resolve(hasFixes:false,hasFit:true,preferEstimate:requested) == .estimate)
            precondition(PhoneMapSource.resolve(hasFixes:true,hasFit:true,preferEstimate:requested) == (requested ? .estimate : .measured))
        }
        for source in [PhoneMapSource.measured,.estimate,.waiting] {
            for aligned in [false,true] {
                for hasDestination in [false,true] {
                    precondition(source.canShowReturnMarker(alignedReference:aligned,hasDestination:hasDestination)
                                 == (source != .waiting && aligned && hasDestination))
                }
            }
        }
        let china = P(31.22,121.47),outside = P(-33.86,151.21)
        let groups = PhoneMapFix.runs([fix(1,china.x,china.y),fix(2,china.x,china.y),
            fix(3,nil,nil),fix(5,31.23,121.48),fix(6,31.25,121.49,55),
            fix(7,37,122),fix(8,38,123,2,true),fix(25,outside.x,outside.y)])
        precondition(groups == [[china],[P(31.23,121.48)],[P(37,122)],[P(38,123)],[outside]])
        let dense = (0..<20000).map { fix(Double($0),30,100+Double($0)*0.0001) }
        let limited = PhoneMapFix.runs(dense,limit:200)
        precondition(limited.count==1 && limited[0].count==200)
        check(limited[0][199].y,101.9999)

        var sparseEnds = [PhoneMapFix]()
        for i in 0..<20003 {
            let time = Double(i)
            let longitude = 100.0 + time * 0.0001
            let gap = (i == 1 || i == 20000)
            sparseEnds.append(fix(time,31.0,longitude,2.0,gap))
        }
        let broken = PhoneMapFix.runs(sparseEnds)
        precondition(broken.first == [P(31,100)] && broken.last?.last == P(31,102.0002))
        precondition(broken.reduce(0) { $0 + $1.count } == 4096)
        precondition(broken.count == 3 &&
                     broken[1].allSatisfy { $0.y>100 && $0.y<102 } &&
                     broken[2].allSatisfy { $0.y>=102 })
        precondition(PhoneMapFix.runs(sparseEnds,limit:0).isEmpty)
        precondition(PhoneMapFix.runs(sparseEnds,limit:1) == [[P(31,102.0002)]])
        let visual = (0...15).map { t in (Double(t)/10,V(Double(t)/10+7,4,0)) }
        let blind = (0...15).map { t in (Double(t)/10+0.23,V(0,Double(t)/10+20,0)) }
        let cmp = PhoneAlignmentComparison(visual,blind,yaw: -.pi/2,mirrorX:false,mirrorY:false)!
        check(cmp.duration,1.27);check(cmp.visualTravel,1.27);check(cmp.inertialTravel,1.27)
        check(cmp.visual.last!.x,cmp.inertial.last!.x);check(cmp.inertial.last!.y,0)
        precondition(PhoneAlignmentComparison([],blind,yaw:0,mirrorX:false,mirrorY:false) == nil)
        precondition(PhoneAlignmentComparison(visual,[(3,V.zero),(3.5,V.zero)],yaw:0,mirrorX:false,mirrorY:false) == nil)
        precondition(PhoneAlignmentComparison(visual,[(0,V.zero),(1.5,V.zero)],yaw:0,mirrorX:false,mirrorY:false) == nil)
        print("PASS: homogeneous clip edges/near/far, occlusion depths, raw Apple fix segments and limits, paired alignment/gaps")
    }
}
