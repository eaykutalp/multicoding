import SwiftUI

let defaultTemplates = """
Review the working changes for bugs and missing tests.
Explain this project and its main entry points.
Run the relevant tests and summarize any failures.
"""

enum SessionLayout: String, CaseIterable, Identifiable {
    case chat = "Chat View", terminal = "Terminal View", split = "Split View"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .terminal: return "terminal"
        case .split: return "rectangle.split.2x1"
        }
    }
}

struct SessionSurface: View {
    @EnvironmentObject var store: Store
    let tab: TabItem
    let terminal: TermView
    let theme: Theme
    @AppStorage("defaultLayout") private var preferred = SessionLayout.terminal.rawValue
    @AppStorage("lastLayout") private var previous = SessionLayout.chat.rawValue
    private var provider: SessionProvider { store.provider(of: tab) }
    private var runtime: TabRuntime { store.runtime[tab.id] ?? TabRuntime() }
    private var layout: SessionLayout {
        let fallback = preferred == "Remember Last View" ? previous : preferred
        return SessionLayout(rawValue: store.modes[tab.id] ?? fallback) ?? .terminal
    }
    private var chat: some View {
        ChatPane(tab: tab, terminal: terminal, provider: provider)
            .id(tab.id.uuidString + (tab.codexThreadID ?? tab.antigravityConversationID ?? tab.claudeSessionID.uuidString) + String(terminal.process.shellPid))
    }

    var body: some View {
        if provider == .shell || provider == .custom {
            TerminalHost(termView: terminal, theme: theme)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Picker("View", selection: Binding(get: { layout }, set: { mode in
                        store.modes[tab.id] = mode.rawValue
                        previous = mode.rawValue
                    })) {
                        ForEach(SessionLayout.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                        }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Spacer()
                    if runtime.connecting {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { store.stop(tab.id) }.controlSize(.small)
                    }
                    Text(runtime.phase).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if !runtime.live && runtime.statusState != .error {
                        Button("Start") { store.start(tab.id) }.controlSize(.small)
                    }
                }.padding(.horizontal, 12).padding(.vertical, 7)
                if runtime.statusState == .error && !runtime.connecting {
                    HStack {
                        Text(runtime.statusDetail ?? "Session failed").font(.callout).textSelection(.enabled)
                        Spacer()
                        Button("Edit") { store.editingTabID = tab.id }
                        if !runtime.agentConnected { Button("Retry") { store.start(tab.id) } }
                    }.padding(10).background(.orange.opacity(0.10))
                }
                Divider()
                switch layout {
                case .terminal: TerminalHost(termView: terminal, theme: theme)
                case .chat:
                    ZStack {
                        TerminalHost(termView: terminal, theme: theme, focus: false)
                            .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                        chat
                    }
                case .split:
                    HSplitView {
                        chat.frame(minWidth: 220)
                        TerminalHost(termView: terminal, theme: theme, focus: false).frame(minWidth: 140)
                    }
                }
            }
        }
    }
}

struct WorkspaceSettings: View {
    @EnvironmentObject var store: Store
    @AppStorage("defaultLayout") private var layout = SessionLayout.terminal.rawValue
    @AppStorage("promptTemplates") private var templates = defaultTemplates
    @AppStorage("jumpKey") private var jump = "k"
    @AppStorage("gridKey") private var grid = "g"
    @State private var logs = false

    var body: some View {
        Section("Conversation layout") {
            Picker("Default Session View", selection: $layout) {
                ForEach(SessionLayout.allCases) { mode in Text(mode.rawValue).tag(mode.rawValue) }
                Text("Remember Last View").tag("Remember Last View")
            }.onChange(of: layout) { _, _ in store.modes = [:] }
        }
        Section("Shortcuts") {
            Picker("Jump to Session", selection: $jump) {
                ForEach(["k","j","l"], id: \.self) { Text("⌘" + $0.uppercased()).tag($0) }
            }
            Picker("Live Grid", selection: $grid) {
                ForEach(["g","v","m"], id: \.self) { Text("⇧⌘" + $0.uppercased()).tag($0) }
            }
        }
        Section("Prompt templates · one per line") {
            TextEditor(text: $templates).frame(height: 80)
            Button("Restore templates") { templates = defaultTemplates }
        }
        Button("Connection log…") { logs = true }.sheet(isPresented: $logs) {
            VStack(alignment: .leading) {
                Text("Connection log").font(.headline)
                ScrollView {
                    Text(verbatim: store.diagnostics.isEmpty ? "No events yet" : store.diagnostics.joined(separator: "\n\n"))
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                HStack {
                    Button("Clear") { store.diagnostics = [] }
                    Spacer()
                    Button("Done") { logs = false }.keyboardShortcut(.defaultAction)
                }
            }.padding().frame(width: 560, height: 400)
        }
    }
}
