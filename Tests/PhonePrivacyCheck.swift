import Foundation
@main struct PhonePrivacyCheck {
    static func main() {
        typealias P = PhonePrivacyState
        precondition(P.undecided.action == .request)
        for state in [P.denied,.limited] { precondition(state.action == .settings) }
        for state in [P.allowed,.whileUsing,.always,.restricted,.unsupported,.unknown] { precondition(state.action == .none) }
        for state in [P.undecided,.denied,.unknown,.restricted,.unsupported] { precondition(!state.locationGranted) }
        precondition(P.whileUsing.locationGranted && P.always.locationGranted)
        precondition(P.location(.denied,global:false) == .servicesOff)
        precondition(P.location(.undecided,global:false) == .servicesOff)
        precondition(P.location(.denied,global:true) == .denied)
        precondition(P.location(.restricted,global:false) == .restricted)
        precondition(P.location(.denied,global:nil) == .unknown)
        precondition(P.servicesOff.action == .none && !P.servicesOff.locationGranted)
        print("PASS privacy policy: prompt only while undetermined; Settings for denial; capability is not a grant")
    }
}
