import CryptoKit
import Foundation

/// Errors raised when validating or normalizing a browser profile name.
public enum StoreIdError: Error, Equatable, LocalizedError, Sendable {
    case invalidProfile(String)
    case reservedProfileName(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProfile(let reason):
            return "Invalid profile name: \(reason)"
        case .reservedProfileName(let name):
            return "Profile name '\(name)' is reserved for ephemeral tabs; use ephemeral mode instead."
        }
    }
}

/// Deterministic UUIDv5 (RFC 4122 §4.3) mapping from a profile name
/// to a stable `UUID` for `WKWebsiteDataStore(forIdentifier:)`.
///
/// Uses the shared namespace `7B6E3A40-9C2D-4F18-B5A1-3E8D7C6B5A49` so profiles
/// (e.g. `default`, `work`, `claude:hraness`) share persistent WebKit cookie and
/// storage containers seamlessly with `vapor-plugin-claude-reset`.
public enum StoreId {
    /// Shared fixed namespace UUID with `vapor-plugin-claude-reset`.
    public static let namespace = UUID(uuidString: "7B6E3A40-9C2D-4F18-B5A1-3E8D7C6B5A49")!

    /// Default profile name used when none or whitespace-only is provided.
    public static let defaultProfile = "default"

    /// Maximum permitted length of a normalized profile name.
    public static let maxProfileLength = 128

    /// Returns `true` if `profile` lies in the reserved ephemeral namespace
    /// (`"ephemeral"` or `"ephemeral:*"`, case-insensitive after trimming).
    public static func isEphemeralProfile(_ profile: String) -> Bool {
        let p = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return p == "ephemeral" || p.hasPrefix("ephemeral:")
    }

    /// Normalizes and validates a profile name.
    ///
    /// - Trims leading and trailing whitespace/newlines.
    /// - Defaults to `"default"` if `nil` or empty after trimming.
    /// - Rejects reserved ephemeral names (`ephemeral`, `ephemeral:*`), path traversal (`..`),
    ///   path separators (`/` or `\`), leading dots, control characters, whitespace inside names,
    ///   or names longer than 128 characters.
    public static func normalizeProfile(_ raw: String?) throws -> String {
        guard let raw else {
            return defaultProfile
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return defaultProfile
        }
        if isEphemeralProfile(trimmed) {
            throw StoreIdError.reservedProfileName(trimmed)
        }
        if trimmed.count > maxProfileLength {
            throw StoreIdError.invalidProfile("exceeds \(maxProfileLength) characters")
        }
        if trimmed.contains("..") {
            throw StoreIdError.invalidProfile("must not contain '..'")
        }
        if trimmed.hasPrefix(".") {
            throw StoreIdError.invalidProfile("must not start with '.'")
        }
        if trimmed.contains("/") || trimmed.contains("\\") {
            throw StoreIdError.invalidProfile("must not contain path separators")
        }

        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
            let isAllowedPunct = scalar == "-" || scalar == "_" || scalar == ":" || scalar == "." || scalar == "@"
            if !(isAlphaNum || isAllowedPunct) {
                throw StoreIdError.invalidProfile("contains disallowed character '\(scalar)'")
            }
        }
        return trimmed
    }

    /// Normalizes a profile name and returns its deterministic UUIDv5 store identifier.
    public static func uuid(forProfile profile: String?) throws -> UUID {
        let normalized = try normalizeProfile(profile)
        return uuidV5(namespace: namespace, name: normalized)
    }

    /// Direct UUIDv5 lookup matching `vapor-plugin-claude-reset`'s `StoreId.uuid(for:)`.
    public static func uuid(for accountId: String) -> UUID {
        let normalized = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        return uuidV5(namespace: namespace, name: normalized)
    }

    /// Computes an RFC 4122 Section 4.3 UUIDv5 (SHA-1) from a namespace UUID and UTF-8 name.
    public static func uuidV5(namespace: UUID, name: String) -> UUID {
        var hasher = Insecure.SHA1()
        withUnsafeBytes(of: namespace.uuid) { rawBuffer in
            hasher.update(bufferPointer: rawBuffer)
        }
        if let nameData = name.data(using: .utf8) {
            hasher.update(data: nameData)
        }

        let digest = Array(hasher.finalize())
        var bytes: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )

        // Set version to 5 (0101xxxx).
        bytes.6 = (bytes.6 & 0x0F) | 0x50
        // Set variant to RFC 4122 (10xxxxxx).
        bytes.8 = (bytes.8 & 0x3F) | 0x80

        return UUID(uuid: bytes)
    }
}
