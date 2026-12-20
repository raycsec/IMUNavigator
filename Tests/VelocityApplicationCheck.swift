import Foundation
import simd

@main struct VelocityApplicationCheck {
    enum Source { case vio, steps, inertial, gps, rest }
    static func run(_ source: Source, _ model: Vector?, _ trust: Double) -> Navigation {
        var nav = Navigation()
        for i in 0...400 {
            let t = Double(i)/200
            if source == .vio && i%4==0 {
                _ = nav.observe(Vector(t,0,0),time:t,rejectJumps:true)
            }
            _ = nav.tick(time:t,acceleration:.zero,gravity:Vector(0,0,-1),quiet:source == .rest,
                         vehicle:false,walking:source == .inertial || source == .steps || source == .gps,
                         gnss:source == .gps ? Vector(1,0,0) : nil,
                         steps:source == .steps ? Vector(0.005,0,0) : nil,altitude:nil,learn:false,zupt:true,
                         damping:Vector(repeating:1),fixTime:t,fixSigma:0.2,learned:model,learnedConfidence:trust)
        }
        return nav
    }

    static func main() {
        let estimate = Vector(1.20,0.05,0)
        for source in [Source.vio,.steps,.inertial] {
            let baseline = run(source,nil,0)
            let fused = run(source,estimate,0.88)
            let weak = run(source,estimate,0.22)
            precondition(fused.usedLearned && fused.learnedWeight>0)
            precondition(fused.position.x>weak.position.x && weak.position.x>baseline.position.x)
            precondition(fused.position.z==baseline.position.z)
            precondition(run(source,estimate,0).position==baseline.position)
            precondition(run(source,Vector(10,0,0),1).position==baseline.position)
            precondition(run(source,Vector(.nan,0,0),1).position==baseline.position)
            if source != .inertial {
                precondition(run(source,Vector(-1,0,0),1).position==baseline.position,"opposite velocity during \(source)")
                precondition(abs(fused.distance-2)<0.15)
            }
            print("PASS applied model correction",source,baseline.position.x,weak.position.x,fused.position.x)
        }
        let stopped = run(.rest,estimate,1)
        precondition(stopped.stopped && !stopped.usedLearned && stopped.distance==0)
        precondition(!run(.gps,estimate,1).usedLearned)
        print("PASS no learned drift at rest and no override of precise GNSS")
    }
}
