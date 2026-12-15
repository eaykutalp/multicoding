import Foundation
import SwiftUI

enum TabColor: String, Codable, CaseIterable, Identifiable {
    case none, red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray

    var id: String { rawValue }

    var color: Color? {
        switch self {
        case .none: return nil
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .cyan: return .cyan
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .brown: return .brown
        case .gray: return .gray
        }
    }

    var label: String { self == .none ? "None" : rawValue.capitalized }
}

struct TabItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    /// nil inherits the group's directory (or the home folder).
    var directory: String?
    /// nil inherits the group's command; "" means a plain shell.
    var command: String?
    /// nil inherits the project, or infers the provider of a legacy command.
    var provider: SessionProvider?
    var color: TabColor = .none
    /// Stable Claude Code session id so the conversation resumes across relaunches.
    var claudeSessionID = UUID()
    /// Assigned by Codex, never guessed from the working directory or latest chat.
    var codexThreadID: String?
    /// Whether this tab has already launched Antigravity. Its `--continue` flag resumes
    /// the most recent conversation for the workspace after the first launch.
    var antigravityStarted = false
    /// The exact Antigravity conversation assigned to this tab, once its statusline reports it.
    var antigravityConversationID: String?
    /// Set when the session runs in its own git worktree; `directory` is the worktree.
    var worktree: Worktree?
    /// The name follows the title Claude Code gives the conversation until the session is renamed.
    var autoName: Bool
    var readOnly = false
    var effort = ThinkingLevel.automatic
    var pinned = false
    var archived = false
    var lastOpened: Date?

    init(name: String, directory: String? = nil, command: String? = nil, worktree: Worktree? = nil) {
        self.name = name
        self.autoName = Self.isDefaultName(name)
        self.directory = directory
        self.command = command
        self.worktree = worktree
    }

    // Every field is optional on decode so saved workspaces survive schema changes.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Session"
        directory = try c.decodeIfPresent(String.self, forKey: .directory)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        // A value from a newer version decodes as unset rather than failing the whole workspace.
        provider = try? c.decodeIfPresent(SessionProvider.self, forKey: .provider)
        color = (try? c.decodeIfPresent(TabColor.self, forKey: .color)) ?? .none
        claudeSessionID = try c.decodeIfPresent(UUID.self, forKey: .claudeSessionID) ?? UUID()
        codexThreadID = try c.decodeIfPresent(String.self, forKey: .codexThreadID)
        antigravityStarted = try c.decodeIfPresent(Bool.self, forKey: .antigravityStarted) ?? false
        antigravityConversationID = try c.decodeIfPresent(String.self, forKey: .antigravityConversationID)
        worktree = try c.decodeIfPresent(Worktree.self, forKey: .worktree)
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        effort = (try? c.decode(ThinkingLevel.self, forKey: .effort)) ?? .automatic
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        lastOpened = try c.decodeIfPresent(Date.self, forKey: .lastOpened)
        autoName = try c.decodeIfPresent(Bool.self, forKey: .autoName) ?? Self.isDefaultName(name)
    }

    /// A name MultiCoding made up, such as "Session 3", as opposed to one the user chose.
    static func isDefaultName(_ name: String) -> Bool {
        guard name.hasPrefix("Session") else { return false }
        let number = name.dropFirst("Session".count)
        return number.isEmpty || (number.first == " " && number.count > 1
            && number.dropFirst().allSatisfy { $0.isASCII && $0.isNumber })
    }

    /// The conversation's topic from a terminal title Claude Code sets, without its status
    /// glyph ("✳ Fix login bug" → "Fix login bug"). nil for titles that aren't a topic.
    static func name(fromTitle title: String) -> String? {
        let topic = String(title.drop { !$0.isLetter && !$0.isNumber })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty, topic.count <= 80, topic.caseInsensitiveCompare("Claude Code") != .orderedSame,
              topic.caseInsensitiveCompare("claude") != .orderedSame else { return nil }
        return topic
    }

    func resolvedProvider(in group: TabGroup) -> SessionProvider {
        provider ?? command.map { SessionProvider.infer(command: $0) } ?? group.provider
    }
}

struct Worktree: Codable, Hashable {
    var branch: String
    /// The branch it was made from; diffs and merges compare against it.
    var base: String
    /// The main checkout that owns the worktree.
    var repo: String
}

enum SessionOrder: String, Codable {
    case recent, manual

    static let legacyKey = CodingUserInfoKey(rawValue: "sessionSortManual")!
}

struct TabGroup: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var directory: String?
    var command: String? = ""
    var provider: SessionProvider = .shell
    var isCollapsed = false
    /// New sessions get their own git worktree.
    var useWorktrees = false
    /// Start supported agents without interactive permission prompts.
    var skipAgentPermissionPrompts = false
    /// Runs in each new worktree before the session's command, e.g. to copy ignored
    /// files like `.env` or install dependencies. Empty runs nothing.
    var icon = "folder.fill"
    var tint = TabColor.none
    var favorite = false
    var sessionOrder: SessionOrder = .recent
    var models: [String: String] = [:]
    var worktreeSetup = ""
    var tabs: [TabItem] = []

    init(name: String, directory: String? = nil, tabs: [TabItem] = []) {
        self.name = name
        self.directory = directory
        self.tabs = tabs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Project"
        directory = try c.decodeIfPresent(String.self, forKey: .directory)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        provider = (try? c.decodeIfPresent(SessionProvider.self, forKey: .provider)) ?? SessionProvider.infer(command: command)
        isCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        useWorktrees = try c.decodeIfPresent(Bool.self, forKey: .useWorktrees) ?? false
        skipAgentPermissionPrompts = try c.decodeIfPresent(Bool.self, forKey: .skipAgentPermissionPrompts) ?? false
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "folder.fill"
        tint = (try? c.decode(TabColor.self, forKey: .tint)) ?? .none
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        sessionOrder = (try? c.decode(SessionOrder.self, forKey: .sessionOrder))
            ?? (decoder.userInfo[SessionOrder.legacyKey] as? SessionOrder) ?? .recent
        models = try c.decodeIfPresent([String: String].self, forKey: .models) ?? [:]
        worktreeSetup = try c.decodeIfPresent(String.self, forKey: .worktreeSetup) ?? ""
        tabs = try c.decodeIfPresent([TabItem].self, forKey: .tabs) ?? []
    }
}

enum SessionNaming {
    static func number(in name: String) -> Int? {
        guard name.hasPrefix("Session "),
              let value = Int(name.dropFirst("Session ".count)), value > 0 else { return nil }
        return value
    }

    static func nextName(in tabs: [TabItem]) -> String {
        let used = Set(tabs.map { $0.name.lowercased() })
        var number = max(tabs.compactMap { self.number(in: $0.name) }.max() ?? 0, tabs.count) + 1
        while used.contains("session \(number)".lowercased()) { number += 1 }
        return "Session \(number)"
    }

    /// Renames only duplicate app-generated names. User-chosen names are kept as-is.
    static func repairDuplicates(in group: inout TabGroup) -> Bool {
        var used = Set(group.tabs.filter { !$0.autoName || !TabItem.isDefaultName($0.name) }
            .map { $0.name.lowercased() })
        var changed = false
        for index in group.tabs.indices where group.tabs[index].autoName && TabItem.isDefaultName(group.tabs[index].name) {
            var name = group.tabs[index].name
            if used.contains(name.lowercased()) {
                name = nextName(in: group.tabs)
                group.tabs[index].name = name
                changed = true
            }
            used.insert(name.lowercased())
        }
        return changed
    }

    static func uniquifyGeneratedName(_ tab: inout TabItem, among existing: [TabItem]) {
        guard tab.autoName, TabItem.isDefaultName(tab.name),
              existing.contains(where: { $0.name.localizedCaseInsensitiveCompare(tab.name) == .orderedSame }) else { return }
        tab.name = nextName(in: existing)
    }
}

struct Workspace: Codable {
    var groups: [TabGroup] = []
    var selectedTabID: UUID?
}

/// Live, non-persisted state of one terminal tab.
struct TabRuntime: Equatable {
    var provider: SessionProvider?
    var agentConnected = false
    var workingSince: Date?
    var connecting = false
    var live: Bool { !exited && (connecting || agentConnected || busy || statusState == .blocked) }
    var phase: String {
        if connecting { return "Connecting" }
        if statusState == .error { return agentConnected ? "Task failed" : "Connection failed" }
        if exited { return "Stopped" }
        if statusState == .blocked { return awaitsPermission ? "Waiting for approval" : "Waiting for input" }
        if statusState == .working { return "Working" }
        return live ? "Ready" : "Stopped"
    }
    var title = ""
    var cwd: String?
    var hasActivity = false
    var needsAttention = false
    var exited = false
    /// A program (e.g. claude) is running in the shell, as opposed to an idle prompt.
    var busy = false
    var statusState: StatusState?
    var statusDetail: String?
    /// Why a blocked program waits: permission, question or auth.
    var statusKind: String?
    /// OSC 7501 records other than the root, e.g. Claude Code's subagents.
    var statusChildren: [StatusChild] = []

    enum StatusState: String { case idle, working, done, blocked, error }

    struct StatusChild: Equatable {
        let id: String
        let state: StatusState?
        let kind: String?
        let message: String?
        let title: String?
    }

    /// Claude Code is waiting on a tool permission, which Allow/Deny can answer. It reports plan
    /// approval and peer messages as "permission" too, but their first option isn't a plain
    /// yes; a tool prompt's message reads "approve <Tool>: …".
    var awaitsPermission: Bool {
        guard statusState == .blocked, statusKind == "permission" else { return false }
        guard provider != .codex, let message = statusDetail else { return true }
        return message.range(of: #"^approve [\w-]+: "#, options: .regularExpression) != nil
    }

    func statusLine(showFolder: Bool = true) -> String? {
        if let s = statusState {
            switch s {
            case .blocked: return (statusDetail ?? statusKind).map { "Needs you · \($0)" } ?? "Needs you"
            case .working: return statusDetail.map { "Working · \($0)" } ?? "Working…"
            case .done: return "Done"
            case .error: return statusDetail.map { "Error · \($0)" } ?? "Error"
            case .idle: break
            }
        }
        if exited { return "Stopped" }
        if !title.isEmpty { return title }
        if showFolder, let cwd { return (cwd as NSString).abbreviatingWithTildeInPath }
        return nil
    }

    var statusColor: Color? {
        switch statusState {
        case .blocked: return .orange
        case .working: return .blue
        case .done: return .green
        case .error: return .red
        default: return nil
        }
    }
}

enum Persistence {
    static let directory: URL = {
        // Development smoke tests can use disposable state without opening or
        // replacing the user's real workspace.
        if let path = ProcessInfo.processInfo.environment["MULTICODING_WORKSPACE_DIRECTORY"], !path.isEmpty {
            let dir = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // A beta build (./build.sh --beta) keeps its own workspace next to the release one.
        let dir = base.appendingPathComponent(Persistence.isBeta ? "MultiCoding Beta" : "MultiCoding", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var workspaceURL: URL { directory.appendingPathComponent("workspace.json") }

    /// Built with `./build.sh --beta`: a separate app, preferences and workspace.
    static let isBeta = Bundle.main.bundleIdentifier?.hasSuffix(".beta") == true

    static var backupURL: URL { directory.appendingPathComponent("workspace.json.bak") }

    // Older builds used a single sidebar preference. Import it only for projects
    // without a saved order, including when restoring the backup.
    static func decodeWorkspace(_ data: Data, legacyManual: Bool) throws -> Workspace {
        let decoder = JSONDecoder()
        if legacyManual { decoder.userInfo[SessionOrder.legacyKey] = SessionOrder.manual }
        return try decoder.decode(Workspace.self, from: data)
    }

    /// Falls back to the previous save if the current file is missing or unreadable.
    static func loadWorkspace() -> Workspace? {
        let legacyManual = UserDefaults.standard.bool(forKey: SessionOrder.legacyKey.rawValue)
        for url in [workspaceURL, backupURL] {
            if let data = try? Data(contentsOf: url),
               let workspace = try? decodeWorkspace(data, legacyManual: legacyManual),
               !workspace.groups.isEmpty {
                return workspace
            }
        }
        return nil
    }

    static func save(_ workspace: Workspace) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(workspace)
            if let current = try? Data(contentsOf: workspaceURL), current != data,
               (try? JSONDecoder().decode(Workspace.self, from: current)) != nil {
                do { try current.write(to: backupURL, options: .atomic) }
                catch { report("Backup failed", error) }
            }
            try data.write(to: workspaceURL, options: .atomic)
        } catch { report("Workspace could not be saved", error) }
    }

    private static func report(_ title: String, _ error: Error) {
        Task { @MainActor in Notices.shared.post(title, detail: error.localizedDescription, isError: true) }
    }
}
