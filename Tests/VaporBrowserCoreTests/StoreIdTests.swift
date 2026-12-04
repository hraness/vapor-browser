import Foundation
import VaporBrowserCore
import XCTest

final class StoreIdTests: XCTestCase {
    func testRFC4122UUIDv5TestVector() {
        // Standard DNS namespace UUID from RFC 4122 Appendix C.
        let dnsNamespace = UUID(uuidString: "6ba7b810-9dad-11d1-80b4-00c04fd430c8")!
        let derived = StoreId.uuidV5(namespace: dnsNamespace, name: "python.org")
        XCTAssertEqual(derived.uuidString.lowercased(), "886313e1-3b8a-5372-9b90-0c9aee199e5d")
    }

    func testSharedNamespaceWithVaporPluginClaudeReset() throws {
        // Shared namespace must match vapor-plugin-claude-reset exactly.
        XCTAssertEqual(
            StoreId.namespace.uuidString.uppercased(),
            "7B6E3A40-9C2D-4F18-B5A1-3E8D7C6B5A49"
        )

        // Direct account lookup and normalized profile lookup must agree.
        let direct = StoreId.uuid(for: "claude:hraness")
        let viaProfile = try StoreId.uuid(forProfile: "  claude:hraness \n")
        XCTAssertEqual(direct, viaProfile)

        // Verify version nibble == 5 (0101xxxx) and variant == RFC 4122 (10xxxxxx).
        XCTAssertEqual(direct.uuid.6 & 0xF0, 0x50)
        XCTAssertEqual(direct.uuid.8 & 0xC0, 0x80)

        // Distinct profiles map to distinct store UUIDs.
        let defaultId = try StoreId.uuid(forProfile: nil)
        let workId = try StoreId.uuid(forProfile: "work")
        XCTAssertNotEqual(defaultId, workId)
        XCTAssertNotEqual(defaultId, direct)
    }

    func testProfileNormalizationAndRejection() throws {
        XCTAssertEqual(try StoreId.normalizeProfile(nil), "default")
        XCTAssertEqual(try StoreId.normalizeProfile(""), "default")
        XCTAssertEqual(try StoreId.normalizeProfile("   \t\n  "), "default")
        XCTAssertEqual(try StoreId.normalizeProfile("  work  "), "work")
        XCTAssertEqual(try StoreId.normalizeProfile("claude:hraness"), "claude:hraness")
        XCTAssertEqual(try StoreId.normalizeProfile("user@example.com"), "user@example.com")
        XCTAssertEqual(try StoreId.normalizeProfile("team_1-prod.v2"), "team_1-prod.v2")

        // Invalid profiles must be rejected.
        let invalidProfiles = [
            "../etc/passwd",
            "foo/bar",
            "foo\\bar",
            "a..b",
            ".hidden",
            "has space",
            "bad\0null",
            String(repeating: "a", count: 129),
        ]
        for bad in invalidProfiles {
            XCTAssertThrowsError(try StoreId.normalizeProfile(bad), "Expected rejection for '\(bad)'") { error in
                guard case StoreIdError.invalidProfile = error else {
                    XCTFail("Expected StoreIdError.invalidProfile, got \(error)")
                    return
                }
            }
        }

        // Reserved ephemeral profile names must be rejected with reservedProfileName.
        let reservedNames = ["ephemeral", "EPHEMERAL", "  ephemeral  ", "ephemeral:tab_1", "Ephemeral:custom"]
        for reserved in reservedNames {
            XCTAssertTrue(StoreId.isEphemeralProfile(reserved), "Expected isEphemeralProfile=true for '\(reserved)'")
            XCTAssertThrowsError(try StoreId.normalizeProfile(reserved), "Expected rejection for '\(reserved)'") { error in
                guard case StoreIdError.reservedProfileName = error else {
                    XCTFail("Expected StoreIdError.reservedProfileName, got \(error)")
                    return
                }
            }
        }

        XCTAssertFalse(StoreId.isEphemeralProfile("default"))
        XCTAssertFalse(StoreId.isEphemeralProfile("work"))
        XCTAssertFalse(StoreId.isEphemeralProfile("ephemeral_work"))
    }
}
