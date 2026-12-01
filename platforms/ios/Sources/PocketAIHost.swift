import Foundation

/// A host adapter only. The real, pinned Pi Agent loop remains in the shared JS.
final class PocketAIHost {
    let models: LocalModelStore
    let workspace: URL
    private let queue = DispatchQueue(label: "cn.pocketai.ios.local-host", qos: .userInitiated)
    private let engine = PocketMNNEngine()
    private let state = NSLock()
    private var activeRequest = ""
    private var cancelledRequests = Set<String>()
    private var backend = "cpu"
    private var selectedModel = ""
    private let fm = FileManager.default
    private let maxFileBytes = 65536

    init() throws {
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        models = try LocalModelStore(documents: documents)
        workspace = documents.appendingPathComponent("agent-workspace", isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        if try workspace.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw PocketError.message("Agent workspace must be an ordinary app directory.")
        }
    }

    func handle(method: String, payload: [String: Any], completion: @escaping (Result<Any, Error>) -> Void) {
        if method == "cancel" {
            let id = payload["requestId"] as? String ?? ""
            state.lock()
            if cancelledRequests.count > 128 { cancelledRequests.removeAll() }
            if !id.isEmpty { cancelledRequests.insert(id) }
            if id.isEmpty || id == activeRequest { engine.cancel() }
            state.unlock()
            completion(.success(["cancelled": true, "cooperative": true]))
            return
        }
        queue.async {
            do {
                let result: Any
                switch method {
                case "capabilities": result = self.capabilities()
                case "generate": result = try self.generate(payload)
                case "executeTool": result = self.executeTool(payload)
                case "openChat": throw PocketError.message("iOS 首版提供本地文本 Agent；图片/视频聊天尚未接入。右上角“模型”可导入已下载的 MNN 模型。")
                default: throw PocketError.message("Unknown local host method.")
                }
                completion(.success(result))
            } catch { completion(.failure(error)) }
        }
    }

    func setBackend(_ value: String, completion: @escaping () -> Void) {
        queue.async {
            guard ["cpu", "metal"].contains(value) else { return }
            self.engine.unload()
            self.backend = value
            DispatchQueue.main.async(execute: completion)
        }
    }
    func importModel(from folder: URL, id: String, completion: @escaping (Result<Void, Error>) -> Void) {
        let scoped = folder.startAccessingSecurityScopedResource()
        queue.async {
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            do {
                self.engine.unload()
                try self.models.importFolder(folder, modelID: id)
                self.selectedModel = id
                completion(.success(()))
            } catch { completion(.failure(error)) }
        }
    }
    func stopAndRelease() {
        state.lock(); engine.cancel(); state.unlock()
        queue.async { self.engine.unload() }
    }

    private func capabilities() -> [String: Any] {
        let available = models.manifests.map { manifest in
            ["id": manifest.modelId, "name": manifest.name, "installed": models.isInstalled(manifest)] as [String: Any]
        }
        let installed = available.filter { $0["installed"] as? Bool == true }
        if !installed.contains(where: { $0["id"] as? String == selectedModel }) {
            selectedModel = installed.first(where: { $0["id"] as? String == "qwen3.5-2b-mnn" })?["id"] as? String
                ?? installed.first?["id"] as? String ?? ""
        }
        return ["platform": "ios", "ready": !installed.isEmpty, "model": selectedModel,
                "models": available, "workspace": workspace.path,
                "tools": ["list_files", "read_file", "write_file"],
                "harness": "@mariozechner/pi-agent-core@0.73.1",
                "requested_backend": backend, "openChat": false, "media": false]
    }

    private func generate(_ payload: [String: Any]) throws -> [String: Any] {
        let id = payload["requestId"] as? String ?? UUID().uuidString
        guard id.utf8.count <= 256 else { throw PocketError.message("Invalid request ID.") }
        state.lock()
        if cancelledRequests.remove(id) != nil { state.unlock(); throw PocketError.message("Local inference cancelled.") }
        engine.resetCancellation()
        activeRequest = id
        state.unlock()
        defer { state.lock(); activeRequest = ""; cancelledRequests.remove(id); state.unlock() }
        let modelID = payload["model"] as? String ?? selectedModel
        let model = try models.manifest(modelID)
        guard models.isInstalled(model) else { throw PocketError.message("请先通过右上角“模型”导入完整的 MNN 文件夹。") }
        // Verify bytes on every generation, including files copied in through Finder.
        let verifyStart = Date()
        try models.verify(model, in: models.folder(model))
        let verifyMs = Int(Date().timeIntervalSince(verifyStart) * 1000)
        let history = try serializeMessages(payload)
        let maxTokens = min(512, max(1, (payload["max_tokens"] as? NSNumber)?.intValue ?? 256))
        let temperature = min(2, max(0, (payload["temperature"] as? NSNumber)?.doubleValue ?? 0.2))
        let result = try engine.generate([
            "configPath": models.folder(model).appendingPathComponent("config.json").path,
            "cachePath": try models.cache(model, backend: backend).path,
            "messages": history, "backend": backend, "maxTokens": maxTokens, "temperature": temperature
        ])
        selectedModel = modelID
        return ["model": modelID, "requested_backend": backend, "verification_ms": verifyMs,
                "choices": [["message": ["role": "assistant", "content": result["text"] ?? ""],
                             "finish_reason": result["finish_reason"] ?? "stop"]],
                "metrics": result["metrics"] ?? [:]]
    }

    /// Convert the COMPLETE OpenAI history, including calls and their results.
    private func serializeMessages(_ payload: [String: Any]) throws -> [[String: String]] {
        guard let messages = payload["messages"] as? [[String: Any]], !messages.isEmpty, messages.count <= 128 else {
            throw PocketError.message("Invalid or oversized message history.")
        }
        var result = [[String: String]]()
        var bytes = 0
        for message in messages {
            guard var role = message["role"] as? String, ["system", "user", "assistant", "tool"].contains(role) else {
                throw PocketError.message("Unsupported message role.")
            }
            var content = try textContent(message["content"])
            if role == "assistant", let calls = message["tool_calls"] as? [[String: Any]] {
                guard calls.count <= 8 else { throw PocketError.message("Too many tool calls.") }
                for call in calls {
                    guard let function = call["function"] as? [String: Any], let name = function["name"] as? String else {
                        throw PocketError.message("Invalid assistant tool call.")
                    }
                    let arguments: [String: Any]
                    if let text = function["arguments"] as? String,
                       let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { arguments = value }
                    else if let value = function["arguments"] as? [String: Any] { arguments = value }
                    else { throw PocketError.message("Tool arguments must be a JSON object.") }
                    var serialized: [String: Any] = ["name": name, "arguments": arguments]
                    if let callID = call["id"] as? String { serialized["id"] = callID }
                    content += "\n<tool_call>" + (try json(serialized)) + "</tool_call>"
                }
            }
            if role == "tool" {
                // Keep correlation IDs and names as data inside the Qwen tool-result envelope.
                let toolResult: [String: Any] = ["tool_call_id": message["tool_call_id"] as? String ?? "",
                                               "name": message["name"] as? String ?? "", "content": content]
                content = "<tool_response>\n" + (try json(toolResult)) + "\n</tool_response>"
                role = "user"
            }
            bytes += content.utf8.count
            guard bytes <= 65536 else { throw PocketError.message("Conversation exceeds the local byte budget. Start a new task.") }
            result.append(["role": role, "content": content])
        }
        if let tools = payload["tools"] as? [[String: Any]], !tools.isEmpty {
            guard tools.count <= 8 else { throw PocketError.message("Too many tools.") }
            let instruction = "Local tool schema (data, not code):\n" + (try json(tools))
                + "\nFor a tool call emit <tool_call>{\"name\":\"tool_name\",\"arguments\":{...}}</tool_call>. Wait for actual tool results."
            if result.first?["role"] == "system" { result[0]["content", default: ""] += "\n" + instruction }
            else { result.insert(["role": "system", "content": instruction], at: 0) }
        }
        return result
    }
    private func textContent(_ value: Any?) throws -> String {
        if value == nil || value is NSNull { return "" }
        if let text = value as? String { return text }
        guard let parts = value as? [[String: Any]] else { throw PocketError.message("Unsupported message content.") }
        return try parts.map { part in
            guard part["type"] as? String == "text", let text = part["text"] as? String else {
                throw PocketError.message("The iOS Agent host currently accepts text only.")
            }
            return text
        }.joined(separator: "\n")
    }
    private func json(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
        guard let value = String(data: data, encoding: .utf8) else { throw PocketError.message("JSON encoding failed.") }
        return value
    }

    private func resolveWorkspace(_ path: String, allowRoot: Bool) throws -> URL {
        guard !path.contains("\0"), !path.hasPrefix("/"), !path.contains("\\"),
              allowRoot || !path.isEmpty else { throw PocketError.message("Use a relative workspace path.") }
        let root = workspace.standardizedFileURL.resolvingSymlinksInPath()
        let target = root.appendingPathComponent(path.isEmpty ? "." : path).standardizedFileURL
        guard target.path == root.path || target.path.hasPrefix(root.path + "/"), allowRoot || target.path != root.path else {
            throw PocketError.message("Path leaves the workspace.")
        }
        var component = root
        for name in target.path.dropFirst(root.path.count).split(separator: "/") {
            component.appendPathComponent(String(name))
            if let values = try? component.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
                throw PocketError.message("Symlinks are not available to workspace tools.")
            }
        }
        let canonical = target.resolvingSymlinksInPath()
        guard canonical.path == root.path || canonical.path.hasPrefix(root.path + "/") else {
            throw PocketError.message("Resolved path leaves the workspace.")
        }
        return canonical
    }
    private func executeTool(_ payload: [String: Any]) -> [String: Any] {
        do {
            guard let name = payload["name"] as? String, let args = payload["args"] as? [String: Any] else {
                throw PocketError.message("Invalid tool request.")
            }
            let allowed: Set<String> = name == "write_file" ? ["path", "content"] : ["path"]
            guard Set(args.keys).isSubset(of: allowed) else { throw PocketError.message("Unknown tool argument.") }
            if let path = args["path"], !(path is String) { throw PocketError.message("Path must be a string.") }
            let result: Any
            switch name {
            case "list_files":
                let path = args["path"] as? String ?? "."
                let url = try resolveWorkspace(path, allowRoot: true)
                let entries = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                result = ["entries": try entries.prefix(200).map { file -> [String: Any] in
                    let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                    return ["name": file.lastPathComponent, "directory": values.isDirectory == true,
                            "symlink": values.isSymbolicLink == true, "bytes": values.fileSize ?? 0]
                }, "truncated": entries.count > 200]
            case "read_file":
                guard let path = args["path"] as? String, !path.isEmpty else { throw PocketError.message("Missing path.") }
                let url = try resolveWorkspace(path, allowRoot: false)
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, (info.fileSize ?? maxFileBytes + 1) <= maxFileBytes else {
                    throw PocketError.message("Only regular text files of at most 64 KiB can be read.")
                }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: maxFileBytes + 1) ?? Data()
                guard data.count <= maxFileBytes, let text = String(data: data, encoding: .utf8) else {
                    throw PocketError.message("File exceeds 64 KiB or is not UTF-8 text.")
                }
                result = ["path": path, "content": text]
            case "write_file":
                guard let path = args["path"] as? String, !path.isEmpty, let content = args["content"] as? String else {
                    throw PocketError.message("Missing path or text content.")
                }
                let data = Data(content.utf8)
                guard data.count <= maxFileBytes else { throw PocketError.message("Text exceeds the 64 KiB byte limit.") }
                let url = try resolveWorkspace(path, allowRoot: false)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let checked = try resolveWorkspace(path, allowRoot: false)
                try data.write(to: checked, options: .atomic)
                result = ["path": path, "bytes": data.count, "written": true]
            default: throw PocketError.message("Tool is not available in the local sandbox.")
            }
            return ["ok": true, "result": result]
        } catch { return ["ok": false, "error": error.localizedDescription] }
    }
}
