import AppKit
import SwiftUI
import Testing
@testable import Observatory

/// The logbook's text boxes, when SwiftUI takes the line height of one font for that of another.
@MainActor
struct TextBoxFontTests {
    @Test func aBoxGivenTheHeightOfOtherTextPutsItRight() throws {
        let boxes = try Self.boxes(in: VStack(spacing: 0) {
            ForEach([27, 21], id: \.self) { size in
                TextField("Box", text: .constant("QJ1GYQ")).textFieldStyle(.plain).textBoxFont(size, .heavy)
            }
        }, wrong: { [27: 24, 21: 32][$0] })
        #expect(boxes.map(\.frame.height) == [32, 24])
        #expect(boxes.map(\.frame.minY) == [0, 32])
    }

    @Test func aLabelledBoxPutsItRight() throws {
        let boxes = try Self.boxes(in: LoggerField("Name", text: .constant("Gypsy"), prompt: "Any", size: 23), wrong: { $0 == 23 ? 17 : nil })
        #expect(boxes.map(\.frame.height) == [27])
    }

    /// The call and both reports.
    @Test func logEntryPutsItRight() throws {
        let model = LogEntryModel(book: LogBook(store: try LoggerTest.store()), radio: FakeRadio(), settings: LoggerSettingsStore(url: nil),
                                  lookup: FakeLookup(answers: [:]), pause: .zero)
        let boxes = try Self.boxes(in: LogEntryPanelView(model: model), wrong: { $0 == 24 ? 17 : nil }).filter { $0.fontSize > 23 }
        #expect(boxes.map(\.frame.height) == [28, 28, 28])
    }

    /// Every size and weight in use. Were the box's own idea of the height not SwiftUI's, it would leave the font
    /// it was asked for. One font can truly have the height of another here, so one of a few hairs under the size will do.
    @Test func aRightHeightIsLeftAlone() throws {
        for (size, weight) in [(12, .semibold), (12, .heavy), (14, .bold), (15, .heavy), (20, .bold), (20, .heavy), (22, .bold),
                               (24, .bold), (24, .heavy), (26, .heavy)] as [(CGFloat, Font.Weight)] {
            #expect(try Self.keepsItsFont(size) { $0.textBoxFont($1, weight) }, "\(size) \(weight)")
        }
        #expect(try Self.keepsItsFont(12) { $0.textBoxFont($1, .semibold).monospacedDigit() })
        #expect(try Self.keepsItsFont(14, secure: true) { $0.textBoxFont($1, .bold) })
    }

    /// A box that lives long meets more wrong heights than it may in a row, and is right after each. It works out
    /// the height of a size once.
    @Test func aLongLivedBoxNeverRunsOut() throws {
        let host = Host(TypedBox(size: 30))
        try host.layOut()
        var wrongs = 0
        for size in stride(from: 31.0, through: 44, by: 1) {
            host.show(TypedBox(size: size))
            // Whichever hair under the size the box is at by now.
            var isFirst = true
            try host.layOut {
                guard isFirst, abs($0 - size) < 0.5 else { return nil }
                isFirst = false
                wrongs += 1
                return 17
            }
            let room = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size))
            #expect(host.boxes.map(\.frame.height) == [room], "\(size)")
        }
        #expect(wrongs > 9)
        host.asked = []
        for size in [31.0, 32, 31, 32] {
            host.show(TypedBox(size: size))
            try host.layOut()
        }
        #expect(host.asked.filter { !$0.rounded }.isEmpty)
    }

    /// Heights that never come right are given up on.
    @Test func aBoxThatIsAlwaysWrongStopsAsking() throws {
        let host = Host(TypedBox(size: 50))
        // It stays with the ninth try, however often it is laid out.
        for passes in [10, 1, 2, 3] {
            try host.layOut(passes: passes) { (49...50).contains($0) ? 17 : nil }
            let size = try #require(host.boxes.first).fontSize
            #expect(abs(size - 49.991) < 0.0005, "\(size)")
        }
    }

    @Test func typingGoesOnThroughAChangeOfFont() throws {
        let host = Host(TypedBox(size: 46))
        try host.layOut()
        let field = try #require(host.fields.first)
        #expect(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("QJ1GYQ", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 1, length: 3))

        host.show(TypedBox(size: 47))
        try host.layOut { $0 == 47 ? 17 : nil }
        let box = try #require(host.boxes.first)
        #expect(box.fontSize < 47 && box.fontSize > 46.9)
        #expect(host.fields.first === field)
        #expect(field.currentEditor() === editor && host.window.firstResponder === editor)
        #expect(editor.string == "QJ1GYQ" && editor.selectedRange() == NSRange(location: 1, length: 3))
        editor.insertText("X", replacementRange: editor.selectedRange())
        try host.layOut()
        #expect(field.stringValue == "QXYQ")
    }

    private struct TypedBox: View {
        let size: CGFloat
        @State private var text = ""
        var body: some View { TextField("Box", text: $text).textFieldStyle(.plain).textBoxFont(size, .heavy) }
    }

    /// Whether a box with SwiftUI's own heights stays with the font it was given.
    private static func keepsItsFont(_ size: CGFloat, secure: Bool = false, _ font: (AnyView, CGFloat) -> some View) throws -> Bool {
        // Not the size itself, which the tests above have wrong.
        for hair in 1...5 {
            let asked = size - CGFloat(hair) * 0.0001
            let field = secure ? AnyView(SecureField("Box", text: .constant("QJ1"), prompt: Text("Not set")).textFieldStyle(.plain))
                               : AnyView(TextField("Box", text: .constant("QJ1")).textFieldStyle(.plain))
            let boxes = try boxes(in: font(field, asked)) { _ in nil }
            if boxes.count == 1, abs(boxes[0].fontSize - asked) < 0.00005 { return true }
        }
        return false
    }

    private static func boxes(in view: some View, wrong: @escaping (CGFloat) -> CGFloat?) throws -> [(frame: CGRect, fontSize: CGFloat)] {
        let host = Host(view)
        try host.layOut(wrong: wrong)
        return host.boxes
    }

    /// A window with one view, whose first line heights can be wrong.
    @MainActor private final class Host {
        let window: NSWindow
        private let view: NSHostingView<AnyView>
        /// The fonts whose line heights were worked out.
        var asked: [(size: CGFloat, rounded: Bool)] = []

        init(_ content: some View) {
            view = NSHostingView(rootView: Self.framed(content))
            view.frame = CGRect(x: 0, y: 0, width: 560, height: 560)
            window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
        }

        private static func framed(_ content: some View) -> AnyView { AnyView(content.frame(width: 560, height: 560, alignment: .top)) }

        func show(_ content: some View) { view.rootView = Self.framed(content) }

        /// SwiftUI remembers line heights by where a font is in memory, so a new font can get the height of one that
        /// is gone. Which one cannot be chosen, so here the first answer for a size that `wrong` knows is wrong instead.
        /// No other view in the tests has text of these sizes, as SwiftUI goes on remembering what it was told.
        func layOut(passes: Int = 10, wrong: @escaping (CGFloat) -> CGFloat? = { _ in nil }) throws {
            let method = try #require(class_getInstanceMethod(NSLayoutManager.self, #selector(NSLayoutManager.defaultLineHeight(for:))))
            typealias LineHeight = @convention(c) (NSLayoutManager, Selector, NSFont) -> CGFloat
            let own = method_getImplementation(method), real = unsafeBitCast(own, to: LineHeight.self)
            let stale: @convention(block) (NSLayoutManager, NSFont) -> CGFloat = { manager, font in
                // The text is rounded; the box measures the plain font, which is as high.
                let rounded = font.fontName.contains("Rounded")
                MainActor.assumeIsolated { self.asked.append((font.pointSize, rounded)) }
                return (rounded ? wrong(font.pointSize) : nil) ?? real(manager, #selector(NSLayoutManager.defaultLineHeight(for:)), font)
            }
            // Put back before anything else can run: nothing here waits.
            method_setImplementation(method, imp_implementationWithBlock(stale))
            defer { method_setImplementation(method, own) }
            if window.contentView !== view { window.contentView = view }
            for _ in 0..<passes { view.layoutSubtreeIfNeeded() }
        }

        var fields: [NSTextField] {
            var found: [NSTextField] = []
            func find(_ view: NSView) {
                if let field = view as? NSTextField { found.append(field) }
                view.subviews.forEach(find)
            }
            find(view)
            return found
        }

        var boxes: [(frame: CGRect, fontSize: CGFloat)] {
            fields.map { ($0.convert($0.bounds, to: view), $0.font?.pointSize ?? 0) }.sorted { $0.0.minY < $1.0.minY }
        }
    }
}
