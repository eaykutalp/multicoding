import SwiftUI

struct ProjectPicker: View {
    @EnvironmentObject var store: Store
    @State private var search = ""
    @State private var showing = false

    private var projects: [TabGroup] {
        store.groups.filter { search.isEmpty || ($0.name + " " + ($0.directory ?? "")).localizedCaseInsensitiveContains(search) }
            .sorted { a, b in
                if a.favorite != b.favorite { return a.favorite }
                return (a.tabs.compactMap(\.lastOpened).max() ?? .distantPast) > (b.tabs.compactMap(\.lastOpened).max() ?? .distantPast)
            }
    }
    private var waiting: [TabItem] {
        store.allTabs.map(\.tab).filter { store.runtime[$0.id]?.statusState == .blocked }
    }

    var body: some View {
        VStack(spacing: 10) {
            Button { showing.toggle() } label: {
                HStack {
                    let selected = store.groups.first(where: { $0.id == store.focusProject })
                    Image(systemName: selected?.icon ?? "folder.fill").foregroundStyle(selected?.tint.color ?? Color.accentColor)
                    Text(store.groups.first(where: { $0.id == store.focusProject })?.name ?? "All Projects")
                        .font(.headline).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .padding(10).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showing, arrowEdge: .bottom) { picker }
            HStack {
                Button { store.showQuickSwitcher = true } label: {
                    Label("Find chat", systemImage: "magnifyingglass").font(.callout)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                if !waiting.isEmpty {
                    Menu {
                        ForEach(waiting) { tab in
                            Button((store.group(containing: tab.id)?.name ?? "") + " / " + tab.name) {
                                store.selectedTabID = tab.id
                                store.grid = false
                            }
                        }
                    } label: { Label("\(waiting.count)", systemImage: "bell.fill").foregroundStyle(.orange) }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                Button { store.grid.toggle() } label: { Image(systemName: store.grid ? "rectangle" : "square.grid.2x2") }
                    .buttonStyle(.plain).help("Toggle live grid")
            }.padding(.horizontal, 4)
        }.padding(10)
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search projects", text: $search)
            Button("All Projects") { store.focusProject = nil; showing = false }
            Divider()
            ScrollView {
                LazyVStack(spacing: 9) {
                    ForEach(projects) { group in
                        let running = group.tabs.filter { store.runtime[$0.id]?.live == true }.count
                        let blocked = group.tabs.filter { store.runtime[$0.id]?.statusState == .blocked }.count
                        HStack {
                            Button { store.updateGroup(group.id) { $0.favorite.toggle() } } label: {
                                Image(systemName: group.favorite ? "star.fill" : "star")
                            }
                            Button {
                                store.focusProject = group.id
                                let recent = group.tabs.filter { !$0.archived }.max { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }
                                store.selectedTabID = recent?.id
                                showing = false
                            } label: {
                                HStack {
                                    Image(systemName: group.icon).foregroundStyle(group.tint.color ?? Color.accentColor)
                                    Text(group.name).lineLimit(1)
                                    Spacer()
                                    if blocked > 0 { Label("\(blocked)", systemImage: "bell.fill").foregroundStyle(.orange) }
                                    Text("\(running) active").font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Add Project…") { showing = false; store.openFolderPanel() }
        }.buttonStyle(.plain).padding(14).frame(width: 300, height: 330)
    }
}

enum ChatPeriod: String, CaseIterable {
    case today = "Today", yesterday = "Yesterday", week = "Last 7 days", older = "Earlier"

    static func period(_ date: Date?, now: Date, calendar: Calendar = .current) -> Self {
        guard let date, let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                                        to: calendar.startOfDay(for: now)).day else { return .older }
        if age <= 0 { return .today }
        if age == 1 { return .yesterday }
        return age < 7 ? .week : .older
    }
}

struct ProjectSessions: View {
    @EnvironmentObject var store: Store
    let project: TabGroup
    @State private var expanded = false

    @AppStorage("sessionSortManual") private var manual = false

    @ViewBuilder private func section(_ title: String, _ tabs: [TabItem]) -> some View {
        if !tabs.isEmpty { Section(title + "  ·  " + String(tabs.count)) {
            ForEach(tabs) { tab in
                TabRow(tab: tab).tag(tab.id)
                    .contextMenu { TabMenu(tab: tab, groupID: project.id) }
            }
        } }
    }

    var body: some View {
        let tabs = project.tabs.sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
        let normal = tabs.filter { !$0.archived && !$0.pinned }
        let now = Date()
        List(selection: $store.selectedTabID) {
            GroupHeader(group: project).selectionDisabled()
            if !project.isCollapsed {
                Picker("Order", selection: $manual) {
                    Text("Recent").tag(false)
                    Text("Manual").tag(true)
                }.labelsHidden().pickerStyle(.segmented).selectionDisabled()
                if manual {
                    let visible = project.tabs.filter { !$0.archived }
                    ForEach(visible) { tab in
                        TabRow(tab: tab).tag(tab.id).contextMenu { TabMenu(tab: tab, groupID: project.id) }
                    }.onMove { offsets, destination in
                        var sorted = visible
                        sorted.move(fromOffsets: offsets, toOffset: destination)
                        store.updateGroup(project.id) { group in
                            let ids = sorted.map(\.id)
                            let current = group.tabs.filter { !$0.archived }
                            guard Set(ids) == Set(current.map(\.id)) else { return }
                            var ordered = ids.compactMap { id in current.first { $0.id == id } }.makeIterator()
                            for i in group.tabs.indices where !group.tabs[i].archived {
                                if let next = ordered.next() { group.tabs[i] = next }
                            }
                        }
                    }
                } else {
                    section("Pinned", tabs.filter { $0.pinned && !$0.archived })
                    section("Active", normal.filter { store.runtime[$0.id]?.live == true })
                    ForEach(ChatPeriod.allCases, id: \.self) { period in
                        section(period.rawValue, normal.filter {
                            store.runtime[$0.id]?.live != true && ChatPeriod.period($0.lastOpened, now: now) == period
                        })
                    }
                }
                if tabs.contains(where: { $0.archived }) {
                    DisclosureGroup("Archived", isExpanded: $expanded) {
                        ForEach(tabs.filter { $0.archived }) { tab in
                            Button { store.setArchive(tab.id, false) } label: {
                                Label(tab.name, systemImage: "arrow.uturn.backward").lineLimit(1)
                            }.buttonStyle(.plain).help("Restore session")
                        }
                    }
                }
            }
        }.listStyle(.sidebar).scrollContentBackground(.hidden)
    }
}

extension Store {
    func setArchive(_ id: UUID, _ archived: Bool) {
        refreshBusy(id)
        if archived && runtime[id]?.live == true {
            Notices.shared.post("Session still running", detail: "Stop the session before archiving it.", isError: true)
            return
        }
        updateTab(id) { $0.archived = archived }
        if !archived { selectedTabID = id }
        else if selectedTabID == id { selectedTabID = group(containing: id)?.tabs.first(where: { !$0.archived })?.id }
    }
}
