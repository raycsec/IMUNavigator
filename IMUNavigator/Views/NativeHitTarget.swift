// Debug-only geometry of a visible native control; no action is invoked here.
#if DEBUG
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated struct NativeHitTarget {
    let window: CGRect
    let control: CGRect
    var center: CGPoint { CGPoint(x: control.midX, y: control.midY) }
    // For the LTR archive UI gates, keep the entire horizontal movement on
    // the visible body button, never the ellipsis, trash, or another cell.
    // Both swipes must exceed even the largest production commit threshold
    // (130pt). A short row isn't a reason to test an easier gesture.
    var archiveSwipe: (from: CGPoint, to: CGPoint)? {
        let inset = min(8,control.width * 0.05)
        let a = CGPoint(x:control.maxX-inset,y:control.midY)
        let b = CGPoint(x:control.minX+inset,y:control.midY)
        guard a.x-b.x > 130 else { return nil }
        return (a,b)
    }
    init?(window: CGRect, control: CGRect) {
        guard [window.minX,window.minY,window.width,window.height,
               control.minX,control.minY,control.width,control.height].allSatisfy(\.isFinite),
              window.width > 0, window.height > 0, control.width >= 44, control.height >= 44,
              window.contains(control) else { return nil }
        self.window = window
        self.control = control
    }
    init?(record: String) {
        let parts = record.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count == 8 else { return nil }
        let n = parts.compactMap { Double($0) }.map { CGFloat($0) }
        guard n.count == 8, n[2] > 0, n[3] > 0, n[6] >= 44, n[7] >= 44 else { return nil }
        self.init(window: CGRect(x:n[0],y:n[1],width:n[2],height:n[3]),
                  control: CGRect(x:n[4],y:n[5],width:n[6],height:n[7]))
    }
    var record: String {
        [window.minX,window.minY,window.width,window.height,
         control.minX,control.minY,control.width,control.height]
            .map { String(Double($0)) }.joined(separator: ";")
    }
}

#if canImport(UIKit) && targetEnvironment(simulator)
import UIKit
extension UIButton {
    @MainActor func activeScreenTarget() -> NativeHitTarget? {
        guard isEnabled, !isHidden, let window, window.isKeyWindow, let scene = window.windowScene,
              scene.activationState == .foregroundActive else { return nil }
        let r = convert(bounds,to:window)
        guard let hit = window.hitTest(CGPoint(x:r.midX,y:r.midY),with:nil),
              hit === self || hit.isDescendant(of:self) else { return nil }
        return NativeHitTarget(window:window.convert(window.bounds,to:scene.screen.coordinateSpace),
                               control:window.convert(r,to:scene.screen.coordinateSpace))
    }
}
#endif
#endif
