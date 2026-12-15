import SwiftUI

struct SessionOptions: View {
    @EnvironmentObject var store: Store
    let tab: TabItem
    let provider: SessionProvider
    let export: () -> Void
    let enqueue: () -> Void
    let canQueue: Bool
    @State private var confirm = false
    @State private var effort: ThinkingLevel = .automatic
    @State private var readOnly = false
    @State private var open = false

    private var limited: String { provider == .codex ? "Read only" : "Plan" }
    private var requiresRestart: Bool {
        tab.readOnly != readOnly || (provider == .claude && effort != tab.effort)
    }
    private var busy: Bool {
        let rt = store.runtime[tab.id]
        return rt?.connecting == true || rt?.statusState == .working || rt?.statusState == .blocked ||
            store.queues[tab.id]?.items.isEmpty == false
    }

    var body: some View {
        Button {
            effort = tab.effort
            readOnly = tab.readOnly
            open = true
        } label: {
            Image(systemName: tab.readOnly ? "lock.fill" : "slider.horizontal.3")
        }.help("Reasoning, permissions, queue and export")
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Session controls").font(.headline)
                if provider != .gemini {
                    Picker("Reasoning", selection: $effort) {
                        ForEach(ThinkingLevel.allCases) { option in
                            Text(option.rawValue.capitalized).tag(option)
                        }
                    }
                    Text(provider == .codex ? "Applies to new chat turns. Automatic uses the thread setting." : "Available levels depend on the Claude model.").font(.caption)
                }
                Picker("Permissions", selection: $readOnly) {
                    Text("Project default").tag(false)
                    Text(limited).tag(true)
                }
                if !readOnly && store.group(containing: tab.id)?.skipAgentPermissionPrompts == true {
                    Text("This project skips permission prompts. Codex also runs without sandbox restrictions.").foregroundStyle(.orange).font(.caption)
                }
                if busy { Text("Finish the current work and clear the queue before changing settings.").font(.caption) }
                Button(requiresRestart ? "Apply and restart…" : "Apply") {
                    if requiresRestart { confirm = true } else { apply() }
                }.buttonStyle(.borderedProminent).disabled(busy)
                Divider()
                Button("Add draft to queue") { open = false; enqueue() }.disabled(!canQueue)
                Button("Export conversation as Markdown…") {
                    open = false
                    DispatchQueue.main.async { export() }
                }
            }.padding(16).frame(width: 320)
            .confirmationDialog("Restart this session with the selected permissions? Unsaved terminal input will be lost.", isPresented: $confirm, titleVisibility: .visible) {
                Button("Restart") { apply() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func apply() {
        guard !busy, store.tab(tab.id) != nil, store.selectedTabID == tab.id else { return }
        let restart = requiresRestart
        store.updateTab(tab.id) {
            $0.effort = effort
            $0.readOnly = readOnly
        }
        open = false
        if restart { store.restart(tab.id) }
    }
}

struct PendingBar: View {
    @EnvironmentObject var store: Store
    let tab: UUID
    let restore: (PendingMessage) -> Void
    let emptyDraft: Bool
    @State private var showing = false
    var body: some View {
        if let queue = store.queues[tab], !queue.items.isEmpty {
            let automatic = queue.items.first?.scope.provider == .codex && !queue.paused && queue.items.first?.scope == store.scope(tab)
            HStack {
                Button { showing.toggle() } label: {
                    Label("\(queue.items.count) queued", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Text(queue.sending != nil ? "Sending…" : automatic ? "After successful completion" : "Review before sending")
                    .lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                if automatic {
                    Button("Pause") { store.pauseQueue(tab) }
                } else if let first = queue.items.first {
                    Button("Edit next") { restore(first) }.disabled(!emptyDraft || queue.sending != nil || first.scope != store.scope(tab))
                }
            }.font(.callout).frame(maxWidth: 780).padding(.horizontal)
                .popover(isPresented: $showing) {
                    VStack(alignment: .leading) {
                        Text("Session queue").font(.headline)
                        Text("Pending messages are kept until this session closes or you quit.").font(.caption)
                        ScrollView {
                            ForEach(queue.items) { item in
                                HStack {
                                    Text(item.preview).lineLimit(2)
                                    Spacer()
                                    Button("Edit") { showing = false; restore(item) }
                                        .disabled(!emptyDraft || item.scope != store.scope(tab))
                                    Button { store.queues[tab]?.remove(item.id) } label: { Image(systemName: "xmark") }
                                }.disabled(item.id == queue.sending)
                                Divider()
                            }
                        }
                    }.padding().frame(width: 360, height: 225)
                }
        }
    }
}

struct ContextMeter: View {
    let usage: String
    let fraction: Double?
    var body: some View {
        if let used = fraction {
            ZStack {
                Circle().stroke(.secondary.opacity(0.25), lineWidth: 3)
                Circle().trim(from: 0, to: used).stroke(used >= 0.85 ? Color.orange : Color.accentColor,
                    style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
            }.frame(width: 16, height: 16).padding(2)
                .help(usage + " · ~\(Int((1 - used) * 100))% remaining")
        } else if !usage.isEmpty {
            Image(systemName: "chart.pie").foregroundStyle(.secondary).help(usage)
        }
    }
}

struct WorkIndicator: View {
    let since: Date?
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").symbolEffect(.pulse).foregroundStyle(Color.accentColor)
            Text("Working")
            if let since { Text(since, style: .timer).monospacedDigit().fixedSize() }
        }.foregroundStyle(.secondary).font(.callout)
    }
}

