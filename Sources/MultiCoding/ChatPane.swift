import SwiftUI
import UniformTypeIdentifiers

struct ChatPane: View {
    @EnvironmentObject var store: Store
    let tab: TabItem
    let terminal: TermView
    let provider: SessionProvider
    @StateObject private var feed = Conversation()
    @State private var draft = ""
    @State private var files: [URL] = []
    @State private var searching = false
    @FocusState private var searchFocus: Bool
    @State private var query = ""
    @State private var sending = false
    @State private var following = true
    @State private var issue: String?
    @State private var resource = ""
    @State private var ready = false
    @State private var targeted = false
    @AppStorage("promptTemplates") private var templates = defaultTemplates

    private var runtime: TabRuntime { store.runtime[tab.id] ?? TabRuntime() }
    private var visible: [ChatEntry] {
        query.isEmpty ? feed.entries : feed.entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }
    private var canSend: Bool {
        guard !sending, !runtime.connecting, !runtime.exited, runtime.statusState != .blocked,
              runtime.statusState != .working, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { return false }
        return provider == .codex ? runtime.agentConnected && tab.codexThreadID != nil : ready
    }

    var body: some View {
        VStack(spacing: 0) {
            if searching {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Search this conversation", text: $query).focused($searchFocus)
                        .textFieldStyle(.plain).onAppear { searchFocus = true }
                        .onExitCommand { query = ""; searching = false }
                    Text(String(visible.count))
                    Button { query = ""; searching = false } label: { Image(systemName: "xmark.circle.fill") }
                }.buttonStyle(.plain).foregroundStyle(.secondary).padding(10)
                Divider()
            }
            timeline
            if runtime.awaitsPermission {
                HStack {
                    Text(runtime.statusDetail ?? "Review request").lineLimit(3)
                    Spacer()
                    PermissionButtons(tabID: tab.id)
                }.padding(12).background(.orange.opacity(0.10))
            }
            if let problem = issue ?? feed.issue {
                HStack {
                    Text(problem).foregroundStyle(.orange).lineLimit(4).textSelection(.enabled)
                    Spacer()
                    if feed.issue != nil { Button("Reload") { loadHistory() } }
                    Button("Dismiss") { issue = nil; feed.issue = nil }
                }.font(.caption).padding(8)
            }
            HStack(spacing: 14) {
                Button { searching.toggle(); query = "" } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f").help("Find in conversation")
                Button { following.toggle() } label: { Image(systemName: following ? "arrow.down.circle.fill" : "arrow.down.circle") }
                    .help("Follow replies")
                Spacer()
                Text(resource).font(.caption2).lineLimit(1)
            }.buttonStyle(.plain).foregroundStyle(.secondary).frame(maxWidth: 780).padding(.horizontal, 22)
            composer
        }
        .onAppear {
            draft = store.drafts[tab.id] ?? ""
            files = store.attachments[tab.id] ?? []
        }
        .onChange(of: draft) { _, value in store.drafts[tab.id] = value }
        .onChange(of: files) { _, value in store.attachments[tab.id] = value }
        .onDisappear { CodexManager.shared.detachFeed(feed, tab: tab.id) }
        .task(id: runtime.agentConnected) { await monitor() }
        .dropDestination(for: URL.self) { urls, _ in
            let local = urls.filter(\.isFileURL)
            files += local
            return !local.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if feed.cursor != nil { Button("Load older messages") { following = false; loadHistory() }.disabled(feed.loading) }
                    if feed.loading { ProgressView().controlSize(.small) }
                    if !query.isEmpty && visible.isEmpty { Text("No matching messages").foregroundStyle(.secondary) }
                    if feed.entries.isEmpty && !feed.loading {
                        VStack(spacing: 10) {
                            Image(systemName: "bubble.left.and.text.bubble.right").font(.largeTitle)
                            Text(runtime.live ? "What would you like to work on?" : "Continue this session").font(.title3.bold())
                            Text(provider.label + " · " + (store.group(containing: tab.id)?.name ?? tab.name)).foregroundStyle(.secondary)
                            if provider == .gemini && runtime.live {
                                Button("Check CLI setup in Terminal") { store.modes[tab.id] = SessionLayout.terminal.rawValue }
                                    .buttonStyle(.link)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 78)
                    }
                    ForEach(visible) { row in
                        ChatCard(entry: row, agent: provider.label, edit: { draft = $0 }, diff: { store.showPanel(.changes) })
                    }
                    if runtime.statusState == .working {
                        HStack { ProgressView().controlSize(.small); Text(runtime.phase).foregroundStyle(.secondary) }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.frame(maxWidth: 780).padding(.horizontal, 18).padding(.vertical, 12).frame(maxWidth: .infinity)
            }
            .onChange(of: feed.entries.last) { _, _ in
                if following && query.isEmpty { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: following) { _, value in if value { proxy.scrollTo("end", anchor: .bottom) } }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(files.indices, id: \.self) { i in
                            Button { files.remove(at: i) } label: { Label(files[i].lastPathComponent, systemImage: "xmark.circle") }
                        }
                    }
                }
            }
            TextField("Message " + provider.label + "…", text: $draft, axis: .vertical)
                .lineLimit(2...9).textFieldStyle(.plain).font(.body).disabled(sending)
                .onSubmit { if canSend { submit() } }
            HStack(spacing: 12) {
                Button {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { files += panel.urls }
                } label: { Image(systemName: "paperclip") }.help("Attach files")
                Menu {
                    ForEach(templates.split(separator: "\n").map(String.init), id: \.self) { prompt in
                        Button(String(prompt.prefix(55))) { draft = prompt + "\n" + draft }
                    }
                } label: { Image(systemName: "text.badge.plus") }.menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Text(provider.label).font(.caption.weight(.medium))
                Text(feed.usage).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                if runtime.statusState == .working && !runtime.connecting {
                    Button { interrupt() } label: { Image(systemName: "stop.circle.fill").font(.title2) }.help("Stop generating")
                } else {
                    Button { submit() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary).disabled(!canSend).help("Send")
                }
            }.buttonStyle(.plain)
        }.padding(14).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(targeted ? Color.accentColor : Color.secondary.opacity(0.28)))
            .frame(maxWidth: 780).padding(14)
    }

    private func interrupt() {
        if provider == .codex {
            Task {
                do { try await CodexManager.shared.interrupt(tab.id) }
                catch { issue = error.localizedDescription }
            }
        } else { store.stop(tab.id) }
    }

    private func loadHistory() {
        if let thread = tab.codexThreadID {
            Task { await CodexManager.shared.history(feed, tab: tab.id, expected: thread) }
        }
    }

    private func monitor() async {
        if provider == .codex {
            CodexManager.shared.observe(feed, tab: tab.id)
            if runtime.agentConnected, !feed.loaded, let thread = tab.codexThreadID {
                await CodexManager.shared.history(feed, tab: tab.id, expected: thread)
            }
        }
        let reader = LocalChatReader()
        var tick = 0
        while !Task.isCancelled {
            if tick % 5 == 0 {
                let sample = await Task.detached(priority: .utility) { ProcessSample.capture() }.value
                guard !Task.isCancelled else { return }
                resource = sample.summary(terminal.process.shellPid)
                ready = isInteractive(sample)
                store.refreshBusy(tab.id)
            }
            if provider == .claude {
                let rows = await reader.read(tab.claudeSessionID)
                feed.usage = await reader.usage
                if !Task.isCancelled && rows != feed.entries {
                    feed.entries = rows
                    if let first = rows.first(where: { $0.kind == .user }) { store.nameFromPrompt(tab.id, first.text) }
                }
            } else if provider == .gemini {
                var rows: [ChatEntry] = []
                if let id = tab.antigravityConversationID.flatMap(UUID.init(uuidString:)) {
                    rows = await reader.read(id, antigravity: true)
                    guard !Task.isCancelled else { return }
                    feed.usage = await reader.usage
                }
                if !rows.isEmpty {
                    if feed.entries != rows {
                        feed.entries = rows
                        if let first = rows.first(where: { $0.kind == .user }) { store.nameFromPrompt(tab.id, first.text) }
                    }
                }
            }
            tick += 1
            do { try await Task.sleep(for: .milliseconds(provider == .codex ? 1000 : 650)) } catch { break }
        }
    }

    private func isInteractive(_ sample: ProcessSample) -> Bool {
        sample.hasAgent(provider, below: terminal.process.shellPid)
            && store.acceptsBracketedPaste(tab.id)
    }

    private func submit() {
        guard canSend else { return }
        let text = draft, urls = files
        issue = nil
        sending = true
        Task {
            defer { sending = false }
            do {
                if provider == .codex {
                    guard let thread = tab.codexThreadID else { throw CodexError.disconnected }
                    try await CodexManager.shared.send(text, files: urls, tab: tab.id, expected: thread)
                } else {
                    let sample = await Task.detached(priority: .userInitiated) { ProcessSample.capture() }.value
                    guard isInteractive(sample), store.terminalPIDs[tab.id] == terminal.process.shellPid,
                          store.runtime[tab.id]?.statusState != .blocked else {
                        throw CodexError.server("The agent isn't ready. Check the terminal.")
                    }
                    let value = urls.isEmpty ? text : text + "\n" + TermView.shellEscaped(urls)
                    terminal.paste(value)
                    try await Task.sleep(for: .milliseconds(150))
                    let latest = await Task.detached(priority: .userInitiated) { ProcessSample.capture() }.value
                    guard isInteractive(latest), store.runtime[tab.id]?.statusState != .blocked,
                          store.terminalPIDs[tab.id] == terminal.process.shellPid else {
                        throw CodexError.server("Check the pasted message in the terminal.")
                    }
                    terminal.send(txt: "\r")
                    if provider == .gemini {
                        feed.entries.append(ChatEntry(id: UUID().uuidString, kind: .user, text: value))
                    }
                }
                store.nameFromPrompt(tab.id, text)
                if draft == text { draft = ""; store.drafts[tab.id] = "" }
                if files == urls { files = []; store.attachments[tab.id] = [] }
                following = true
            } catch { issue = error.localizedDescription }
        }
    }
}
