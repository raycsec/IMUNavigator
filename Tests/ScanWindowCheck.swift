import Foundation
import simd

@main struct ScanWindowCheck {
    typealias P = SIMD3<Float>

    static func sample(_ window:inout ScanWindow,_ sector:Int,_ time:Double,
                       position:P = .zero,stable:Bool = true,mapped:Bool = true,
                       now:Double? = nil,relocalizing:Bool = false) {
        let angle = (Double(sector)+0.5) * .pi/6
        let direction = P(Float(sin(angle)),0,Float(cos(angle)))
        window.observe(time:time,now:now ?? time,seconds:window.seconds,position:position,
                       direction:direction,stable:stable,mapped:mapped,relocalizing:relocalizing)
    }

    static func ready(_ window:inout ScanWindow,_ time:Double,now:Double? = nil,position:P = .zero,
                      stable:Bool = true,mapped:Bool = true) -> Bool {
        window.canSave(time:time,now:now ?? time,position:position,stable:stable,mapped:mapped)
    }

    static func lifetime(_ seconds:Double) {
        var window = ScanWindow()
        window.advance(to:100,seconds:seconds)
        for i in 0..<9 { sample(&window,i,100+Double(i)*0.1) }
        precondition(!ready(&window,100.85))
        sample(&window,9,101)
        precondition(window.count==10 && window.progress==1)
        precondition(ready(&window,101.1))
        window.advance(to:103)
        precondition(window.count==10 && window.progress<1)
        precondition(!ready(&window,103))
        let late = 100+seconds-0.1
        sample(&window,9,late)
        precondition(ready(&window,late))
        // The current frame is fresh but one sector has expired since capture.
        precondition(!ready(&window,late,now:100+seconds))
        precondition(window.count==9)
        window.advance(to:late+seconds)
        precondition(window.count==0 && window.nextExpiry==nil)
    }

    static func main() {
        for span in [10.0,20,120] { lifetime(span) }
        var w = ScanWindow()
        func auto(_ time:Double,features:Int = 40) -> Bool {
            w.canSave(time:time,now:time,position:.zero,stable:true,mapped:true,
                      automatic:true,features:features)
        }
        for i in 0..<10 { sample(&w,0,1+Double(i)*0.05) }
        precondition(!auto(1.46))
        for i in 10...15 { sample(&w,0,1+Double(i)*0.05) }
        precondition(!ready(&w,1.75) && !auto(1.75,features:39) && auto(1.75))
        sample(&w,0,1.8,stable:false)
        precondition(!auto(1.8))
        sample(&w,0,1.85)
        precondition(!auto(1.85))
        w.reset()
        precondition(w.seconds==20)
        sample(&w,0,1)
        sample(&w,1,7)
        sample(&w,2,11)
        sample(&w,3,19)
        w.advance(to:20,seconds:10)
        precondition(w.count==2)
        w.advance(to:20,seconds:120)
        precondition(w.count==2)
        w.advance(to:131)
        precondition(w.count==1)
        w.reset()
        w.advance(to:1,seconds:10)
        sample(&w,0,1)
        w.advance(to:12,seconds:120)
        precondition(w.count==0)

        w.reset()
        sample(&w,0,1)
        sample(&w,1,1.1,position:P(2,0,0))
        precondition(w.count==2)
        sample(&w,2,1.2,position:P(2.01,0,0),stable:false)
        precondition(w.count==2)
        sample(&w,2,1.3,position:P(2.01,0,0))
        precondition(w.count==1)
        sample(&w,3,1.4,position:P(2.01,3,0))
        precondition(w.count==1)

        w.reset()
        sample(&w,0,2)
        sample(&w,1,2)
        sample(&w,1,1.99,now:2.01)
        sample(&w,1,2.1,now:2.5)
        sample(&w,1,2.9,now:2.6)
        sample(&w,1,2.7,position:P(.nan,0,0))
        sample(&w,1,2.6,now:2.75)
        w.observe(time:2.8,now:2.8,seconds:20,position:.zero,direction:P(0,1,0),stable:true,mapped:true)
        precondition(w.count==1)
        sample(&w,1,3,stable:false)
        sample(&w,2,6)
        precondition(w.count==2)
        for i in 0..<12 { sample(&w,i,7+Double(i)*0.05,mapped:false) }
        precondition(w.count==12 && w.progress==0.85 && !ready(&w,7.6))
        sample(&w,0,8)
        precondition(ready(&w,8,position:P(0,2,0)))
        precondition(!ready(&w,8,position:P(0,2.01,0)))
        precondition(!ready(&w,8,stable:false))
        precondition(!ready(&w,8,mapped:false))
        precondition(!ready(&w,7.95,now:8))
        precondition(!ready(&w,8,now:8.25))
        precondition(!ready(&w,8.5))
        sample(&w,1,9)
        precondition(ready(&w,9))
        sample(&w,1,9.1,stable:false,relocalizing:true)
        precondition(w.count==0 && w.progress==0)
        sample(&w,1,9.05,now:9.15)
        precondition(w.count==0)
        sample(&w,1,9.2)
        w.reset()
        precondition(w.count==0 && w.nextExpiry==nil && !ready(&w,9.2))
        print("PASS scan window: 10/20/120s, resize, save-time expiry, motion, mapping, interrupted and late frames")
    }
}
