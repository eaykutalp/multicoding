import SwiftUI
import ImageIO

enum ThinkingLevel: String, Codable, CaseIterable, Identifiable {
    case automatic, low, medium, high, xhigh
    var id: String { rawValue }
}

struct DeliveryScope: Equatable {
    let tab: UUID
    let provider: SessionProvider
    let thread: String
    let project: UUID
    let path: String
}

struct PendingMessage: Identifiable {
    let id = UUID()
    let scope: DeliveryScope
    let text: String
    let files: [URL]
    let model: String
    let effort: ThinkingLevel
    let readOnly: Bool
    var preview: String { text.isEmpty ? files.map(\.lastPathComponent).joined(separator: ", ") : text }
}

struct MessageQueue {
    private(set) var items: [PendingMessage] = []
    private(set) var sending: UUID?
    var paused = false
    mutating func add(_ item: PendingMessage) {
        guard !items.contains(where: { $0.id == item.id }) else { return }
        items.append(item)
    }
    mutating func remove(_ id: UUID) {
        guard sending != id else { return }
        items.removeAll { $0.id == id }
    }
    mutating func take(for scope: DeliveryScope) -> PendingMessage? {
        guard !paused, sending == nil, let first = items.first, first.scope == scope else { return nil }
        sending = first.id
        return first
    }
    mutating func finish(_ id: UUID, success: Bool) {
        guard sending == id else { return }
        sending = nil
        if success { remove(id) } else { paused = true }
    }
}

extension Store {
    func scope(_ id: UUID) -> DeliveryScope? {
        guard let tab = tab(id), let group = group(containing: id) else { return nil }
        let agent = provider(of: tab)
        let key: String
        switch agent {
        case .codex: guard let thread = tab.codexThreadID else { return nil }; key = thread
        case .claude: key = tab.claudeSessionID.uuidString
        case .gemini: guard let thread = tab.antigravityConversationID else { return nil }; key = thread
        default: return nil
        }
        return DeliveryScope(tab: id, provider: agent, thread: key, project: group.id, path: directory(of: tab) ?? "")
    }

    func pauseQueue(_ id: UUID) {
        if queues[id]?.items.isEmpty == false { queues[id]?.paused = true }
    }

    func advance(_ id: UUID, thread: String) {
        guard queues[id]?.items.isEmpty == false else { return }
        guard let target = scope(id), target.provider == .codex, target.thread == thread,
              queues[id]?.items.first?.scope == target,
              let state = runtime[id], state.agentConnected, !state.connecting, !state.exited,
              state.statusState == .done else { pauseQueue(id); return }
        guard let message = queues[id]?.take(for: target) else { return }
        Task { @MainActor in
            do {
                guard scope(id) == target, queues[id]?.sending == message.id, queues[id]?.paused == false,
                      runtime[id]?.statusState == .done, runtime[id]?.agentConnected == true,
                      tab(id)?.readOnly == message.readOnly,
                      message.files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
                else { throw CodexError.server("Session or attachments changed.") }
                try await CodexManager.shared.send(message.text, files: message.files, tab: id,
                    expected: thread, model: message.model, effort: message.effort)
                queues[id]?.finish(message.id, success: true)
            } catch {
                queues[id]?.finish(message.id, success: false)
                Notices.shared.post("Queue paused", detail: error.localizedDescription, isError: true)
            }
        }
    }
}

struct CompletionItem: Identifiable, Equatable {
    let title: String
    let symbol: String
    let insertion: String
    var id: String { title + insertion }

    static func token(_ draft: String) -> String? {
        guard let last = draft.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last,
              last.first == "@" || last.first == "/" else { return nil }
        return String(last)
    }

    static func search(token: String, root: URL?, provider: SessionProvider, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Self] {
        let query = String(token.dropFirst())
        let fm = FileManager.default
        var result: [Self] = []
        if token.hasPrefix("/") {
            for (name, text) in [("review", "Review my working changes for bugs and regressions."), ("test", "Run the relevant tests and summarize failures."), ("explain", "Explain the selected code and its dependencies."), ("plan", "Plan the implementation without changing files.")] {
                if query.isEmpty || name.localizedCaseInsensitiveContains(query) {
                    result.append(Self(title: "/" + name, symbol: "text.bubble", insertion: text))
                }
            }
            let locations = provider == .codex ? [".agents/skills", ".codex/skills"] :
                provider == .claude ? [".claude/skills"] : [".agents/skills", ".gemini/antigravity/skills"]
            for base in [root, home].compactMap({ $0 }) {
                for folder in locations {
                    let dir = base.appendingPathComponent(folder)
                    let paths = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                    for url in paths.sorted(by: { $0.path < $1.path }) {
                        let name = url.lastPathComponent
                        let file = url.appendingPathComponent("SKILL.md")
                        guard fm.fileExists(atPath: file.path), query.isEmpty || name.localizedCaseInsensitiveContains(query),
                              !result.contains(where: { $0.title == "/" + name }) else { continue }
                        result.append(Self(title: "/" + name, symbol: "wand.and.stars", insertion: "Use the skill at \(Git.quote(file.path)) for this task."))
                    }
                }
            }
        } else if let root = root?.resolvingSymlinksInPath().standardizedFileURL,
                  root.path != "/", root.path != home.resolvingSymlinksInPath().standardizedFileURL.path,
                  let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            let ignored = Set(["node_modules", "vendor", "DerivedData", "build", "dist", "target", "__pycache__"])
            var scanned = 0
            for case let url as URL in walker {
                scanned += 1
                if Task.isCancelled || scanned > 30000 { break }
                if ignored.contains(url.lastPathComponent) { walker.skipDescendants(); continue }
                guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), info.isSymbolicLink != true else { continue }
                // macOS may report /private/var for a root chosen via /var. The
                // enumerator depth stays relative to the selected directory.
                let relative = url.pathComponents.suffix(walker.level).joined(separator: "/")
                guard query.isEmpty || relative.localizedCaseInsensitiveContains(query) else { continue }
                result.append(Self(title: relative, symbol: info.isDirectory == true ? "folder" : "doc", insertion: "@" + TermView.shellEscaped([URL(fileURLWithPath: url.path)])))
                if result.count >= 80 { break }
            }
        }
        return Array(result.prefix(12))
    }
}

struct CompletionList: View {
    let token: String
    let root: URL?
    let provider: SessionProvider
    let select: (CompletionItem) -> Void
    @State private var items: [CompletionItem] = []
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    Button { select(item) } label: {
                        Label(item.title, systemImage: item.symbol).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.frame(height: min(132, CGFloat(items.count) * 30))
        .task(id: token) {
            items = []
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            let work = Task.detached(priority: .utility) { [token, root, provider] in
                CompletionItem.search(token: token, root: root, provider: provider)
            }
            let values = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { items = values }
        }
    }
}

struct AttachedFile: View {
    let url: URL
    let remove: () -> Void
    @State private var preview: NSImage?
    var body: some View {
        HStack {
            if let preview { Image(nsImage: preview).resizable().scaledToFill().frame(width: 46, height: 40).clipShape(RoundedRectangle(cornerRadius: 6)) }
            else { Image(systemName: "doc") }
            Text(url.lastPathComponent).truncationMode(.middle).lineLimit(1).frame(maxWidth: 128)
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("Remove")
        }.padding(5).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .task(id: url) {
            preview = nil
            let image = await Task.detached(priority: .utility) { [url] () -> CGImage? in
                guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 128
                ] as CFDictionary)
            }.value
            if !Task.isCancelled, let image { preview = NSImage(cgImage: image, size: .zero) }
        }
    }
}

enum ChatExport {
    static func markdown(title: String, agent: String, entries: [ChatEntry]) -> String {
        var parts = ["# " + title]
        for entry in entries {
            switch entry.kind {
            case .user: parts.append("## You\n\n" + entry.text)
            case .assistant: parts.append("## " + agent + "\n\n" + entry.text)
            default:
                let longest = entry.text.split(whereSeparator: { $0 != "\u{60}" }).map(\.count).max() ?? 0
                let fence = String(repeating: "\u{60}", count: max(3, longest + 1))
                parts.append(fence + (entry.kind == .changes ? "diff" : "text") + "\n" + entry.text + "\n" + fence)
            }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }
}

