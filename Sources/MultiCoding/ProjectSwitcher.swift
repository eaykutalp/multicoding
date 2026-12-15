import SwiftUI

struct ProjectPicker: View {
    @EnvironmentObject private var store: Store
    @AppStorage("jumpKey") private var jump = "k"

    var body: some View {
        let project = store.groups.first { $0.id == store.focusProject }
        let waiting = store.allTabs.map(\.tab).filter { store.runtime[$0.id]?.statusState == .blocked }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let project, store.renamingID == project.id {
                    RenameField(initial: project.name) { store.rename(project.id, to: $0) }
                } else {
                    Button { store.projectPickerOpen = true } label: {
                        HStack(spacing: 9) {
                            Image(systemName: project?.icon ?? "folder.fill")
                                .foregroundStyle(project?.tint.color ?? Color.accentColor)
                            Text(project?.name ?? "All Projects")
                                .font(.system(size: 16, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                        }.frame(height: 30).contentShape(Rectangle())
                    }.help("Switch project (⇧⌘P)")
                    .accessibilityLabel("Switch project, " + (project?.name ?? "All Projects"))
                    .contextMenu { if let project { GroupMenu(group: project) } }
                }
                Spacer(minLength: 0)
                if let project {
                    Button { store.editingGroupID = project.id } label: {
                        Image(systemName: "gearshape").frame(width: 24, height: 28)
                    }.help("Project settings")
                }
            }.font(.system(size: 17)).padding(.top, 14)
            HStack {
                Button { store.showQuickSwitcher = true } label: {
                    HStack {
                        Label("Find chat", systemImage: "magnifyingglass")
                        Spacer()
                        Text("⌘" + jump.uppercased()).font(.caption).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    }.contentShape(Rectangle())
                }.foregroundStyle(.secondary)
                if !waiting.isEmpty {
                    Menu {
                        ForEach(waiting) { tab in
                            Button((store.group(containing: tab.id)?.name ?? "") + " / " + tab.name) {
                                store.reveal(tab.id)
                            }
                        }
                    } label: { Label("\(waiting.count)", systemImage: "bell.fill").foregroundStyle(.orange) }
                        .menuStyle(.borderlessButton).fixedSize()
                }
            }.padding(.vertical, 14)
            Divider()
            if let project {
                HStack(spacing: 0) {
                    ForEach([SessionProvider.claude, .gemini, .codex, .shell]) { agent in
                        Button { store.newTab(in: project.id, command: agent.command) } label: {
                            ProviderIcon(provider: agent).frame(width: 22, height: 22)
                                .frame(maxWidth: .infinity).frame(height: 43).contentShape(Rectangle())
                        }.help("New \(agent.label) session in \(project.name)")
                    }
                }.padding(.vertical, 4)
                Divider()
            }
        }.buttonStyle(.plain).padding(.horizontal, 16)
    }
}

struct ProjectActivity {
    var running = 0
    var approvals = 0
    var questions = 0

    init(_ project: TabGroup, runtime: [UUID: TabRuntime], shellJobs: Set<UUID>) {
        for tab in project.tabs where !tab.archived {
            guard let rt = runtime[tab.id], !rt.exited, !rt.connecting else { continue }
            if rt.statusState == .blocked {
                if rt.statusKind == "permission" || rt.statusKind == "approval" { approvals += 1 }
                else { questions += 1 }
            } else if rt.statusState == .working || shellJobs.contains(tab.id) {
                running += 1
            }
        }
    }
}

enum ProjectSearch {
    static func matches(_ groups: [TabGroup], query: String) -> [TabGroup] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return groups.filter { group in
            let path = group.directory ?? ""
            let text = group.name + " " + path + " " + (path as NSString).abbreviatingWithTildeInPath
            return terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }.sorted { a, b in
            if a.favorite != b.favorite { return a.favorite }
            let left = a.tabs.compactMap(\.lastOpened).max() ?? .distantPast
            let right = b.tabs.compactMap(\.lastOpened).max() ?? .distantPast
            if left != right { return left > right }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func session(in project: TabGroup, current: UUID?) -> UUID? {
        let visible = project.tabs.filter { !$0.archived }
        if let current, visible.contains(where: { $0.id == current }) { return current }
        return visible.max { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }?.id
    }
}

struct ProjectSwitcher: View {
    @EnvironmentObject private var store: Store
    let theme: Theme
    @State private var query = ""
    @State private var cursor: UUID?
    @State private var shellJobs: Set<UUID> = []
    @FocusState private var focused: Bool
    private var results: [TabGroup] { ProjectSearch.matches(store.groups, query: query) }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.36).contentShape(Rectangle()).onTapGesture { dismiss() }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Switch project").font(.title2.weight(.semibold))
                        Spacer()
                        Button(action: dismiss) { Image(systemName: "xmark").foregroundStyle(.secondary) }
                            .help("Close (Esc)")
                    }
                    searchField
                    projectList
                    Divider()
                    Button { store.openFolderPanel() } label: {
                        HStack {
                            Label("Add Project…", systemImage: "plus").foregroundStyle(Color.accentColor)
                            Spacer()
                            Text("⌘O").foregroundStyle(.secondary).font(.callout)
                        }.padding(.vertical, 4).contentShape(Rectangle())
                    }
                }
                .padding(19).frame(width: min(470, geometry.size.width - 40), height: min(510, geometry.size.height - 36))
                .background(Color(nsColor: theme.chrome), in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.16)))
                .shadow(color: .black.opacity(0.30), radius: 22, y: 12)
                .buttonStyle(.plain)
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onAppear { cursor = store.focusProject; focused = true }
        .onExitCommand { dismiss() }
        .task {
            while !Task.isCancelled {
                let jobs = store.terminalPIDs.filter { id, _ in
                    let provider = store.runtime[id]?.provider
                    return provider == .shell || provider == .custom
                }
                if !jobs.isEmpty {
                    let sample = await Task.detached(priority: .utility) { ProcessSample.capture() }.value
                    guard !Task.isCancelled else { return }
                    shellJobs = Set(jobs.compactMap { sample.children($0.value).isEmpty ? nil : $0.key })
                } else { shellJobs = [] }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search projects…", text: $query).textFieldStyle(.plain).focused($focused)
                .onChange(of: query) { _, _ in cursor = searching ? results.first?.id : store.focusProject }
                .onKeyPress(.downArrow) { step(1); return .handled }
                .onKeyPress(.upArrow) { step(-1); return .handled }
                .onSubmit {
                    if let cursor, results.contains(where: { $0.id == cursor }) { choose(cursor) }
                    else if !searching { choose(nil) }
                    else if let first = results.first { choose(first.id) }
                }
            if !query.isEmpty {
                Button { query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .help("Clear search")
            }
        }.padding(10).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(focused ? Color.accentColor : Color.secondary.opacity(0.4)))
    }

    private var projectList: some View {
        let matches = results
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if !searching {
                        Button { choose(nil) } label: {
                            HStack {
                                Label("All Projects", systemImage: "folder.on.folder")
                                Spacer()
                                if store.focusProject == nil { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }.padding(9).contentShape(Rectangle())
                                .background(cursor == nil ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }.id("all")
                        Divider().padding(.vertical, 4)
                    }
                    if matches.isEmpty { Text("No matching projects").foregroundStyle(.secondary).padding(10) }
                    ForEach([true, false], id: \.self) { favorite in
                        let section = matches.filter { $0.favorite == favorite }
                        if !section.isEmpty {
                            Text(favorite ? "Favorites" : "Other projects").font(.caption.weight(.medium))
                                .foregroundStyle(.secondary).padding(.leading, 7).padding(.vertical, 5)
                            ForEach(section) { group in
                                ProjectChoice(group: group, highlighted: cursor == group.id,
                                    activity: ProjectActivity(group, runtime: store.runtime, shellJobs: shellJobs)) {
                                    choose(group.id)
                                }.id(group.id.uuidString)
                            }
                        }
                    }
                }
            }.onChange(of: cursor) { _, id in proxy.scrollTo(id?.uuidString ?? "all") }
        }
    }

    private func step(_ direction: Int) {
        var choices = results.map { Optional($0.id) }
        if !searching { choices.insert(nil, at: 0) }
        guard !choices.isEmpty else { return }
        let index = choices.firstIndex(of: cursor) ?? (direction > 0 ? -1 : 0)
        cursor = choices[(index + direction + choices.count) % choices.count]
    }

    private func dismiss() { store.projectPickerOpen = false }

    private func choose(_ id: UUID?) {
        if let id {
            guard let project = store.groups.first(where: { $0.id == id }) else { return }
            store.focusProject = id
            store.selectedTabID = ProjectSearch.session(in: project, current: store.selectedTabID)
        } else { store.focusProject = nil }
        store.grid = false
        dismiss()
    }
}

private struct ProjectChoice: View {
    @EnvironmentObject var store: Store
    let group: TabGroup
    let highlighted: Bool
    let activity: ProjectActivity
    let choose: () -> Void
    @State private var hovering = false
    private var selected: Bool { store.focusProject == group.id }

    var body: some View {
        HStack(spacing: 5) {
            Button(action: choose) {
                HStack(spacing: 10) {
                    Image(systemName: group.icon).font(.title3).foregroundStyle(group.tint.color ?? Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.name).fontWeight(.medium).lineLimit(1)
                        if let path = group.directory {
                            Text((path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 3)
                    if activity.running > 0 {
                        HStack(spacing: 4) {
                            Circle().fill(.mint).frame(width: 7, height: 7)
                            Text("\(activity.running) running")
                        }.font(.caption)
                    }
                    if activity.approvals + activity.questions > 0 {
                        let pending = activity.approvals + activity.questions
                        let single = activity.approvals > 0 ? "Needs approval" : "Needs input"
                        Label(pending > 1 ? "\(pending) pending" : single, systemImage: "bell")
                            .font(.caption).foregroundStyle(.orange)
                            .help("\(activity.approvals) awaiting approval · \(activity.questions) awaiting input")
                    }
                    if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                }.contentShape(Rectangle())
            }
            Button { store.updateGroup(group.id) { $0.favorite.toggle() } } label: {
                Image(systemName: group.favorite ? "star.fill" : "star")
                    .foregroundStyle(group.favorite ? Color.yellow : Color.secondary)
                    .opacity(group.favorite || hovering ? 1 : 0.45)
            }.help(group.favorite ? "Remove from favorites" : "Add to favorites")
        }.padding(9).frame(minHeight: 46)
            .background(selected ? Color.accentColor.opacity(0.17) : Color.primary.opacity(highlighted || hovering ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 9))
            .onHover { hovering = $0 }
    }
}
