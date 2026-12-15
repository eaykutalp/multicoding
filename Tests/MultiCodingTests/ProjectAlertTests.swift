import XCTest
@testable import MultiCoding

final class ProjectAlertTests: XCTestCase {
    func testProjectSearchMatchesMultipleWordsAndFavoriteFirst() {
        var a = TabGroup(name: "Astro website", directory: "/repo/team")
        let b = TabGroup(name: "AAA", directory: "/repo/team")
        a.favorite = true
        XCTAssertEqual(ProjectSearch.matches([b, a], query: "team  ASTRO"), [a])
        XCTAssertEqual(ProjectSearch.matches([b, a], query: " "), [a, b])
        XCTAssertTrue(ProjectSearch.matches([a], query: "missing").isEmpty)
    }

    func testProjectSwitchUsesLastVisibleSessionWithoutReplacingCurrent() {
        var a = TabItem(name: "old"), b = TabItem(name: "current"), c = TabItem(name: "archived")
        a.lastOpened = Date(timeIntervalSince1970: 1)
        b.lastOpened = Date(timeIntervalSince1970: 2)
        c.lastOpened = Date(timeIntervalSince1970: 3)
        c.archived = true
        let project = TabGroup(name: "A", tabs: [a, b, c])
        XCTAssertEqual(ProjectSearch.session(in: project, current: a.id), a.id)
        XCTAssertEqual(ProjectSearch.session(in: project, current: c.id), b.id)
        XCTAssertEqual(ProjectSearch.session(in: project, current: UUID()), b.id)
        XCTAssertNil(ProjectSearch.session(in: TabGroup(name: "Empty", tabs: [c]), current: nil))
    }

    func testReadyAndExitedSessionsAreNotRunning() {
        let tabs = (0...6).map { TabItem(name: "Session \($0)") }
        let group = TabGroup(name: "A", tabs: tabs)
        let states = [TabRuntime(provider: .codex, agentConnected: true),
                      TabRuntime(provider: .codex, statusState: .working),
                      TabRuntime(provider: .claude, statusState: .blocked, statusKind: "permission"),
                      TabRuntime(provider: .gemini, statusState: .blocked, statusKind: "question"),
                      TabRuntime(provider: .shell), TabRuntime(provider: .shell, exited: true),
                      TabRuntime(provider: .codex, connecting: true, statusState: .working)]
        let activity = ProjectActivity(group, runtime: Dictionary(uniqueKeysWithValues: zip(tabs.map(\.id), states)),
                                       shellJobs: [tabs[4].id, tabs[5].id])
        XCTAssertEqual(activity.running, 2)
        XCTAssertEqual(activity.approvals, 1)
        XCTAssertEqual(activity.questions, 1)
    }

    func testNotificationClickFindsExactSessionEvenWithDuplicateNames() throws {
        var tab = TabItem(name: "Same", command: "codex")
        tab.codexThreadID = "first"
        let other = TabGroup(name: "Same", tabs: [TabItem(name: "Same", command: "codex")])
        var target = TabGroup(name: "Same", tabs: [tab])
        let route = AlertRoute(tabID: tab.id, conversation: AlertRoute.key(for: tab, in: target))
        let click = try XCTUnwrap(AlertRoute(info: route.info))
        XCTAssertEqual(click.project(in: [other, target]), target.id)
        XCTAssertNil(click.project(in: [other]))
        target.tabs[0].archived = true
        XCTAssertNil(click.project(in: [target]))
        target.tabs[0].archived = false
        target.tabs[0].codexThreadID = "different"
        XCTAssertNil(click.project(in: [target]))
        XCTAssertNil(AlertRoute(info: ["tabID": "invalid"]))
    }

    func testNotificationChannels() {
        XCTAssertEqual(AlertEvent.destination(watching: true, front: true, inApp: true, style: "banner"), .none)
        XCTAssertEqual(AlertEvent.destination(watching: false, front: true, inApp: true, style: "banner"), .inApp)
        XCTAssertEqual(AlertEvent.destination(watching: false, front: true, inApp: false, style: "banner"), .none)
        XCTAssertEqual(AlertEvent.destination(watching: false, front: false, inApp: true, style: "silent"), .system)
        XCTAssertEqual(AlertEvent.destination(watching: false, front: false, inApp: false, style: "sound"), .sound)
        XCTAssertEqual(AlertEvent.destination(watching: false, front: false, inApp: true, style: "off"), .none)
    }

    func testRedactionHidesPromptsAndPaths() {
        let message = AlertMessage(tabID: UUID(), event: .permission, agent: "Codex", project: "Secret",
                                   session: "private prompt", detail: "/private/path")
        XCTAssertEqual(message.body(privateMode: true), "Open MultiCoding to view details.")
        XCTAssertEqual(message.body(privateMode: false), "Secret — private prompt\n/private/path")
        XCTAssertEqual(message.title, "Codex · Approval required")
    }

    func testIndependentPreferencesAndLegacyOptOut() throws {
        let name = "test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(AlertEvent.done.enabled(defaults))
        XCTAssertFalse(AlertEvent.command.enabled(defaults))
        defaults.set(false, forKey: Prefs.notifyDone)
        defaults.set(false, forKey: Prefs.notifyNeedsYou)
        AlertEvent.migrate(defaults)
        XCTAssertFalse(AlertEvent.input.enabled(defaults))
        XCTAssertFalse(AlertEvent.failed.enabled(defaults))
        defaults.set(true, forKey: AlertEvent.failed.key)
        AlertEvent.migrate(defaults)
        XCTAssertTrue(AlertEvent.failed.enabled(defaults))
        XCTAssertFalse(AlertEvent.done.enabled(defaults))
        XCTAssertEqual(AlertEvent.status(.blocked, kind: "approval"), .permission)
        XCTAssertEqual(AlertEvent.status(.blocked, kind: "question"), .input)
        XCTAssertNil(AlertEvent.status(.idle, kind: nil))
    }

    func testRepeatSuppressionIsScopedToSessionAndTurn() {
        var history = AlertHistory()
        let id = UUID()
        XCTAssertTrue(history.accept(tab: id, event: .permission, detail: "A"))
        XCTAssertFalse(history.accept(tab: id, event: .permission, detail: "A"))
        XCTAssertTrue(history.accept(tab: UUID(), event: .permission, detail: "A"))
        XCTAssertFalse(history.accept(tab: id, event: .program, detail: "A"))
        XCTAssertTrue(history.accept(tab: id, event: .input, detail: "B"))
        history.reset(id)
        XCTAssertTrue(history.accept(tab: id, event: .permission, detail: "B"))
    }

    func testQuotaAlertOnlyOncePerWindowUntilRecovery() {
        var tracker = QuotaTracker()
        XCTAssertTrue(tracker.update("a", percent: 100))
        XCTAssertFalse(tracker.update("a", percent: 100))
        XCTAssertTrue(tracker.update("b", percent: 100))
        XCTAssertFalse(tracker.update("a", percent: 0))
        XCTAssertTrue(tracker.update("a", percent: 100))
    }

    func testLongCommandsRequireMarkersAndIgnoreInterrupts() {
        let time = Date()
        var command = LongCommand()
        for value in ["D;130", "D", "D;not-a-code", "D;143"] {
            XCTAssertNil(command.marker("C", now: time))
            XCTAssertNil(command.marker(value, now: time.addingTimeInterval(45)))
        }
        XCTAssertNil(command.marker("C", now: time))
        XCTAssertNil(command.marker("D;0", now: time.addingTimeInterval(29)))
        XCTAssertNil(command.marker("C", now: time))
        XCTAssertEqual(command.marker("D;0", now: time.addingTimeInterval(30)), 0)
        XCTAssertNil(command.marker("D;0", now: time.addingTimeInterval(42)))
    }

    @MainActor
    func testCodexInterruptionDoesNotNotifySuccess() async {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "root")
        var states = [TabRuntime.StatusState]()
        manager.onStatus = { _, status in states.append(status.state) }
        manager.receive(["method": "turn/started", "params": ["threadId": "root", "turn": ["id": "one"]]], owner: tab)
        manager.receive(["method": "turn/completed", "params": ["threadId": "root",
                        "turn": ["id": "one", "status": "interrupted"]]], owner: tab)
        XCTAssertEqual(states, [.working, .idle])
    }
}
