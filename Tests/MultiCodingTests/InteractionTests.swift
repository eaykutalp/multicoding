import XCTest
@testable import MultiCoding

final class InteractionTests: XCTestCase {
    func testQueueRejectsDifferentDestinationsAndDoubleDelivery() throws {
        let tab = UUID(), project = UUID()
        let scope = DeliveryScope(tab: tab, provider: .codex, thread: "abc", project: project, path: "/tmp/project")
        var queue = MessageQueue()
        let first = PendingMessage(scope: scope, text: "first", files: [], model: "", effort: .automatic, readOnly: true)
        let next = PendingMessage(scope: scope, text: "next", files: [], model: "", effort: .high, readOnly: true)
        queue.add(first); queue.add(first); queue.add(next)
        XCTAssertEqual(queue.items.count, 2)
        XCTAssertNil(queue.take(for: DeliveryScope(tab: tab, provider: .codex, thread: "new", project: project, path: scope.path)))
        XCTAssertNil(queue.take(for: DeliveryScope(tab: UUID(), provider: .codex, thread: "abc", project: project, path: scope.path)))
        XCTAssertNil(queue.take(for: DeliveryScope(tab: tab, provider: .codex, thread: "abc", project: UUID(), path: scope.path)))
        XCTAssertEqual(queue.take(for: scope)?.id, first.id)
        queue.remove(first.id)
        XCTAssertNil(queue.take(for: scope))
        queue.finish(next.id, success: true)
        XCTAssertNil(queue.take(for: scope))
        queue.finish(first.id, success: true)
        XCTAssertEqual(queue.take(for: scope)?.id, next.id)
        queue.finish(next.id, success: false)
        XCTAssertTrue(queue.paused)
        XCTAssertNil(queue.take(for: scope))
        XCTAssertEqual(queue.items.first?.id, next.id)
    }

    @MainActor
    func testConfirmedCompletionOnlyOnceAndOnlyForRoot() async {
        let manager = CodexManager()
        let tab = UUID()
        manager.register(tabID: tab, threadID: "thread")
        var finished = [Bool]()
        manager.onFinish = { _, _, ok in finished.append(ok) }
        func event(_ method: String, _ id: String, _ status: String, thread: String = "thread") {
            manager.receive(["method": method, "params": ["threadId": thread, "turn": ["id": id, "status": status]]], owner: tab)
        }
        event("turn/started", "a", "inProgress")
        event("turn/completed", "a", "completed", thread: "other")
        event("turn/completed", "stale", "completed")
        XCTAssertTrue(finished.isEmpty)
        manager.receive(["method": "thread/status/changed", "params": ["threadId": "thread", "status": ["type": "idle"]]], owner: tab)
        event("turn/completed", "a", "completed")
        event("turn/completed", "a", "completed")
        event("turn/started", "b", "inProgress")
        event("turn/completed", "b", "interrupted")
        event("turn/started", "c", "inProgress")
        event("turn/completed", "c", "failed")
        XCTAssertEqual(finished, [true, false, false])
    }

    @MainActor
    func testActiveModelFollowsOnlyTheRootConversation() async {
        let manager = CodexManager(), first = Conversation(), second = Conversation()
        let id = UUID()
        manager.register(tabID: id, threadID: "root")
        manager.observe(first, tab: id)
        func start(_ thread: String, _ model: String) {
            manager.receive(["method": "turn/started", "params": ["threadId": thread, "turn": ["id": "a", "model": model]]], owner: id)
        }
        start("root", "chosen")
        start("other", "unexpected")
        XCTAssertEqual(first.currentModel, "chosen")
        manager.detachFeed(first, tab: id)
        manager.observe(second, tab: id)
        XCTAssertEqual(second.currentModel, "chosen")
        manager.close(id)
        XCTAssertNil(second.currentModel)
    }

    func testOldWorkspaceAndScopedPermissionRoundTrip() throws {
        let old = try JSONDecoder().decode(TabGroup.self, from: Data(#"{"tabs":[{"name":"Saved"}]}"#.utf8))
        XCTAssertEqual(old.tabs[0].effort, .automatic)
        XCTAssertFalse(old.tabs[0].readOnly)
        var copy = old
        copy.icon = "globe"; copy.tint = .green
        copy.tabs[0].readOnly = true
        copy.tabs[0].effort = .high
        let loaded = try JSONDecoder().decode(TabGroup.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(loaded, copy)
        XCTAssertFalse(loaded.skipAgentPermissionPrompts)
    }

    func testProjectSearchIgnoresGeneratedFilesHiddenFilesAndLinks() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent("app")
        for folder in ["src", "node_modules", ".git", ".agents/skills/audit"] {
            try FileManager.default.createDirectory(at: project.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for file in ["src/App.swift", ".git/Secret.swift", "node_modules/Other.swift", ".agents/skills/audit/SKILL.md"] {
            try Data().write(to: project.appendingPathComponent(file))
        }
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("outside.swift"), withDestinationURL: home)
        func search(_ token: String) -> [String] {
            CompletionItem.search(token: token, root: project, provider: .codex, home: home).map(\.title)
        }
        XCTAssertEqual(search("@swift"), ["src/App.swift"])
        XCTAssertTrue(search("@src").contains("src"))
        let alias = home.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: project)
        XCTAssertEqual(CompletionItem.search(token: "@swift", root: alias, provider: .codex, home: home).map(\.title), ["src/App.swift"])
        XCTAssertTrue(CompletionItem.search(token: "@", root: alias, provider: .codex, home: project).isEmpty)
        XCTAssertEqual(search("/audit"), ["/audit"])
        XCTAssertNil(CompletionItem.token("a@example.com"))
        XCTAssertNil(CompletionItem.token("@path "))
        XCTAssertEqual(CompletionItem.token("check @src/App"), "@src/App")
    }

    func testRelativeDatesUseCalendarDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_728_000_001)
        XCTAssertEqual(ChatPeriod.period(now, now: now, calendar: calendar), .today)
        XCTAssertEqual(ChatPeriod.period(now.addingTimeInterval(-5), now: now, calendar: calendar), .yesterday)
        XCTAssertEqual(ChatPeriod.period(now.addingTimeInterval(-6 * 86400), now: now, calendar: calendar), .week)
        XCTAssertEqual(ChatPeriod.period(now.addingTimeInterval(-7 * 86400), now: now, calendar: calendar), .older)
        XCTAssertEqual(ChatPeriod.period(nil, now: now), .older)
    }

    func testMarkdownFencesAndPatch() {
        let ticks = String(repeating: "\u{60}", count: 3)
        let text = ChatExport.markdown(title: "Örnek", agent: "Codex", entries: [
            ChatEntry(id: "a", kind: .user, text: "öğren"),
            ChatEntry(id: "b", kind: .output, text: ticks)
        ])
        XCTAssertTrue(text.contains("öğren"))
        XCTAssertTrue(text.contains(ticks + "\u{60}text"))
        XCTAssertEqual(ChatEntry.patch("old", "new"), "-old\n+new")
    }

    @MainActor
    func testTurnMetricsAreScoped() async {
        let feed = Conversation()
        feed.event("turn/started", ["turn": ["id": "a"]])
        feed.event("item/completed", ["turnId": "a", "item": ["type":"agentMessage","text":"answer","id":"one"]])
        feed.event("thread/tokenUsage/updated", ["turnId":"a","tokenUsage":["last":["outputTokens": 10, "totalTokens":50], "modelContextWindow": 100] as [String:Any]])
        feed.event("turn/completed", ["turn":["id":"a"]])
        XCTAssertEqual(feed.entries.first?.tokens, 10)
        XCTAssertNotNil(feed.entries.first?.seconds)
        XCTAssertEqual(feed.fraction, 0.5)
        feed.event("thread/tokenUsage/updated", ["turnId":"b","tokenUsage":["last":["outputTokens": 20, "totalTokens":90]]])
        XCTAssertEqual(feed.entries.first?.tokens, 10)
        XCTAssertNil(feed.fraction)
    }
}
