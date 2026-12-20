import Foundation

@main struct TravelCheck {
    static let epoch = 1_800_000_000.0

    static func expect(_ state: inout TravelClassifier, _ t: Double, _ vehicle: Bool,
                       automotive: Bool = false, pedestrian: Bool = false,
                       stationary: Bool = false, cycling: Bool = false,
                       speed: Double? = nil, stamp: Double? = nil, sigma: Double = 0.3,
                       steps: Bool = false, file: StaticString = #fileID, line: UInt = #line) {
        let actual = state.update(time:t,automotive:automotive,pedestrian:pedestrian,
                                  stationary:stationary,cycling:cycling,speed:speed,
                                  stamp:stamp,sigma:sigma,steps:steps)
        precondition(actual == vehicle,"vehicle=\(actual) at t=\(t)",file:file,line:line)
    }

    static func activity(_ hz: Int) {
        var state = TravelClassifier()
        for i in 0...hz {
            expect(&state,Double(i)/Double(hz),false,automotive:true)
        }
        expect(&state,1.25,false)
        for i in 0...2*hz {
            expect(&state,2+Double(i)/Double(hz),i>=3*hz/2,automotive:true)
        }
        for i in 1...hz { expect(&state,4+Double(i)/Double(hz),true,steps:true) }
        expect(&state,5.25,true)
        for i in 0...2*hz {
            expect(&state,6+Double(i)/Double(hz),i<2*hz,pedestrian:true)
        }
    }

    static func fixes(_ hz: Int) {
        var state = TravelClassifier()
        for i in 0..<hz {
            expect(&state,Double(i)/Double(hz),false,speed:6.5,stamp:epoch)
        }
        expect(&state,1,true,speed:6.7,stamp:epoch+1)
        state.reset()
        expect(&state,0,false,speed:9.99,stamp:epoch)
        state.reset()
        expect(&state,0,false,speed:10,stamp:epoch,sigma:0.71)
        state.reset()
        expect(&state,0,true,speed:10,stamp:epoch,sigma:0.7)
        state.reset()
        expect(&state,0,false)
        expect(&state,1,false,speed:5,stamp:epoch+1)
        expect(&state,2,false,speed:5,stamp:epoch+2)
        expect(&state,3,false,speed:6.2,stamp:epoch+3)
        expect(&state,4,true,speed:6.3,stamp:epoch+4)
    }

    static func conflict() {
        var state = TravelClassifier()
        for i in 0...6 {
            expect(&state,Double(i),false,cycling:true,speed:12,stamp:epoch+Double(i))
        }
        state.reset()
        for i in 0...6 {
            expect(&state,Double(i),false,pedestrian:true,speed:6,stamp:epoch+Double(i),steps:true)
        }
        state.reset()
        expect(&state,0,true,speed:13,stamp:epoch)
        for i in 1...6 {
            expect(&state,Double(i),true,pedestrian:true,speed:9.5,stamp:epoch+Double(i),steps:true)
        }
        expect(&state,7,true,speed:2,stamp:epoch+7)
        expect(&state,8,false,pedestrian:true,speed:1.2,stamp:epoch+8,steps:true)
    }

    static func tunnelAndStop() {
        var state = TravelClassifier()
        expect(&state,0,true,speed:15,stamp:epoch)
        for i in 1...1_200 {
            expect(&state,Double(i)/10,true,stationary:true)
        }
        for i in 121...130 {
            expect(&state,Double(i),true,stationary:true,speed:0,stamp:epoch+Double(i))
        }
        expect(&state,131,true,speed:3,stamp:epoch+131)
        for i in 0...350 {
            let stamp = epoch+132+Double(i/10)
            expect(&state,132+Double(i)/10,i<350,stationary:true,speed:0,stamp:stamp)
        }
    }

    static func locationReset() {
        var state = TravelClassifier()
        expect(&state,0,false,speed:6.5,stamp:epoch)
        state.forgetLocation()
        expect(&state,1,false,speed:6.8,stamp:epoch+1)
        expect(&state,2,true,speed:7,stamp:epoch+2)
        state.forgetLocation()
        expect(&state,3,true)
        expect(&state,4,true,speed:12,stamp:epoch+4)
        state.forgetLocation()
        expect(&state,4.25,false,pedestrian:true,steps:true)
        state.reset()
        expect(&state,0,true,speed:12,stamp:epoch)
        for i in 1...40 {
            expect(&state,Double(i),true,stationary:true,speed:0,stamp:epoch+1)
        }
    }

    static func stepEvidence() {
        var steps = StepEvidence()
        steps.observe(total:100,at:0)
        precondition(!steps.walking(at:0))
        steps.observe(total:101,at:0.5)
        steps.observe(total:102,at:1)
        steps.observe(total:110,at:1)
        steps.observe(total:111,at:0.8)
        precondition(!steps.walking(at:1))
        steps.observe(total:103,at:1.5)
        precondition(!steps.walking(at:1.4) && steps.walking(at:1.5))
        precondition(steps.walking(at:3.2) && !steps.walking(at:3.4))
        steps.observe(total:104,at:4.1)
        precondition(!steps.walking(at:4.1))
        steps.observe(total:120,at:4.5)
        steps.observe(total:122,at:5.2)
        steps.observe(total:120,at:5.6)
        precondition(!steps.walking(at:5.6))
        steps.observe(total:123,at:6)
        precondition(steps.walking(at:6))
        steps.observe(total:123,at:8)
        steps.observe(total:124,at:8.5)
        precondition(!steps.walking(at:8.5))
    }

    static func invalidData() {
        var state = TravelClassifier()
        expect(&state,1,false)
        expect(&state,1,false,speed:13,stamp:epoch)
        expect(&state,0,false,speed:13,stamp:epoch)
        expect(&state,.nan,false,speed:13,stamp:epoch)
        expect(&state,.infinity,false,speed:13,stamp:epoch)
        expect(&state,2,false,speed:13)
        expect(&state,3,false,speed:13,stamp:Double.nan)
        expect(&state,4,false,speed:13,stamp:Double.infinity)
        expect(&state,5,false,speed:Double.infinity,stamp:epoch+5)
        expect(&state,6,false,speed:Double.nan,stamp:epoch+6)
        expect(&state,7,false,speed: -1,stamp:epoch+7)
        for (i,sigma) in [Double.nan,.infinity,-1,99,99].enumerated() {
            expect(&state,8+Double(i),false,speed:14,stamp:epoch+8+Double(i),sigma:sigma)
        }
        expect(&state,13,false,speed:6.5,stamp:epoch+13)
        expect(&state,14,false,speed:6.5,stamp:epoch+12)
        expect(&state,15,true,speed:6.5,stamp:epoch+15)
        expect(&state,14,true,pedestrian:true,steps:true)
        state.reset()
        expect(&state,0,false,speed:6.5,stamp:epoch)
        state.reset()
        expect(&state,1,false,speed:6.5,stamp:epoch+1)
    }

    static func main() {
        for hz in [40,100,200] {
            activity(hz)
            fixes(hz)
        }
        conflict()
        tunnelAndStop()
        locationReset()
        stepEvidence()
        invalidData()
        print("PASS automatic vehicle entry, independent fixes, tunnel, stop, pedestrian, cycling, quality and time")
    }
}
