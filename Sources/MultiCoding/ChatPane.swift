import SwiftUI
import UniformTypeIdentifiers

struct ChatPane: View {
    @EnvironmentObject var store: Store
    let tab: TabItem
    let terminal: TermView
    let provider: SessionProvider
    @StateObject private var feed = Conversation()
    @State private var draft = ""
    @State private var replacement: String?
    @State private var files: [URL] = []
    @State private var searching = false
    @FocusState private var searchFocus: Bool
    @State private var query = ""
    @State private var sending = false
    @State private var exporting = false
    @State private var dismissedToken: String?
    @State private var suggestions = Suggestions()
    private var completion: CompletionRequest? {
        guard let token, token != dismissedToken else { return nil }
        return CompletionRequest(token: token, root: store.directory(of: tab).map { URL(fileURLWithPath: $0) }, provider: provider)
    }
    private var token: String? { CompletionItem.token(draft) }
    private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty }
    private var canQueue: Bool { !sending && hasDraft && store.scope(tab.id) != nil && !runtime.connecting }
    private var shouldQueue: Bool { runtime.statusState == .working || runtime.statusState == .blocked || store.queues[tab.id]?.sending != nil }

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
            PendingBar(tab: tab.id, restore: restore, emptyDraft: !hasDraft && !sending)
            composer
        }
        .onAppear {
            draft = store.drafts[tab.id] ?? ""
            files = store.attachments[tab.id] ?? []
        }
        .onChange(of: draft) { _, value in
            store.drafts[tab.id] = value
            dismissedToken = nil
        }
        .onChange(of: files) { _, value in store.attachments[tab.id] = value }
        .confirmationDialog("Replace the current draft and remove its attachments?", isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), titleVisibility: .visible, presenting: replacement) { message in
            Button("Replace draft", role: .destructive) {
                draft = message
                files = []
                typing = true
            }
            Button("Cancel", role: .cancel) {}
        }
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
                                    Button(action) { editDraft(action + ": ") }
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
                        WorkIndicator(since: runtime.workingSince)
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

    private func editDraft(_ value: String) {
        guard !sending else { return }
        if hasDraft { replacement = value }
        else { draft = value; typing = true }
    }

    private func card(_ row: ChatEntry) -> some View {
        ChatCard(entry: row, agent: provider.label, edit: editDraft, diff: { store.showPanel(.changes) })
    }

    private var modelControl: some View {
        Button {
            modelInput = model
            picking = true
        } label: {
            HStack(spacing: 5) {
                ProviderIcon(provider: provider).frame(width: 15, height: 15)
                Text(model.isEmpty ? feed.currentModel ?? provider.label : model).lineLimit(1)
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

    private func insert(_ item: CompletionItem, token: String) {
        guard CompletionItem.token(draft) == token else { return }
        draft = String(draft.dropLast(token.count)) + item.insertion + " "
        suggestions = Suggestions()
        typing = true
    }

    private var inputField: some View {
        TextField("Ask for changes or describe a task…", text: $draft, axis: .vertical)
            .focused($typing).lineLimit(2...10).textFieldStyle(.plain).font(.system(size: 15)).disabled(sending)
            .onKeyPress(.escape) {
                guard let completion else { return .ignored }
                dismissedToken = completion.token
                suggestions = Suggestions()
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .tab, .return], phases: .down) { press in
                if press.modifiers.contains(.shift) || press.modifiers.contains(.command) || press.modifiers.contains(.option) { return .ignored }
                if let completion, completion == suggestions.request, !suggestions.items.isEmpty {
                    if press.key == .upArrow || press.key == .downArrow {
                        suggestions.move(down: press.key == .downArrow)
                        return .handled
                    }
                    if let item = suggestions.choice(for: completion, allowFirst: press.key == .tab) {
                        insert(item, token: completion.token)
                        return .handled
                    }
                }
                guard press.key == .return else { return .ignored }
                if shouldQueue { enqueue() } else if canSend { submit() }
                return .handled
            }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let completion {
                CompletionList(request: completion, results: $suggestions) { item in
                    if completion == self.completion { insert(item, token: completion.token) }
                }
            }
            if !files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(files.indices, id: \.self) { i in
                            AttachedFile(url: files[i]) {
                                if files.indices.contains(i) { files.remove(at: i) }
                            }
                        }
                    }
                }.frame(height: 54)
            }
            inputField
            GeometryReader { area in
                ScrollView(.horizontal, showsIndicators: false) { toolbar.frame(minWidth: area.size.width) }
            }.frame(height: 28)
        }.padding(14).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(targeted ? Color.accentColor : typing ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.28)))
            .frame(maxWidth: 780).padding(14)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = true
                panel.canChooseDirectories = true
                if panel.runModal() == .OK { files += panel.urls }
            } label: { Image(systemName: "paperclip") }.help("Attach files or folders")
            Menu {
                Button("Reference file or folder") { draft += " @"; typing = true }
                Button("Commands and skills") { draft += " /"; typing = true }
                Divider()
                ForEach(templates.split(separator: "\n").map(String.init), id: \.self) { prompt in
                    Button(String(prompt.prefix(55))) { draft = prompt + "\n" + draft; typing = true }
                }
            } label: { Image(systemName: "text.badge.plus") }.menuStyle(.borderlessButton).fixedSize()
            modelControl.frame(maxWidth: 165)
            SessionOptions(tab: tab, provider: provider, export: exportChat, enqueue: enqueue, canQueue: canQueue)
            if tab.effort != .automatic && provider != .gemini {
                Text(tab.effort.rawValue).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button { searching.toggle(); query = "" } label: { Image(systemName: "magnifyingglass") }
                .keyboardShortcut("f").help("Search conversation")
            ContextMeter(usage: feed.usage, fraction: feed.fraction)
            if exporting { ProgressView().controlSize(.small) }
            if shouldQueue && canQueue {
                Button(action: enqueue) { Image(systemName: "text.badge.plus").font(.title3) }.help("Queue message")
            }
            if runtime.statusState == .working && !runtime.connecting {
                Button(action: interrupt) { Image(systemName: "stop.circle.fill").font(.title2) }.help("Stop generating")
            } else {
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .foregroundStyle(canSend && !shouldQueue ? Color.accentColor : Color.secondary)
                    .disabled(!canSend || shouldQueue).help("Send")
            }
        }.buttonStyle(.plain)
    }

    private func restore(_ message: PendingMessage) {
        guard !hasDraft, message.scope == store.scope(tab.id),
              store.queues[tab.id]?.sending != message.id else { return }
        store.pauseQueue(tab.id)
        store.queues[tab.id]?.remove(message.id)
        draft = message.text
        files = message.files
        typing = true
    }

    private func enqueue() {
        guard canQueue, let target = store.scope(tab.id) else { return }
        let item = PendingMessage(scope: target, text: draft, files: files, model: model,
                                  effort: tab.effort, readOnly: tab.readOnly)
        if store.queues[tab.id]?.items.isEmpty != false { store.queues[tab.id] = MessageQueue() }
        store.queues[tab.id]?.add(item)
        if target.provider != .codex || runtime.statusState != .working || !runtime.agentConnected { store.pauseQueue(tab.id) }
        draft = ""; files = []
    }

    private func exportChat() {
        guard !exporting else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = tab.name.replacingOccurrences(of: "/", with: "-") + ".md"
        panel.message = "Includes messages and tool output. Check for sensitive content before sharing."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                var rows = feed.entries
                if provider == .codex, let thread = tab.codexThreadID {
                    guard runtime.agentConnected else { throw CodexError.disconnected }
                    rows = try await CodexManager.shared.exportRows(tab: tab.id, expected: thread)
                } else if provider == .claude || provider == .gemini {
                    let reader = LocalChatReader()
                    let session = provider == .claude ? tab.claudeSessionID : tab.antigravityConversationID.flatMap(UUID.init(uuidString:))
                    if let session {
                        rows = try await reader.exportRows(session, antigravity: provider == .gemini)
                    }
                }
                guard !rows.isEmpty else { throw CodexError.server("No recorded conversation to export.") }
                let title = tab.name, label = provider.label
                try await Task.detached(priority: .utility) { [rows] in
                    let value = ChatExport.markdown(title: title, agent: label, entries: rows)
                    try value.write(to: url, atomically: true, encoding: .utf8)
                }.value
            } catch { issue = error.localizedDescription }
        }
    }

    private func interrupt() {
        store.pauseQueue(tab.id)
        if provider == .codex {
            store.suppressCompletion(tab.id)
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
        guard canSend, !shouldQueue else { return }
        let text = draft, urls = files
        issue = nil
        sending = true
        Task {
            defer { sending = false }
            do {
                if provider == .codex {
                    guard let thread = tab.codexThreadID else { throw CodexError.disconnected }
                    try await CodexManager.shared.send(text, files: urls, tab: tab.id, expected: thread, model: model, effort: tab.effort)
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
