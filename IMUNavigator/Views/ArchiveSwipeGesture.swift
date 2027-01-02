import SwiftUI
import UIKit

/// An actual directional UIKit recognizer, rather than a zero-distance drag on a
/// SwiftUI List. Fail vertical intent before beginning, so scrolling still belongs
/// to the list. Button taps and assistive actions do not require a pan.
struct ArchiveSwipeGesture<ID: Hashable & Sendable>: UIGestureRecognizerRepresentable {
    typealias Lease = ArchiveDeleteInteraction<ID>.Touch
    let id: ID
    let width: Double
    let isRTL: Bool
    let begin: () -> Lease?
    let ended: (Lease, Double, Double, Double) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var lease: Lease?
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Do not make the vertical List wait on our horizontal recognizer.
            guard let list = other.view as? UIScrollView else { return false }
            return other === list.panGestureRecognizer
        }
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let delta = pan.velocity(in:nil)
            return abs(delta.x) > 1.5 * abs(delta.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        switch pan.state {
        case .began: coordinator.lease = begin()
        case .ended:
            defer { coordinator.lease = nil }
            guard let lease = coordinator.lease else { return }
            let t = pan.translation(in:nil)
            ended(lease,Double(isRTL ? t.x : -t.x),Double(t.y),width)
        case .failed, .cancelled: coordinator.lease = nil
        default: break
        }
    }
}
