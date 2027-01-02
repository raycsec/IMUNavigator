import Foundation

@main struct TripUncertaintyCheck {
    static func main() {
        var trip = TripPositionUncertainty()
        precondition(trip.cumulative == 0 && trip.lastSecond == nil)
        for i in 1...128 { trip.observe(time:Double(i)/64,elapsed:1.0/64,variance:0.25,stopped:false) }
        precondition(trip.cumulative == 1 && trip.lastSecond == 0.5)
        for i in 129...256 { trip.observe(time:Double(i)/64,elapsed:1.0/64,variance:0.25,stopped:true) }
        precondition(trip.cumulative == 1 && trip.lastSecond == 0)
        trip.observe(time:500,elapsed:1.0/64,variance:1,stopped:false)
        precondition(trip.cumulative == 1+1.0/64 && trip.lastSecond == nil)
        for (t,dt,v) in [(499.0,0.1,1.0),(501,1,1),(501,0.1,-1),(501,0.1,.nan)] {
            trip.observe(time:t,elapsed:dt,variance:v,stopped:false)
        }
        precondition(trip.cumulative == 1+1.0/64)
        trip = TripPositionUncertainty()
        precondition(trip.cumulative == 0 && trip.lastSecond == nil)
        print("PASS trip uncertainty: accumulates meters; stop preserves total; incomplete windows absent; resets for a new trip")
    }
}
