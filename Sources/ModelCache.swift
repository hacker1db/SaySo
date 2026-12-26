import CoreML
import CryptoKit
import Foundation
import Security

/// SaySo compiles Phonon-2 itself, keeps the compiled model beside the verified package (where Phonon looks first), and signs it.
///
/// The signature is an HMAC-SHA256 over every file in the compiled model (relative path, size and contents), keyed by a random
/// 256-bit secret kept in the login Keychain. Before each load the HMAC is recomputed; a missing, unsigned or tampered model is
/// deleted and compiled again from the package, whose files `LocalTranscriber.verifyInstall()` has just checked against pinned
/// sha256 values. A process running as you could still swap files between this check and Core ML opening them; that needs the
/// same access that could replace SaySo itself, so it is out of scope.
enum ModelCache {
    static var compiledURL: URL { LocalTranscriber.modelURL.appendingPathComponent("Phonon-2.mlmodelc", isDirectory: true) }
    static var signatureURL: URL { LocalTranscriber.modelURL.appendingPathComponent("Phonon-2.mlmodelc.hmac") }
    static var packageURL: URL { LocalTranscriber.modelURL.appendingPathComponent("Phonon-2.mlpackage", isDirectory: true) }
    private static var keyService: String { AppInfo.keychainService }
    private static let keyAccount = "hmac-key"

    /// Makes sure a compiled model with a valid signature exists, compiling and signing it when needed. Call after `verifyInstall()`.
    static func ensureSigned(progress: ((String) -> Void)? = nil) throws {
        if try hasValidSignature() { return }
        try compileAndSign(progress: progress)
    }

    /// Whether a compiled model and its signature file both exist, without hashing anything. True on every launch after the
    /// first, so SaySo can let dictation start while the (still fully verified) load finishes.
    static var hasCompiledCopy: Bool {
        FileManager.default.fileExists(atPath: compiledURL.path) && FileManager.default.fileExists(atPath: signatureURL.path)
    }

    /// Recomputes the HMAC of the compiled model and compares it with the stored one. Read-only: it never compiles or deletes,
    /// so it can run at the same time as `LocalTranscriber.verifyInstall()`.
    static func hasValidSignature() throws -> Bool {
        let key = try signingKey()
        guard FileManager.default.fileExists(atPath: compiledURL.path),
              let stored = try? Data(contentsOf: signatureURL),
              let actual = try? signature(of: compiledURL, key: key) else { return false }
        return stored == actual
    }

    /// Compiles the verified package and signs the result. Call only after `LocalTranscriber.verifyInstall()` succeeded.
    static func compileAndSign(progress: ((String) -> Void)? = nil) throws {
        let key = try signingKey()
        trace("compiled model missing, unsigned or changed; compiling a fresh copy")
        remove()
        progress?("Preparing Phonon-2 for this Mac (once, a few minutes)…")
        let temporary = try MLModel.compileModel(at: packageURL)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.moveItem(at: temporary, to: compiledURL)
        try signature(of: compiledURL, key: key).write(to: signatureURL, options: .atomic)
    }

    /// Deletes the compiled model and its signature so the next load compiles from the package again.
    static func remove() {
        try? FileManager.default.removeItem(at: compiledURL)
        try? FileManager.default.removeItem(at: signatureURL)
    }

    static func signature(of directory: URL, key: SymmetricKey) throws -> Data {
        var mac = HMAC<SHA256>(key: key)
        let base = directory.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw NSError(domain: "Sayso", code: 6, userInfo: [NSLocalizedDescriptionKey: "Cannot read the compiled model."])
        }
        var files: [URL] = []
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            // A link could point the loader outside the signed tree, so its presence alone invalidates the model.
            if values.isSymbolicLink == true { throw NSError(domain: "Sayso", code: 7, userInfo: [NSLocalizedDescriptionKey: "Unexpected link in the compiled model."]) }
            if values.isRegularFile == true { files.append(url) }
        }
        for url in files.sorted(by: { $0.path < $1.path }) {
            let relative = String(url.standardizedFileURL.path.dropFirst(base.count))
            mac.update(data: Data(relative.utf8)); mac.update(data: Data([0]))
            let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
            var size: UInt64 = 0
            while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { mac.update(data: chunk); size += UInt64(chunk.count) }
            withUnsafeBytes(of: size.littleEndian) { mac.update(data: Data($0)) }
        }
        return Data(mac.finalize())
    }

    /// The HMAC key from the login Keychain, created on first use. Only this app can read it without a prompt.
    static func signingKey() throws -> SymmetricKey {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keyService,
                                    kSecAttrAccount as String: keyAccount, kSecReturnData as String: true]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 { return SymmetricKey(data: data) }
        guard status == errSecItemNotFound else { throw keychainError(status) }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keyService,
                                  kSecAttrAccount as String: keyAccount, kSecValueData as String: data,
                                  kSecAttrLabel as String: "SaySo model cache signing key",
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw keychainError(added) }
        remove()   // anything compiled before this key existed is unsigned
        return key
    }

    private static func keychainError(_ status: OSStatus) -> NSError {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
        return NSError(domain: "Sayso", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Keychain access for the model signing key failed: \(message)"])
    }
}
