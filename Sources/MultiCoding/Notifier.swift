import AppKit
import UserNotifications

/// macOS notifications for sessions you aren't looking at. Clicking one opens its session.
/// Only works when MultiCoding runs as an app bundle: the notification center traps in a bare
/// binary (`swift run`), so there it does nothing.
@MainActor
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private let center: UNUserNotificationCenter? =
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil

    /// Call before launch finishes, so a click on a notification reaches us.
    func activate() {
        center?.delegate = self
    }

    /// The macOS alert sounds, by name, plus "Default".
    static let sounds = ["Default", "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    /// Plays the sound chosen in Settings. Sound-only notifications are just this.
    func playSound() {
        let name = UserDefaults.standard.string(forKey: Prefs.notifySound) ?? ""
        let sound = NSSound(named: name.isEmpty || name == "Default" ? "Glass" : name) ?? NSSound(named: "Glass")
        sound?.play()
    }

    @Published private(set) var toasts: [AlertMessage] = []
    private var pending: [UUID: UUID] = [:]
    private var history = AlertHistory()
    private var delayed: [UUID: Task<Void, Never>] = [:]
    private var quota = QuotaTracker()
    private let defaults = UserDefaults.standard

    func checkLimits(_ limits: [UsageMonitor.Limit], provider: SessionProvider) {
        let reached = limits.filter { limit in
            quota.update(provider.rawValue + "/" + limit.id, percent: limit.percent)
        }
        guard !reached.isEmpty, AlertEvent.quota.enabled() else { return }
        // Limits are account-wide, never attribute them to an arbitrary conversation.
        present(AlertMessage(tabID: nil, event: .quota, agent: provider.label, project: "",
                             session: reached.map(\.label).joined(separator: ", "), detail: nil))
    }

    func post(_ message: AlertMessage) {
        guard let id = message.tabID else { return }
        if message.event != .program { delayed.removeValue(forKey: id)?.cancel() }
        guard message.event.enabled(),
              history.accept(tab: id, event: message.event, detail: message.detail ?? "") else { return }
        if message.event == .program {
            delayed[id]?.cancel()
            delayed[id] = Task {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                delayed[id] = nil
                present(message)
            }
        } else { present(message) }
    }

    func newTurn(_ id: UUID) { history.reset(id) }

    private func present(_ message: AlertMessage) {
        let style = defaults.string(forKey: Prefs.notifyStyle) ?? "banner"
        let front = NSApp.isActive && AppDelegate.workspaceWindow?.isKeyWindow == true
        let destination = AlertEvent.destination(
            watching: message.tabID.map { Store.shared.isWatching($0) } ?? false,
            front: front, inApp: defaults.object(forKey: "alert.inApp") as? Bool ?? true, style: style)
        switch destination {
        case .none: return
        case .sound: playSound()
        case .inApp:
            if style != "silent" { playSound() }
            toasts.removeAll { $0.tabID == message.tabID && $0.agent == message.agent }
            toasts.insert(message, at: 0)
            toasts = Array(toasts.prefix(3))
            Task {
                try? await Task.sleep(for: .seconds(8))
                remove(message)
            }
        case .system:
            guard let center else { return }
            let key = message.tabID ?? message.id
            pending[key] = message.id
            Task {
                defer { if pending[key] == message.id { pending[key] = nil } }
                guard await isAuthorized(center), pending[key] == message.id else { return }
                let content = UNMutableNotificationContent()
                content.title = message.title
                content.body = message.body(privateMode: defaults.object(forKey: "alert.private") as? Bool ?? true)
                if style != "silent" {
                    let sound = defaults.string(forKey: Prefs.notifySound) ?? "Default"
                    if sound.isEmpty || sound == "Default" { content.sound = .default } else { playSound() }
                }
                if let id = message.tabID {
                    content.threadIdentifier = id.uuidString
                    content.userInfo = AlertRoute(tabID: id, conversation: message.conversation).info
                }
                do {
                    try await center.add(UNNotificationRequest(identifier: key.uuidString, content: content, trigger: nil))
                } catch { NSLog("MultiCoding notification failed: %@", error.localizedDescription) }
            }
        }
    }

    func sendTest() async -> String {
        guard let center, await isAuthorized(center) else { return "Allow notifications for MultiCoding in System Settings." }
        let content = UNMutableNotificationContent()
        content.title = "MultiCoding"
        content.body = "Test notification"
        if defaults.string(forKey: Prefs.notifyStyle) != "silent" { content.sound = .default }
        if let id = Store.shared.selectedTabID { content.userInfo = ["tabID": id.uuidString] }
        do {
            try await center.add(UNNotificationRequest(identifier: "multicoding-test", content: content, trigger: nil))
            return "Sent to macOS. Check Notification Center or Focus if no banner appears."
        } catch { return error.localizedDescription }
    }

    func remove(_ message: AlertMessage) { toasts.removeAll { $0.id == message.id } }

    func open(_ message: AlertMessage) {
        remove(message)
        if let id = message.tabID { Store.shared.reveal(id, conversation: message.conversation) }
        else { AppDelegate.bringForward() }
    }

    func clear(tabID: UUID) {
        delayed.removeValue(forKey: tabID)?.cancel()
        pending[tabID] = nil
        if toasts.contains(where: { $0.tabID == tabID }) { toasts.removeAll { $0.tabID == tabID } }
        center?.removePendingNotificationRequests(withIdentifiers: [tabID.uuidString])
        center?.removeDeliveredNotifications(withIdentifiers: [tabID.uuidString])
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        guard let center else { return .denied }
        return await center.notificationSettings().authorizationStatus
    }

    /// Asks now, for the welcome sheet. Returns the resulting status.
    func requestAuthorization() async -> UNAuthorizationStatus {
        guard let center else { return .denied }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await center.notificationSettings().authorizationStatus
    }

    /// Asks for permission the first time there is something to show, not at launch.
    private func isAuthorized(_ center: UNUserNotificationCenter) async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined: return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default: return false
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// MultiCoding only posts for sessions you aren't watching, so show them even while it's in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let route = AlertRoute(info: response.notification.request.content.userInfo)
        await MainActor.run {
            if let route { Store.shared.reveal(route.tabID, conversation: route.conversation) }
            else { AppDelegate.bringForward() }
        }
    }
}
