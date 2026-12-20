import Foundation
import simd

@main struct Replay {
    static func main() {
        for hz in [40,60,100,200] {
            var n = Navigation()
            func advance(_ i: Int, _ a: Double, _ riding: Bool = false) {
                _ = n.tick(time: Double(i)/Double(hz),acceleration: Vector(a,0,0), gravity: Vector(0,0,-1), quiet: a == 0,vehicle: riding,walking: false,gnss:nil,steps:nil,altitude:nil,learn:true,zupt:true,damping:Vector(repeating:1))
            }
            for i in 0...hz { advance(i,0) }
            precondition(n.stopped)
            for i in (hz+1)...(2*hz) { advance(i,2,true) }
            for i in (2*hz+1)...(12*hz) { advance(i,0,true) }
            precondition(!n.stopped && abs(n.distance-21)<0.1)
            let p = n.position
            advance(1,2)
            advance(50*hz,1)
            precondition(n.position == p && n.velocity == .zero)
            n.observe(Vector(100,0,0),time:51,rejectJumps:true)
            n.observe(Vector(-200,0,0),time:51.02,rejectJumps:true)
            precondition(n.visualPosition == p)
            print("PASS", hz, n.distance)
        }
        var gate = LockGate()
        for i in 0..<30 {
            let matched = gate.accept(Vector(i < 10 ? 0 : 20,0,0),time:Double(i)/30)
            if i < 22 { precondition(!matched) }
            if i > 23 { precondition(matched) }
        }
        var nav = Navigation()
        nav.distance = 35
        nav.relock(Vector(50,30,0))
        precondition(nav.distance == 35 && nav.position.x == 50)
        var b = BiasLearner()
        for _ in 0..<3000 { _ = b.estimate(gravity:.zero,target:Vector(0.1,0,0),dt:0.01) }
        precondition(abs(b.estimate(gravity:.zero,target:nil,dt:0.01).x-0.1)<0.001)
    }
}
