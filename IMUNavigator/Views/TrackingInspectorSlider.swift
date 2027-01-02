import SwiftUI
import UIKit

#if DEBUG && targetEnvironment(simulator)
/// Read-only UI-test telemetry: UIKit's real rendered thumb rectangles in screen points.
/// No setting, thumb or test-expected value is changed by this observer.
private final class InspectorAuditSlider: UISlider {
    private let audit = ProcessInfo.processInfo.arguments.contains("--audit-yaw-touch")
    var lastEvent = "idle"
    override var accessibilityLabel:String? {
        get {
            guard audit,window != nil,bounds.width>0 else { return super.accessibilityLabel }
            let track=trackRect(forBounds:bounds)
            func center(_ v:Float)->CGPoint {
                let rect=thumbRect(forBounds:bounds,trackRect:track,value:v)
                let screen=UIAccessibility.convertToScreenCoordinates(rect,in:self)
                return CGPoint(x:screen.midX,y:screen.midY)
            }
            let low=center(minimumValue), high=center(maximumValue), thumb=center(value)
            return "thumb|\(low.x)|\(high.x)|\(thumb.x)|\(thumb.y)|\(lastEvent)"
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
        @objc func begin(_ slider:UISlider) { touching=true;lastCommitted=nil;audit("began",slider);owner.began() }
        @objc func change(_ slider:UISlider) {
            let v=current(slider)
            slider.accessibilityValue=String(format:"%.\(owner.digits)f",v)+owner.unit
            if touching || slider.isTracking { owner.changed(v) }
            else { lastCommitted=v;owner.ended(v) } // VoiceOver & keyboard
        }
        @objc func end(_ slider:UISlider) {
            let v=current(slider);touching=false;lastCommitted=v;audit("ended",slider)
            slider.setValue(Float(v),animated:false)
            slider.accessibilityValue=String(format:"%.\(owner.digits)f",v)+owner.unit
            owner.ended(v)
        }
        @objc func cancel(_ slider:UISlider) {
            // A scroll/resignation can interrupt a finger halfway across the track.
            // Cancel is not touch-up. Restore the committed angle, not this draft.
            touching=false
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
        let s=UISlider()
        #endif
        s.isContinuous=true
        s.minimumValue=Float(range.lowerBound);s.maximumValue=Float(range.upperBound)
        s.setValue(Float(value),animated:false)
        s.accessibilityIdentifier=identifier;s.accessibilityLabel=label
        s.addTarget(coordinator,action:#selector(Coordinator.begin(_:)),for:.touchDown)
        s.addTarget(coordinator,action:#selector(Coordinator.change(_:)),for:.valueChanged)
        s.addTarget(coordinator,action:#selector(Coordinator.end(_:)),for:[.touchUpInside,.touchUpOutside])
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
