// Lyra Glass: the Help window. Its words are docs/help/LYRA_GLASS.md, which is copied into the app.
import AppKit
import SwiftUI

struct HelpTopic: Identifiable, Equatable {
    enum Block: Equatable { case heading(String), text(String), item(mark: String, String) }
    let title: String
    var blocks: [Block] = []
    var id: String { title }

    /// Reads the few kinds of line the help file uses: `##` starts a topic, `###` is a heading in it, and lines that
    /// start with `-` or a number are lists. The rest are paragraphs, one to a line.
    static func read(_ file: String) -> [HelpTopic] {
        var topics: [HelpTopic] = []
        for line in file.split(separator: "\n") {
            if line.hasPrefix("## ") { topics.append(HelpTopic(title: String(line.dropFirst(3)))); continue }
            guard !topics.isEmpty else { continue }
            let block: Block = if line.hasPrefix("### ") { .heading(String(line.dropFirst(4))) }
                else if line.hasPrefix("- ") { .item(mark: "\u{2022}", String(line.dropFirst(2))) }
                else if let m = line.prefixMatch(of: #/(\d+\.) /#) { .item(mark: String(m.1), String(line[m.range.upperBound...])) }
                else { .text(String(line)) }
            topics[topics.count - 1].blocks.append(block)
        }
        return topics
    }

    static let all: [HelpTopic] = {
        guard let url = Bundle.main.url(forResource: "LYRA_GLASS", withExtension: "md"),
              let file = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return read(file)
    }()

    func matches(_ words: String) -> Bool {
        let words = words.trimmingCharacters(in: .whitespaces)
        return words.isEmpty || ([title] + blocks.map(\.words)).contains { $0.localizedStandardContains(words) }
    }
}

extension HelpTopic.Block {
    /// What it says, without the marks for bold.
    var words: String {
        switch self {
        case .heading(let s), .text(let s), .item(_, let s): s.replacing("**", with: "")
        }
    }
}

struct HelpView: View {
    let topics: [HelpTopic]
    @Binding var chosen: String?
    @State private var search = ""

    var body: some View {
        let found = topics.filter { $0.matches(search) }
        let topic = found.first { $0.title == chosen } ?? found.first
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Search help", text: $search, prompt: LoggerStyle.prompt("Search help")).textFieldStyle(.lyraBox).padding(.bottom, 8)
                ForEach(found) { t in
                    Button { chosen = t.title } label: {
                        Text(t.title).font(.system(size: 13, weight: t == topic ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 6)
                            .background(t == topic ? AnyShapeStyle(.white.opacity(0.14)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(t == topic ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(12).frame(width: 215).background(.black.opacity(0.25))
            if let topic {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(topic.title).font(.system(size: 24, weight: .bold)).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                        ForEach(Array(topic.blocks.enumerated()), id: \.offset) { _, block in row(block) }
                    }
                    .textSelection(.enabled).padding(24).frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(topic.title)
            } else {
                Text(topics.isEmpty ? "The help file is missing from this copy of Lyra Glass" : "Nothing in the help matches")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 620, minHeight: 380)
        .background(Color(white: 0.12)).environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func row(_ block: HelpTopic.Block) -> some View {
        switch block {
        case .heading(let s): Text(s).font(.system(size: 16, weight: .semibold)).padding(.top, 10).accessibilityAddTraits(.isHeader)
        case .text(let s): words(s)
        case .item(let mark, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mark).font(.system(size: 14)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 14, alignment: .trailing)
                words(s)
            }
        }
    }

    private func words(_ s: String) -> some View {
        Text((try? AttributedString(markdown: s)) ?? AttributedString(s))
            .font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
}

/// One window, raised each time it is asked for.
@MainActor
enum HelpWindow {
    private static var window: NSWindow?
    private static var chosen: String?

    /// `topic` opens at that page; nil leaves the page that was open.
    static func show(topic: String? = nil) {
        if let topic { chosen = topic }
        let w = window ?? {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 780, height: 580), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Lyra Glass Help"
            w.isReleasedWhenClosed = false
            w.center()
            return w
        }()
        window = w
        w.contentView = NSHostingView(rootView: Pages(first: chosen) { chosen = $0 })
        w.makeKeyAndOrderFront(nil)
    }

    private struct Pages: View {
        @State private var chosen: String?
        let remember: (String?) -> Void
        init(first: String?, remember: @escaping (String?) -> Void) { (_chosen, self.remember) = (State(initialValue: first), remember) }
        var body: some View { HelpView(topics: HelpTopic.all, chosen: $chosen).onChange(of: chosen) { remember($1) } }
    }
}
