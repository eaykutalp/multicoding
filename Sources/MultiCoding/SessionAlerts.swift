import SwiftUI
import UserNotifications

enum AlertEvent: String, CaseIterable {
    case done, permission, input, failed, quota, program, command

    var title: String {
        switch self {
        case .done: return "Task completed"
        case .permission: return "Approval required"
        case .input: return "Input needed"
        case .failed: return "Task failed"
        case .quota: return "Usage limit reached"
        case .program: return "Terminal notification"
        case .command: return "Long command finished"
        }
    }

    var key: String {
        switch self {
        case .done: return Prefs.notifyDone
        case .permission: return Prefs.notifyNeedsYou
        case .program: return Prefs.notifyPrograms
        default: return "alert." + rawValue
        }
    }

    static func migrate(_ defaults: UserDefaults = .standard) {
        for (event, original) in [(AlertEvent.input, Prefs.notifyNeedsYou), (.failed, Prefs.notifyDone)] {
            if defaults.object(forKey: event.key) == nil {
                defaults.set(defaults.object(forKey: original) as? Bool ?? true, forKey: event.key)
            }
        }
    }

    func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        (defaults.object(forKey: key) as? Bool) ?? (self != .command)
    }

    static func status(_ state: TabRuntime.StatusState?, kind: String?) -> Self? {
        switch state {
        case .done: return .done
        case .error: return .failed
        case .blocked: return kind == "permission" || kind == "approval" ? .permission : .input
        default: return nil
        }
    }

    enum Destination { case system, inApp, sound, none }
    static func destination(watching: Bool, front: Bool, inApp: Bool, style: String) -> Destination {
        guard !watching, style != "off" else { return .none }
        if style == "sound" { return .sound }
        if front { return inApp ? .inApp : .none }
        return .system
    }
}

struct AlertRoute: Equatable {
    let tabID: UUID
    let conversation: String?

    init(tabID: UUID, conversation: String?) {
        self.tabID = tabID
        self.conversation = conversation
    }

    init?(info: [AnyHashable: Any]) {
        guard let raw = info["tabID"] as? String, let id = UUID(uuidString: raw) else { return nil }
        self.init(tabID: id, conversation: info["conversation"] as? String)
    }

    var info: [String: String] {
        var value = ["tabID": tabID.uuidString]
        value["conversation"] = conversation
        return value
    }

    func project(in groups: [TabGroup]) -> UUID? {
        for group in groups {
            guard let tab = group.tabs.first(where: { $0.id == tabID && !$0.archived }) else { continue }
            guard let conversation else { return group.id }
            return conversation == Self.key(for: tab, in: group) ? group.id : nil
        }
        return nil
    }

    static func key(for tab: TabItem, in group: TabGroup) -> String {
        let provider = tab.resolvedProvider(in: group)
        let thread: String?
        switch provider {
        case .codex: thread = tab.codexThreadID
        case .claude: thread = tab.claudeSessionID.uuidString
        case .gemini: thread = tab.antigravityConversationID
        case .shell, .custom: thread = nil
        }
        return provider.rawValue + "/" + (thread ?? "")
    }
}

struct AlertMessage: Identifiable {
    let id = UUID()
    let tabID: UUID?
    let event: AlertEvent
    let agent: String
    let project: String
    let session: String
    let detail: String?
    var conversation: String?
    var title: String { agent + " · " + event.title }
    var context: String { [project, session].filter { !$0.isEmpty }.joined(separator: " — ") }

    func body(privateMode: Bool) -> String {
        // Session names can come from the first prompt or a terminal title.
        if privateMode { return "Open MultiCoding to view details." }
        return String([context, detail ?? ""].filter { !$0.isEmpty }.joined(separator: "\n").prefix(300))
    }
}

struct AlertHistory {
    private var last: [UUID: (AlertEvent, String, Date)] = [:]
    mutating func accept(tab: UUID, event: AlertEvent, detail: String, now: Date = Date()) -> Bool {
        if let (previous, text, date) = last[tab], now.timeIntervalSince(date) < 3 {
            if previous == event && text == detail { return false }
            // Some agents send both an OSC desktop event and a structured status.
            if previous != .program && event == .program { return false }
            if previous == .permission && event == .permission { return false }
        }
        last[tab] = (event, detail, now)
        return true
    }
    mutating func reset(_ id: UUID) { last[id] = nil }
}

struct QuotaTracker {
    private var full: Set<String> = []
    mutating func update(_ key: String, percent: Int) -> Bool {
        if percent < 100 { full.remove(key); return false }
        return full.insert(key).inserted
    }
}

struct LongCommand {
    private var started: Date?

    // OSC 133 C marks execution, D carries the exit status. Plain output is never parsed.
    mutating func marker(_ value: String, now: Date = Date()) -> Int? {
        let parts = value.split(separator: ";", omittingEmptySubsequences: false)
        switch parts.first {
        case "C": started = now
        case "D":
            defer { started = nil }
            guard let started, parts.count >= 2, let status = Int(parts[1]),
                  (0...125).contains(status), now.timeIntervalSince(started) >= 30 else { return nil }
            return status
        case "A": started = nil
        default: break
        }
        return nil
    }
}

struct AlertStack: View {
    @ObservedObject private var notifier = Notifier.shared
    let theme: Theme

    var body: some View {
        VStack(alignment: .trailing, spacing: 7) {
            ForEach(notifier.toasts) { alert in
                HStack(alignment: .top, spacing: 10) {
                    Button { notifier.open(alert) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(alert.title).font(.callout.weight(.semibold)).lineLimit(1)
                            if !alert.context.isEmpty {
                                Text(alert.context).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.help("Open in MultiCoding")
                    Button { notifier.remove(alert) } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                        .help("Dismiss")
                }.buttonStyle(.plain).padding(13).frame(width: 302)
                    .background(Color(nsColor: theme.chrome), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.15)))
                    .shadow(color: .black.opacity(0.22), radius: 9, y: 4)
            }
        }.padding(12)
    }
}

struct AlertSettings: View {
    @AppStorage(Prefs.notifyStyle) private var style = "banner"
    @AppStorage(Prefs.notifySound) private var sound = "Default"
    @AppStorage("alert.inApp") private var inApp = true
    @AppStorage("alert.private") private var privateMode = true
    @State private var permission: UNAuthorizationStatus?
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        Section("Notifications") {
            HStack {
                Text("macOS notifications")
                Spacer()
                if permission == .denied {
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                } else if permission == .notDetermined {
                    Button("Enable") { Task { permission = await Notifier.shared.requestAuthorization() } }
                } else if let permission {
                    Text(permission == .authorized ? "Allowed" : "Limited").foregroundStyle(.secondary)
                }
            }.task { permission = await Notifier.shared.authorizationStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { permission = await Notifier.shared.authorizationStatus() }
            }
            ForEach(AlertEvent.allCases, id: \.self) { event in
                EventToggle(event: event)
            }
            Text("Long commands require shell integration (OSC 133) and a reported exit status after 30 seconds.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Style", selection: $style) {
                Text("Notifications with sound").tag("banner")
                Text("Notifications only").tag("silent")
                Text("Sound only").tag("sound")
                Text("Off").tag("off")
            }
            Toggle("Show in-app alerts while MultiCoding is active", isOn: $inApp)
            Toggle("Hide project, session and message details in macOS alerts", isOn: $privateMode)
            HStack {
                Picker("Sound", selection: $sound) {
                    ForEach(Notifier.sounds, id: \.self) { Text($0).tag($0) }
                }
                Button("Play") { Notifier.shared.playSound() }.controlSize(.small)
            }
            Button("Test Notification") {
                testing = true
                Task {
                    result = await Notifier.shared.sendTest()
                    permission = await Notifier.shared.authorizationStatus()
                    testing = false
                }
            }.disabled(testing)
            if let result { Text(result).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct EventToggle: View {
    let event: AlertEvent
    @AppStorage private var enabled: Bool
    init(event: AlertEvent) {
        self.event = event
        _enabled = AppStorage(wrappedValue: event.enabled(), event.key)
    }

    var body: some View { Toggle(event.title, isOn: $enabled) }
}
