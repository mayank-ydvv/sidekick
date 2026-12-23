import Foundation
import Security

/// API keys and connection tokens.
///
/// They live in a private file (`~/Library/Application Support/Sidekick/secrets.json`, readable only by your user
/// account: folder 0700, file 0600), not in the macOS Keychain. The Keychain ties its "Always Allow" to the exact
/// build of an app without an Apple developer team, so every update asked for your password once per key.
/// Keys saved by older versions are moved out of the Keychain once, on the first launch (`migrateLegacy`).
enum Keychain {
    static let service = "com.mayankyadav.sidekick"

    static func get(_ account: String) -> String? { SecretFile.shared.get(account) }

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool { SecretFile.shared.set(value, for: account) }

    @discardableResult
    static func delete(_ account: String) -> Bool { SecretFile.shared.set(nil, for: account) }

    /// One time: copies every item older versions kept in the Keychain into the file, then removes it from the
    /// Keychain. macOS may ask once per old item for this last read.
    static func migrateLegacy() {
        let file = SecretFile.shared
        guard !file.migrated else { return }
        for account in legacyAccounts() {
            if file.get(account) == nil, let value = legacyGet(account) { file.set(value, for: account) }
            if file.get(account) != nil { legacyDelete(account) }
        }
        file.markMigrated()
    }

    // MARK: Legacy Keychain items (read once for the move)

    /// Account names only (no secret data, so listing them never asks for a password).
    private static func legacyAccounts() -> [String] {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    private static func legacyGet(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func legacyDelete(_ account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}

extension Keychain {
    static let geminiAccount = "gemini-api-key"
}

/// The private secrets file. Loaded once, cached in memory, safe to use from any thread.
final class SecretFile: @unchecked Sendable {
    static let shared = SecretFile(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Sidekick", isDirectory: true))

    private static let migratedKey = "__keychainMigrated"
    private let lock = NSLock()
    private let url: URL
    private var values: [String: String]

    init(directory: URL) {
        url = directory.appendingPathComponent("secrets.json")
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if let d = try? Data(contentsOf: url), let v = try? JSONDecoder().decode([String: String].self, from: d) {
            values = v
        } else {
            values = [:]
            // There but unreadable: keep it, because the next saved key would replace it.
            if let size = try? fm.attributesOfItem(atPath: url.path)[.size] as? Int, size > 0 {
                let aside = directory.appendingPathComponent("secrets-unreadable.json")
                if !fm.fileExists(atPath: aside.path) { try? fm.copyItem(at: url, to: aside) }
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
                Log.app.error("the saved keys couldn't be read")
            }
        }
    }

    func get(_ account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[account]
    }

    @discardableResult
    func set(_ value: String?, for account: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        values[account] = value
        return save()
    }

    var migrated: Bool { self.get(Self.migratedKey) != nil }
    func markMigrated() { set("1", for: Self.migratedKey) }

    /// Written to a temporary file that is made owner-only before it replaces the real one.
    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(values) else { return false }
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".secrets-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            try? fm.removeItem(at: tmp)
            return false
        }
    }
}
