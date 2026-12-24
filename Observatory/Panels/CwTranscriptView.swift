import AppKit
import SwiftUI

/// A decoded-text window: a read-only, selectable text view that follows the newest copy while
/// it is scrolled to the end (scrolling up to re-read pauses following until you return).
/// Double-click a word to make it His Call; right-click a word for His Call or Name.
struct CwTranscriptView: NSViewRepresentable {
    let text: NSAttributedString
    /// For the follow-the-end slack: about one and a half lines.
    let fontSize: CGFloat
    /// The selection changed (empty when nothing is selected).
    let onSelection: (String) -> Void
    let onHisCall: (String) -> Void
    let onName: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = GrabTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isRichText = true
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineBreakMode = .byCharWrapping
        tv.delegate = context.coordinator
        scroll.documentView = tv

        context.coordinator.scroll = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator,
                                               selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.onSelection = onSelection
        c.slack = fontSize * 1.5
        guard let tv = scroll.documentView as? GrabTextView else { return }
        tv.onHisCall = onHisCall
        tv.onName = onName
        guard let storage = tv.textStorage, !storage.isEqual(to: text) else { return }
        let follow = c.followEnd
        c.updating = true
        let selection = tv.selectedRanges
        storage.setAttributedString(text)
        // Keep a selection the operator is making while copy streams in, if it still fits.
        let length = storage.length
        let kept = selection.filter { NSMaxRange($0.rangeValue) <= length }
        if !kept.isEmpty { tv.selectedRanges = kept }
        c.updating = false
        if follow { tv.scrollToEndOfDocument(nil) }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var scroll: NSScrollView?
        var onSelection: (String) -> Void = { _ in }
        var followEnd = true
        var updating = false
        var slack: CGFloat = 18

        @objc func scrolled() {
            guard !updating, let scroll, let doc = scroll.documentView else { return }
            let visible = scroll.contentView.bounds
            followEnd = visible.maxY >= doc.bounds.height - slack
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let tv = notification.object as? NSTextView else { return }
            let ns = tv.string as NSString
            let text = tv.selectedRanges.map { ns.substring(with: $0.rangeValue) }.joined()
            // After this update pass: SwiftUI state must not change while it draws.
            DispatchQueue.main.async { [onSelection] in onSelection(text) }
        }
    }
}

/// The transcript's text view: double-click a word for His Call, right-click for a menu.
final class GrabTextView: NSTextView {
    var onHisCall: (String) -> Void = { _ in }
    var onName: (String) -> Void = { _ in }

    /// The word under a point in this view, by the panel's own word rule (letters, digits, /).
    private func word(at point: NSPoint) -> String {
        let text = string
        let i = min(characterIndexForInsertion(at: point), text.utf16.count)
        // The text view counts UTF-16 units; the word rule counts characters.
        let offset = text.distance(from: text.startIndex, to: String.Index(utf16Offset: i, in: text))
        return CwTranscript.word(in: text, at: offset)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2 else { return }
        let w = word(at: convert(event.locationInWindow, from: nil))
        if !w.isEmpty { onHisCall(w.uppercased()) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let w = word(at: convert(event.locationInWindow, from: nil))
        let menu = NSMenu()
        let his = NSMenuItem(title: "→ His Call:  \(w.uppercased())", action: #selector(grabHisCall(_:)),
                             keyEquivalent: "")
        let name = NSMenuItem(title: "→ Name:  \(w)", action: #selector(grabName(_:)), keyEquivalent: "")
        for item in [his, name] {
            item.target = self
            item.representedObject = w
            item.isEnabled = !w.isEmpty
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        return menu
    }

    @objc private func grabHisCall(_ sender: NSMenuItem) {
        if let w = sender.representedObject as? String { onHisCall(w.uppercased()) }
    }

    @objc private func grabName(_ sender: NSMenuItem) {
        if let w = sender.representedObject as? String { onName(w) }
    }
}
