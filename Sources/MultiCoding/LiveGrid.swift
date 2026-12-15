import SwiftUI

struct ProcessSample {
    struct Row {
        let pid: Int32
        let parent: Int32
        let cpu: Double
        let kb: Int
        let name: String
    }
    var rows: [Int32: [Row]] = [:]

    init(_ output: String) {
        for line in output.split(separator: "\n") {
            let fields = line.split(maxSplits: 4, whereSeparator: \.isWhitespace)
            guard fields.count == 5, let pid = Int32(fields[0]), let parent = Int32(fields[1]),
                  let cpu = Double(fields[2]), let kb = Int(fields[3]) else { continue }
            let name = (String(fields[4]) as NSString).lastPathComponent.lowercased()
            rows[parent, default: []].append(Row(pid: pid, parent: parent, cpu: cpu, kb: kb, name: name))
        }
    }

    static func capture() -> Self {
        let command = Process(), pipe = Pipe()
        command.executableURL = URL(fileURLWithPath: "/bin/ps")
        command.arguments = ["-ax", "-o", "pid=,ppid=,pcpu=,rss=,comm="]
        command.environment = ["LC_ALL": "C"]
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice
        do { try command.run() } catch { return Self("") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        return Self(String(decoding: data, as: UTF8.self))
    }

    func children(_ pid: Int32) -> [Row] {
        guard pid > 0 else { return [] }
        var result = [Row](), queue = [pid], seen = Set<Int32>()
        while let next = queue.popLast(), seen.insert(next).inserted {
            for child in rows[next] ?? [] { queue.append(child.pid); result.append(child) }
        }
        return result
    }

    func hasAgent(_ agent: SessionProvider, below pid: Int32) -> Bool {
        guard [.codex, .claude, .gemini].contains(agent) else { return false }
        return children(pid).contains { $0.name == agent.command || $0.name.hasPrefix(agent.command + "-") }
    }

    func summary(_ pid: Int32) -> String {
        let tree = children(pid)
        guard !tree.isEmpty else { return "" }
        return String(format: "%.1f%% CPU · %d MB", tree.reduce(0.0) { $0 + $1.cpu }, tree.reduce(0) { $0 + $1.kb } / 1024)
    }
}

struct LiveGrid: View {
    @EnvironmentObject var store: Store
    let theme: Theme
    @State private var sample = ProcessSample("")
    @State private var page = 0

    private var sessions: [TabItem] {
        let pids = store.terminalPIDs
        return store.allTabs.map(\.tab).filter { tab in
            (store.focusProject == nil || store.group(containing: tab.id)?.id == store.focusProject) && !tab.archived && pids[tab.id] != nil && store.runtime[tab.id]?.exited == false
        }
    }

    var body: some View {
        let tabs = sessions
        let pages = max(1, (tabs.count + 3) / 4)
        let index = min(page, pages - 1)
        let visible = Array(tabs.dropFirst(index * 4).prefix(4))
        VStack {
            if pages > 1 {
                HStack {
                    Button("Previous") { page = index - 1 }.disabled(index == 0)
                    Text("\(index + 1) / \(pages)")
                    Button("Next") { page = index + 1 }.disabled(index + 1 >= pages)
                }
            }
            if visible.isEmpty {
                ContentUnavailableView("No live sessions", systemImage: "square.grid.2x2")
            } else {
                GeometryReader { geo in
                    let count = visible.count == 1 ? 1 : 2
                    let height = visible.count > 2 ? (geo.size.height - 8) / 2 : geo.size.height
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0)), count: count), spacing: 8) {
                        ForEach(visible) { tab in
                            VStack(spacing: 0) {
                                Button {
                                    store.selectedTabID = tab.id
                                    store.grid = false
                                } label: {
                                    HStack {
                                        Circle().fill(store.runtime[tab.id]?.statusColor ?? Color.secondary).frame(width: 7, height: 7)
                                        Text(tab.name).bold().lineLimit(1)
                                        Spacer()
                                        Text(sample.summary(store.terminalPIDs[tab.id] ?? 0)).font(.caption2)
                                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    }.padding(8).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                if let terminal = store.terminal(for: tab.id) {
                                    TerminalHost(termView: terminal, theme: theme, focus: false)
                                }
                            }.frame(height: max(1, height)).background(.primary.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }
            }
        }.padding(8)
        .task {
            while !Task.isCancelled {
                sample = await Task.detached(priority: .utility) { ProcessSample.capture() }.value
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }
}
