import Foundation

/// Client-side handling of `browser_screenshot`'s `path` for the `vapor-browser mcp` stdio bridge.
///
/// The daemon never writes files (a caller could otherwise write anywhere on the daemon's Mac).
/// The bridge removes `path` before forwarding the call, then writes the returned image itself,
/// on the machine where the agent runs.
public enum McpClientScreenshot {
    /// When `request` is a `tools/call` of `browser_screenshot` with a non-empty `path`, returns the
    /// request without `path` and the path to write. Otherwise returns `nil`.
    public static func extractPath(from request: Data) -> (forwarded: Data, path: String)? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: request),
              var object = value.objectValue,
              object["method"]?.stringValue == "tools/call",
              var params = object["params"]?.objectValue,
              params["name"]?.stringValue == "browser_screenshot",
              var arguments = params["arguments"]?.objectValue,
              let path = arguments["path"]?.stringValue,
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        arguments.removeValue(forKey: "path")
        params["arguments"] = .object(arguments)
        object["params"] = .object(params)
        guard let forwarded = try? encoder().encode(JSONValue.object(object)) else { return nil }
        return (forwarded, path)
    }

    /// Writes the first image in a `browser_screenshot` response to `path` with `write`, and adds a
    /// text block saying where it went (or why it was not saved). Returns the response to print.
    public static func saveImage(
        response: Data,
        to path: String,
        write: (Data, String) throws -> Void
    ) -> Data {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: response),
              var object = value.objectValue,
              var result = object["result"]?.objectValue,
              var content = result["content"]?.arrayValue
        else {
            return response
        }
        let image = content.lazy.compactMap { block -> Data? in
            guard block["type"]?.stringValue == "image", let base64 = block["data"]?.stringValue else { return nil }
            return Data(base64Encoded: base64)
        }.first
        // Drop any daemon note about the path; this bridge is the one saving it.
        content.removeAll { block in
            block["type"]?.stringValue == "text" && (block["text"]?.stringValue?.hasPrefix("Not saved to ") ?? false)
        }
        let note: String
        if let image {
            do {
                try write(image, path)
                note = "Saved screenshot to \(path)"
            } catch {
                note = "Could not save screenshot to \(path): \(error.localizedDescription)"
                result["isError"] = .bool(true)
            }
        } else {
            note = "No image to save to \(path)."
        }
        content.append(.object(["type": .string("text"), "text": .string(note)]))
        result["content"] = .array(content)
        object["result"] = .object(result)
        return (try? encoder().encode(JSONValue.object(object))) ?? response
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
