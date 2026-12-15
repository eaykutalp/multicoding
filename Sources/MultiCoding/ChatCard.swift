import SwiftUI

struct ChatCard: View {
    let entry: ChatEntry
    @State private var hovering = false
    let agent: String
    let edit: (String) -> Void
    let diff: () -> Void

    var body: some View {
        switch entry.kind {
        case .user, .assistant:
            VStack(alignment: .leading, spacing: 9) {
                if entry.kind == .assistant {
                    Label(agent, systemImage: "sparkles").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                let sections = entry.text.components(separatedBy: "\u{60}\u{60}\u{60}")
                ForEach(sections.indices, id: \.self) { index in
                    if index % 2 == 1 {
                        let parts = sections[index].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                        let source = String(parts.last ?? "")
                        VStack(alignment: .leading) {
                            HStack {
                                Text(parts.count > 1 ? String(parts[0]) : "Code").font(.caption)
                                Spacer()
                                copy(source)
                            }
                            ScrollView(.horizontal) {
                                Text(Self.highlight(source)).font(.system(.body, design: .monospaced))
                            }
                        }.padding(12).background(.black.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                    } else {
                        let raw = sections[index].trimmingCharacters(in: .newlines)
                        if !raw.isEmpty {
                            Text(Self.markdown(raw)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if entry.kind == .assistant {
                    let details = [entry.model, entry.tokens.map { "\($0.formatted()) output tokens" },
                                   entry.seconds.map { String(format: "%.1f s", $0) }].compactMap { $0 }
                    if !details.isEmpty {
                        Text(details.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.system(size: 15)).textSelection(.enabled)
            .padding(.horizontal, entry.kind == .user ? 15 : 0)
            .padding(.vertical, entry.kind == .user ? 10 : 0)
            .background(entry.kind == .user ? Color.primary.opacity(0.085) : Color.clear, in: RoundedRectangle(cornerRadius: 17))
            .frame(maxWidth: entry.kind == .user ? 570 : .infinity, alignment: entry.kind == .user ? .trailing : .leading)
            .padding(.leading, entry.kind == .user ? 36 : 0)
            .frame(maxWidth: .infinity, alignment: entry.kind == .user ? .trailing : .leading)
            .padding(.bottom, 20)
            .overlay(alignment: entry.kind == .user ? .bottomTrailing : .bottomLeading) {
                HStack(spacing: 12) {
                    if entry.kind == .user {
                        Button { edit(entry.text) } label: { Image(systemName: "pencil") }.help("Edit as new message")
                    }
                    copy(entry.text)
                }.buttonStyle(.plain).foregroundStyle(.secondary).font(.caption).opacity(hovering ? 1 : 0)
            }
            .contentShape(Rectangle()).onHover { hovering = $0 }
        case .changes, .command, .output:
            DisclosureGroup {
                ScrollView([.horizontal, .vertical]) {
                    if entry.kind == .changes {
                        InlinePatch(text: entry.text)
                    } else {
                        Text(verbatim: entry.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }.frame(maxHeight: 240)
                if entry.kind == .changes { Button("Review line changes", action: diff) }
            } label: {
                HStack {
                    Image(systemName: entry.kind == .changes ? "doc.badge.gearshape" : "terminal")
                    Text(verbatim: String(entry.text.prefix(140))).lineLimit(1).font(.callout.monospaced())
                    Spacer()
                    copy(entry.text)
                }
            }.padding(10).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func copy(_ value: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help("Copy")
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    static func highlight(_ code: String) -> AttributedString {
        guard code.utf8.count < 50000 else { return AttributedString(code) }
        let pattern = #""[^"\n]*"|//[^\n]*|\b(func|let|var|const|return|if|else|for|while|class|struct|guard|import|async|await|def|function|true|false|null|nil|[0-9]+)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return AttributedString(code) }
        var result = AttributedString()
        var start = code.startIndex
        for match in regex.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            guard let range = Range(match.range, in: code) else { continue }
            result += AttributedString(String(code[start..<range.lowerBound]))
            let token = String(code[range])
            var part = AttributedString(token)
            part.foregroundColor = token.hasPrefix("//") ? Color.secondary : token.hasPrefix("\"") ? Color.green : Color.purple
            result += part
            start = range.upperBound
        }
        result += AttributedString(String(code[start...]))
        return result
    }
}

private struct InlinePatch: View {
    let text: String
    var body: some View {
        let lines = text.components(separatedBy: "\n")
        LazyVStack(alignment: .leading, spacing: 1) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                let tint: Color = line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red :
                    line.hasPrefix("@@") ? .blue : .primary
                Text(verbatim: line.isEmpty ? " " : line).foregroundStyle(tint)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tint.opacity(0.09))
            }
        }.font(.system(.caption, design: .monospaced)).textSelection(.enabled)
    }
}
