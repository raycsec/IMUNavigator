import SwiftUI
import UIKit

/// Resolve a finger drag against the actual endpoint thumb centers, not the view
/// edges. Includes the initial grab offset so touching the edge of the thumb
/// does not jump the value. The signed span also handles right-to-left tracks.
struct InspectorThumbProjection {
    let minimumX: CGFloat
    let span: CGFloat
    let grabOffset: CGFloat

    init?(minimumX: CGFloat, maximumX: CGFloat, thumbX: CGFloat, fingerX: CGFloat, thumbWidth: CGFloat) {
        let span = maximumX - minimumX
        guard [minimumX, maximumX, thumbX, fingerX, thumbWidth, span].allSatisfy({ $0.isFinite }),
              abs(span) >= 1, thumbWidth > 0 else { return nil }
        self.minimumX = minimumX
        self.span = span
        // Preserve an actual thumb grab. A track press (or delayed delivery
        // after the finger has left the thumb) seeks to the touch instead.
        let offset = fingerX - thumbX
        self.grabOffset = abs(offset) <= thumbWidth / 2 ? offset : 0
    }

    func fraction(at x: CGFloat) -> Double? {
        guard x.isFinite else { return nil }
        return Double(min(1, max(0, (x - grabOffset - minimumX) / span)))
    }
}


/// Keep UIKit's physical touch available when a generated control action has
/// no UIEvent (e.g. UIKit first sends a coalesced value notification).
private class InspectorTouchSlider: UISlider {
    private(set) weak var trackedFinger: UITouch?
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        trackedFinger = touch
        let accepted = super.beginTracking(touch, with: event)
        if !accepted { trackedFinger = nil }
        return accepted
    }
    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        trackedFinger = nil
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        trackedFinger = nil
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Read-only UI-test telemetry: UIKit's real rendered thumb rectangles in screen points.
/// No setting, thumb or test-expected value is changed by this observer.
private final class InspectorAuditSlider: InspectorTouchSlider {
    private let auditYaw = ProcessInfo.processInfo.arguments.contains("--audit-yaw-touch")
    private let auditMemory = ProcessInfo.processInfo.arguments.contains("--audit-memory-touch")
    var lastEvent = "idle"
    var pointerAudit = "no physical touch observed"
    override var accessibilityLabel:String? {
        get {
            let memory = accessibilityIdentifier == "settings.slamMemory" || accessibilityIdentifier == "settings.cloudMemory"
            guard (auditYaw && accessibilityIdentifier == "alignment.yaw") || (auditMemory && memory),
                  window != nil,bounds.width>0 else { return super.accessibilityLabel }
            let track=trackRect(forBounds:bounds)
            func center(_ v:Float)->CGPoint {
                let rect=thumbRect(forBounds:bounds,trackRect:track,value:v)
                let screen=UIAccessibility.convertToScreenCoordinates(rect,in:self)
                return CGPoint(x:screen.midX,y:screen.midY)
            }
            let low=center(minimumValue), high=center(maximumValue), thumb=center(value)
            return "thumb|\(low.x)|\(high.x)|\(thumb.x)|\(thumb.y)|\(pointerAudit)|\(lastEvent)"
        }
        set { super.accessibilityLabel=newValue }
    }
}
#endif

/// UIKit owns the thumb while a touch/VoiceOver adjustment is in flight.
/// Sensor-driven SwiftUI redraws must not write an older saved value into it.
struct TrackingInspectorSlider: UIViewRepresentable {
    let value:Double
    let range:ClosedRange<Double>
    let step:Double
    let digits:Int
    let unit:String
    let label:String
    let identifier:String
    let began:()->Void
    let changed:(Double)->Void
    let ended:(Double)->Void
    let cancelled:()->Void

    @MainActor final class Coordinator:NSObject {
        var owner:TrackingInspectorSlider
        var touching=false
        var lastCommitted:Double?
        init(_ owner:TrackingInspectorSlider) { self.owner=owner }
        private func current(_ slider:UISlider)->Double {
            let base=owner.range.lowerBound
            return min(owner.range.upperBound,max(base,base+((Double(slider.value)-base)/owner.step).rounded()*owner.step))
        }
        private func audit(_ event:String,_ slider:UISlider) {
            #if DEBUG && targetEnvironment(simulator)
            (slider as? InspectorAuditSlider)?.lastEvent=event
            #endif
        }
        private var activeTouch: UITouch?
        private var drag: InspectorThumbProjection?
        private var lastDraft: Double?

        private func finger(in event: UIEvent?, slider: UISlider) -> UITouch? {
            // Some UIKit control actions do not carry a UIEvent. A UITouch is
            // updated in place until release, so use the original finger there;
            // never substitute a second finger.
            if let activeTouch {
                guard let touches = event?.allTouches else { return activeTouch }
                return touches.contains(activeTouch) ? activeTouch : nil
            }
            if let tracked = (slider as? InspectorTouchSlider)?.trackedFinger { return tracked }
            guard let touches = event?.allTouches else { return nil }
            let hits = touches.filter { touch in
                guard let view = touch.view else { return false }
                return view === slider || view.isDescendant(of: slider)
            }
            return hits.count == 1 ? hits.first : nil
        }

        @objc func begin(_ slider: UISlider, event: UIEvent?) {
            touching = true
            lastCommitted = nil
            lastDraft = nil
            activeTouch = nil
            drag = nil
            if let touch = finger(in: event, slider: slider) {
                let track = slider.trackRect(forBounds: slider.bounds)
                func center(_ value: Float) -> CGFloat {
                    slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: value).midX
                }
                activeTouch = touch
                drag = InspectorThumbProjection(minimumX: center(slider.minimumValue),
                                               maximumX: center(slider.maximumValue),
                                               thumbX: center(slider.value),
                                               fingerX: touch.location(in: slider).x,
                                               thumbWidth: slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.value).width)
            }
            audit("began", slider)
            owner.began()
        }

        /// UIControl may end a fast drag with only an intermediate .valueChanged
        /// sample. Use the same finger that began this transaction; a real release
        /// position, when present, takes precedence over that stale native value.
        /// Programmatic actions, keyboard and VoiceOver still use UIKit's value.
        private func syncPointer(_ slider: UISlider, event: UIEvent?) {
            guard touching, let drag, let touch = finger(in: event, slider: slider) else { return }
            let x = touch.location(in: slider).x
            guard let fraction = drag.fraction(at: x) else { return }
            let raw = owner.range.lowerBound + fraction * (owner.range.upperBound - owner.range.lowerBound)
            slider.setValue(Float(raw), animated: false)
            #if DEBUG && targetEnvironment(simulator)
            (slider as? InspectorAuditSlider)?.pointerAudit =
                "fingerX=\(x); minX=\(drag.minimumX); span=\(drag.span); grab=\(drag.grabOffset); phase=\(touch.phase.rawValue)"
            #endif
        }

        @objc func change(_ slider: UISlider, event: UIEvent?) {
            syncPointer(slider, event: event)
            let v = current(slider)
            slider.accessibilityValue = String(format:"%.\(owner.digits)f", v) + owner.unit
            if touching || slider.isTracking {
                guard lastDraft != v else { return }
                lastDraft = v
                owner.changed(v)
            } else {
                lastCommitted = v
                owner.ended(v) // VoiceOver & keyboard
            }
        }

        @objc func end(_ slider: UISlider, event: UIEvent?) {
            syncPointer(slider, event: event)
            let v = current(slider)
            touching = false
            activeTouch = nil
            drag = nil
            lastDraft = nil
            lastCommitted = v
            audit("ended", slider)
            slider.setValue(Float(v), animated: false)
            slider.accessibilityValue = String(format:"%.\(owner.digits)f", v) + owner.unit
            owner.ended(v)
        }
        @objc func cancel(_ slider:UISlider) {
            // A scroll/resignation can interrupt a finger halfway across the track.
            // Cancel is not touch-up. Restore the committed value, not this draft.
            touching=false;activeTouch=nil;drag=nil;lastDraft=nil
            let v=owner.value
            lastCommitted=v; slider.setValue(Float(v),animated:false)
            slider.accessibilityValue=String(format:"%.\(owner.digits)f",v)+owner.unit
            audit("cancelled",slider)
            owner.cancelled()
        }
    }
    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeUIView(context:Context)->UISlider { control(coordinator:context.coordinator) }
    func control(coordinator:Coordinator)->UISlider {
        #if DEBUG && targetEnvironment(simulator)
        let s:UISlider=InspectorAuditSlider()
        #else
        let s=InspectorTouchSlider()
        #endif
        s.isContinuous=true
        s.minimumValue=Float(range.lowerBound);s.maximumValue=Float(range.upperBound)
        s.setValue(Float(value),animated:false)
        s.accessibilityIdentifier=identifier;s.accessibilityLabel=label
        s.addTarget(coordinator,action:#selector(Coordinator.begin(_:event:)),for:.touchDown)
        s.addTarget(coordinator,action:#selector(Coordinator.change(_:event:)),for:[.valueChanged,.touchDragInside,.touchDragOutside])
        s.addTarget(coordinator,action:#selector(Coordinator.end(_:event:)),for:[.touchUpInside,.touchUpOutside])
        s.addTarget(coordinator,action:#selector(Coordinator.cancel(_:)),for:.touchCancel)
        return s
    }
    func updateUIView(_ s:UISlider,context:Context) {
        let core=context.coordinator;core.owner=self
        guard !core.touching,!s.isTracking else { return }
        // A queued SwiftUI render from the last drag can still carry its older
        // value before the AppStorage commit is observed. Read back the commit.
        if let awaiting=core.lastCommitted {
            guard abs(awaiting-value) < max(1e-7,step/3) else { return }
            core.lastCommitted=nil
        }
        if abs(Double(s.value)-value)>step/3 { s.setValue(Float(value),animated:false) }
        s.accessibilityValue=String(format:"%.\(digits)f",value)+unit;s.accessibilityLabel=label
    }
}
