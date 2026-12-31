import Foundation

/// Presentation only. A local frame is never mixed with the route history.
enum DepthDisplayPolicy {
    enum Mode { case hidden, currentFrame, registered }
    nonisolated static func select(age: Double, normal: Bool, motionLimited: Bool,
                                   passenger: Bool, rapid: Bool, validPose: Bool) -> Mode {
        guard age.isFinite, age >= 0, age < 0.30, normal || motionLimited else { return .hidden }
        if passenger || motionLimited || rapid { return .currentFrame }
        return validPose ? .registered : .hidden
    }
}
