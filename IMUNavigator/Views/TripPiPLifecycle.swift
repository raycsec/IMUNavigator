// A return from .inactive alone (e.g. Control Center) is not a trip to another
// app. Observe handoffs; never translate a lifecycle event into a manual start.
nonisolated struct TripPiPLifecycle {
    enum Outcome: Equatable { case none, waiting, displayed, notStarted, closed }
    private(set) var recording = false
    private(set) var declinedThisTrip = false
    private(set) var outcome: Outcome = .none
    private var away = false
    mutating func recordingChanged(_ value: Bool) {
        guard value != recording else { return }
        recording = value; declinedThisTrip = false; outcome = .none; away = false
    }
    mutating func userRearmed() { declinedThisTrip = false; outcome = .none }
    func wantsInline(enabled: Bool, navigation: Bool) -> Bool {
        recording && enabled && navigation && !declinedThisTrip
    }
    mutating func leftForeground(eligible: Bool, windowActive: Bool) {
        guard !away else { return }
        away = true
        if windowActive { outcome = .displayed }
        else if eligible { outcome = .waiting }
    }
    mutating func returned(windowActive: Bool) {
        if away && outcome == .waiting && !windowActive { outcome = .notStarted }
        if away { declinedThisTrip = false }; away = false
    }
    mutating func didStart() { outcome = .displayed }
    mutating func didStop(restored: Bool) {
        if restored { outcome = .none }
        else { declinedThisTrip = recording; outcome = .closed }
    }
    // No positive state comes from eligibility, a timeout or foreground entry.
    mutating func declined() { if outcome != .displayed { outcome = .notStarted } }
}
