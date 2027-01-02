import Foundation

@main enum TripAutoPiPLifecycleCheck {
    static func main() {
        var s=TripPiPLifecycle()
        precondition(!s.wantsInline(enabled:true,navigation:true))
        s.recordingChanged(true)
        precondition(s.wantsInline(enabled:true,navigation:true))
        precondition(!s.wantsInline(enabled:false,navigation:true) && !s.wantsInline(enabled:true,navigation:false))
        // Interruptions without background must not request/record a window.
        s.returned(windowActive:false)
        precondition(s.outcome == .none)
        s.leftForeground(eligible:true,windowActive:false)
        precondition(s.outcome == .waiting)
        s.leftForeground(eligible:true,windowActive:false)
        s.returned(windowActive:false)
        precondition(s.outcome == .notStarted)
        s.leftForeground(eligible:true,windowActive:false);s.didStart()
        precondition(s.outcome == .displayed)
        s.didStop(restored:false)
        precondition(!s.wantsInline(enabled:true,navigation:true) && s.outcome == .closed)
        // Simulated duplicate notifications and repeated same-trip configure
        // events must not reopen a window the person closed.
        s.recordingChanged(true);s.leftForeground(eligible:true,windowActive:false)
        precondition(s.outcome == .closed && !s.wantsInline(enabled:true,navigation:true))
        s.returned(windowActive:false)
        precondition(s.wantsInline(enabled:true,navigation:true))
        s.leftForeground(eligible:true,windowActive:false);s.didStart()
        s.returned(windowActive:true);s.didStop(restored:true)
        precondition(s.wantsInline(enabled:true,navigation:true) && s.outcome == .none)
        s.leftForeground(eligible:true,windowActive:false);s.declined();s.returned(windowActive:false)
        precondition(s.outcome == .notStarted)
        s.recordingChanged(false);precondition(s.outcome == .none && !s.wantsInline(enabled:true,navigation:true))
        print("PASS no trip / disabled / non-navigation / interruption / denied auto / real delegate-only start / close suppresses retry / next departure / restore / end")
    }
}
