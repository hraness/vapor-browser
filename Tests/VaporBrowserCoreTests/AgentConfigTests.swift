import Foundation
import VaporBrowserCore
import XCTest

final class AgentConfigTests: XCTestCase {
    func testAllNineAgentTargetsAreGenerated() {
        XCTAssertEqual(AgentConfigGenerator.defaultDaemonURL, "http://127.0.0.1:7846")
        let all = AgentConfigGenerator.generateAll(
            binaryPath: "/usr/local/bin/vapor-browser",
            daemonURL: "http://127.0.0.1:7846"
        )
        XCTAssertEqual(all.count, 9)

        let targets = Set(all.map(\.agent))
        let expected: Set<AgentTarget> = [
            .claude, .codex, .antigravity, .opencode,
            .cursor, .windsurf, .zed, .goose, .generic,
        ]
        XCTAssertEqual(targets, expected)
    }

    func testJSONAgentConfigsAreValidJSON() throws {
        let jsonTargets: [AgentTarget] = [
            .claude, .antigravity, .opencode, .cursor, .windsurf, .zed, .generic,
        ]

        for target in jsonTargets {
            let output = AgentConfigGenerator.generate(
                for: target,
                binaryPath: "/opt/bin/vapor-browser",
                daemonURL: "http://127.0.0.1:7846"
            )
            XCTAssertEqual(output.format, "json", "Expected JSON format for \(target)")

            let data = Data(output.snippet.utf8)
            let parsed = try JSONDecoder().decode(JSONValue.self, from: data)
            guard case .object(let root) = parsed else {
                XCTFail("Expected root JSON object for \(target)")
                continue
            }

            switch target {
            case .claude, .antigravity, .cursor, .windsurf:
                let server = root["mcpServers"]?["vapor-browser"]
                XCTAssertEqual(server?["command"]?.stringValue, "/opt/bin/vapor-browser")
                XCTAssertEqual(server?["args"]?.arrayValue, [.string("mcp")])
            case .opencode:
                let server = root["mcp"]?["vapor-browser"]
                XCTAssertEqual(server?["type"]?.stringValue, "local")
                XCTAssertEqual(server?["enabled"]?.boolValue, true)
                XCTAssertEqual(server?["command"]?.arrayValue, [.string("/opt/bin/vapor-browser"), .string("mcp")])
            case .zed:
                let cmd = root["context_servers"]?["vapor-browser"]?["command"]
                XCTAssertEqual(cmd?["path"]?.stringValue, "/opt/bin/vapor-browser")
                XCTAssertEqual(cmd?["args"]?.arrayValue, [.string("mcp")])
            case .generic:
                let stdio = root["mcpServers"]?["vapor-browser"]
                XCTAssertEqual(stdio?["command"]?.stringValue, "/opt/bin/vapor-browser")
                let remote = root["mcpServers"]?["vapor-browser-remote"]
                XCTAssertEqual(remote?["transport"]?.stringValue, "streamable-http")
                XCTAssertEqual(remote?["url"]?.stringValue, "http://127.0.0.1:7846/mcp")
                XCTAssertEqual(output.cliCommand, "rex forward 7846:127.0.0.1:7846")
            default:
                break
            }
        }
    }

    func testCodexTOMLAndGooseYAMLConfigs() {
        let codex = AgentConfigGenerator.generate(for: .codex, binaryPath: "/usr/local/bin/vapor-browser")
        XCTAssertEqual(codex.format, "toml")
        XCTAssertEqual(codex.configPath, "~/.codex/config.toml")
        XCTAssertTrue(codex.snippet.contains("[mcp_servers.vapor_browser]"))
        XCTAssertTrue(codex.snippet.contains("command = \"/usr/local/bin/vapor-browser\""))
        XCTAssertTrue(codex.snippet.contains("args = [\"mcp\"]"))

        let goose = AgentConfigGenerator.generate(for: .goose, binaryPath: "/usr/local/bin/vapor-browser")
        XCTAssertEqual(goose.format, "yaml")
        XCTAssertTrue(goose.snippet.contains("extensions:"))
        XCTAssertTrue(goose.snippet.contains("vapor-browser:"))
        XCTAssertTrue(goose.snippet.contains("type: stdio"))
        XCTAssertTrue(goose.snippet.contains("cmd: \"/usr/local/bin/vapor-browser\""))

        let claude = AgentConfigGenerator.generate(for: .claude, binaryPath: "/usr/local/bin/vapor-browser")
        XCTAssertEqual(claude.cliCommand, "claude mcp add vapor-browser -- /usr/local/bin/vapor-browser mcp")
    }
}
