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
    @State private var models: [String] = []
    @State private var picking = false
    @State private var modelInput = ""
    @FocusState private var typing: Bool
    private var model: String { store.group(containing: tab.id)?.models[provider.rawValue] ?? "" }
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
                            ProviderIcon(provider: provider).frame(width: 36, height: 36)
                            Text(runtime.live ? "What would you like to work on?" : "Continue this session").font(.title2.weight(.semibold))
                            Text(provider.label + " · " + (store.group(containing: tab.id)?.name ?? tab.name)).foregroundStyle(.secondary)
                            HStack {
                                ForEach(["Review changes", "Explain project", "Run tests"], id: \.self) { action in
                                    Button(action) { draft = action + ": "; typing = true }
                                }
                            }.buttonStyle(.bordered).controlSize(.small).padding(.vertical, 6)
                            if provider == .gemini && runtime.live {
                                Button("Check CLI setup in Terminal") { store.modes[tab.id] = SessionLayout.terminal.rawValue }
                                    .buttonStyle(.link)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 78)
                    }
                    ForEach(ChatBlock.group(visible)) { block in
                        if block.isWork {
                            DisclosureGroup {
                                ForEach(block.items) { row in card(row) }
                            } label: {
                                Label("Tool activity · " + String(block.items.count), systemImage: "hammer")
                                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        } else if let row = block.items.first { card(row) }
                    }
                    if runtime.statusState == .working {
                        HStack { ProgressView().controlSize(.small); Text(runtime.phase).foregroundStyle(.secondary) }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.background(TimelineMarker()).frame(maxWidth: 780).padding(.horizontal, 18).padding(.vertical, 12).frame(maxWidth: .infinity)
            }
            .modifier(TrackBottom(following: $following))
            .overlay(alignment: .bottom) {
                if !following && query.isEmpty {
                    Button { following = true; proxy.scrollTo("end", anchor: .bottom) } label: {
                        Image(systemName: "arrow.down").padding(9).background(.regularMaterial, in: Circle()).shadow(radius: 2)
                    }.buttonStyle(.plain).padding(.bottom, 6).help("Latest message")
                }
            }
            .onChange(of: feed.entries.last) { _, _ in
                if following && query.isEmpty { proxy.scrollTo("end", anchor: .bottom) }
            }

        }
    }

    private func card(_ row: ChatEntry) -> some View {
        ChatCard(entry: row, agent: provider.label, edit: { draft = $0; typing = true }, diff: { store.showPanel(.changes) })
    }

    private var modelControl: some View {
        Button {
            modelInput = model
            picking = true
        } label: {
            HStack(spacing: 5) {
                ProviderIcon(provider: provider).frame(width: 15, height: 15)
                Text(model.isEmpty ? provider.label : model).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }.font(.callout.weight(.medium))
        }.popover(isPresented: $picking) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Project model · " + provider.label).font(.headline)
                TextField("CLI default", text: $modelInput).textFieldStyle(.roundedBorder)
                if !models.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(models, id: \.self) { name in Button(name) { modelInput = name } }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 140)
                }
                Text(provider == .codex ? "Applies to the next chat message. Restart to reset to CLI defaults." : "Applies when this agent next starts.").font(.caption)
                HStack {
                    Button("Reset") { modelInput = "" }
                    Spacer()
                    Button("Apply") {
                        if let group = store.group(containing: tab.id) {
                            store.updateGroup(group.id) { $0.models[provider.rawValue] = modelInput.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        picking = false
                    }.buttonStyle(.borderedProminent)
                }
            }.padding().frame(width: 296)
        }.task(id: picking) {
            if picking && provider == .codex { models = await CodexManager.shared.modelNames(tab: tab.id) }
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
            TextField("Ask for changes or describe a task…", text: $draft, axis: .vertical)
                .focused($typing).lineLimit(2...10).textFieldStyle(.plain).font(.system(size: 15)).disabled(sending)
                .onKeyPress(keys: [.return], phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    if canSend { submit() }
                    return .handled
                }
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
                modelControl
                Spacer()
                Button { searching.toggle(); query = "" } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f").help("Search conversation")
                if !feed.usage.isEmpty {
                    Image(systemName: "chart.pie").foregroundStyle(.secondary).help(feed.usage)
                }
                if runtime.statusState == .working && !runtime.connecting {
                    Button { interrupt() } label: { Image(systemName: "stop.circle.fill").font(.title2) }.help("Stop generating")
                } else {
                    Button { submit() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary).disabled(!canSend).help("Send")
                }
            }.buttonStyle(.plain)
        }.padding(14).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(targeted ? Color.accentColor : typing ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.28)))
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
                    try await CodexManager.shared.send(text, files: urls, tab: tab.id, expected: thread, model: model)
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

struct ChatBlock: Identifiable {
    let id: String
    let isWork: Bool
    var items: [ChatEntry]

    static func group(_ rows: [ChatEntry]) -> [Self] {
        var blocks: [Self] = []
        for row in rows {
            let work = row.kind != .user && row.kind != .assistant
            if work && blocks.last?.isWork == true {
                blocks[blocks.count - 1].items.append(row)
            } else {
                blocks.append(Self(id: row.id, isWork: work, items: [row]))
            }
        }
        return blocks
    }
}

private struct TrackBottom: ViewModifier {
    @Binding var following: Bool
    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { event in
            guard let view = event.object as? NSScrollView, view.identifier?.rawValue == "chatTimeline",
                  let doc = view.documentView else { return }
            following = doc.bounds.height - view.documentVisibleRect.maxY < 48
        }
    }
}

private struct TimelineMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { view.enclosingScrollView?.identifier = NSUserInterfaceItemIdentifier("chatTimeline") }
    }
}
