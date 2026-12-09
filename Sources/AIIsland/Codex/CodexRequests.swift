import Foundation

extension ChatApproval {
    /// nil = a request this app doesn't know.
    init?(_ id: RPCID, _ method: String, _ p: [String: Any]) {
        let thread = p["threadId"] as? String ?? ""
        let reason = p["reason"] as? String
        switch method {
        case "item/commandExecution/requestApproval":
            let command = ChatEntry.unwrapped(p["command"] as? String ?? "a command")
            self.init(requestID: "\(id)", threadID: thread, kind: .command, title: "Run this command?",
                      detail: [command, reason].compactMap { $0 }.joined(separator: "\n\n"), canRemember: true)
        case "item/fileChange/requestApproval":
            self.init(requestID: "\(id)", threadID: thread, kind: .fileChange, title: "Apply these file changes?",
                      detail: reason ?? "Codex wants to edit files in this project.", canRemember: true)
        case "item/permissions/requestApproval":
            let asked = p["permissions"] as? [String: Any] ?? [:]
            var lines = [reason].compactMap { $0 }
            if (asked["network"] as? [String: Any])?["enabled"] as? Bool == true { lines.append("Network access") }
            let fs = asked["fileSystem"] as? [String: Any]
            if let entries = fs?["entries"] as? [[String: Any]] {
                for e in entries {
                    let path = e["path"] as? [String: Any]
                    let name = path?["path"] as? String ?? path?["pattern"] as? String
                        ?? (path?["value"] as? [String: Any])?["kind"] as? String ?? "?"
                    lines.append("\((e["access"] as? String ?? "access").capitalized): \(name)")
                }
            } else {
                for path in fs?["write"] as? [String] ?? [] { lines.append("Write: \(path)") }
                for path in fs?["read"] as? [String] ?? [] { lines.append("Read: \(path)") }
            }
            self.init(requestID: "\(id)", threadID: thread, kind: .permissions, title: "Give Codex more access?",
                      detail: lines.joined(separator: "\n"), canRemember: true,
                      payload: (try? JSONSerialization.data(withJSONObject: asked)) ?? Data())
        case "mcpServer/elicitation/request":
            let server = p["serverName"] as? String ?? "An MCP server"
            let meta = p["_meta"] as? [String: Any] ?? [:]
            let persist = (meta["persist"] as? [String]) ?? (meta["persist"] as? String).map { [$0] } ?? []
            var lines = [p["message"] as? String].compactMap { $0 }
            if let args = meta["tool_params"], let data = try? JSONSerialization.data(withJSONObject: args, options: [.prettyPrinted, .fragmentsAllowed]),
               let text = String(data: data, encoding: .utf8) { lines.append(text) }
            let schema = p["requestedSchema"] as? [String: Any]
            let fields = Self.fields(schema)
            self.init(requestID: "\(id)", threadID: thread, kind: .mcp, title: "\(server) needs your OK", detail: lines.joined(separator: "\n\n"),
                      fields: fields ?? [], url: (p["url"] as? String).flatMap(URL.init(string:)),
                      canRemember: persist.contains("session"), unsupported: p["mode"] as? String != "url" && fields == nil)
        case "item/tool/requestUserInput":
            let fields = (p["questions"] as? [[String: Any]] ?? []).compactMap { q -> ChatField? in
                guard let qid = q["id"] as? String else { return nil }
                let options = (q["options"] as? [[String: Any]] ?? []).compactMap { o in
                    (o["label"] as? String).map { ChatField.Option(value: $0, label: $0, detail: o["description"] as? String ?? "") }
                }
                return ChatField(id: qid, title: q["question"] as? String ?? "", detail: q["header"] as? String ?? "",
                                  kind: !options.isEmpty ? .choice : q["isSecret"] as? Bool == true ? .secret : .text,
                                  options: options, allowsOther: q["isOther"] as? Bool ?? false)
            }
            self.init(requestID: "\(id)", threadID: thread, kind: .question, title: "Codex has a question", detail: "", fields: fields)
        default:
            return nil
        }
    }

    /// An MCP form's fields; nil if it has a kind this app can't show.
    private static func fields(_ schema: [String: Any]?) -> [ChatField]? {
        guard let schema, let properties = schema["properties"] as? [String: Any] else { return nil }
        let required = Set(schema["required"] as? [String] ?? [])
        var out: [ChatField] = []
        for (key, raw) in properties.sorted(by: { $0.key < $1.key }) {
            guard let f = raw as? [String: Any] else { return nil }
            var field = ChatField(id: key, title: f["title"] as? String ?? key, detail: f["description"] as? String ?? "",
                                   kind: .text, required: required.contains(key))
            if let d = f["default"], !(d is NSNull) { field.initial = "\(d)" }
            if let titled = f["oneOf"] as? [[String: Any]] {
                field.kind = .choice
                field.options = titled.compactMap { o in (o["const"] as? String).map { .init(value: $0, label: o["title"] as? String ?? $0) } }
            } else if let values = f["enum"] as? [String] {
                let names = f["enumNames"] as? [String] ?? values
                field.kind = .choice
                field.options = zip(values, names.count == values.count ? names : values).map { .init(value: $0, label: $1) }
            } else {
                switch f["type"] as? String {
                case "string": field.kind = .text
                case "number": field.kind = .number
                case "integer": field.kind = .integer
                case "boolean":
                    field.kind = .toggle
                    field.initial = (f["default"] as? Bool ?? false) ? "true" : "false"
                default: return nil
                }
            }
            out.append(field)
        }
        return out
    }

    /// What to send back to Codex.
    func response(_ answer: ChatAnswer, values: [String: String]) -> [String: Any] {
        let value = { (f: ChatField) in (values[f.id] ?? f.initial).trimmingCharacters(in: .whitespacesAndNewlines) }
        switch kind {
        case .command, .fileChange:
            return ["decision": answer == .allow ? "accept" : answer == .allowForChat ? "acceptForSession" : "decline"]
        case .permissions:
            guard answer != .decline else { return ["permissions": [String: Any](), "scope": "turn"] }
            // Grant exactly what was asked (nulls left out).
            return ["permissions": payload.jsonObject.filter { !($0.value is NSNull) }, "scope": answer == .allowForChat ? "session" : "turn"]
        case .mcp:
            guard answer != .decline else { return ["action": "decline", "content": NSNull()] }
            var content: [String: Any] = [:]
            for f in fields {
                let v = value(f)
                if v.isEmpty { continue }
                switch f.kind {
                case .number: content[f.id] = Double(v) ?? 0
                case .integer: content[f.id] = Int(v) ?? 0
                case .toggle: content[f.id] = v == "true"
                default: content[f.id] = v
                }
            }
            var out: [String: Any] = ["action": "accept", "content": url == nil ? content as Any : NSNull()]
            if answer == .allowForChat { out["_meta"] = ["persist": "session"] }
            return out
        case .question:
            var answers: [String: Any] = [:]
            for f in fields { answers[f.id] = ["answers": answer == .decline || value(f).isEmpty ? [String]() : [value(f)]] }
            return ["answers": answers]
        }
    }
}
