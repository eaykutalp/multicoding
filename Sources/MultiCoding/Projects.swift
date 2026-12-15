import SwiftUI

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

    @ViewBuilder private func section(_ title: String, _ tabs: [TabItem]) -> some View {
        if !tabs.isEmpty { Section(title) {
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
            Group {
                if project.sessionOrder == .manual {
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
            .environment(\.defaultMinListRowHeight, 33)
            .overlay {
                if tabs.isEmpty { Text("No sessions").font(.callout).foregroundStyle(.secondary) }
            }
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
