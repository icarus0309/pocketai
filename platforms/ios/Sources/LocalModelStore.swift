import Foundation
import CryptoKit

struct ModelFile: Codable {
    let name: String
    let size: Int64
    let sha256: String
}
struct ModelManifest: Codable {
    let modelId: String
    let name: String
    let revision: String
    let totalBytes: Int64
    let vision: Bool
    let files: [ModelFile]
}

enum PocketError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(value) = self { return value }; return nil }
}

/// Only pinned model data from the bundled registry is imported. No model repo code runs.
final class LocalModelStore {
    let modelsRoot: URL
    let cacheRoot: URL
    let manifests: [ModelManifest]
    private let fm = FileManager.default

    init(documents: URL) throws {
        let manager = FileManager.default
        modelsRoot = documents.appendingPathComponent("models", isDirectory: true)
        cacheRoot = try manager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("PocketAI/MNN", isDirectory: true)
        guard let registry = Bundle.main.url(forResource: "ModelRegistry", withExtension: nil) else {
            throw PocketError.message("Bundled model registry is missing. Run scripts/ios/build.sh.")
        }
        let files = try manager.contentsOfDirectory(at: registry, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        manifests = try files.map { try JSONDecoder().decode(ModelManifest.self, from: Data(contentsOf: $0)) }
        guard !manifests.isEmpty else { throw PocketError.message("The bundled model registry is empty.") }
        for manifest in manifests {
            guard Self.validID(manifest.modelId), manifest.files.count >= 5, manifest.files.count <= 100,
                  Set(manifest.files.map(\.name)).count == manifest.files.count,
                  manifest.files.allSatisfy({ Self.validID($0.name) && $0.size > 0 && $0.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }),
                  manifest.files.reduce(Int64(0), { $0 + $1.size }) == manifest.totalBytes else {
                throw PocketError.message("Invalid pinned model registry.")
            }
        }
        try fm.createDirectory(at: modelsRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
    }

    static func validID(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$", options: .regularExpression) != nil
    }
    func manifest(_ id: String) throws -> ModelManifest {
        guard let value = manifests.first(where: { $0.modelId == id }) else {
            throw PocketError.message("Model is not in this build's pinned MNN registry.")
        }
        return value
    }
    func folder(_ manifest: ModelManifest) -> URL {
        modelsRoot.appendingPathComponent(manifest.modelId, isDirectory: true)
    }
    func isInstalled(_ manifest: ModelManifest) -> Bool {
        let root = folder(manifest)
        guard let data = try? Data(contentsOf: root.appendingPathComponent(".installed.json")),
              let marker = try? JSONDecoder().decode(ModelManifest.self, from: data),
              marker.modelId == manifest.modelId, marker.revision == manifest.revision,
              marker.files.count == manifest.files.count else { return false }
        for entry in manifest.files {
            guard let stored = marker.files.first(where: { $0.name == entry.name }), stored.size == entry.size,
                  stored.sha256 == entry.sha256, regularFile(root.appendingPathComponent(entry.name), size: entry.size) else { return false }
        }
        return true
    }
    func verify(_ manifest: ModelManifest, in root: URL) throws {
        for file in manifest.files {
            let url = root.appendingPathComponent(file.name)
            guard regularFile(url, size: file.size), try sha256(url) == file.sha256 else {
                throw PocketError.message("Model SHA-256/size check failed: \(file.name)")
            }
        }
        try validateLayout(root)
    }
    func cache(_ manifest: ModelManifest, backend: String) throws -> URL {
        let directory = cacheRoot.appendingPathComponent(manifest.modelId, isDirectory: true)
            .appendingPathComponent(backend, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Call while holding the selected folder's security-scoped access.
    func importFolder(_ source: URL, modelID: String) throws {
        let entry = try manifest(modelID)
        // Verify before copying and verify the resulting local bytes again.
        try verify(entry, in: source)
        let staging = modelsRoot.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for file in entry.files {
                try fm.copyItem(at: source.appendingPathComponent(file.name), to: staging.appendingPathComponent(file.name))
            }
            try verify(entry, in: staging)
            let marker = try JSONEncoder().encode(entry)
            try marker.write(to: staging.appendingPathComponent(".installed.json"), options: .atomic)
            let target = folder(entry)
            let backup = modelsRoot.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)
            var oldMoved = false
            if fm.fileExists(atPath: target.path) { try fm.moveItem(at: target, to: backup); oldMoved = true }
            do { try fm.moveItem(at: staging, to: target) }
            catch {
                if oldMoved { try? fm.moveItem(at: backup, to: target) }
                throw error
            }
            if oldMoved { try? fm.removeItem(at: backup) }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    private func regularFile(_ url: URL, size: Int64) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, Int64(values.fileSize ?? -1) == size else { return false }
        return true
    }
    private func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty { digest.update(data: block) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func validateLayout(_ root: URL) throws {
        let raw = try Data(contentsOf: root.appendingPathComponent("config.json"))
        guard let config = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              (config["llm_model"] as? String ?? "llm.mnn") == "llm.mnn",
              (config["llm_weight"] as? String ?? "llm.mnn.weight") == "llm.mnn.weight" else {
            throw PocketError.message("Unsupported MNN model layout.")
        }
        for key in ["base_dir", "external_weight_path"] {
            if let value = config[key] as? String, !["", ".", "./"].contains(value) {
                throw PocketError.message("Model config may not redirect its files outside the imported folder.")
            }
        }
        for key in ["llm_model", "llm_weight", "tokenizer_file", "visual_model", "visual_weight"] {
            if let value = config[key] as? String, !Self.validID(value) {
                throw PocketError.message("Unsafe model config path.")
            }
        }
    }
}
