import SwiftUI
import UIKit

/// A real, focusable primary action in each reusable List row. Horizontal
/// reveal/confirm gestures still belong to the surrounding row.
struct ArchiveOpenControl: UIViewRepresentable {
    let file: ArchiveFile
    let activate: () -> Void
    let reveal: () -> Void
    let arm: () -> Void

    final class OpenButton: UIButton {
        var openAction: (() -> Void)?
        var revealAction: (() -> Void)?
        var armAction: (() -> Void)?

        @objc func openFile() { openAction?() }
        @objc func showOperations() -> Bool {
            guard isEnabled, let revealAction else { return false }
            revealAction(); return true
        }
        @objc func armRemoval() -> Bool {
            guard isEnabled, let armAction else { return false }
            armAction(); return true
        }

        #if DEBUG && targetEnvironment(simulator)
        override var accessibilityValue: String? {
            get {
                guard ProcessInfo.processInfo.arguments.contains("--audit-archive-hit-target")
                else { return super.accessibilityValue }
                return activeScreenTarget()?.record
            }
            set { super.accessibilityValue = newValue }
        }
        #endif
    }
    func makeUIView(context: Context) -> OpenButton {
        let button = OpenButton(type:.system)
        button.contentHorizontalAlignment = .leading
        button.addTarget(button,action:#selector(OpenButton.openFile),for:.primaryActionTriggered)
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name:L("显示操作"),target:button,selector:#selector(OpenButton.showOperations)),
            UIAccessibilityCustomAction(name:L("删除"),target:button,selector:#selector(OpenButton.armRemoval))
        ]
        return button
    }
    func updateUIView(_ button: OpenButton, context: Context) {
        button.openAction = activate; button.revealAction = reveal; button.armAction = arm
        button.isEnabled = context.environment.isEnabled
        let date = file.date.formatted(date:.numeric,time:.standard)
        let title = file.name ?? date
        let size = ByteCountFormatter.string(fromByteCount:Int64(file.size),countStyle:.file)
        let subtitle = [file.name == nil ? nil : date, file.format, size].compactMap { $0 }.joined(separator:" · ")
        var style = UIButton.Configuration.plain()
        style.title = title; style.subtitle = subtitle
        style.titleAlignment = .leading
        style.titleLineBreakMode = .byTruncatingMiddle
        style.subtitleLineBreakMode = .byTruncatingTail
        style.titlePadding = 4; style.imagePadding = 12
        style.baseForegroundColor = .label
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle:.body)
            return outgoing
        }
        style.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle:.caption1)
            outgoing.foregroundColor = .secondaryLabel
            return outgoing
        }
        style.contentInsets = .init(top:5,leading:0,bottom:5,trailing:0)
        style.image = UIImage(systemName:file.format == "SQLite" ? "externaldrive.fill" : "doc.text.fill")
        style.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle:.body)
        button.configuration = style
        button.accessibilityIdentifier = "history.archive."+file.id.lastPathComponent
        button.accessibilityLabel = title+", "+subtitle
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.subtitleLabel?.adjustsFontForContentSizeCategory = true
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: OpenButton, context: Context) -> CGSize? {
        guard let width=proposal.width, width.isFinite, width > 0 else { return nil }
        let height=uiView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude)).height
        return CGSize(width:width,height:max(44,height))
    }
    static func dismantleUIView(_ button: OpenButton, coordinator: ()) {
        button.accessibilityCustomActions=nil
        button.openAction=nil; button.revealAction=nil; button.armAction=nil
    }
}

