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
        HStack {
            Label(title, systemImage: systemImage)
                .allowsHitTesting(false).accessibilityHidden(true)
            Spacer(minLength: 0)
            SwitchControl(isOn: $isOn, title: title, identifier: identifier).fixedSize()
        }
        .frame(minHeight: 44)
        // Make the title and padding tappable, but never intercept or
        // double-handle touches on the switch above this background.
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { isOn.toggle() }
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct SwitchControl: UIViewRepresentable {
    @Binding var isOn: Bool
    let title: String
    let identifier: String

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Bool>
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
        if control.isOn != isOn { control.setOn(isOn, animated: false) }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISwitch, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }
}
