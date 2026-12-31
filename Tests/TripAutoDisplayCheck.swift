import Foundation
@main enum TripAutoDisplayCheck {
    static func main() {
        let x=UUID(),y=UUID()
        precondition(TripAutomaticReturn.choice(endpoint:true,slots:[1,2]) == .endpoint)
        precondition(TripAutomaticReturn.choice(endpoint:false,slots:[2]) == .waypoint(2))
        precondition(TripAutomaticReturn.choice(endpoint:false,slots:[1,2]) == .chooseWaypoint)
        precondition(TripAutomaticReturn.choice(endpoint:false,slots:[]) == .unavailable)
        for searching in [false,true] {
            precondition(TripAutomaticReturn.display(request:x,accepted:x,returning:true,fresh:true,searching:searching) == .found)
            precondition(TripAutomaticReturn.display(request:x,accepted:y,returning:true,fresh:true,searching:searching) == .notFound)
            precondition(TripAutomaticReturn.display(request:x,accepted:x,returning:true,fresh:false,searching:searching) == .notFound)
            precondition(TripAutomaticReturn.display(request:x,accepted:x,returning:false,fresh:true,searching:searching) == .notFound)
            precondition(TripAutomaticReturn.display(request:nil,accepted:x,returning:true,fresh:true,searching:searching) == nil)
        }
        precondition(TripAutomaticReturn.display(request:x,accepted:nil,returning:false,fresh:false,searching:true) == .waiting)
        print("PASS automatic UI map selection, wrong archive/no fix/stale/manual and confirmed current result")
    }
}
