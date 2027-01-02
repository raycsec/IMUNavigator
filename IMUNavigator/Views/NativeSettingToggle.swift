import SwiftUI
import UIKit

/// The native switch owns both the AX identifier and the actual valueChanged
/// action. A Form Toggle can instead expose a row-wide switch wrapped around
/// the real switch, leaving its default activation point over the title.
struct NativeSettingToggle: View {
    private let titleKey: String
    private let systemImage: String
    @Binding private var isOn: Bool
    private let identifier: String

    init(_ titleKey: String, systemImage: String, isOn: Binding<Bool>, identifier: String) {
        self.titleKey = titleKey
        self.systemImage = systemImage
        _isOn = isOn
        self.identifier = identifier
    }

    var body: some View {
        let title = L(titleKey)
        HStack(spacing: 0) {
            // Only the title region has a row gesture. Its hit shape ends
            // before the native switch; one tap cannot reach both writers.
            Label(title, systemImage: systemImage)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle()).onTapGesture { isOn.toggle() }
                .accessibilityHidden(true)
            SwitchControl(isOn: $isOn, title: title, identifier: identifier).fixedSize()
        }
        .accessibilityElement(children: .contain)
    }
}

private struct SwitchControl: UIViewRepresentable {
    @Binding var isOn: Bool
    let title: String
    let identifier: String

    #if DEBUG && targetEnvironment(simulator)
    @Environment(\.settingTouchProbe) var probe
    #endif

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Bool>
        var lastRendered: Bool?
        init(_ selection: Binding<Bool>) { self.selection = selection }
        @objc func changed(_ sender: UISwitch) { selection.wrappedValue = sender.isOn }
    }

    func makeCoordinator() -> Coordinator { Coordinator($isOn) }
    func makeUIView(context: Context) -> UISwitch {
        let control = UISwitch()
        control.onTintColor = UIColor(Color.rayAccent)
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return control
    }
    func updateUIView(_ control: UISwitch, context: Context) {
        context.coordinator.selection = $isOn
        control.accessibilityIdentifier = identifier
        control.accessibilityLabel = title
        control.isEnabled = context.environment.isEnabled
        // Sensor/scene publications may redraw the Form during UIControl
        // tracking. An unchanged model is not a new command to the thumb.
        if context.coordinator.lastRendered != isOn {
            context.coordinator.lastRendered = isOn
            if control.isOn != isOn { control.setOn(isOn, animated: false) }
        }
        #if DEBUG && targetEnvironment(simulator)
        probe?.attach(control)
        #endif
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISwitch, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Observer only. Never sets a value, invokes an action, or synthesizes input.
@MainActor final class SettingTouchProbe: NSObject {
    private weak var control: UISwitch?
    private var changes = 0
    func attach(_ sender: UISwitch) {
        guard sender !== control else { return }
        control?.removeTarget(self, action: #selector(changed), for: .valueChanged)
        control = sender
        sender.addTarget(self, action: #selector(changed), for: .valueChanged)
    }
    @objc private func changed() { changes += 1 }

    var record: String {
        guard let control, control.isEnabled, !control.isHidden,
              let window = control.window, window.isKeyWindow, !window.isHidden,
              let scene = window.windowScene, scene.activationState == .foregroundActive else { return "" }
        let local = control.convert(control.bounds, to: window)
        let p = CGPoint(x: local.midX, y: local.midY)
        guard local.width > 0, local.height > 0, window.bounds.contains(local),
              let hit = window.hitTest(p, with: nil), hit === control || hit.isDescendant(of: control)
        else { return "" }
        let space = scene.screen.coordinateSpace
        let bounds = window.convert(window.bounds, to: space), face = window.convert(local, to: space)
        guard !face.isEmpty, bounds.contains(face), face.midX.isFinite, face.midY.isFinite else { return "" }
        return "switchWindow=\(bounds); switchFace=\(face); hitX=\(face.midX); hitY=\(face.midY); valueChanges=\(changes); pid=\(ProcessInfo.processInfo.processIdentifier)"
    }
}
private struct SettingTouchProbeKey: EnvironmentKey { static let defaultValue: SettingTouchProbe? = nil }
extension EnvironmentValues {
    var settingTouchProbe: SettingTouchProbe? {
        get { self[SettingTouchProbeKey.self] }
        set { self[SettingTouchProbeKey.self] = newValue }
    }
}
#endif
