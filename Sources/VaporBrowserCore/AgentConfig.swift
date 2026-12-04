import Foundation

/// Supported coding-agent MCP client targets for `vapor-browser`.
public enum AgentTarget: String, CaseIterable, Codable, Equatable, Sendable {
    case claude
    case codex
    case antigravity
    case opencode
    case cursor
    case windsurf
    case zed
    case goose
    case generic
}

/// Generated MCP configuration snippet and instructions for a target coding agent.
public struct AgentConfigOutput: Codable, Equatable, Sendable {
    public let agent: AgentTarget
    public let displayName: String
    public let configPath: String
    public let format: String
    public let snippet: String
    public let cliCommand: String?
    public let notes: String

    public init(
        agent: AgentTarget,
        displayName: String,
        configPath: String,
        format: String,
        snippet: String,
        cliCommand: String? = nil,
        notes: String
    ) {
        self.agent = agent
        self.displayName = displayName
        self.configPath = configPath
        self.format = format
        self.snippet = snippet
        self.cliCommand = cliCommand
        self.notes = notes
    }
}

/// Generates ready-to-use MCP configuration snippets for all major coding agents.
public enum AgentConfigGenerator {
    public static let defaultBinaryPath = "vapor-browser"
    public static let defaultDaemonURL = "http://127.0.0.1:17777"

    /// Generates an MCP configuration snippet for a specific coding agent target.
    public static func generate(
        for agent: AgentTarget,
        binaryPath: String = defaultBinaryPath,
        daemonURL: String = defaultDaemonURL
    ) -> AgentConfigOutput {
        let binJSON = jsonString(binaryPath)
        let mcpURL = daemonURL.hasSuffix("/mcp") ? daemonURL : "\(daemonURL)/mcp"
        let mcpURLJSON = jsonString(mcpURL)
        let binTOML = tomlString(binaryPath)
        let binYAML = yamlString(binaryPath)

        switch agent {
        case .claude:
            let snippet = """
            {
              "mcpServers": {
                "vapor-browser": {
                  "command": \(binJSON),
                  "args": ["mcp"]
                }
              }
            }
            """
            return AgentConfigOutput(
                agent: .claude,
                displayName: "Claude Code",
                configPath: ".mcp.json",
                format: "json",
                snippet: snippet,
                cliCommand: "claude mcp add vapor-browser -- \(shellQuote(binaryPath)) mcp",
                notes: "Run the CLI command to register globally, or place the JSON snippet in your project's .mcp.json."
            )

        case .codex:
            let snippet = """
            [mcp_servers.vapor_browser]
            command = \(binTOML)
            args = ["mcp"]
            """
            return AgentConfigOutput(
                agent: .codex,
                displayName: "OpenAI Codex CLI",
                configPath: "~/.codex/config.toml",
                format: "toml",
                snippet: snippet,
                cliCommand: "codex mcp add vapor_browser -- \(shellQuote(binaryPath)) mcp",
                notes: "Add the [mcp_servers.vapor_browser] section to ~/.codex/config.toml."
            )

        case .antigravity:
            let snippet = """
            {
              "mcpServers": {
                "vapor-browser": {
                  "command": \(binJSON),
                  "args": ["mcp"]
                }
              }
            }
            """
            return AgentConfigOutput(
                agent: .antigravity,
                displayName: "Google Antigravity",
                configPath: "~/.gemini/antigravity/mcp_config.json",
                format: "json",
                snippet: snippet,
                cliCommand: nil,
                notes: "Merge into mcp_config.json for Antigravity IDE or Antigravity CLI."
            )

        case .opencode:
            let snippet = """
            {
              "mcp": {
                "vapor-browser": {
                  "type": "local",
                  "command": [\(binJSON), "mcp"],
                  "enabled": true
                }
              }
            }
            """
            return AgentConfigOutput(
                agent: .opencode,
                displayName: "OpenCode",
                configPath: "opencode.json",
                format: "json",
                snippet: snippet,
                cliCommand: nil,
                notes: "Merge into project opencode.json or ~/.config/opencode/opencode.json."
            )

        case .cursor:
            let snippet = """
            {
              "mcpServers": {
                "vapor-browser": {
                  "command": \(binJSON),
                  "args": ["mcp"]
                }
              }
            }
            """
            return AgentConfigOutput(
                agent: .cursor,
                displayName: "Cursor",
                configPath: ".cursor/mcp.json",
                format: "json",
                snippet: snippet,
                cliCommand: nil,
                notes: "Place in .cursor/mcp.json (project) or ~/.cursor/mcp.json (global)."
            )

        case .windsurf:
            let snippet = """
            {
              "mcpServers": {
                "vapor-browser": {
                  "command": \(binJSON),
                  "args": ["mcp"]
                }
              }
            }
            """
            return AgentConfigOutput(
                agent: .windsurf,
                displayName: "Windsurf",
                configPath: "~/.codeium/windsurf/mcp_config.json",
                format: "json",
                snippet: snippet,
                cliCommand: nil,
                notes: "Merge into ~/.codeium/windsurf/mcp_config.json and refresh MCP servers."
            )

        case .zed:
            let snippet = """
            {
              "context_servers": {
                "vapor-browser": {
                  "command": {
                    "path": \(binJSON),
                    "args": ["mcp"],
                    "env": {}
                  }
                }
              }
            }
            """
            return AgentConfigOutput(
                agent: .zed,
                displayName: "Zed",
                configPath: "~/.config/zed/settings.json",
                format: "json",
                snippet: snippet,
                cliCommand: nil,
                notes: "Merge the context_servers entry into Zed's settings.json."
            )

        case .goose:
            let snippet = """
            extensions:
              vapor-browser:
                name: vapor-browser
                type: stdio
                cmd: \(binYAML)
                args:
                  - mcp
                enabled: true
            """
            return AgentConfigOutput(
                agent: .goose,
                displayName: "Goose",
                configPath: "~/.config/goose/config.yaml",
                format: "yaml",
                snippet: snippet,
                cliCommand: nil,
                notes: "Add the vapor-browser stdio extension under extensions in ~/.config/goose/config.yaml."
            )

        case .generic:
            let snippet = """
            {
              "mcpServers": {
                "vapor-browser": {
                  "command": \(binJSON),
                  "args": ["mcp"]
                },
                "vapor-browser-remote": {
                  "transport": "streamable-http",
                  "url": \(mcpURLJSON)
                }
              }
            }
            """
            return AgentConfigOutput(
                agent: .generic,
                displayName: "Generic MCP (Stdio + Streamable HTTP)",
                configPath: "mcp.json",
                format: "json",
                snippet: snippet,
                cliCommand: "rex forward 17777:127.0.0.1:17777",
                notes: "Use stdio locally, or Streamable HTTP (\(mcpURL)) from remote/Linux agents forwarded via rex forward."
            )
        }
    }

    /// Generates MCP configuration snippets for all supported coding agents.
    public static func generateAll(
        binaryPath: String = defaultBinaryPath,
        daemonURL: String = defaultDaemonURL
    ) -> [AgentConfigOutput] {
        AgentTarget.allCases.map { generate(for: $0, binaryPath: binaryPath, daemonURL: daemonURL) }
    }

    private static func jsonString(_ value: String) -> String {
        if let data = try? JSONEncoder().encode(value),
           let str = String(data: data, encoding: .utf8)
        {
            return str
        }
        return "\"\(value)\""
    }

    private static func tomlString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func yamlString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func shellQuote(_ value: String) -> String {
        if value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }) {
            return value
        }
        return "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
