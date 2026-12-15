import AppKit
import SwiftUI

struct QuickSwitcher: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    @State private var cursor = 0
    private struct Match: Identifiable {
        let tab: TabItem
        let group: TabGroup
        var id: UUID { tab.id }
    }

    private var matches: [Match] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return store.allTabs.map { Match(tab: $0.tab, group: $0.group) }.filter { m in
            let runtime = store.runtime[m.id]
            let terms = [m.tab.name, m.group.name, m.group.directory ?? "", runtime?.title ?? "",
                         store.provider(of: m.tab).label, runtime?.phase ?? "", m.tab.archived ? "archived" : ""]
            let text = terms.joined(separator: " ")
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }.sorted { a, b in
            if a.tab.archived != b.tab.archived { return !a.tab.archived }
            if a.tab.pinned != b.tab.pinned { return a.tab.pinned }
            return (a.tab.lastOpened ?? .distantPast) > (b.tab.lastOpened ?? .distantPast)
        }
    }

    var body: some View {
        let results = matches
        VStack(spacing: 0) {
            TextField("Find by project, agent, status or title…", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($focused)
                .onChange(of: query) { _, _ in cursor = 0 }
                .onKeyPress(.downArrow) { cursor = max(0, min(cursor + 1, results.count - 1)); return .handled }
                .onKeyPress(.upArrow) { cursor = max(0, cursor - 1); return .handled }
                .onSubmit { if results.indices.contains(cursor) { pick(results[cursor].id) } }
            Divider()
            ScrollViewReader { proxy in
            List(results) { match in
                Button { pick(match.id) } label: {
                    HStack {
                        Circle()
                            .fill(store.runtime[match.id]?.statusColor ?? match.tab.color.color ?? Color.secondary.opacity(0.35))
                            .frame(width: 8, height: 8)
                        ProviderIcon(provider: store.provider(of: match.tab)).frame(width: 14, height: 14)
                        Text(match.tab.name).lineLimit(1)
                        if match.tab.archived { Image(systemName: "archivebox") }
                        Text(match.group.name).foregroundStyle(.secondary)
                        Spacer()
                        if let line = store.runtime[match.id]?.statusLine() {
                            Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).id(match.id)
                .listRowBackground(results.indices.contains(cursor) && results[cursor].id == match.id ? Color.accentColor.opacity(0.18) : .clear)
            }
            .listStyle(.plain)
            .onChange(of: cursor) { _, i in if results.indices.contains(i) { proxy.scrollTo(results[i].id) } }
            }
        }
        .frame(width: 460, height: 380)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
    }

    private func pick(_ id: UUID) {
        if store.tab(id)?.archived == true { store.setArchive(id, false) }
        store.grid = false
        store.selectedTabID = id
        dismiss()
    }
}

private func chooseDirectory(current: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    if !current.isEmpty {
        panel.directoryURL = URL(fileURLWithPath: (current as NSString).expandingTildeInPath)
    }
    return panel.runModal() == .OK ? panel.url?.path : nil
}

struct TabEditSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let tabID: UUID

    private enum CommandMode: String, CaseIterable, Identifiable {
        case claude = "Claude Code", codex = "Codex", gemini = "Antigravity", shell = "Plain shell", custom = "Custom"
        var id: String { rawValue }
    }

    @State private var name = ""
    @State private var directory = ""
    @State private var mode: CommandMode = .shell
    @State private var customCommand = ""
    @State private var sessionID = UUID()
    @State private var codexThreadID: String?
    /// Only a fresh start is saved: Codex can assign or replace the thread while the sheet is open.
    @State private var freshConversation = false

    private var provider: SessionProvider {
        switch mode {
        case .claude: return .claude
        case .codex: return .codex
        case .gemini: return .gemini
        case .shell: return .shell
        case .custom: return .custom
        }
    }

    var body: some View {
        let group = store.group(containing: tabID)
        Form {
            TextField("Name", text: $name)
            HStack {
                TextField("Folder", text: $directory, prompt: Text(group?.directory ?? "~"))
                Button("Choose…") { if let dir = chooseDirectory(current: directory) { directory = dir } }
            }
            if !provider.startsAutomatically(in: directory.isEmpty ? group?.directory ?? "~" : directory) {
                HomeFolderHint(provider: provider)
            }
            Picker("Command", selection: $mode) {
                ForEach(CommandMode.allCases) { Text($0.rawValue).tag($0) }
            }
            if mode == .custom {
                TextField("Command", text: $customCommand, prompt: Text("claude"))
            }
            if provider == .claude || provider == .codex {
                LabeledContent(provider == .codex ? "Codex conversation" : "Claude conversation") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(provider == .codex ? codexThreadID ?? "New conversation" : sessionID.uuidString.lowercased())
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button("Start a fresh conversation on next restart") {
                            if provider == .codex { codexThreadID = nil }
                            else { sessionID = UUID() }
                            freshConversation = true
                        }
                        .controlSize(.small)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            guard let tab = store.tab(tabID) else { return }
            name = tab.name
            directory = tab.directory ?? ""
            switch tab.provider {
            case .claude:
                if let command = tab.command, command != "claude" { mode = .custom; customCommand = command }
                else { mode = .claude }
            case .codex: mode = .codex
            case .gemini: mode = .gemini
            case .shell: mode = .shell
            case .custom: mode = .custom; customCommand = tab.command ?? ""
            case nil:
                switch tab.command {
                case nil: mode = .custom; customCommand = store.group(containing: tabID)?.command ?? ""
                case "": mode = .shell
                case "codex": mode = .codex
                case "gemini", "agy": mode = .gemini
                case "claude": mode = .claude
                case let cmd?: mode = .custom; customCommand = cmd
                }
            }
            sessionID = tab.claudeSessionID
            codexThreadID = tab.codexThreadID
        }
    }

    private func save() {
        store.updateTab(tabID) { tab in
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, trimmed != tab.name { tab.name = trimmed; tab.autoName = false }
            tab.directory = directory.isEmpty ? nil : directory
            switch mode {
            case .claude: tab.command = "claude"; tab.provider = .claude
            case .codex: tab.command = "codex"; tab.provider = .codex
            case .gemini: tab.command = "agy"; tab.provider = .gemini
            case .shell: tab.command = ""; tab.provider = .shell
            case .custom: tab.command = customCommand; tab.provider = SessionProvider.infer(command: customCommand)
            }
            if freshConversation {
                if provider == .codex { tab.codexThreadID = nil } else { tab.claudeSessionID = sessionID }
            }
        }
        dismiss()
    }
}

struct GroupEditSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID

    @State private var name = ""
    @State private var directory = ""
    @State private var useWorktrees = false
    @State private var skipAgentPermissionPrompts = false
    @State private var worktreeSetup = ""
    @State private var models: [String: String] = [:]
    @State private var icon = "folder.fill"
    @State private var tint = TabColor.none
    @State private var sessionOrder = SessionOrder.recent

    var body: some View {
        Form {
            Text("Project settings").font(.headline)
            TextField("Project name", text: $name)
            HStack {
                Picker("Icon", selection: $icon) {
                    ForEach(["folder.fill","globe","hammer.fill","briefcase.fill","app.fill","terminal.fill","cube.fill","bolt.fill"], id: \.self) { value in
                        Image(systemName: value).tag(value)
                    }
                }
                Picker("Color", selection: $tint) {
                    ForEach(TabColor.allCases) { color in Text(color.label).tag(color) }
                }
                Image(systemName: icon).foregroundStyle(tint.color ?? .secondary)
            }
            Picker("Session order", selection: $sessionOrder) {
                Text("Recent").tag(SessionOrder.recent)
                Text("Manual").tag(SessionOrder.manual)
            }.pickerStyle(.menu)
            HStack {
                TextField("Folder", text: $directory, prompt: Text("~"))
                Button("Choose…") { if let dir = chooseDirectory(current: directory) { directory = dir } }
            }
            ForEach([SessionProvider.codex, .claude, .gemini]) { provider in
                TextField(provider.label + " model", text: Binding(get: { models[provider.rawValue] ?? "" },
                    set: { models[provider.rawValue] = $0.trimmingCharacters(in: .whitespacesAndNewlines) }), prompt: Text("CLI default"))
            }
            Toggle("Give new sessions their own Git worktree", isOn: $useWorktrees)
            Toggle("Skip permission prompts for all agents", isOn: $skipAgentPermissionPrompts)
            Text("Lets Claude Code, Codex and Antigravity run tools without asking. Codex also runs without its sandbox. Takes effect when sessions start or restart.")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Worktree setup", text: $worktreeSetup, prompt: Text("cp \"$MULTICODING_REPO/.env\" . && npm install"))
                .font(.system(.body, design: .monospaced))
            Text(WorktreeSetupHint.text)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            guard let group = store.groups.first(where: { $0.id == groupID }) else { return }
            name = group.name
            directory = group.directory ?? ""
            useWorktrees = group.useWorktrees
            skipAgentPermissionPrompts = group.skipAgentPermissionPrompts
            icon = group.icon; tint = group.tint
            sessionOrder = group.sessionOrder
            models = group.models
            worktreeSetup = group.worktreeSetup
        }
    }

    private func save() {
        store.updateGroup(groupID) { group in
            group.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? group.name : name
            group.directory = directory.isEmpty ? nil : directory
            group.useWorktrees = useWorktrees
            group.skipAgentPermissionPrompts = skipAgentPermissionPrompts
            group.icon = icon; group.tint = tint
            group.sessionOrder = sessionOrder
            group.models = models
            group.worktreeSetup = worktreeSetup.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        dismiss()
    }
}

struct RecentSessionsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [RecentConversation] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var byFolder = false
    @State private var provider = SessionProvider.claude
    @State private var error: String?
    @FocusState private var focused: Bool

    private var matches: [RecentConversation] {
        sessions.filter { query.isEmpty || "\($0.prompt) \($0.folder)".localizedCaseInsensitiveContains(query) }
    }

    /// Folders ordered by their most recent session; sessions stay newest-first within each.
    private var folders: [(folder: String, sessions: [RecentConversation])] {
        var order: [String] = []
        var grouped: [String: [RecentConversation]] = [:]
        for session in matches {
            if grouped[session.folder] == nil { order.append(session.folder) }
            grouped[session.folder, default: []].append(session)
        }
        return order.map { ($0, grouped[$0]!) }
    }

    private var openIDs: Set<String> {
        Set(store.allTabs.compactMap { entry in
            guard store.runtime[entry.tab.id]?.live == true else { return nil }
            switch store.provider(of: entry.tab) {
            case .claude: return "claude:" + entry.tab.claudeSessionID.uuidString.lowercased()
            case .codex: return entry.tab.codexThreadID.map { "codex:" + $0 }
            case .gemini: return entry.tab.antigravityConversationID.map { "antigravity:" + $0 }
            case .shell, .custom: return nil
            }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Search recent conversations…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { if let first = matches.first { pick(first) } }
                Picker("", selection: $byFolder) {
                    Text("Recent").tag(false)
                    Text("By folder").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(12)
            Picker("Agent", selection: $provider) {
                Text("All").tag(SessionProvider.shell)
                Text("Claude Code").tag(SessionProvider.claude)
                Text("Codex").tag(SessionProvider.codex)
                Text("Antigravity").tag(SessionProvider.gemini)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            Divider()
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                Text(error ?? (sessions.isEmpty ? "No conversations found" : "No matches"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if byFolder {
                        ForEach(folders, id: \.folder) { entry in
                            Section(entry.folder) {
                                ForEach(entry.sessions) { row($0, showFolder: false) }
                            }
                        }
                    } else {
                        ForEach(matches) { row($0, showFolder: true) }
                    }
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 560, height: 440)
        .onAppear { provider = [.claude, .codex, .gemini].contains(store.selectedProvider) ? store.selectedProvider : .claude }
        .onExitCommand { dismiss() }
        .task(id: provider) {
            focused = true
            loaded = false; error = nil; sessions = []
            do {
                let result: [RecentConversation]
                if provider == .shell {
                    async let claude = Task.detached { RecentSession.load().map(RecentConversation.claude) }.value
                    async let agy = Task.detached { ((try? AntigravityConversation.load()) ?? []).map(RecentConversation.antigravity) }.value
                    let codex = (try? await CodexManager.shared.recent()) ?? []
                    let local = await (claude, agy)
                    result = (local.0 + local.1 + codex.map(RecentConversation.codex)).sorted { $0.date > $1.date }
                } else if provider == .codex {
                    result = try await CodexManager.shared.recent().map(RecentConversation.codex)
                } else if provider == .gemini {
                    result = try await Task.detached { try AntigravityConversation.load().map(RecentConversation.antigravity) }.value
                } else {
                    result = await Task.detached { RecentSession.load().map(RecentConversation.claude) }.value
                }
                guard !Task.isCancelled else { return }
                sessions = result; loaded = true
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription; loaded = true
            }
        }
    }

    private func row(_ session: RecentConversation, showFolder: Bool) -> some View {
        Button { pick(session) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    if provider == .shell { Text(String(session.id.prefix { $0 != ":" }).capitalized).font(.caption).foregroundStyle(.secondary) }
                    Text(session.prompt).lineLimit(1)
                    Spacer()
                    if openIDs.contains(session.id) {
                        Text("open").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    if showFolder { Text(session.folder) }
                    Spacer()
                    Text(session.date, format: .relative(presentation: .named))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pick(_ session: RecentConversation) {
        store.grid = false
        switch session {
        case .claude(let recent): store.openClaudeSession(recent)
        case .codex(let recent): store.openCodexSession(recent)
        case .antigravity(let recent): store.openAntigravitySession(recent)
        }
        dismiss()
    }
}

/// Shown when an agent would open in the home folder, where MultiCoding doesn't start it.
private struct HomeFolderHint: View {
    let provider: SessionProvider

    var body: some View {
        Text("Choose a project folder. In your home folder \(provider.label) doesn't start on its own: it would read Downloads, Documents, Pictures and Music, and macOS would ask you about each.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
