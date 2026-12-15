import AppKit
import Combine
import SwiftUI

extension UUID: Identifiable {
    public var id: UUID { self }
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published var projectPickerOpen = false
    @Published var focusProject: UUID? {
        didSet { UserDefaults.standard.set(focusProject == nil, forKey: "showAllProjects") }
    }
    @Published var grid = false
    @Published var diagnostics: [String] = []
    @Published var queues: [UUID: MessageQueue] = [:]
    @Published var modes: [UUID: String] = [:]
    var attachments: [UUID: [URL]] = [:]
    var drafts: [UUID: String] = [:]
    var terminalPIDs: [UUID: Int32] {
        terminals.compactMapValues { $0.process.shellPid > 0 ? $0.process.shellPid : nil }
    }
    func log(_ id: UUID, _ detail: String) {
        diagnostics.insert(Date().formatted(date: .omitted, time: .standard) + "  " + (tab(id)?.name ?? "Session") + " · " + detail, at: 0)
        diagnostics = Array(diagnostics.prefix(100))
    }
    @Published var groups: [TabGroup]
    @Published var selectedTabID: UUID? {
        didSet {
            // Deferred: this fires inside the List's selection update.
            guard let id = selectedTabID else { return }
            DispatchQueue.main.async { [weak self] in
                if let previous = oldValue, previous != id,
                   self?.runtime[previous]?.statusState == .blocked {
                    self?.requestAttention(previous)
                }
                guard let self, self.selectedTabID == id else { return }
                if let group = self.group(containing: id), self.focusProject != nil { self.focusProject = group.id }
                self.updateTab(id) { $0.lastOpened = Date() }
                self.clearAttention(id)
                self.refreshBusy(id)
            }
        }
    }
    @Published private(set) var runtime: [UUID: TabRuntime] = [:] {
        didSet {
            let count = runtime.values.filter(\.needsAttention).count
            NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
            NSApp.dockTile.display()
        }
    }
    @Published var renamingID: UUID?
    @Published var editingTabID: UUID?
    @Published var editingGroupID: UUID?
    @Published var showQuickSwitcher = false
    @Published var showRecentSessions = false
    @Published var showWelcome = false
    /// A file the user ⌘-clicked in a terminal; the files panel shows it.
    @Published var previewRequest: String?
    /// File paths mentioned in the selected session's output, newest last.
    @Published private(set) var mentionedPaths: [String] = []
    /// Local server URLs (localhost, …) in the selected session's output, newest last.
    @Published private(set) var mentionedURLs: [String] = []
    /// The project a "New Session in Worktree" sheet is open for.
    @Published var newWorktreeGroupID: UUID?
    var newWorktreeProvider: SessionProvider?
    /// The subagent whose transcript the files panel shows.
    @Published var openAgent: AgentRef?
    @Published var openCodexAgent: CodexAgentRef?
    /// A git action in progress per session ("Pushing…"), shown in the Changes tab.
    @Published var gitActivity: [UUID: String] = [:]
    /// One web view per session, kept while the session lives.
    private var browsers: [UUID: BrowserSession] = [:]

    private var terminals: [UUID: TermView] = [:]
    private var codexStarts: [UUID: Task<Void, Never>] = [:]
    private var codexStopping: Set<UUID> = []
    private var antigravityIDTasks: [UUID: Task<Void, Never>] = [:]
    /// Sessions whose startup command is about to be typed; Start would type it a second time.
    private var pendingCommands: [UUID: UUID] = [:]
    /// A worktree setup command to run before a new Codex session's TUI starts.
    private var codexSetup: [UUID: String] = [:]
    private var cancellables = Set<AnyCancellable>()

    private init() {
        Self.configureAntigravityStatusLine()
        let saved = Persistence.loadWorkspace()
        var groups = saved?.groups ?? []
        if groups.isEmpty {
            groups = [TabGroup(name: "Default", tabs: [TabItem(name: "Session 1")])]
        }
        var repairedSessionNames = false
        for index in groups.indices {
            repairedSessionNames = SessionNaming.repairDuplicates(in: &groups[index]) || repairedSessionNames
        }
        // A session keeps the provider and command it was created with. Project defaults
        // apply only to newly created sessions; changing them must not turn an old tab into
        // a different agent when Play/Continue is pressed.
        for gi in groups.indices {
            let group = groups[gi]
            for ti in groups[gi].tabs.indices {
                let inherited = groups[gi].tabs[ti].provider == nil
                let provider = groups[gi].tabs[ti].resolvedProvider(in: group)
                groups[gi].tabs[ti].provider = provider
                if saved != nil, provider == .gemini {
                    groups[gi].tabs[ti].antigravityStarted = true
                    if let recovered = Self.antigravityConversationID(for: groups[gi].tabs[ti].id) {
                        groups[gi].tabs[ti].antigravityConversationID = recovered
                    }
                }
                if groups[gi].tabs[ti].command == nil {
                    groups[gi].tabs[ti].command = inherited ? group.command : provider.command
                }
            }
        }
        self.groups = groups
        let allIDs = Set(groups.flatMap { $0.tabs.map(\.id) })
        if let sel = saved?.selectedTabID, allIDs.contains(sel), !groups.contains(where: { $0.tabs.contains(where: { $0.id == sel && $0.archived }) }) {
            selectedTabID = sel
        } else {
            selectedTabID = groups.flatMap(\.tabs).first(where: { !$0.archived })?.id
        }
        if !UserDefaults.standard.bool(forKey: "showAllProjects") {
            focusProject = groups.first(where: { group in
                group.tabs.contains { $0.id == selectedTabID }
            })?.id ?? groups.first?.id
        }
        if repairedSessionNames {
            Persistence.save(Workspace(groups: groups, selectedTabID: selectedTabID))
        }

        $groups.dropFirst()
            .sink { [weak self] groups in
                Persistence.save(Workspace(groups: groups, selectedTabID: self?.selectedTabID))
            }
            .store(in: &cancellables)
        $selectedTabID.dropFirst()
            .sink { [weak self] selected in
                guard let self else { return }
                Persistence.save(Workspace(groups: self.groups, selectedTabID: selected))
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async {
                if let id = Store.shared.selectedTabID, Store.shared.isWatching(id) { Store.shared.clearAttention(id) }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { Store.shared.markWaitingSessionsForAttention() }
        }

        CodexManager.shared.onStatus = { [weak self] id, status in
            guard let self, self.runtime[id]?.provider == .codex, self.terminals[id] != nil else { return }
            self.applyStatus(status.state, kind: status.kind, message: status.detail, children: [], for: id)
            self.update(id) {
                $0.busy = status.state == .working || status.state == .blocked
                if !CodexManager.shared.isConnected(id) { $0.agentConnected = false }
            }
            if status.state == .error, let message = status.detail { self.log(id, message) }
        }
        CodexManager.shared.onPrompt = { [weak self] id, text in self?.nameFromPrompt(id, text) }
        CodexManager.shared.onFinish = { [weak self] id, thread, success in
            if success { self?.advance(id, thread: thread) } else { self?.pauseQueue(id) }
        }
        CodexManager.shared.onThreadChange = { [weak self] id, thread in
            self?.pauseQueue(id)
            Notifier.shared.clear(tabID: id)
            self?.updateTab(id) { $0.codexThreadID = thread }
            self?.save()
        }
        if saved == nil { save() }
        // Fresh installs (no workspace yet) get the welcome sheet; updates don't. It stays under
        // Help › Welcome to MultiCoding. A beat later, so the window is there to present it on.
        if !UserDefaults.standard.bool(forKey: Prefs.welcomed) {
            UserDefaults.standard.set(true, forKey: Prefs.welcomed)
            if saved == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showWelcome = true }
            }
        }
        if UserDefaults.standard.bool(forKey: Prefs.autoResume) {
            startAllSessions()
        } else {
            // Restored tabs stay dormant until selected (shell) or played (claude).
            for entry in allTabs { runtime[entry.tab.id] = TabRuntime(exited: true) }
        }
    }

    // MARK: Lookup

    func location(of tabID: UUID) -> (group: Int, tab: Int)? {
        for (g, group) in groups.enumerated() {
            if let t = group.tabs.firstIndex(where: { $0.id == tabID }) { return (g, t) }
        }
        return nil
    }

    func tab(_ id: UUID) -> TabItem? {
        location(of: id).map { groups[$0.group].tabs[$0.tab] }
    }

    func group(containing tabID: UUID) -> TabGroup? {
        location(of: tabID).map { groups[$0.group] }
    }

    var selectedTab: TabItem? { selectedTabID.flatMap(tab) }

    func provider(of tab: TabItem) -> SessionProvider {
        runtime[tab.id]?.provider ?? group(containing: tab.id).map { tab.resolvedProvider(in: $0) } ?? .shell
    }

    var selectedProvider: SessionProvider { selectedTab.map(provider(of:)) ?? .shell }

    var selectedGroup: TabGroup? {
        selectedTabID.flatMap(group(containing:)) ?? groups.first(where: { $0.id == focusProject }) ?? groups.first
    }

    var allTabs: [(tab: TabItem, group: TabGroup)] {
        groups.flatMap { g in g.tabs.map { ($0, g) } }
    }

    var runningSessionCount: Int {
        terminals.keys.filter { !(runtime[$0]?.exited ?? false) }.count
    }

    // MARK: Terminal lifecycle

    /// The live view for a tab; a dormant tab gets a plain shell (no claude) on first show.
    func terminal(for tabID: UUID) -> TermView? {
        if let view = terminals[tabID] { return view }
        guard let loc = location(of: tabID) else { return nil }
        return makeTerminal(tab: groups[loc.group].tabs[loc.tab], group: groups[loc.group],
                            command: UserDefaults.standard.bool(forKey: Prefs.autoResume) && !groups[loc.group].tabs[loc.tab].archived ? nil : "")
    }

    private func startAllSessions() {
        let all = allTabs.filter { !$0.tab.archived }
        let ordered = all.filter { $0.tab.id == selectedTabID } + all.filter { $0.tab.id != selectedTabID }
        var delay: TimeInterval = 0
        for entry in ordered {
            let id = entry.tab.id
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.terminals[id] == nil, let loc = self.location(of: id) else { return }
                _ = self.makeTerminal(tab: self.groups[loc.group].tabs[loc.tab], group: self.groups[loc.group])
            }
            delay += 0.65
        }
    }

    @discardableResult
    private func makeTerminal(tab: TabItem, group: TabGroup, command: String? = nil) -> TermView {
        commands[tab.id] = nil
        stopped.remove(tab.id)
        let view = TermView(tabID: tab.id)
        terminals[tab.id] = view
        // A replaced view (restart) still reports its exit; only the current one may update the tab.
        view.onEvent = { [weak self, weak view] event in
            guard let self, let view, self.terminals[tab.id] === view else { return }
            self.handle(event, for: tab.id)
        }
        launch(view, tab: tab, group: group, command: command)
        return view
    }

    private func launch(_ view: TermView, tab: TabItem, group: TabGroup, command: String?) {
        let home = NSHomeDirectory()
        var dir = ((tab.directory ?? group.directory) as NSString?)?.expandingTildeInPath ?? home
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) || !isDir.boolValue { dir = home }

        let inherited = ProcessInfo.processInfo.environment
        let shell = inherited["SHELL"] ?? "/bin/zsh"
        // A clean login environment, like Terminal.app: nothing leaks in from whoever
        // launched MultiCoding (e.g. a Claude session's CLAUDE_CODE_* markers).
        var env: [String: String] = [
            "HOME": home,
            "USER": inherited["USER"] ?? NSUserName(),
            "LOGNAME": inherited["LOGNAME"] ?? NSUserName(),
            "SHELL": shell,
            "TMPDIR": inherited["TMPDIR"] ?? NSTemporaryDirectory(),
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": inherited["LANG"] ?? "en_US.UTF-8",
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "TERM_PROGRAM": "MultiCoding",
        ]
        env["MULTICODING_TAB_ID"] = tab.id.uuidString
        if let enc = inherited["__CF_USER_TEXT_ENCODING"] { env["__CF_USER_TEXT_ENCODING"] = enc }
        if let codexHome = inherited["CODEX_HOME"] { env["CODEX_HOME"] = codexHome }
        let provider = tab.resolvedProvider(in: group)
        if provider == .codex {
            env["MULTICODING_CODEX_TOKEN"] = CodexManager.shared.connection(for: tab.id).token
        }
        if let worktree = tab.worktree {
            env["MULTICODING_REPO"] = worktree.repo
        }

        view.startProcess(
            executable: shell,
            args: ["-l"],
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: "-" + (shell as NSString).lastPathComponent,
            currentDirectory: dir
        )
        update(tab.id) {
            $0.provider = provider; $0.agentConnected = false
            $0.connecting = false; $0.busy = false; $0.exited = false; $0.cwd = dir; $0.title = ""
            $0.statusState = nil; $0.statusKind = nil; $0.statusDetail = nil; $0.statusChildren = []
        }
        if provider == .gemini { updateTab(tab.id) { $0.antigravityStarted = true } }
        if provider == .gemini {
            watchForAntigravityConversation(tabID: tab.id)
        }

        // A tab without a project folder (or whose folder is gone) opens in the home folder;
        // there the agent waits until the user starts it.
        if command == nil, !provider.startsAutomatically(in: dir, home: home) {
            if provider == .codex {
                update(tab.id) { $0.statusState = .error; $0.statusDetail = "Choose a valid project folder before continuing." }
            }
            Notices.shared.post("\(provider.label) didn't start in \(tab.name)",
                                detail: "The session has no project folder, so it opened in your home folder. Set one with Edit Session… or Edit Project…, or start \(provider.label) yourself.",
                                isError: true)
            return
        }

        if provider == .codex, command == nil {
            startCodex(view, tab: tab, cwd: dir, skipPermissionPrompts: group.skipAgentPermissionPrompts)
        } else if let command = command ?? startupCommand(tab: tab, group: group), !command.isEmpty {
            let token = UUID()
            pendingCommands[tab.id] = token
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard self?.pendingCommands[tab.id] == token, self?.terminals[tab.id] === view else { return }
                self?.pendingCommands[tab.id] = nil
                view.send(txt: command + "\n")
            }
        }
    }

    private func startCodex(_ view: TermView, tab: TabItem, cwd: String, skipPermissionPrompts: Bool) {
        guard codexStarts[tab.id] == nil else { return }
        update(tab.id) { $0.connecting = true; $0.busy = true; $0.statusState = .working; $0.statusDetail = "Connecting to Codex…" }
        codexStarts[tab.id] = Task { [weak self, weak view] in
            defer {
                if let self, let view, self.terminals[tab.id] === view { self.codexStarts[tab.id] = nil }
            }
            do {
                let model = self?.group(containing: tab.id)?.models["codex"]
                func prepare() async throws -> (threadID: String, command: String) {
                    try await CodexManager.shared.prepare(tabID: tab.id, threadID: tab.codexThreadID,
                                                                  cwd: cwd, name: tab.name,
                                                                  skipPermissionPrompts: skipPermissionPrompts, model: model, readOnly: tab.readOnly)
                }
                let launch: (threadID: String, command: String)
                do { launch = try await prepare() }
                catch {
                    // Never replay a new thread/start after an ambiguous timeout.
                    guard tab.codexThreadID != nil, let failure = error as? CodexError else { throw error }
                    switch failure {
                    case .timeout, .disconnected, .unavailable:
                        self?.log(tab.id, "Retrying saved conversation")
                        try await Task.sleep(for: .seconds(1))
                        try Task.checkCancellation()
                        launch = try await prepare()
                    case .server: throw error
                    }
                }
                try Task.checkCancellation()
                guard let self, let view, self.terminals[tab.id] === view else { return }
                self.updateTab(tab.id) { $0.codexThreadID = launch.threadID }
                self.save()
                let setup = self.codexSetup.removeValue(forKey: tab.id)
                view.send(txt: (setup.map { Self.afterSetup($0, launch.command) } ?? launch.command) + "\n")
                var stable = 0
                for _ in 0..<(setup == nil ? 100 : 1200) {
                    try await Task.sleep(for: .milliseconds(150))
                    guard self.terminals[tab.id] === view else { return }
                    guard CodexManager.shared.isConnected(tab.id) else { throw CodexError.disconnected }
                    if self.acceptsBracketedPaste(tab.id) && Self.hasChildProcess(of: view.process.shellPid) {
                        stable += 1
                        if stable >= 2 {
                            let sample = await Task.detached(priority: .userInitiated) { ProcessSample.capture() }.value
                            try Task.checkCancellation()
                            guard self.terminals[tab.id] === view else { return }
                            if sample.hasAgent(.codex, below: view.process.shellPid) { break }
                            stable = 0
                        }
                    } else { stable = 0 }
                }
                guard stable >= 2, CodexManager.shared.isConnected(tab.id) else { throw CodexError.server("Codex terminal did not become ready. Check the terminal before retrying.") }
                self.update(tab.id) {
                    $0.connecting = false
                    $0.agentConnected = true
                    if $0.statusDetail == "Connecting to Codex…" { $0.statusDetail = nil; $0.statusState = .idle }
                    $0.busy = $0.statusState == .working || $0.statusState == .blocked
                }
                self.log(tab.id, "Connected")
            } catch {
                guard !Task.isCancelled, let self, let view, self.terminals[tab.id] === view else { return }
                self.log(tab.id, error.localizedDescription)
                self.update(tab.id) { $0.connecting = false; $0.agentConnected = false; $0.busy = false }
                self.applyStatus(.error, kind: nil, message: error.localizedDescription, children: [], for: tab.id)
            }
        }
    }

    private func closeCodex(_ id: UUID) {
        pauseQueue(id)
        pendingCommands[id] = nil
        codexStarts.removeValue(forKey: id)?.cancel()
        if runtime[id]?.connecting == true { update(id) { $0.connecting = false } }
        CodexManager.shared.close(id)
    }

    private func watchForAntigravityConversation(tabID: UUID) {
        antigravityIDTasks[tabID]?.cancel()
        antigravityIDTasks[tabID] = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let tab = self.tab(tabID),
                      self.provider(of: tab) == .gemini,
                      self.runtime[tabID]?.exited == false else { return }
                if let id = Self.antigravityConversationID(for: tabID), id != tab.antigravityConversationID {
                    self.updateTab(tabID) { $0.antigravityConversationID = id }
                    self.save()
                }
            }
        }
    }

    private static func antigravityConversationID(for tabID: UUID) -> String? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/MultiCoding/antigravity-conversations")
            .appendingPathComponent(tabID.uuidString)
        guard let data = try? Data(contentsOf: url),
              let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    /// Antigravity exposes the exact conversation ID through its documented statusline JSON.
    /// Preserve custom commands, but refresh a collector path left behind by an older app bundle.
    private static func configureAntigravityStatusLine() {
        guard let script = Bundle.main.url(forResource: "antigravity-statusline", withExtension: "sh") else { return }
        let settingsURL = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".gemini/antigravity-cli/settings.json")
        try? FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let existing = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            settings = existing
        }
        if let status = settings["statusLine"] as? [String: Any],
           let configured = status["command"] as? String {
            let oldCommand = URL(fileURLWithPath: configured)
            let isBundledCollector = oldCommand.lastPathComponent == script.lastPathComponent
                && configured.contains(".app/Contents/Resources/")
            if !isBundledCollector || configured == script.path { return }
        }
        settings["statusLine"] = [
            "type": "command",
            "command": script.path,
            "stack_with_default": true
        ]
        guard JSONSerialization.isValidJSONObject(settings),
              let output = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? output.write(to: settingsURL, options: .atomic)
    }

    /// Kills the shell and everything it spawned (claude, node, …), not just the shell.
    private func killTree(_ view: TermView) {
        let pid = view.process.shellPid
        if pid > 0 { Darwin.kill(-pid, SIGHUP) }
        view.terminate()
    }

    /// Stops a session: its whole process tree is killed and the tab shows as stopped.
    /// Interrupts whatever runs in the shell, like Ctrl-C. Sent twice because Claude Code
    /// asks for a second Ctrl-C to exit. The shell itself stays at its prompt.
    func stop(_ id: UUID) {
        suppressCompletion(id)
        pauseQueue(id)
        if runtime[id]?.connecting == true { kill(id); return }
        if runtime[id]?.provider == .codex {
            guard let view = terminals[id], !(runtime[id]?.exited ?? true),
                  codexStarts[id] == nil, codexStopping.insert(id).inserted else { return }
            Task {
                defer { self.codexStopping.remove(id) }
                do {
                    try await CodexManager.shared.interrupt(id)
                    guard self.terminals[id] === view else { return }
                    view.send(txt: "\u{03}")
                    // Wait for the remote client to exit before removing its endpoint.
                    for attempt in 0..<50 {
                        if !Self.hasChildProcess(of: view.process.shellPid) { break }
                        try await Task.sleep(for: .milliseconds(100))
                        guard self.terminals[id] === view else { return }
                        // Some TUI states use the first Ctrl-C to dismiss input and
                        // require a second to exit. The task is already confirmed idle.
                        if attempt == 9 { view.send(txt: "\u{03}") }
                    }
                    guard !Self.hasChildProcess(of: view.process.shellPid) else {
                        throw CodexError.server("The task stopped, but the Codex terminal has not exited. Its server was left open.")
                    }
                    try await CodexManager.shared.closeAndWait(id)
                    guard self.terminals[id] === view else { return }
                    self.update(id) {
                        $0.busy = false
                        $0.agentConnected = false
                        $0.statusState = nil
                        $0.statusDetail = nil
                        $0.statusKind = nil
                    }
                } catch {
                    Self.showError("Couldn't stop Codex", error.localizedDescription)
                }
            }
            return
        }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return }
        view.send(txt: "\u{03}")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { view.send(txt: "\u{03}") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshBusy(id) }
    }

    /// Force-kills the session's whole process tree; the tab shows as exited.
    func kill(_ id: UUID) {
        suppressCompletion(id)
        closeCodex(id)
        guard let view = terminals[id] else { return }
        killTree(view)
        update(id) { $0.exited = true; $0.statusState = nil; $0.busy = false; $0.agentConnected = false }
    }

    /// Rescans the selected session's scrollback for file paths and local URLs (background, cheap).
    func scanMentionedPaths() {
        guard let id = selectedTabID, let view = terminals[id] else { mentionedPaths = []; mentionedURLs = []; return }
        // Read the buffer on the main actor; match and check files off it.
        let text = view.scrollbackText()
        Task { [weak self] in
            let (paths, urls) = await Task.detached {
                (TermView.mentionedPaths(in: text), TermView.mentionedLocalURLs(in: text))
            }.value
            guard let self, self.selectedTabID == id else { return }
            if self.mentionedPaths != paths { self.mentionedPaths = paths }
            if self.mentionedURLs != urls { self.mentionedURLs = urls }
        }
    }

    /// Types text into a session's prompt as a paste; `submit` presses Return after it.
    /// false when the session isn't running, so nothing was typed.
    @discardableResult
    func sendText(_ text: String, to id: UUID, submit: Bool) -> Bool {
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return false }
        view.paste(text)
        if submit {
            // A beat later, so the program has taken the paste before Return arrives.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { view.send(txt: "\r") }
        }
        return true
    }

    /// Whether the program in the session takes a paste as one block, without acting on its newlines.
    func acceptsBracketedPaste(_ id: UUID) -> Bool {
        terminals[id]?.terminalInputStateSnapshot()?.bracketedPasteMode == true
    }

    /// Answers Claude Code's permission prompt: "1" picks its "Yes" wherever the highlight is
    /// (Return would take the highlighted row, e.g. "allow all edits during this session"),
    /// Escape is its "No, and tell Claude what to do differently".
    /// For Codex, `codexApproval` is the request the buttons showed.
    func answerPermission(_ id: UUID, allow: Bool, codexApproval: CodexApproval? = nil) {
        if runtime[id]?.provider == .codex {
            guard let codexApproval else { return }
            Task {
                do { try await CodexManager.shared.answer(codexApproval, tabID: id, allow: allow) }
                catch { Self.showError("Couldn't answer Codex", error.localizedDescription) }
            }
            return
        }
        guard let view = terminals[id], runtime[id]?.awaitsPermission == true else { return }
        view.send(txt: allow ? "1" : "\u{1b}")
    }

    /// Shows the right panel on the given tab.
    func showPanel(_ tab: PanelTab) {
        UserDefaults.standard.set(true, forKey: Prefs.showFiles)
        UserDefaults.standard.set(tab.rawValue, forKey: Prefs.panelTab)
    }

    func openAgentTranscript(_ agent: SubAgent, in tabID: UUID) {
        openCodexAgent = nil
        openAgent = AgentRef(tabID: tabID, agent: agent)
        showPanel(.files)
    }

    func browser(for id: UUID) -> BrowserSession {
        if let browser = browsers[id] { return browser }
        let browser = BrowserSession(tabID: id)
        browsers[id] = browser
        return browser
    }

    /// Re-checks whether the shell has a child process (claude, a build, …).
    func refreshBusy(_ id: UUID) {
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return }
        let pid = view.process.shellPid
        let busy = pid > 0 && Self.hasChildProcess(of: pid)
        if runtime[id]?.provider == .codex {
            guard codexStarts[id] == nil else { return }
            if !busy {
                update(id) {
                    $0.agentConnected = false
                    $0.busy = false
                    if $0.statusState != .error { $0.statusState = nil; $0.statusDetail = nil; $0.statusKind = nil }
                }
            }
            return
        }
        update(id) { $0.busy = busy }
    }

    private static func hasChildProcess(of pid: pid_t) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return false }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 8)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return false }
        return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).contains { $0.kp_eproc.e_ppid == pid }
    }

    /// Starts the selected provider in an idle shell or resumes its exact saved chat.
    func start(_ id: UUID) {
        guard let loc = location(of: id), codexStarts[id] == nil, pendingCommands[id] == nil, !codexStopping.contains(id) else { return }
        if groups[loc.group].tabs[loc.tab].archived { updateTab(id) { $0.archived = false } }
        // Play on a background row should also bring that session's terminal into view.
        selectedTabID = id
        let tab = groups[loc.group].tabs[loc.tab]
        // The Codex App Server token is injected into the shell when its terminal is
        // created. After Stop closes that server, Play must create a fresh shell too;
        // reusing the old shell would send the stale token and get HTTP 401.
        if tab.resolvedProvider(in: groups[loc.group]) == .codex,
           runtime[id]?.statusState == .error && runtime[id]?.agentConnected != true,
           let view = terminals[id], Self.hasChildProcess(of: view.process.shellPid) {
            modes[id] = SessionLayout.terminal.rawValue
            Notices.shared.post("Terminal is still active", detail: "Inspect the running process or choose Restart Session to replace it.", isError: true)
            return
        }
        if tab.resolvedProvider(in: groups[loc.group]) == .codex,
           !CodexManager.shared.isConnected(id) {
            restart(id)
            return
        }
        if let view = terminals[id], !(runtime[id]?.exited ?? true) {
            guard !Self.hasChildProcess(of: view.process.shellPid) else { return }
            guard codexStarts[id] == nil else { return }
            if runtime[id]?.provider != tab.resolvedProvider(in: groups[loc.group]) { restart(id); return }
        }
        if tab.resolvedProvider(in: groups[loc.group]) != .claude {
            if let view = terminals[id], !(runtime[id]?.exited ?? true) {
                if provider(of: tab) == .codex {
                    startCodex(view, tab: tab, cwd: runtime[id]?.cwd ?? directory(of: tab) ?? NSHomeDirectory(),
                               skipPermissionPrompts: groups[loc.group].skipAgentPermissionPrompts)
                } else if let command = startupCommand(tab: tab, group: groups[loc.group]), !command.isEmpty {
                    view.send(txt: command + "\n")
                }
            } else {
                restart(id)
            }
            return
        }
        let session = tab.claudeSessionID.uuidString.lowercased()
        let command = startupCommand(tab: tab, group: groups[loc.group]) ?? "claude --session-id \(session)"
        if let view = terminals[id], !(runtime[id]?.exited ?? true) {
            guard !(runtime[id]?.busy ?? false) else { return }
            view.send(txt: command + "\n")
        } else {
            terminals.removeValue(forKey: id)?.removeFromSuperview()
            makeTerminal(tab: tab, group: groups[loc.group], command: command)
            objectWillChange.send()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshBusy(id) }
    }

    /// Resolves the tab's command and, for `claude`, pins it to the tab's session id so the
    /// conversation resumes on relaunch.
    func startupCommand(tab: TabItem, group: TabGroup) -> String? {
        Self.agentCommand(tab: tab, group: group, hasConversation: Self.claudeSessionExists)
    }

    static func agentCommand(tab: TabItem, group: TabGroup, hasConversation: (String) -> Bool) -> String? {
        let raw = (tab.command ?? group.command ?? "").trimmingCharacters(in: .whitespaces)
        if tab.resolvedProvider(in: group) == .shell { return nil }
        guard !raw.isEmpty else { return nil }
        if tab.resolvedProvider(in: group) == .gemini {
            let command = raw == "gemini" ? "agy" : raw
            let resumed = if let id = tab.antigravityConversationID, command == "agy" { "agy --conversation \(id)" } else { command }
            // Never guess the workspace's latest conversation when a tab has no ID.
            let model = group.models["gemini"] ?? ""
            let launch = model.isEmpty ? resumed : resumed + " --model " + Git.quote(model)
            if tab.readOnly { return launch + " --mode plan" }
            return Self.withPermissionBypass(launch, provider: .gemini, enabled: group.skipAgentPermissionPrompts)
        }
        if tab.resolvedProvider(in: group) == .codex, raw == "codex" {
            let resume = tab.codexThreadID.map { " resume " + Git.quote($0) } ?? ""
            if tab.readOnly { return "codex --sandbox read-only --ask-for-approval never" + resume }
            if tab.codexThreadID != nil {
                let bypass = group.skipAgentPermissionPrompts ? " --dangerously-bypass-approvals-and-sandbox" : ""
                return "codex" + bypass + resume
            }
        }
        guard tab.resolvedProvider(in: group) == .claude else { return raw }
        let session = tab.claudeSessionID.uuidString.lowercased()
        var command = SessionProvider.claudeCommand(raw, sessionID: tab.claudeSessionID, conversationExists: hasConversation(session))
        if let model = group.models["claude"], !model.isEmpty { command += " --model " + Git.quote(model) }
        if tab.effort != .automatic { command += " --effort " + tab.effort.rawValue }
        if tab.readOnly { return command + " --permission-mode plan" }
        return Self.withPermissionBypass(command, provider: .claude, enabled: group.skipAgentPermissionPrompts)
    }

    private static func withPermissionBypass(_ command: String, provider: SessionProvider, enabled: Bool) -> String {
        guard enabled else { return command }
        let flag: String
        switch provider {
        case .claude, .gemini: flag = "--dangerously-skip-permissions"
        default: return command
        }
        return command.contains(flag) ? command : "\(command) \(flag)"
    }

    /// Claude Code writes each conversation to ~/.claude/projects/<project>/<session>.jsonl.
    private static func claudeSessionExists(_ session: String) -> Bool {
        let projects = NSHomeDirectory() + "/.claude/projects"
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: projects) else { return false }
        return dirs.contains { FileManager.default.fileExists(atPath: "\(projects)/\($0)/\(session).jsonl") }
    }

    /// A project's folder may be typed as "~/app" or "/Users/me/app/"; Finder and agents
    /// report "/Users/me/app".
    private static func samePath(_ directory: String?, _ path: String) -> Bool {
        func normalized(_ p: String) -> String { ((p as NSString).expandingTildeInPath as NSString).standardizingPath }
        return directory.map(normalized) == normalized(path)
    }

    /// Opens a folder as a new group with one Claude session inside it.
    func openFolder(_ path: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        if let existing = groups.first(where: { Self.samePath($0.directory, path) }) {
            newTab(in: existing.id)
            return
        }
        let group = TabGroup(name: (path as NSString).lastPathComponent, directory: path, tabs: [TabItem(name: "Session 1")])
        groups.append(group)
        makeTerminal(tab: group.tabs[0], group: group)
        selectedTabID = group.tabs[0].id
    }

    /// Opens an existing Claude conversation as a session in the project for its folder.
    func openClaudeSession(_ recent: RecentSession) {
        if let existing = allTabs.first(where: { $0.tab.claudeSessionID == recent.id && provider(of: $0.tab) == .claude }) {
            continueRecent(existing.tab)
            return
        }
        let gi: Int
        if let index = groups.firstIndex(where: { Self.samePath($0.directory, recent.cwd) }) {
            gi = index
        } else {
            groups.append(TabGroup(name: (recent.cwd as NSString).lastPathComponent, directory: recent.cwd))
            gi = groups.count - 1
        }
        var tab = TabItem(name: recent.tabName.isEmpty ? "Session" : recent.tabName)
        tab.provider = .claude
        tab.command = "claude"
        tab.claudeSessionID = recent.id
        addSession(tab, to: groups[gi].id)
    }

    func openAntigravitySession(_ recent: AntigravityConversation) {
        if let existing = allTabs.first(where: { provider(of: $0.tab) == .gemini && $0.tab.antigravityConversationID == recent.id }) {
            continueRecent(existing.tab)
            return
        }
        let groupID: UUID
        if let group = groups.first(where: { Self.samePath($0.directory, recent.cwd) }) {
            groupID = group.id
        } else {
            let group = TabGroup(name: (recent.cwd as NSString).lastPathComponent, directory: recent.cwd)
            groups.append(group)
            groupID = group.id
        }
        var tab = TabItem(name: String(recent.name.prefix(60)), command: "agy")
        tab.provider = .gemini
        tab.antigravityConversationID = recent.id
        tab.antigravityStarted = true
        addSession(tab, to: groupID)
    }

    private func continueRecent(_ tab: TabItem) {
        if tab.archived { updateTab(tab.id) { $0.archived = false } }
        if let project = group(containing: tab.id), project.isCollapsed {
            updateGroup(project.id) { $0.isCollapsed = false }
        }
        selectedTabID = tab.id
        refreshBusy(tab.id)
        guard runtime[tab.id]?.live != true else { return }
        if let directory = directory(of: tab), !FileManager.default.fileExists(atPath: directory) {
            editingTabID = tab.id
            Notices.shared.post("Project folder missing", detail: "Choose a folder for this conversation.", isError: true)
            return
        }
        start(tab.id)
    }

    func openCodexSession(_ recent: CodexConversation) {
        if let existing = allTabs.first(where: { $0.tab.codexThreadID == recent.id && provider(of: $0.tab) == .codex }) {
            continueRecent(existing.tab)
            return
        }
        let groupID: UUID
        if let group = groups.first(where: { Self.samePath($0.directory, recent.cwd) }) {
            groupID = group.id
        } else {
            var group = TabGroup(name: (recent.cwd as NSString).lastPathComponent, directory: recent.cwd)
            group.provider = .codex; group.command = "codex"
            groups.append(group); groupID = group.id
        }
        var tab = TabItem(name: String(recent.name.prefix(60)), command: "codex")
        tab.provider = .codex; tab.codexThreadID = recent.id
        addSession(tab, to: groupID)
    }

    func openFolderPanel() {
        if projectPickerOpen {
            projectPickerOpen = false
            DispatchQueue.main.async { self.openFolderPanel() }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { openFolder($0.path) }
        if let group = selectedGroup { focusProject = group.id; grid = false }
    }

    private var commands: [UUID: LongCommand] = [:]
    private var stopped: Set<UUID> = []

    func suppressCompletion(_ id: UUID) {
        commands[id] = nil
        stopped.insert(id)
    }

    private func handle(_ event: TermEvent, for id: UUID) {
        switch event {
        case .shellMarker(let value):
            guard let provider = runtime[id]?.provider, provider == .shell || provider == .custom else { return }
            if let code = commands[id, default: LongCommand()].marker(value) {
                notify(id, event: .command, detail: "Exit status " + String(code))
            }
        case .bell:
            if !isWatching(id) { update(id) { $0.needsAttention = true } }
        case .title(let title):
            refreshBusy(id)
            // Claude Code rewrites the title as its state changes; treat that as activity.
            update(id) {
                if $0.title != title, !isWatching(id) { $0.hasActivity = true }
                $0.title = title
            }
            if runtime[id]?.provider == .claude, tab(id)?.autoName == true,
               let name = TabItem.name(fromTitle: title), tab(id)?.name != name {
                updateTab(id) { $0.name = name }
            }
        case .directory(let dir):
            update(id) { $0.cwd = dir }
        case .exited:
            closeCodex(id)
            update(id) { $0.agentConnected = false; $0.exited = true; $0.statusState = nil; $0.statusKind = nil; $0.statusChildren = []; $0.busy = false }
        case .openPath(let path):
            previewRequest = path
        case .status(let state, let kind, let message, let children):
            // Codex also emits terminal OSC status. Its protocol is authoritative,
            // particularly for approval IDs; mixing both can revive stale buttons.
            guard runtime[id]?.provider != .codex else { return }
            applyStatus(state, kind: kind, message: message, children: children, for: id)
        case .notification(let title, let body):
            guard !isWatching(id) else { return }
            update(id) { $0.needsAttention = true }
            notify(id, event: .program, detail: [title, body].compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func applyStatus(_ state: TabRuntime.StatusState?, kind: String?, message: String?, children: [TabRuntime.StatusChild], for id: UUID) {
        let previous = runtime[id]?.statusState
        let priorEvent = AlertEvent.status(previous, kind: runtime[id]?.statusKind)
        let event = AlertEvent.status(state, kind: kind)
        let changed = event != priorEvent || (state == .blocked && message != runtime[id]?.statusDetail)
        if state == .working && previous != .working && previous != .blocked {
            stopped.remove(id)
            Notifier.shared.newTurn(id)
        }
        let suppressed = stopped.contains(id) && (state == .done || state == .error)
        let elapsed = runtime[id]?.workingSince.map { max(0, Int(Date().timeIntervalSince($0))) }
        if state == .error { pauseQueue(id) }
        update(id) {
            if state == .working && $0.workingSince == nil { $0.workingSince = Date() }
            if state != .working && state != .blocked { $0.workingSince = nil }
            $0.statusState = state; $0.statusKind = kind; $0.statusDetail = message; $0.statusChildren = children
            if changed && event != nil && !suppressed && !isWatching(id) { $0.needsAttention = true }
        }
        if changed && !suppressed, let event {
            let detail = event == .done ? elapsed.map { "\($0 / 60)m \($0 % 60)s" } : message
            notify(id, event: event, detail: detail)
        }
    }

    private func notify(_ id: UUID, event: AlertEvent, detail: String?) {
        guard let tab = tab(id), let group = group(containing: id), !tab.archived, !isWatching(id) else { return }
        Notifier.shared.post(AlertMessage(tabID: id, event: event, agent: provider(of: tab).label,
            project: group.name, session: tab.name, detail: detail, conversation: AlertRoute.key(for: tab, in: group)))
    }

    /// Select the existing tab, even from Grid or All Projects. Never create or
    /// restart a session for an obsolete notification.
    func reveal(_ id: UUID, conversation: String? = nil) {
        AppDelegate.bringForward()
        let route = AlertRoute(tabID: id, conversation: conversation)
        guard let project = route.project(in: groups) else {
            Notices.shared.post("Session unavailable", detail: "This session changed, closed or was archived.", isError: false)
            return
        }
        projectPickerOpen = false
        showQuickSwitcher = false
        showRecentSessions = false
        grid = false
        focusProject = project
        selectedTabID = id
        clearAttention(id)
    }

    func isWatching(_ id: UUID) -> Bool {
        selectedTabID == id && !grid && !projectPickerOpen && NSApp.isActive
            && AppDelegate.workspaceWindow?.isKeyWindow == true
    }

    /// Flags a session for something that happened outside its terminal, like its pull
    /// request's checks failing.
    func requestAttention(_ id: UUID) {
        // A late result for a closed tab would leave a badge nothing can clear.
        guard tab(id) != nil else { return }
        if !isWatching(id) { update(id) { $0.needsAttention = true } }
    }

    /// If an agent became blocked while its terminal was visible, mark it when the user
    /// leaves the app so the Dock badge and one-shot bounce still call them back.
    private func markWaitingSessionsForAttention() {
        for (id, status) in runtime where status.statusState == .blocked {
            requestAttention(id)
        }
    }

    private func clearAttention(_ id: UUID) {
        update(id) { $0.hasActivity = false; $0.needsAttention = false }
        Notifier.shared.clear(tabID: id)
    }

    private func update(_ id: UUID, _ mutate: (inout TabRuntime) -> Void) {
        var value = runtime[id] ?? TabRuntime()
        let before = value
        mutate(&value)
        if !before.needsAttention && value.needsAttention {
            // Match Terminal's Dock behavior when an unattended session needs input.
            _ = NSApp.requestUserAttention(.informationalRequest)
        }
        if value != before { runtime[id] = value }
    }

    // MARK: Tabs

    func nameFromPrompt(_ id: UUID, _ text: String) {
        guard let current = tab(id), current.autoName, TabItem.isDefaultName(current.name),
              let line = text.split(separator: "\n").first else { return }
        let title = String(line.prefix(55)).trimmingCharacters(in: .whitespaces)
        if !title.isEmpty { updateTab(id) { $0.name = title; $0.autoName = false } }
    }

    func newTab(in groupID: UUID? = nil, command: String? = nil) {
        let command = command ?? ""
        guard let gi = groups.firstIndex(where: { $0.id == (groupID ?? selectedGroup?.id) }) ?? groups.indices.first else {
            newGroup()
            return
        }
        if command != "", groups[gi].useWorktrees {
            newWorktreeProvider = SessionProvider.infer(command: command)
            newWorktreeGroupID = groups[gi].id
            return
        }
        var tab = TabItem(name: SessionNaming.nextName(in: groups[gi].tabs), command: command)
        tab.provider = SessionProvider.infer(command: command)
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
        makeTerminal(tab: tab, group: groups[gi])
        selectedTabID = tab.id
    }

    /// Adds a ready-made session to a project and starts it. `setup` runs once before the
    /// session's command, which only starts if it succeeds.
    func addSession(_ tab: TabItem, to groupID: UUID, setup: String? = nil) {
        guard let gi = groups.firstIndex(where: { $0.id == groupID }) else { return }
        var tab = tab
        SessionNaming.uniquifyGeneratedName(&tab, among: groups[gi].tabs)
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
        var command: String?
        if let setup = setup?.trimmingCharacters(in: .whitespacesAndNewlines), !setup.isEmpty {
            if tab.resolvedProvider(in: groups[gi]) == .codex {
                // Codex starts after its app-server connects; the setup runs in front of it then.
                codexSetup[tab.id] = setup
            } else {
                command = Self.afterSetup(setup, startupCommand(tab: tab, group: groups[gi]))
            }
        }
        makeTerminal(tab: tab, group: groups[gi], command: command)
        selectedTabID = tab.id
    }

    /// `command` after `setup`, only if it succeeds. A trailing ";" or "&" can't stand in
    /// front of "&&", and "&" already ends the setup by putting it in the background.
    nonisolated static func afterSetup(_ setup: String, _ command: String?) -> String {
        var setup = setup.trimmingCharacters(in: .whitespacesAndNewlines)
        // An escaped "\;" (find -exec) is an argument, not a separator.
        while setup.hasSuffix(";"), !setup.hasSuffix("\\;") { setup = String(setup.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard let command else { return setup }
        let background = setup.hasSuffix("&") && !setup.hasSuffix("&&") && !setup.hasSuffix("\\&")
        return setup + (background ? " " : " && ") + command
    }

    func closeTab(_ id: UUID) {
        closeCodex(id)
        antigravityIDTasks.removeValue(forKey: id)?.cancel()
        guard let loc = location(of: id) else { return }
        if let view = terminals.removeValue(forKey: id) {
            killTree(view)
            view.removeFromSuperview()
        }
        commands[id] = nil; stopped.remove(id)
        Notifier.shared.newTurn(id)
        queues[id] = nil
        attachments[id] = nil; drafts[id] = nil; modes[id] = nil
        runtime[id] = nil
        Notifier.shared.clear(tabID: id)
        browsers.removeValue(forKey: id)?.close()
        if openAgent?.tabID == id { openAgent = nil }
        if openCodexAgent?.tabID == id { openCodexAgent = nil }
        groups[loc.group].tabs.remove(at: loc.tab)
        if selectedTabID == id {
            let siblings = groups[loc.group].tabs.filter { !$0.archived }
            selectedTabID = siblings.isEmpty ? allTabs.first(where: { !$0.tab.archived })?.tab.id : siblings[min(loc.tab, siblings.count - 1)].id
        }
    }

    func restart(_ id: UUID) {
        antigravityIDTasks.removeValue(forKey: id)?.cancel()
        closeCodex(id)
        guard let loc = location(of: id) else { return }
        if let view = terminals.removeValue(forKey: id) {
            killTree(view)
            view.removeFromSuperview()
        }
        makeTerminal(tab: groups[loc.group].tabs[loc.tab], group: groups[loc.group])
        objectWillChange.send()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if let loc = location(of: id) {
            groups[loc.group].tabs[loc.tab].name = trimmed
            groups[loc.group].tabs[loc.tab].autoName = false
        } else if let gi = groups.firstIndex(where: { $0.id == id }) {
            groups[gi].name = trimmed
        }
    }

    func updateTab(_ id: UUID, _ mutate: (inout TabItem) -> Void) {
        guard let loc = location(of: id) else { return }
        mutate(&groups[loc.group].tabs[loc.tab])
    }

    func updateGroup(_ id: UUID, _ mutate: (inout TabGroup) -> Void) {
        guard let gi = groups.firstIndex(where: { $0.id == id }) else { return }
        mutate(&groups[gi])
    }

    func moveTabs(in groupID: UUID, from source: IndexSet, to destination: Int) {
        updateGroup(groupID) { $0.tabs.move(fromOffsets: source, toOffset: destination) }
    }

    func moveTab(_ id: UUID, toGroup groupID: UUID) {
        guard let loc = location(of: id), let gi = groups.firstIndex(where: { $0.id == groupID }), groups[loc.group].id != groupID else { return }
        pauseQueue(id)
        let tab = groups[loc.group].tabs.remove(at: loc.tab)
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
    }

    // MARK: Groups

    func newGroup() {
        let group = TabGroup(name: "Project \(groups.count + 1)", tabs: [TabItem(name: "Session 1")])
        groups.append(group)
        makeTerminal(tab: group.tabs[0], group: group)
        selectedTabID = group.tabs[0].id
        renamingID = group.id
    }

    func deleteGroup(_ id: UUID) {
        guard let gi = groups.firstIndex(where: { $0.id == id }) else { return }
        let running = groups[gi].tabs.filter { !(runtime[$0.id]?.exited ?? true) }.count
        if running > 0 {
            let alert = NSAlert()
            alert.messageText = "Delete “\(groups[gi].name)”?"
            alert.informativeText = "\(running) running session\(running == 1 ? "" : "s") will be closed."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for tab in groups[gi].tabs { closeTab(tab.id) }
        groups.remove(at: gi)
        if focusProject == id { focusProject = nil }
        if groups.isEmpty { newGroup() }
    }

    /// Drops `groupID` at the position of `targetID`.
    func moveGroup(_ groupID: UUID, onto targetID: UUID) {
        guard groupID != targetID,
              let from = groups.firstIndex(where: { $0.id == groupID }),
              let to = groups.firstIndex(where: { $0.id == targetID }) else { return }
        let group = groups.remove(at: from)
        groups.insert(group, at: to)
    }

    /// Applies a drag in the flat sidebar list. Moving a project row reorders projects;
    /// moving a session row places it under whichever project row ends up above it.
    func moveRows(_ rows: [SidebarRow], from source: IndexSet, to destination: Int) {
        guard let first = source.first else { return }
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        switch rows[first] {
        case .group:
            let order = moved.compactMap { row -> UUID? in
                if case .group(let g) = row { return g.id } else { return nil }
            }
            groups.sort { a, b in (order.firstIndex(of: a.id) ?? 0) < (order.firstIndex(of: b.id) ?? 0) }
        case .tab(let tab, let fromGroupID):
            guard let newIndex = moved.firstIndex(where: { $0.id == tab.id }) else { return }
            var targetID = groups.first?.id
            var position = 0
            for row in moved[..<newIndex].reversed() {
                if case .group(let g) = row { targetID = g.id; break }
                position += 1
            }
            guard let targetID, let gi = groups.firstIndex(where: { $0.id == targetID }),
                  let loc = location(of: tab.id) else { return }
            if fromGroupID == targetID {
                groups[gi].tabs.remove(at: loc.tab)
                groups[gi].tabs.insert(tab, at: min(position, groups[gi].tabs.count))
            } else {
                pauseQueue(tab.id)
                groups[loc.group].tabs.remove(at: loc.tab)
                groups[gi].tabs.insert(tab, at: min(position, groups[gi].tabs.count))
                groups[gi].isCollapsed = false
            }
        }
    }

    func moveGroup(_ groupID: UUID, by offset: Int) {
        guard let from = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let to = from + offset
        guard groups.indices.contains(to) else { return }
        groups.swapAt(from, to)
    }

    func expandedBinding(_ groupID: UUID) -> Binding<Bool> {
        Binding(
            get: { !(self.groups.first(where: { $0.id == groupID })?.isCollapsed ?? false) },
            set: { expanded in self.updateGroup(groupID) { $0.isCollapsed = !expanded } }
        )
    }

    // MARK: Navigation

    func selectIndex(_ index: Int) {
        guard let tabs = selectedGroup?.tabs.filter({ !$0.archived }), tabs.indices.contains(index) else { return }
        selectedTabID = tabs[index].id
    }

    func selectRelative(_ offset: Int) {
        let tabs = allTabs.filter { !$0.tab.archived && (focusProject == nil || $0.group.id == focusProject) }.map(\.tab.id)
        guard !tabs.isEmpty else { return }
        let current = selectedTabID.flatMap(tabs.firstIndex(of:)) ?? 0
        selectedTabID = tabs[(current + offset + tabs.count) % tabs.count]
    }

    // MARK: Persistence

    private func save() {
        Persistence.save(Workspace(groups: groups, selectedTabID: selectedTabID))
    }

    func applyAppearance() {
        let theme = Theme.current
        terminals.values.forEach { $0.apply(theme) }
    }

    /// Saves the layout and kills every session's process tree, running or not.
    func prepareForTermination() {
        save()
        codexStarts.values.forEach { $0.cancel() }
        CodexManager.shared.shutdown()
        terminals.values.forEach(killTree)
    }
}
