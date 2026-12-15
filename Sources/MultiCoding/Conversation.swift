import Foundation
import Combine

struct ChatEntry: Identifiable, Equatable {
    enum Kind { case user, assistant, command, changes, output }
    let id: String
    let kind: Kind
    var text: String
    var model: String?
    var tokens: Int?
    var seconds: Double?
    var turnID: String?

    static func codex(_ item: [String: Any]) -> Self? {
        guard let id = item["id"] as? String else { return nil }
        switch item["type"] as? String {
        case "userMessage":
            let parts = item["content"] as? [[String: Any]] ?? []
            return Self(id: id, kind: .user, text: parts.compactMap { ($0["text"] ?? $0["path"]) as? String }.joined(separator: "\n"))
        case "agentMessage": return Self(id: id, kind: .assistant, text: item["text"] as? String ?? "")
        case "commandExecution":
            let command = item["command"] as? String ?? "Command"
            return Self(id: id, kind: .command, text: command + "\n" + String((item["aggregatedOutput"] as? String ?? "").prefix(24000)))
        case "fileChange":
            let files = item["changes"] as? [[String: Any]] ?? []
            let diff = files.map { ($0["path"] as? String ?? "File") + "\n" + ($0["diff"] as? String ?? "") }.joined(separator: "\n")
            return Self(id: id, kind: .changes, text: String(diff.prefix(48000)))
        default: return nil
        }
    }

    static func patch(_ old: String, _ new: String) -> String {
        let removed = old.isEmpty ? [] : old.components(separatedBy: "\n").map { "-" + $0 }
        let added = new.isEmpty ? [] : new.components(separatedBy: "\n").map { "+" + $0 }
        return String((removed + added).joined(separator: "\n").prefix(48000))
    }

    static func requestBody(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("<USER_REQUEST>") {
            guard let end = value.range(of: "</USER_REQUEST>", options: .backwards) else { return "" }
            return String(value[..<end.lowerBound].dropFirst("<USER_REQUEST>".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if ["<ADDITIONAL_METADATA>", "<USER_SETTINGS_CHANGE>", "<USER_REQUEST/>"].contains(where: { value.hasPrefix($0) }) { return "" }
        return value
    }

    static func antigravity(_ row: [String: Any]) -> [Self] {
        let id = UUID().uuidString
        let text = row["content"] as? String ?? ""
        switch row["type"] as? String {
        case "USER_INPUT":
            let body = requestBody(text)
            return body.isEmpty ? [] : [Self(id: id, kind: .user, text: body)]
        case "PLANNER_RESPONSE":
            var entries = text.isEmpty ? [] : [Self(id: id, kind: .assistant, text: text, model: row["model"] as? String, tokens: row["output_tokens"] as? Int)]
            for tool in row["tool_calls"] as? [[String: Any]] ?? [] {
                let args = tool["args"] as? [String: Any] ?? [:]
                let label = tool["name"] as? String ?? "Tool"
                let path = (args["TargetFile"] ?? args["file_path"]) as? String
                let command = (args["CommandLine"] ?? args["command"]) as? String
                entries.append(Self(id: UUID().uuidString, kind: path == nil ? .command : .changes,
                                    text: label + " " + (path ?? command ?? "")))
            }
            return entries
        case "GENERIC":
            let output = row["error"] as? String ?? text
            return output.isEmpty ? [] : [Self(id: id, kind: .output, text: String(output.prefix(24000)))]
        default: return []
        }
    }

    static func claude(_ data: Data) -> [Self] {
        guard let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return claudeRecord(row)
    }

    static func claudeRecord(_ row: [String: Any]) -> [Self] {
        guard row["isMeta"] as? Bool != true, let message = row["message"] as? [String: Any],
              let role = row["type"] as? String, role == "user" || role == "assistant" else { return [] }
        let key = row["uuid"] as? String ?? UUID().uuidString
        let kind: Kind = role == "user" ? .user : .assistant
        if let text = message["content"] as? String { return [Self(id: key, kind: kind, text: text)] }
        let parts = message["content"] as? [[String: Any]] ?? []
        return parts.enumerated().compactMap { offset, part -> Self? in
            let id = key + String(offset)
            switch part["type"] as? String {
            case "text":
                let usage = message["usage"] as? [String: Any]
                return Self(id: id, kind: kind, text: part["text"] as? String ?? "",
                            model: message["model"] as? String, tokens: usage?["output_tokens"] as? Int)
            case "tool_use":
                let input = part["input"] as? [String: Any] ?? [:]
                let name = part["name"] as? String ?? "Tool"
                let path = input["file_path"] as? String
                if let path, let new = (input["new_string"] ?? input["content"]) as? String {
                    let old = input["old_string"] as? String ?? ""
                    return Self(id: id, kind: .changes, text: path + "\n" + Self.patch(old, new))
                }
                return Self(id: id, kind: .command, text: name + " " + (path ?? input["command"] as? String ?? ""))
            case "tool_result":
                return Self(id: id, kind: .output, text: String(Transcript.text(of: part["content"]).prefix(24000)))
            default: return nil
            }
        }
    }
}

actor LocalChatReader {
    private(set) var usage = ""
    private var file: URL?
    private var offset: UInt64 = 0
    private var partial = Data()
    private var rows: [ChatEntry] = []

    func exportRows(_ session: UUID, antigravity: Bool) async throws -> [ChatEntry] {
        _ = read(session, antigravity: antigravity)
        guard let file else { return [] }
        var result: [ChatEntry] = []
        for try await line in file.lines {
            let data = Data(line.utf8)
            if antigravity {
                if let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    result.append(contentsOf: ChatEntry.antigravity(row))
                }
            } else { result.append(contentsOf: ChatEntry.claude(data)) }
        }
        return result
    }

    func read(_ session: UUID, antigravity: Bool = false, home: String = NSHomeDirectory()) -> [ChatEntry] {
        if file == nil && antigravity {
            file = URL(fileURLWithPath: home + "/.gemini/antigravity-cli/brain/")
                .appendingPathComponent(session.uuidString.lowercased())
                .appendingPathComponent(".system_generated/logs/transcript.jsonl")
        } else if file == nil {
            let root = URL(fileURLWithPath: home + "/.claude/projects")
            let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            file = folders.map { $0.appendingPathComponent(session.uuidString.lowercased() + ".jsonl") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return rows }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size != offset else { return rows }
        if size < offset { rows = []; partial = Data(); offset = 0 }
        let skip = size - offset > 4_000_000
        if skip { offset = size - 4_000_000; partial = Data() }
        do {
            try handle.seek(toOffset: offset)
            let chunk = try handle.read(upToCount: 4_000_000) ?? Data()
            offset += UInt64(chunk.count)
            partial.append(chunk)
            let lines = partial.split(separator: 10, omittingEmptySubsequences: false)
            for line in lines.dropLast().dropFirst(skip ? 1 : 0) {
                guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                let message = row["message"] as? [String: Any]
                let counters = antigravity ? row : (message?["usage"] as? [String: Any] ?? [:])
                if let input = counters["input_tokens"] as? Int, let output = counters["output_tokens"] as? Int {
                    usage = "\(input.formatted()) in · \(output.formatted()) out"
                }
                rows.append(contentsOf: antigravity ? ChatEntry.antigravity(row) : ChatEntry.claudeRecord(row))
            }
            partial = Data(lines.last ?? Data())
            if partial.count > 4_000_000 { partial = Data() }
            rows = Array(rows.suffix(300))
        } catch { return rows }
        return rows
    }
}

@MainActor
final class Conversation: ObservableObject {
    @Published var entries: [ChatEntry] = []
    @Published var usage = ""
    @Published var fraction: Double?
    private var started: [String: Date] = [:]
    private var counts: [String: Int] = [:]
    var currentModel: String?
    @Published var issue: String?
    @Published var cursor: String?
    @Published var loading = false
    var loaded = false

    func prepend(_ history: [ChatEntry]) {
        var known = Set(entries.map(\.id))
        entries = history.filter { known.insert($0.id).inserted } + entries
    }

    func event(_ method: String, _ params: [String: Any]) {
        let turn = params["turn"] as? [String: Any]
        let key = params["turnId"] as? String ?? turn?["id"] as? String
        switch method {
        case "turn/started":
            if let key { started[key] = Date() }
        case "turn/completed":
            if let key, let date = started.removeValue(forKey: key),
               let i = entries.lastIndex(where: { $0.turnID == key && $0.kind == .assistant }) {
                entries[i].seconds = Date().timeIntervalSince(date)
            }
            if let key { counts[key] = nil }
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any], var entry = ChatEntry.codex(item) else { return }
            entry.turnID = key
            if entry.kind == .assistant {
                entry.model = item["model"] as? String ?? currentModel
                if let key { entry.tokens = counts[key] }
            }
            if let index = entries.lastIndex(where: { $0.id == entry.id }) { entries[index] = entry }
            else { entries.append(entry) }
        case "item/agentMessage/delta", "item/commandExecution/outputDelta":
            guard let id = params["itemId"] as? String, let delta = params["delta"] as? String else { return }
            if let index = entries.lastIndex(where: { $0.id == id }) {
                if entries[index].kind == .assistant || entries[index].text.count < 24000 { entries[index].text += delta }
            } else if method == "item/agentMessage/delta" {
                entries.append(ChatEntry(id: id, kind: .assistant, text: delta, model: currentModel, turnID: key))
            }
        case "thread/tokenUsage/updated":
            guard let stats = params["tokenUsage"] as? [String: Any], let last = stats["last"] as? [String: Any],
                  let count = last["totalTokens"] as? Int else { return }
            if let key, let output = last["outputTokens"] as? Int {
                if started[key] != nil { counts[key] = output }
                if let i = entries.lastIndex(where: { $0.turnID == key && $0.kind == .assistant }) { entries[i].tokens = output }
            }
            fraction = nil
            usage = count.formatted() + " tokens"
            if let limit = stats["modelContextWindow"] as? Int, limit > 0 { fraction = min(1, max(0, Double(count) / Double(limit))); usage += " · \(Int(Double(count) / Double(limit) * 100))% context" }
        default: break
        }
    }
}
