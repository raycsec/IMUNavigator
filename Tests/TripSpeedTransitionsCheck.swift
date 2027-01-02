import Foundation
@main enum TripSpeedTransitionsCheck {
    static func main() {
        var t=TripSpeedTransitions<Int>()
        for i in 0..<10000 {
            // Only three real samples encode both state changes, far from a geometric sampling stride.
            let known = i != 5173
            let v:Double = i == 5174 ? 0 : 7
            t.observe(i,id:i,available:known,speed:v)
        }
        let selected=t.including([0,4000,8000,9999],id:{ $0 })
        precondition(selected == [0,4000,5172,5173,5174,5175,8000,9999])
        var old=TripSpeedTransitions<Int>()
        for i in 0..<20 { old.observe(i,id:i,available:nil,speed:i%2==0 ? 0 : 7) }
        precondition(old.including([0,19],id:{$0}) == [0,19])
        var bounded=TripSpeedTransitions<Int>(limit:4)
        for i in 0..<20000 { bounded.observe(i,id:i,available:i%2==0,speed:1) }
        precondition(bounded.including([0,19999],id:{$0}) == [0,19996,19997,19998,19999])
        bounded.observe(5,id:5,available:false,speed:0)
        precondition(bounded.including([9,1],id:{$0}) == [9,1])
        print("PASS original ground-speed loss, stop and re-acquisition samples survive spatial thinning; bounded, legacy and unordered cases")
    }
}
