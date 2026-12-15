import Foundation
import SwiftUI

struct CodexApproval: Hashable, Identifiable {
    let id: CodexRequestID
    let threadID: String
    let turnID: String
    let method: String
    let detail: String

    init?(message: [String: Any]) {
        guard let method = message["method"] as? String,
              ["item/commandExecution/requestApproval", "item/fileChange/requestApproval"].contains(method),
              let id = CodexRequestID(message["id"]),
              let params = message["params"] as? [String: Any],
              let thread = params["threadId"] as? String,
              let turn = params["turnId"] as? String else { return nil }
        self.id = id; threadID = thread; turnID = turn; self.method = method
        detail = params["command"] as? String ?? params["reason"] as? String ?? "Approve file changes in Codex"
    }
}

struct CodexStatus: Equatable {
    let state: TabRuntime.StatusState
    var kind: String? = nil
    var detail: String? = nil

    static func decode(_ raw: [String: Any]) -> CodexStatus? {
        switch raw["type"] as? String {
        case "idle": return CodexStatus(state: .idle)
        case "active":
            let flags = raw["activeFlags"] as? [String] ?? []
            if flags.contains("waitingOnApproval") { return CodexStatus(state: .blocked, kind: "approval", detail: "Answer the approval request in Codex") }
            if flags.contains("waitingOnUserInput") { return CodexStatus(state: .blocked, kind: "question", detail: "Answer the question in Codex") }
            return CodexStatus(state: .working)
        case "systemError": return CodexStatus(state: .error, detail: "Codex reported an error")
        case "notLoaded": return CodexStatus(state: .idle, detail: "Conversation unloaded")
        default: return nil
        }
    }
}

/// The protocol client and TUI share a MultiCoding-owned server per terminal. No global daemon is
/// stopped, and every operation is addressed to an exact thread or request ID.
@MainActor
final class CodexManager: ObservableObject {
    static let shared = CodexManager()
    private var connections: [UUID: CodexConnection] = [:]
    private let catalog = CodexConnection()
    var onFinish: ((UUID, String, Bool) -> Void)?
    private var observedTurns: [String: String] = [:]
    private var submitting: Set<UUID> = []
    var onThreadChange: ((UUID, String) -> Void)?
    var onStatus: ((UUID, CodexStatus) -> Void)?
    @Published private(set) var approvals: [String: [CodexApproval]] = [:]
    @Published private(set) var answering: Set<CodexApproval> = []
    @Published private(set) var limits: [UsageMonitor.Limit] = []
    @Published private(set) var usageError: String?
    /// The account's plan, like "free" or "plus", from the last usage read.
    @Published private(set) var plan: String?
    @Published private(set) var agents: [UUID: [CodexAgent]] = [:]
    private var agentOwners: [String: UUID] = [:]
    private var threads: [UUID: String] = [:]
    private var turns: [String: String] = [:]
    private var status: [String: CodexStatus] = [:]
    private var completedTurns: [String: String] = [:]
    private var quotaBucket: [String: Any] = [:]
    private var refreshingUsage = false
    private var retiring: [UUID: Task<Void, Error>] = [:]
    private var draining: [String: (UUID, Task<Void, Error>)] = [:]

    private var observers: [UUID: Conversation] = [:]
    var onPrompt: ((UUID, String) -> Void)?

    private var activeModels: [UUID: String] = [:]
    func observe(_ feed: Conversation, tab: UUID) {
        observers[tab] = feed
        feed.currentModel = activeModels[tab]
    }

    private func setModel(_ model: String?, tab: UUID) {
        activeModels[tab] = model
        observers[tab]?.currentModel = model
    }
    func detachFeed(_ feed: Conversation, tab: UUID) {
        if observers[tab] === feed { observers[tab] = nil }
    }

    func history(_ feed: Conversation, tab: UUID, expected: String) async {
        guard !feed.loading, let connection = connections[tab], threads[tab] == expected else { return }
        feed.loading = true
        defer { feed.loading = false }
        do {
            var params: [String: Any] = ["threadId": expected, "limit": 50, "sortDirection": "desc"]
            if let cursor = feed.cursor { params["cursor"] = cursor }
            let page = try await connection.request("thread/items/list", params: params)
            guard connections[tab] === connection, threads[tab] == expected, observers[tab] === feed else { return }
            let data = page["data"] as? [[String: Any]] ?? []
            let items = data.compactMap { ($0["item"] as? [String: Any]).flatMap(ChatEntry.codex) }
            feed.prepend(Array(items.reversed()))
            feed.cursor = page["nextCursor"] as? String
            feed.loaded = true
            feed.issue = nil
        } catch { feed.issue = error.localizedDescription }
    }

    func exportRows(tab: UUID, expected: String) async throws -> [ChatEntry] {
        guard let connection = connections[tab], threads[tab] == expected else { throw CodexError.disconnected }
        var rows = [ChatEntry](), cursor: String?
        var seen = Set<String>(), ids = Set<String>()
        repeat {
            var params: [String: Any] = ["threadId": expected, "limit": 50, "sortDirection": "desc"]
            if let cursor { params["cursor"] = cursor }
            let page = try await connection.request("thread/items/list", params: params)
            guard connection === connections[tab], threads[tab] == expected,
                  let data = page["data"] as? [[String: Any]] else { throw CodexError.disconnected }
            for record in data {
                if let item = record["item"] as? [String: Any], let entry = ChatEntry.codex(item),
                   ids.insert(entry.id).inserted { rows.append(entry) }
            }
            cursor = page["nextCursor"] as? String
            if let cursor, !seen.insert(cursor).inserted { throw CodexError.server("Repeated conversation page.") }
        } while cursor != nil
        return Array(rows.reversed())
    }

    func modelNames(tab: UUID) async -> [String] {
        guard let connection = connections[tab], connection.isReady,
              let result = try? await connection.request("model/list", params: [:]),
              let rows = result["data"] as? [[String: Any]] else { return [] }
        return rows.compactMap { ($0["model"] ?? $0["id"]) as? String }
    }

    func send(_ text: String, files: [URL], tab: UUID, expected: String, model: String = "", effort: ThinkingLevel = .automatic) async throws {
        guard let connection = connections[tab], threads[tab] == expected, connection.isReady,
              turns[expected] == nil, approval(for: tab) == nil, submitting.insert(tab).inserted else { throw CodexError.server("Wait for Codex to be ready.") }
        defer { submitting.remove(tab) }
        var input = [[String: String]]()
        var prompt = text
        for file in files {
            if ["png", "jpg", "jpeg", "webp", "gif"].contains(file.pathExtension.lowercased()) {
                input.append(["type": "localImage", "path": file.path])
            } else { prompt += "\n" + file.path }
        }
        if !prompt.isEmpty { input.insert(["type": "text", "text": prompt], at: 0) }
        var params: [String: Any] = ["threadId": expected, "input": input]
        if !model.isEmpty { params["model"] = model }
        if effort != .automatic { params["effort"] = effort.rawValue }
        let previousModel = activeModels[tab]
        if !model.isEmpty { setModel(model, tab: tab) }
        let reply: [String: Any]
        do {
            reply = try await connection.request("turn/start", params: params)
        } catch {
            if connections[tab] === connection, threads[tab] == expected, connection.isReady {
                setModel(previousModel, tab: tab)
            }
            throw error
        }
        guard connections[tab] === connection, threads[tab] == expected,
              let turn = reply["turn"] as? [String: Any], let id = turn["id"] as? String else {
            throw CodexError.server("Delivery unconfirmed. Check chat history before sending again.")
        }
        if completedTurns[expected] != id, turns[expected] == nil {
            observedTurns[expected] = id
            turns[expected] = id
            publish(expected, CodexStatus(state: .working))
        }
    }

    init() {}

    func register(tabID: UUID, threadID: String) { threads[tabID] = threadID }

    func connection(for tabID: UUID) -> CodexConnection {
        if let connection = connections[tabID] { return connection }
        let connection = CodexConnection()
        connections[tabID] = connection
        connection.onMessage = { [weak self] in self?.receive($0, owner: tabID) }
        connection.onDisconnect = { [weak self] in
            guard let self else { return }
            self.clearActivity(tabID)
            self.onStatus?(tabID, CodexStatus(state: .error, detail: CodexError.disconnected.localizedDescription))
        }
        return connection
    }

    static func threadOptions(skipPermissionPrompts: Bool, model: String?, readOnly: Bool) -> [String: Any] {
        var permissions: [String: Any] = [
            "approvalPolicy": skipPermissionPrompts ? "never" : "on-request",
            "sandbox": skipPermissionPrompts ? "danger-full-access" : "workspace-write",
        ]
        if readOnly {
            permissions["approvalPolicy"] = "never"
            permissions["sandbox"] = "read-only"
        }
        if let model, !model.isEmpty { permissions["model"] = model }
        return permissions
    }

    func prepare(tabID: UUID, threadID: String?, cwd: String, name: String,
                 skipPermissionPrompts: Bool, model: String? = nil, readOnly: Bool = false) async throws -> (threadID: String, command: String) {
        let connection = connection(for: tabID)
        if let previous = retiring[tabID] {
            try await previous.value
            try Task.checkCancellation()
        }
        if let threadID, let (_, pending) = draining[threadID] { try await pending.value }
        try Task.checkCancellation()
        try await connection.connect()
        try Task.checkCancellation()
        let permissions = Self.threadOptions(skipPermissionPrompts: skipPermissionPrompts, model: model, readOnly: readOnly)
        let response: [String: Any]
        if let threadID {
            response = try await connection.request("thread/resume", params: ["threadId": threadID, "excludeTurns": true].merging(permissions) { _, new in new })
        } else {
            response = try await connection.request("thread/start", params: ["cwd": cwd].merging(permissions) { _, new in new })
        }
        guard let thread = response["thread"] as? [String: Any], let id = thread["id"] as? String,
              let endpoint = connection.endpoint else { throw CodexError.server("Codex didn't return a conversation ID") }
        guard threadID == nil || threadID == id else { throw CodexError.server("Codex returned a different conversation. The saved ID was kept.") }
        // Naming materializes a new conversation before a second client (the TUI)
        // resumes it, including conversations with no user turn yet.
        if threadID == nil {
            _ = try await connection.request("thread/name/set", params: ["threadId": id, "name": name])
        }
        try Task.checkCancellation()
        register(tabID: tabID, threadID: id)
        setModel(response["model"] as? String ?? model, tab: tabID)
        // Seed the active turn from the resumed thread as well as live notifications;
        // without this, Stop has no turn ID when the turn began before MultiCoding attached.
        if let history = thread["turns"] as? [[String: Any]],
           let active = history.last(where: { $0["status"] as? String == "inProgress" }),
           let turnID = active["id"] as? String {
            turns[id] = turnID
        }
        if let raw = thread["status"] as? [String: Any], let decoded = CodexStatus.decode(raw) {
            publish(id, decoded)
        }
        Task { await refreshUsage() }
        // The remote app-server owns the thread's workspace CWD (supplied to
        // thread/start above). Launch the local TUI client from HOME so its config
        // refresh does not probe macOS-protected project folders such as Desktop.
        // Keep this in a subshell so the terminal itself remains in the project.
        // Codex rejects CLI permission overrides on `resume --remote`. The app-server
        // applies the project policy when creating the thread; remote resume keeps the
        // thread's existing policy and must not repeat the override on the CLI.
        let command = "(cd \(Git.quote(NSHomeDirectory())) && codex resume --remote \(Git.quote(endpoint)) --remote-auth-token-env MULTICODING_CODEX_TOKEN --no-alt-screen \(Git.quote(id)))"
        return (id, command)
    }

    func thread(for tabID: UUID) -> String? { threads[tabID] }
    func isConnected(_ tabID: UUID) -> Bool { connections[tabID]?.isReady == true }

    func approval(for tabID: UUID) -> CodexApproval? {
        if let root = threads[tabID], let approval = approvals[root]?.first { return approval }
        return (agents[tabID] ?? []).compactMap { approvals[$0.id]?.first }.first
    }

    /// All pending approvals belonging to this session, in stable root-then-agent order.
    func pendingApprovals(for tabID: UUID) -> [CodexApproval] {
        let ids = (threads[tabID].map { [$0] } ?? []) + (agents[tabID] ?? []).map(\.id)
        return ids.flatMap { approvals[$0] ?? [] }
    }

    /// Answers `approval`, the one the user was shown, and nothing else: once it's answered the
    /// next one moves up, and a second click (a double-click) must not accept that unseen.
    func answer(_ approval: CodexApproval, tabID: UUID, allow: Bool) async throws {
        guard pendingApprovals(for: tabID).contains(approval), !answering.contains(approval) else { return }
        answering.insert(approval)
        defer { answering.remove(approval) }
        try await connection(for: tabID).respond(to: approval.id, result: ["decision": allow ? "accept" : "decline"])
        // Either client can resolve a request. Do not keep a clickable stale button
        // while waiting for the server's resolved notification.
        removeApproval(approval.id, owner: tabID)
        publish(approval.threadID, CodexStatus(state: turns[approval.threadID] == nil ? .idle : .working))
    }

    func interrupt(_ tabID: UUID) async throws {
        guard let root = threads[tabID], let ownedConnection = connections[tabID], ownedConnection.isReady else {
            throw CodexError.disconnected
        }
        let threadIDs = (agents[tabID] ?? []).map(\.id) + [root]
        for thread in threadIDs {
            let connection = ownedConnection
            // An idle CLI has no active turn to interrupt. Read live server state
            // instead of treating a missing ID (or stored history) as proof of activity.
            let snapshot = try await connection.request("thread/read", params: ["threadId": thread])
            guard let record = snapshot["thread"] as? [String: Any],
                  let rawStatus = record["status"] as? [String: Any],
                  let serverStatus = CodexStatus.decode(rawStatus) else {
                throw CodexError.server("Couldn't read the current Codex task state. The session was left open.")
            }
            if serverStatus.state == .idle {
                turns[thread] = nil
                approvals[thread] = nil
                publish(thread, serverStatus)
                continue
            }
            var turn = turns[thread] ?? approvals[thread]?.first?.turnID
            // A remote TUI may have started its turn before our notification arrived.
            // Read the dedicated paginated turn API so Stop can target that exact turn;
            // paginated threads do not reliably include turns in thread/resume.
            if turn == nil {
                let response = try await connection.request("thread/turns/list", params: [
                    "threadId": thread, "limit": 10, "sortDirection": "desc", "itemsView": "notLoaded"
                ])
                if let history = response["data"] as? [[String: Any]],
                let active = history.first(where: { $0["status"] as? String == "inProgress" }),
                let id = active["id"] as? String {
                    turns[thread] = id
                    turn = id
                }
            }
            guard let turnToInterrupt = turn else {
                throw CodexError.server("Codex reports an active task but its turn ID is unavailable. The session was left open.")
            }
            do {
                _ = try await connection.request("turn/interrupt", params: ["threadId": thread, "turnId": turnToInterrupt])
            } catch let error as CodexError {
                if case .server(let msg) = error, msg.contains("no active turn") {
                    // Turn already completed or was already cancelled
                } else {
                    throw error
                }
            }
            // The interrupt reply and live status notifications can arrive in either
            // order. Confirm server state even if the completion notification was missed.
            var idle = false
            for _ in 0..<25 {
                let result = try await connection.request("thread/read", params: ["threadId": thread])
                if let record = result["thread"] as? [String: Any],
                   let rawStatus = record["status"] as? [String: Any],
                   CodexStatus.decode(rawStatus)?.state == .idle {
                    idle = true
                    break
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            guard idle else {
                throw CodexError.server("Codex has not confirmed that the task is idle. The session was left open.")
            }
            turns[thread] = nil
        }
        publish(root, CodexStatus(state: .idle))
    }

    /// Stop a turn before removing its subscriber or deleting its worktree.
    func detach(_ tabID: UUID) async throws {
        guard let thread = threads[tabID] else { return }
        try await interrupt(tabID)
        if let connection = connections.removeValue(forKey: tabID) {
            connection.close()
            try await connection.waitForShutdown()
        }
        threads[tabID] = nil
        approvals[thread] = nil; status[thread] = nil; turns[thread] = nil
    }

    func shutdown() {
        connections.values.forEach { $0.close() }
        connections = [:]
        catalog.close()
    }

    func closeAndWait(_ tabID: UUID) async throws {
        close(tabID)
        if let shutdown = retiring[tabID] { try await shutdown.value }
    }

    func close(_ tabID: UUID) {
        if let connection = connections.removeValue(forKey: tabID) {
            connection.close()
            let earlier = retiring[tabID]
            let pending = Task {
                if let earlier { try await earlier.value }
                try await connection.waitForShutdown()
            }
            retiring[tabID] = pending
            let marker = UUID()
            if let thread = threads[tabID] {
                draining[thread] = (marker, pending)
                Task {
                    _ = await pending.result
                    if draining[thread]?.0 == marker { draining[thread] = nil }
                }
            }
            Task {
                _ = await pending.result
                if retiring[tabID] == pending { retiring[tabID] = nil }
            }
        }
        clearActivity(tabID)
        threads[tabID] = nil
    }

    private func clearActivity(_ tabID: UUID) {
        setModel(nil, tab: tabID)
        let ids = Set((threads[tabID].map { [$0] } ?? []) + (agents[tabID] ?? []).map(\.id))
        answering = answering.filter { !ids.contains($0.threadID) }
        for id in ids {
            observedTurns[id] = nil
            approvals[id] = nil; turns[id] = nil; status[id] = nil; completedTurns[id] = nil; agentOwners[id] = nil
        }
        agents[tabID] = nil
    }

    func transcript(threadID: String, tabID: UUID) async throws -> String {
        guard threads[tabID] == threadID || agentOwners[threadID] == tabID,
              let connection = connections[tabID] else { throw CodexError.disconnected }
        let result = try await connection.request("thread/items/list", params: ["threadId": threadID, "limit": 100, "sortDirection": "desc"])
        let entries = result["data"] as? [[String: Any]] ?? []
        let items = entries.compactMap { $0["item"] as? [String: Any] }
        return items.reversed().compactMap { item -> String? in
            switch item["type"] as? String {
            case "agentMessage": return item["text"] as? String
            case "userMessage":
                let content = item["content"] as? [[String: Any]] ?? []
                return content.compactMap { $0["text"] as? String }.joined(separator: "\n")
            case "commandExecution":
                return "```sh\n" + (item["command"] as? String ?? "Command") + "\n```\n" + String((item["aggregatedOutput"] as? String ?? "").prefix(6000))
            case "fileChange": return "File changes · " + (item["status"] as? String ?? "")
            default: return nil
            }
        }.joined(separator: "\n\n")
    }

    func recent(limit: Int = 300) async throws -> [CodexConversation] {
        try await catalog.connect()
        var result: [CodexConversation] = []
        var cursor: String?
        repeat {
            var params: [String: Any] = ["limit": min(100, limit - result.count), "sortKey": "updated_at"]
            if let cursor { params["cursor"] = cursor }
            let page = try await catalog.request("thread/list", params: params)
            let rows = page["data"] as? [[String: Any]] ?? []
            result.append(contentsOf: rows.compactMap(CodexConversation.init))
            let next = page["nextCursor"] as? String
            if next == cursor || rows.isEmpty { break }
            cursor = next
        } while cursor != nil && result.count < limit
        return Array(result.prefix(limit))
    }

    func refreshUsage() async {
        guard !refreshingUsage else { return }
        refreshingUsage = true
        defer { refreshingUsage = false }
        let connection: CodexConnection
        if let ready = connections.values.first(where: \.isReady) {
            connection = ready
        } else {
            // No Codex session yet: ask the catalog server, the one the recent list uses.
            do { try await catalog.connect() } catch {
                quotaBucket = [:]; limits = []; usageError = error.localizedDescription
                return
            }
            connection = catalog
        }
        do {
            // A stale login makes the usage request fail with a 401; say so instead.
            let account = try await connection.request("account/read", params: ["refreshToken": true])
            guard account["account"] is [String: Any] else {
                quotaBucket = [:]; limits = []; usageError = "Codex isn't signed in: run codex login"
                return
            }
            let result = try await connection.request("account/rateLimits/read", params: ["excludeResetCreditDetails": true])
            applyLimits(result, replace: true)
        } catch {
            quotaBucket = [:]; limits = []; usageError = "Codex usage unavailable"
        }
    }

    private func applyLimits(_ result: [String: Any], replace: Bool = false) {
        if replace { quotaBucket = [:] }
        if let bucket = result["rateLimits"] as? [String: Any] {
            if let planType = bucket["planType"] as? String, planType != "unknown" { plan = planType }
            for key in ["primary", "secondary"] {
                if let update = bucket[key] as? [String: Any] {
                    let previous = quotaBucket[key] as? [String: Any] ?? [:]
                    // Sparse: a null field is unknown in this update and doesn't clear what we had.
                    quotaBucket[key] = previous.merging(update.filter { !($0.value is NSNull) }) { _, new in new }
                }
            }
        }
        limits = ["primary", "secondary"].compactMap { key in
            guard let raw = quotaBucket[key] as? [String: Any], let used = raw["usedPercent"] as? Int else { return nil }
            let minutes = raw["windowDurationMins"] as? Int ?? 0
            let label = minutes >= 1440 ? "\(minutes / 1440)d" : minutes >= 60 ? "\(minutes / 60)h" : "\(minutes)m"
            return UsageMonitor.Limit(id: "codex-" + key, label: label, percent: used,
                                      resetsAt: (raw["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
        }
        usageError = limits.isEmpty ? "Codex usage unavailable for this account" : nil
    }

    private func publish(_ thread: String, _ value: CodexStatus) {
        status[thread] = value
        let tab = threads.first(where: { $0.value == thread })?.key ?? agentOwners[thread]
        guard let tab, let root = threads[tab] else { return }
        var effective = status[root] ?? CodexStatus(state: .idle)
        if let approval = approval(for: tab) {
            effective = CodexStatus(state: .blocked, kind: "permission", detail: approval.detail)
        }
        onStatus?(tab, effective)
    }

    private func removeApproval(_ id: CodexRequestID, owner: UUID) {
        let owned = Set((threads[owner].map { [$0] } ?? []) + (agents[owner] ?? []).map(\.id))
        for thread in Array(approvals.keys) where owned.contains(thread) {
            approvals[thread]?.removeAll { $0.id == id }
            if approvals[thread]?.isEmpty == true { approvals[thread] = nil }
        }
    }

    func receive(_ message: [String: Any], owner: UUID) {
        guard let method = message["method"] as? String,
              let params = message["params"] as? [String: Any] else { return }
        let thread = params["threadId"] as? String
        if let thread, threads[owner] != thread, agentOwners[thread] != owner { return }
        if let thread, threads[owner] == thread {
            if method == "turn/started", let turn = params["turn"] as? [String: Any], let model = turn["model"] as? String {
                setModel(model, tab: owner)
            }
            observers[owner]?.event(method, params)
            if method == "item/completed", let item = params["item"] as? [String: Any],
               let entry = ChatEntry.codex(item), entry.kind == .user { onPrompt?(owner, entry.text) }
        }
        if let approval = CodexApproval(message: message), completedTurns[approval.threadID] != approval.turnID,
           turns[approval.threadID] == approval.turnID || (turns[approval.threadID] == nil && [.working, .blocked].contains(status[approval.threadID]?.state)) {
            turns[approval.threadID] = approval.turnID
            if approvals[approval.threadID]?.contains(where: { $0.id == approval.id }) != true {
                approvals[approval.threadID, default: []].append(approval)
            }
            publish(approval.threadID, CodexStatus(state: .blocked))
            return
        }
        switch method {
        case "thread/started":
            // A TUI /clear creates a new root conversation. A server is private to
            // this terminal, so the new root can never be attributed to another tab.
            guard let raw = params["thread"] as? [String: Any], let id = raw["id"] as? String else { return }
            if let parent = raw["parentThreadId"] as? String, threads[owner] == parent || agentOwners[parent] == owner {
                updateAgent(id, owner: owner, name: raw["agentNickname"] as? String ?? raw["agentRole"] as? String)
                return
            }
            let source = raw["source"] as? [String: Any]
            guard raw["parentThreadId"] as? String == nil, source?["subAgent"] == nil,
                  let current = threads[owner], current != id else { return }
            clearActivity(owner)
            threads[owner] = id
            onThreadChange?(owner, id)
            guard let connection = connections[owner] else { return }
            Task {
                do {
                    guard threads[owner] == id, connections[owner] === connection else { return }
                    if raw["name"] as? String == nil {
                        _ = try await connection.request("thread/name/set", params: ["threadId": id, "name": "Codex conversation"])
                    }
                    _ = try await connection.request("thread/resume", params: ["threadId": id, "excludeTurns": true])
                } catch { publish(id, CodexStatus(state: .error, detail: error.localizedDescription)) }
            }
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any], item["type"] as? String == "collabAgentToolCall" else { return }
            let states = item["agentsStates"] as? [String: [String: Any]] ?? [:]
            for id in item["receiverThreadIds"] as? [String] ?? [] {
                updateAgent(id, owner: owner, name: item["prompt"] as? String,
                            state: states[id]?["status"] as? String)
            }
        case "thread/status/changed":
            guard let thread, let raw = params["status"] as? [String: Any], let value = CodexStatus.decode(raw) else { return }
            if value.state == .idle { turns[thread] = nil }
            if value.state == .idle, status[thread]?.state == .done || status[thread]?.state == .error { return }
            publish(thread, value)
            if agentOwners[thread] == owner {
                updateAgent(thread, owner: owner, state: value.state == .working ? "running" : value.state == .error ? "errored" : nil)
            }
        case "turn/started":
            guard let thread, let turn = params["turn"] as? [String: Any], let id = turn["id"] as? String else { return }
            guard completedTurns[thread] != id else { return }
            observedTurns[thread] = id
            turns[thread] = id
            approvals[thread] = nil
            publish(thread, CodexStatus(state: .working))
        case "turn/completed":
            guard let thread, let turn = params["turn"] as? [String: Any] else { return }
            let completedID = turn["id"] as? String
            if let completedID, completedTurns[thread] == completedID { return }
            if let active = turns[thread], active != completedID { return }
            if let expected = observedTurns[thread], expected != completedID { return }
            let matched = completedID != nil && observedTurns.removeValue(forKey: thread) == completedID
            turns[thread] = nil; approvals[thread] = nil
            completedTurns[thread] = completedID
            let failed = turn["status"] as? String == "failed"
            let error = turn["error"] as? [String: Any]
            let completed = turn["status"] as? String == "completed"
            let state: TabRuntime.StatusState = failed ? .error : (completed ? .done : .idle)
            publish(thread, CodexStatus(state: state, detail: error?["message"] as? String))
            if threads[owner] == thread {
                onFinish?(owner, thread, matched && turn["status"] as? String == "completed")
            }
            if agentOwners[thread] == owner { updateAgent(thread, owner: owner, state: failed ? "errored" : "completed") }
        case "serverRequest/resolved":
            guard let id = CodexRequestID(params["requestId"]) else { return }
            removeApproval(id, owner: owner)
            if let thread { publish(thread, CodexStatus(state: turns[thread] == nil ? .idle : .working)) }
        case "account/rateLimits/updated": applyLimits(params)
        default: break
        }
    }

    /// Resume includes the turn that may have started before we subscribed.
    /// Live events received while the request was pending take precedence.
    func synchronizeAgent(_ thread: [String: Any], owner: UUID) {
        guard let id = thread["id"] as? String, agentOwners[id] == owner else { return }
        let history = thread["turns"] as? [[String: Any]] ?? []
        if let active = history.last(where: { $0["status"] as? String == "inProgress" }),
           let turnID = active["id"] as? String {
            guard completedTurns[id] != turnID, turns[id] == nil else { return }
            turns[id] = turnID
        } else if turns[id] != nil || completedTurns[id] != nil {
            return
        }
        if let raw = thread["status"] as? [String: Any], let value = CodexStatus.decode(raw) {
            publish(id, value)
        }
    }

    private func updateAgent(_ id: String, owner: UUID, name: String? = nil, state: String? = nil) {
        guard id != threads[owner] else { return }
        agentOwners[id] = owner
        var list = agents[owner] ?? []
        if let index = list.firstIndex(where: { $0.id == id }) {
            if let name, !name.isEmpty { list[index].name = String(name.prefix(160)) }
            if let state { list[index].state = state }
        } else {
            list.append(CodexAgent(id: id, name: String((name ?? "Codex agent").prefix(160)), state: state ?? "running"))
            status[id] = CodexStatus(state: .working)
            if let connection = connections[owner] {
                Task {
                    // A child can be announced before its initial history write.
                    for attempt in 0..<5 {
                        guard agentOwners[id] == owner, connections[owner] === connection else { return }
                        do {
                            let response = try await connection.request("thread/resume", params: ["threadId": id, "excludeTurns": true])
                            guard agentOwners[id] == owner, connections[owner] === connection else { return }
                            if let thread = response["thread"] as? [String: Any] {
                                synchronizeAgent(thread, owner: owner)
                            }
                            return
                        } catch {
                            do { try await Task.sleep(for: .milliseconds(100 * (attempt + 1))) } catch { return }
                        }
                    }
                }
            }
        }
        agents[owner] = list
    }
}

struct CodexAgent: Identifiable, Equatable {
    let id: String
    var name: String
    var state: String
    var finished: Bool { ["completed", "errored", "shutdown", "interrupted", "notFound"].contains(state) }
}

struct CodexAgentRef: Equatable {
    let tabID: UUID
    let agent: CodexAgent
}

struct CodexConversation: Identifiable, Hashable {
    let id: String
    let cwd: String
    let name: String
    let date: Date

    init?(_ raw: [String: Any]) {
        guard let id = raw["id"] as? String, let cwd = raw["cwd"] as? String else { return nil }
        self.id = id; self.cwd = cwd
        name = (raw["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (raw["preview"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Codex conversation"
        date = Date(timeIntervalSince1970: (raw["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
    }
}
