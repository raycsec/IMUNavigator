import Foundation

/// Decisions are for the viewport only. A current-frame preview is never integrated into a route or map.
enum DepthDisplayPolicy {
    enum Mode { case hidden, currentFrame, registered }

    nonisolated static func select(age: Double, normal: Bool, motionLimited: Bool,
                                   passenger: Bool, rapid: Bool, validPose: Bool,
                                   hasDepthFrame: Bool = false) -> Mode {
        guard age.isFinite, age >= 0, age < 0.30 else { return .hidden }
        if normal && validPose && !motionLimited && !passenger && !rapid { return .registered }
        // A depth pixel and its lens calibration live in the camera's own frame, even while
        // ARKit initializes/relocalizes. The renderer validates both buffers and intrinsics
        // before submitting. Without measured depth we keep the existing no-history rules.
        if hasDepthFrame || motionLimited || (normal && (passenger || rapid)) { return .currentFrame }
        return .hidden
    }

    nonisolated static func usableLens(fx: Float, fy: Float, cx: Float, cy: Float) -> Bool {
        fx.isFinite && fx > 0 && fy.isFinite && fy > 0 && cx.isFinite && cy.isFinite
    }
}
