import XCTest
@testable import MultiCoding

final class WorkspaceTests: XCTestCase {
    func testLegacySessionOrderAppliesOnlyToExistingProjectsWithoutAnOrder() throws {
        let data = Data(#"{"groups":[{"name":"Old"},{"name":"Saved","sessionOrder":"recent"}]}"#.utf8)
        let manual = try Persistence.decodeWorkspace(data, legacyManual: true)
        XCTAssertEqual(manual.groups.map(\.sessionOrder), [.manual, .recent])
        let recent = try Persistence.decodeWorkspace(data, legacyManual: false)
        XCTAssertEqual(recent.groups.map(\.sessionOrder), [.recent, .recent])
        XCTAssertEqual(TabGroup(name: "New").sessionOrder, .recent)
    }

    func testProjectOrdersRoundTripWithoutMovingSessions() throws {
        var first = TabGroup(name: "First", tabs: [TabItem(name: "B"), TabItem(name: "A")])
        first.tabs[0].archived = true
        first.sessionOrder = .manual
        let second = TabGroup(name: "Second", tabs: [TabItem(name: "C")])
        let workspace = Workspace(groups: [first, second], selectedTabID: first.tabs[1].id)
        let data = try JSONEncoder().encode(workspace)
        for legacyManual in [true, false] {
            let loaded = try Persistence.decodeWorkspace(data, legacyManual: legacyManual)
            XCTAssertEqual(loaded.groups, workspace.groups)
            XCTAssertEqual(loaded.selectedTabID, workspace.selectedTabID)
        }
    }

    func testDormantAndBusySessions() {
        var state = TabRuntime(provider: .codex)
        XCTAssertFalse(state.live)
        state.connecting = true
        XCTAssertEqual(state.phase, "Connecting")
        XCTAssertTrue(state.live)
        state.connecting = false
        state.statusState = .error
        XCTAssertFalse(state.live)
        state.agentConnected = true
        XCTAssertTrue(state.live)
        state.statusState = .blocked
        state.statusKind = "permission"
        XCTAssertEqual(state.phase, "Waiting for approval")
        state.exited = true
        XCTAssertFalse(state.live)
    }

    func testOldWorkspaceKeepsSavedThread() throws {
        let json = #"{"groups":[{"name":"A","tabs":[{"command":"codex","codexThreadID":"saved"}]}]}"#
        var workspace = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
        let tab = workspace.groups[0].tabs[0]
        XCTAssertFalse(tab.pinned)
        XCTAssertFalse(tab.archived)
        XCTAssertTrue(workspace.groups[0].models.isEmpty)
        workspace.groups[0].models["codex"] = "example"
        workspace.groups[0].tabs[0].archived = true
        let saved = try JSONEncoder().encode(workspace)
        let loaded = try JSONDecoder().decode(Workspace.self, from: saved)
        XCTAssertTrue(loaded.groups[0].tabs[0].archived)
        XCTAssertEqual(loaded.groups[0].tabs[0].codexThreadID, "saved")
        XCTAssertEqual(loaded.groups[0].models["codex"], "example")
    }

    @MainActor
    func testStreamingAndHistoryOverlap() async {
        let feed = Conversation()
        feed.event("item/agentMessage/delta", ["itemId": "1", "delta": "New"])
        feed.prepend([ChatEntry(id: "0", kind: .user, text: "Question"), ChatEntry(id: "1", kind: .assistant, text: "Old")])
        XCTAssertEqual(feed.entries.map(\.text), ["Question", "New"])
        feed.event("item/completed", ["item": ["id": "1", "type": "agentMessage", "text": "Answer"]])
        XCTAssertEqual(feed.entries.map(\.text), ["Question", "Answer"])
        feed.event("thread/tokenUsage/updated", ["tokenUsage": ["last": ["totalTokens": 25], "modelContextWindow": 100] as [String: Any]])
        XCTAssertTrue(feed.usage.contains("25%"))
    }

    @MainActor
    func testCrossSessionEventsDoNotLeak() async {
        let manager = CodexManager(), feed = Conversation(), tab = UUID()
        manager.register(tabID: tab, threadID: "mine")
        manager.observe(feed, tab: tab)
        func delta(_ id: String) {
            manager.receive(["method": "item/agentMessage/delta", "params": ["threadId": id, "itemId": "item", "delta": "reply"]], owner: tab)
        }
        delta("other")
        XCTAssertTrue(feed.entries.isEmpty)
        delta("mine")
        XCTAssertEqual(feed.entries.count, 1)
        manager.detachFeed(feed, tab: tab)
        delta("mine")
        XCTAssertEqual(feed.entries.first?.text, "reply")
    }

    func testAntigravityRequestEnvelope() {
        let envelope = """
        <USER_REQUEST>
        iyii
        </USER_REQUEST>
        <ADDITIONAL_METADATA>clock</ADDITIONAL_METADATA>
        <USER_SETTINGS_CHANGE>model</USER_SETTINGS_CHANGE>
        """
        XCTAssertEqual(ChatEntry.antigravity(["type":"USER_INPUT", "content":envelope]).map(\.text), ["iyii"])
        XCTAssertEqual(ChatEntry.requestBody("<USER_SETTINGS_CHANGE>model</USER_SETTINGS_CHANGE>"), "")
        XCTAssertEqual(ChatEntry.requestBody("<USER_REQUEST>partial"), "")
        XCTAssertEqual(ChatEntry.requestBody("show <div>test</div>"), "show <div>test</div>")
    }

    func testTranscriptRoles() {
        let record = #"{"uuid":"q","type":"user","message":{"content":[{"type":"text","text":"question"},{"type":"tool_result","content":"result"}]}}"#
        let entries = ChatEntry.claude(Data(record.utf8))
        XCTAssertEqual(entries.map(\.kind), [.user, .output])
        XCTAssertEqual(entries.last?.text, "result")
        XCTAssertTrue(ChatEntry.claude(Data("bad".utf8)).isEmpty)
        XCTAssertNil(ChatEntry.codex(["id": "internal", "type": "reasoning"]))
    }

    func testIncrementalAntigravityTranscript() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID()
        let dir = home.appendingPathComponent(".gemini/antigravity-cli/brain/" + id.uuidString.lowercased() + "/.system_generated/logs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("transcript.jsonl")
        let question = #"{"type":"USER_INPUT","content":"Question"}"#
        let answer = #"{"type":"PLANNER_RESPONSE","content":"Reply","thinking":"private","input_tokens":5,"output_tokens":3,"tool_calls":[{"name":"run","args":{"CommandLine":"pwd"}}]}"#
        let reader = LocalChatReader()
        try (question + "\n" + String(answer.prefix(10))).write(to: file, atomically: true, encoding: .utf8)
        let first = await reader.read(id, antigravity: true, home: home.path)
        XCTAssertEqual(first.map(\.text), ["Question"])
        try (question + "\n" + answer + "\n").write(to: file, atomically: true, encoding: .utf8)
        let next = await reader.read(id, antigravity: true, home: home.path)
        XCTAssertEqual(next.map(\.text), ["Question", "Reply", "run pwd"])
        let again = await reader.read(id, antigravity: true, home: home.path)
        XCTAssertEqual(next, again)
    }

    func testActivityStopsAtMessageBoundaries() {
        let kinds: [ChatEntry.Kind] = [.user, .command, .output, .changes, .assistant, .command]
        let blocks = ChatBlock.group(kinds.enumerated().map { ChatEntry(id: String($0.offset), kind: $0.element, text: "x") })
        XCTAssertEqual(blocks.map { $0.items.count }, [1, 3, 1, 1])
    }

    func testResourceIsolation() {
        let sample = ProcessSample("10 1 1.0 1024 zsh\n11 10 5.0 2048 /bin/claude\n12 11 0.5 1024 git\n13 1 80.0 90000 unrelated")
        XCTAssertTrue(sample.hasAgent(.claude, below: 10))
        XCTAssertFalse(sample.hasAgent(.codex, below: 10))
        XCTAssertEqual(sample.children(10).map(\.pid), [11, 12])
        XCTAssertTrue(sample.summary(10).contains("3 MB"))
        XCTAssertTrue(sample.children(0).isEmpty)
    }
}
