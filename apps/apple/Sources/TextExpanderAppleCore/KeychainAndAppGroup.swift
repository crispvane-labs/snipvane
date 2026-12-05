import Foundation
import Security

public protocol KeychainBacking: Sendable {
    func setData(_ data: Data, forKey key: String) throws
    func getData(forKey key: String) throws -> Data?
    func delete(forKey key: String) throws
    func wipeAll() throws
}

public enum AppleStorageError: Error, Sendable, Equatable {
    case keychainStatus(Int32)
    case appGroupUnavailable(String)
}

/// Hardware-backed Apple Keychain store scoped strictly to private `thisDeviceOnly` accessibility.
public final class AppleKeychainBacking: KeychainBacking, Sendable {
    private let service: String

    public init(service: String = "com.crispvane.snipvane.vault") {
        self.service = service
    }

    public func setData(_ data: Data, forKey key: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
        SecItemDelete(query as CFDictionary)

        let attributes: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: data,
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AppleStorageError.keychainStatus(status)
        }
    }

    public func getData(forKey key: String) throws -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw AppleStorageError.keychainStatus(status)
        }
        return item as? Data
    }

    public func delete(forKey key: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AppleStorageError.keychainStatus(status)
        }
    }

    public func wipeAll() throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AppleStorageError.keychainStatus(status)
        }
    }
}

/// Thread-safe in-memory Keychain test double avoiding OS keychain ACL dialogs during `swift test`.
public final class InMemoryKeychainBacking: KeychainBacking, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func setData(_ data: Data, forKey key: String) throws {
        lock.withLock { storage[key] = data }
    }

    public func getData(forKey key: String) throws -> Data? {
        lock.withLock { storage[key] }
    }

    public func delete(forKey key: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: key) }
    }

    public func wipeAll() throws {
        lock.withLock { storage.removeAll() }
    }
}

/// Shared App Group container storage for offline read-only `TXPX` binary keyboard indices.
public struct AppGroupIndexStore: Sendable {
    public static let defaultGroupID = "group.com.crispvane.snipvane"
    public static let indexFileName = "compact_index.txpx"

    public let containerURL: URL

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    public static func forAppGroup(_ identifier: String = defaultGroupID) throws -> AppGroupIndexStore {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            throw AppleStorageError.appGroupUnavailable(identifier)
        }
        return AppGroupIndexStore(containerURL: url)
    }

    public var indexFileURL: URL {
        containerURL.appendingPathComponent(Self.indexFileName, isDirectory: false)
    }

    public func writeEntries(_ entries: [CompactIndexEntry]) throws {
        let data = CompactIndexCodec.encode(entries)
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try data.write(to: indexFileURL, options: [.atomic])
    }

    public func loadEntries() throws -> [CompactIndexEntry]? {
        guard FileManager.default.fileExists(atPath: indexFileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: indexFileURL)
        return try CompactIndexCodec.decode(data)
    }

    public func wipeIndex() throws {
        guard FileManager.default.fileExists(atPath: indexFileURL.path) else {
            return
        }
        try FileManager.default.removeItem(at: indexFileURL)
    }
}
