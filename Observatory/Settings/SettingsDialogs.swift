import AppKit
import SwiftUI

/// The Settings pages' questions and notices, as AppKit alerts.
///
/// SwiftUI presentations (`.alert`, `.confirmationDialog`, `.sheet`) did not appear in the
/// hybrid app, where Qt owns the run loop; `NSAlert.runModal` runs its own modal loop, as the
/// console's TX switch does (TxLiveSwitch.confirmTurnOn).
@MainActor
enum SettingsDialogs {
    /// True when the operator confirms. A destructive action gets a warning style.
    static func confirm(_ title: String, _ message: String = "", button: String,
                        destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = destructive ? .warning : .informational
        alert.messageText = title
        alert.informativeText = message
        let ok = alert.addButton(withTitle: button)
        ok.hasDestructiveAction = destructive
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The index of the button the operator picked, or nil for Cancel.
    static func choose(_ title: String, _ message: String = "", buttons: [String]) -> Int? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for b in buttons { alert.addButton(withTitle: b) }
        alert.addButton(withTitle: "Cancel")
        let i = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return i >= 0 && i < buttons.count ? i : nil
    }

    /// The text the operator entered (trimmed), or nil for Cancel. An empty entry is
    /// returned only when `allowEmpty`.
    static func prompt(_ title: String, _ message: String = "", text: String = "", placeholder: String = "",
                       button: String = "OK", allowEmpty: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let (field, box) = textBox(NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = text
        field.placeholderString = placeholder
        alert.accessoryView = box
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty && !allowEmpty ? nil : v
    }

    /// An alert's text field and the view to put in the alert: the system's own field, or in a scheme the box
    /// that the app's cards have.
    static func textBox(_ frame: NSRect) -> (field: NSTextField, view: NSView) {
        guard LoggerStyle.scheme != nil else {
            let field = NSTextField(frame: frame)
            return (field, field)
        }
        let box = DialogTextBox(frame: frame)
        return (box.field, box)
    }

    static func notify(_ title: String, _ message: String = "", warning: Bool = false) {
        let alert = NSAlert()
        alert.alertStyle = warning ? .warning : .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// A checklist: the ids the operator leaves ticked, or nil for Cancel.
    ///
    /// AppKit checkboxes, like `prompt`'s text field: a SwiftUI checklist hosted in the alert
    /// never redrew while `runModal` ran, so ticks and Select none showed no change.
    static func checklist(_ title: String, _ message: String, items: [(id: String, label: String, detail: String)],
                          initiallyOn: Set<String>, button: String) -> [String]? {
        let list = ChecklistAccessory(items: items, on: initiallyOn)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = list.view
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return list.chosen
    }
}

/// `LyraBoxTextFieldStyle`'s box in AppKit, for an alert. Always dark, as the box is.
@MainActor
final class DialogTextBox: NSView {
    let field: NSTextField = Field()

    /// Tells its box when typing starts and ends.
    private final class Field: NSTextField {
        /// In the grey the app's other boxes have.
        override var placeholderString: String? {
            didSet {
                placeholderAttributedString = placeholderString.map {
                    NSAttributedString(string: $0, attributes: [.foregroundColor: NSColor(LoggerStyle.placeholder),
                                                                .font: font ?? .systemFont(ofSize: NSFont.systemFontSize)])
                }
            }
        }

        override func becomeFirstResponder() -> Bool {
            let took = super.becomeFirstResponder()
            if took { (superview as? DialogTextBox)?.outline(focused: true) }
            return took
        }

        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            (superview as? DialogTextBox)?.outline(focused: false)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor(LoggerStyle.textBox).cgColor
        outline(focused: false)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .white
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        let height = field.fittingSize.height
        field.frame = NSRect(x: 6, y: (bounds.height - height) / 2, width: bounds.width - 12, height: height)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code only") }

    private func outline(focused: Bool) {
        layer?.borderColor = NSColor(focused ? LoggerStyle.blue : LoggerStyle.line).cgColor
        layer?.borderWidth = focused ? 2 : 1
    }
}

/// The checklist inside `SettingsDialogs.checklist`'s alert: one checkbox per item, with its
/// detail under it, in a scroll view, then Select all / Select none.
@MainActor
final class ChecklistAccessory: NSObject {
    let ids: [String]
    let boxes: [NSButton]
    let selectAll: NSButton
    let selectNone: NSButton
    let view: NSView

    static let width: CGFloat = 420
    static let maxListHeight: CGFloat = 300

    init(items: [(id: String, label: String, detail: String)], on: Set<String>) {
        ids = items.map(\.id)
        boxes = items.map { item in
            let b = NSButton(checkboxWithTitle: item.label, target: nil, action: nil)
            b.state = on.contains(item.id) ? .on : .off
            b.setAccessibilityHelp(item.detail.isEmpty ? nil : item.detail)
            return b
        }
        selectAll = NSButton(title: "Select all", target: nil, action: nil)
        selectNone = NSButton(title: "Select none", target: nil, action: nil)

        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        for (item, box) in zip(items, boxes) {
            let row = NSStackView(views: [box])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 1
            if !item.detail.isEmpty {
                let detail = NSTextField(wrappingLabelWithString: item.detail)
                detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                detail.textColor = .secondaryLabelColor
                detail.preferredMaxLayoutWidth = Self.width - 40
                // Lines up under the checkbox's title, not its box.
                let indent = NSStackView(views: [detail])
                indent.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
                row.addArrangedSubview(indent)
            }
            rows.addArrangedSubview(row)
        }
        rows.translatesAutoresizingMaskIntoConstraints = false
        let fitting = rows.fittingSize
        rows.frame = NSRect(x: 0, y: 0, width: Self.width - 20, height: fitting.height)
        rows.translatesAutoresizingMaskIntoConstraints = true

        let doc = FlippedView(frame: rows.frame)
        doc.addSubview(rows)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.width,
                                                height: min(Self.maxListHeight, fitting.height)))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc

        for b in [selectAll, selectNone] { b.controlSize = .small; b.bezelStyle = .rounded }
        let buttons = NSStackView(views: [selectAll, selectNone])
        buttons.orientation = .horizontal
        buttons.frame = NSRect(x: 0, y: 0, width: Self.width, height: 24)

        let height = scroll.frame.height + 8 + buttons.frame.height
        view = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        scroll.frame.origin.y = buttons.frame.height + 8
        view.addSubview(scroll)
        view.addSubview(buttons)
        super.init()
        selectAll.target = self
        selectAll.action = #selector(tickAll)
        selectNone.target = self
        selectNone.action = #selector(tickNone)
    }

    /// The ticked ids, in the items' order.
    var chosen: [String] { zip(ids, boxes).filter { $0.1.state == .on }.map(\.0) }

    @objc func tickAll() { for b in boxes { b.state = .on } }
    @objc func tickNone() { for b in boxes { b.state = .off } }
}

/// Lays the checklist out top-down inside its scroll view.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
