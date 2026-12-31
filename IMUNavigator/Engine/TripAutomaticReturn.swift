import Foundation

/// Presentation policy only. An archive's existence or file name is not a
/// position fix. All positives come from the existing trusted map match.
nonisolated enum TripAutomaticReturn {
    enum Choice:Equatable { case endpoint, waypoint(Int), chooseWaypoint, unavailable }
    enum Display:Equatable { case waiting, found, notFound }
    static func choice(endpoint:Bool,slots:[Int])->Choice {
        if endpoint { return .endpoint }
        if slots.count==1 { return .waypoint(slots[0]) }
        return slots.isEmpty ? .unavailable : .chooseWaypoint
    }
    static func display(request:UUID?,accepted:UUID?,returning:Bool,fresh:Bool,searching:Bool)->Display? {
        guard let request else { return nil }
        if request==accepted,returning,fresh { return .found }
        if searching && accepted==nil { return .waiting }
        return .notFound
    }
}
