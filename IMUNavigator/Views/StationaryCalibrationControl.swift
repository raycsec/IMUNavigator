import SwiftUI
import UIKit

/// The secondary action covers the row, not just the height of its text.
struct StationaryCalibrationControl: UIViewRepresentable {
    let action: () -> Void
    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func activate() { action() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }
    func makeUIView(context: Context) -> UIButton {
        #if DEBUG && targetEnvironment(simulator)
        let button = MeasurableDepartureButton(type: .system)
        #else
        let button = UIButton(type: .system)
        #endif
        var appearance = UIButton.Configuration.plain()
        appearance.image = UIImage(systemName: "timer")
        appearance.imagePadding = 8
        appearance.title = L("先做静止校准")
        appearance.titleLineBreakMode = .byWordWrapping
        appearance.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
        button.configuration = appearance
        button.contentHorizontalAlignment = .leading
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityLabel = appearance.title
        button.accessibilityIdentifier = "departure.static"
        button.addTarget(context.coordinator, action: #selector(Coordinator.activate), for: .primaryActionTriggered)
        return button
    }
    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.action = action
        uiView.isEnabled = context.environment.isEnabled
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
        return CGSize(width: w, height: max(44, measured.height))
    }
}

#if DEBUG && targetEnvironment(simulator)
private final class MeasurableDepartureButton: UIButton {
    override var accessibilityValue: String? {
        get {
            guard ProcessInfo.processInfo.arguments.contains("--audit-display-hit-target") else {
                return super.accessibilityValue
            }
            return activeScreenTarget()?.record
        }
        set { super.accessibilityValue = newValue }
    }
}
#endif
