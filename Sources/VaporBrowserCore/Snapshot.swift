import Foundation

/// An interactive DOM element extracted during a page snapshot.
public struct SnapshotElement: Codable, Equatable, Hashable, Sendable {
    /// Compact stable ref for this snapshot epoch, e.g. `"@e1"`, `"@e2"`.
    public let ref: String
    /// ARIA or inferred semantic role (e.g. `"button"`, `"link"`, `"textbox"`).
    public let role: String
    /// Accessible name or label shown to the user.
    public let name: String
    /// Best-effort CSS selector for debugging/fallback.
    public let selector: String
    /// Lowercase HTML tag name (e.g. `"button"`, `"a"`, `"input"`).
    public let tag: String
    /// Current value for inputs, textareas, or selects.
    public let value: String?
    /// Whether the element is currently disabled.
    public let disabled: Bool

    public init(
        ref: String,
        role: String,
        name: String,
        selector: String,
        tag: String,
        value: String? = nil,
        disabled: Bool = false
    ) {
        self.ref = ref
        self.role = role
        self.name = name
        self.selector = selector
        self.tag = tag
        self.value = value
        self.disabled = disabled
    }
}

/// Complete compact page snapshot for a browser tab at a specific monotonic epoch.
public struct PageSnapshot: Codable, Equatable, Sendable {
    public let tabId: String
    public let profile: String
    public let url: String
    public let title: String
    public let epoch: UInt64
    public let elements: [SnapshotElement]
    public let textPreview: String
    public let totalElementCount: Int?
    public let diagnosticSummary: String?

    public init(
        tabId: String,
        profile: String,
        url: String,
        title: String,
        epoch: UInt64,
        elements: [SnapshotElement],
        textPreview: String,
        totalElementCount: Int? = nil,
        diagnosticSummary: String? = nil
    ) {
        self.tabId = tabId
        self.profile = profile
        self.url = url
        self.title = title
        self.epoch = epoch
        self.elements = elements
        self.textPreview = textPreview
        self.totalElementCount = totalElementCount
        self.diagnosticSummary = diagnosticSummary
    }
}

/// Raw JSON payload returned by `snapshotExtractionJS` inside WebKit.
public struct RawSnapshotPayload: Codable, Equatable, Sendable {
    public let title: String
    public let url: String
    public let textPreview: String
    public let elements: [SnapshotElement]
    public let totalElementCount: Int?

    public init(
        title: String,
        url: String,
        textPreview: String,
        elements: [SnapshotElement],
        totalElementCount: Int? = nil
    ) {
        self.title = title
        self.url = url
        self.textPreview = textPreview
        self.elements = elements
        self.totalElementCount = totalElementCount
    }
}

/// Utilities for parsing and normalizing snapshot element references (`@e1`, `@e2`, ...).
public enum SnapshotRef {
    /// Parses a ref string (accepting `"@e1"` or `"e1"`, case-insensitive) into canonical `"@e<N>"` form.
    /// Returns `nil` if the input is not a valid positive integer element ref.
    public static func parse(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withoutAt: Substring
        if trimmed.hasPrefix("@") {
            withoutAt = trimmed.dropFirst()
        } else {
            withoutAt = Substring(trimmed)
        }

        guard let first = withoutAt.first, first == "e" || first == "E" else {
            return nil
        }
        let digits = withoutAt.dropFirst()
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        guard let index = UInt64(digits), index >= 1 else {
            return nil
        }
        return "@e\(index)"
    }
}

/// Formats a `PageSnapshot` into a compact, token-efficient LLM-friendly tree representation.
///
/// Example output:
/// ```
/// [tab_1 | profile: default | epoch: 3] Sign In — https://example.com/login
/// @e1 [button] "Sign in"
/// @e2 [textbox] "Email" value=""
/// ```
public func formatCompactTree(_ snapshot: PageSnapshot) -> String {
    let cleanTitle = sanitizeInlineText(snapshot.title.isEmpty ? "(untitled)" : snapshot.title)
    var lines: [String] = []
    lines.append("[\(snapshot.tabId) | profile: \(snapshot.profile) | epoch: \(snapshot.epoch)] \(cleanTitle) — \(snapshot.url)")

    for element in snapshot.elements {
        var parts: [String] = [element.ref, "[\(element.role)]"]
        let escapedName = escapeQuotedDisplay(element.name)
        parts.append("\"\(escapedName)\"")
        if let value = element.value {
            let escapedValue = escapeQuotedDisplay(value)
            parts.append("value=\"\(escapedValue)\"")
        }
        if element.disabled {
            parts.append("[disabled]")
        }
        lines.append(parts.joined(separator: " "))
    }

    if let total = snapshot.totalElementCount, total > snapshot.elements.count {
        let remaining = total - snapshot.elements.count
        lines.append("... \(remaining) more elements (use --selector or --max-elements)")
    }

    let preview = sanitizeInlineText(snapshot.textPreview)
    if !preview.isEmpty {
        lines.append("")
        lines.append("Text preview: \(preview)")
    }

    if let diag = snapshot.diagnosticSummary.map(sanitizeInlineText), !diag.isEmpty {
        lines.append(diag)
    }

    return lines.joined(separator: "\n")
}

private func sanitizeInlineText(_ text: String) -> String {
    let collapsed = text
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    var result = ""
    var prevWasSpace = false
    for ch in collapsed {
        if ch == " " {
            if !prevWasSpace {
                result.append(ch)
                prevWasSpace = true
            }
        } else {
            result.append(ch)
            prevWasSpace = false
        }
    }
    return result
}

private func escapeQuotedDisplay(_ text: String) -> String {
    sanitizeInlineText(text)
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
}

/// Encodes a Swift `String` as a safe JavaScript string literal using JSON encoding
/// and escaping U+2028 / U+2029 line terminators so no JS injection is possible.
public func jsStringLiteral(_ value: String) -> String {
    let encoded: String
    if let data = try? JSONEncoder().encode(value),
       let str = String(data: data, encoding: .utf8)
    {
        encoded = str
    } else {
        // Fallback manual escaping (unreachable for valid UTF-8 Swift strings).
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        encoded = "\"\(escaped)\""
    }
    return encoded
        .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
        .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
}

/// Generates a self-contained JavaScript snippet that walks visible interactive elements
/// (optionally scoped to `selector` and capped to `maxElements`), assigns `data-vapor-ref="@eN"`,
/// and returns a JSON string matching `RawSnapshotPayload`.
public func snapshotExtractionJS(selector: String? = nil, maxElements: Int = 150) -> String {
    let scopeLiteral = selector.map(jsStringLiteral) ?? "null"
    let limit = max(1, maxElements)
    return """
    (() => {
      const scopeSelector = \(scopeLiteral);
      const maxElements = \(limit);
      const selector = [
        'a',
        'button',
        'input',
        'textarea',
        'select',
        '[role="button"]',
        '[role="link"]',
        '[role="textbox"]',
        '[role="tab"]',
        '[role="menuitem"]',
        '[contenteditable="true"]'
      ].join(',');

      // Clear stale refs from earlier snapshots.
      document.querySelectorAll('[data-vapor-ref]').forEach((el) => {
        el.removeAttribute('data-vapor-ref');
      });

      const root = scopeSelector ? document.querySelector(scopeSelector) : document;
      if (!root) {
        const bodyText = document.body ? (document.body.innerText || '') : '';
        return JSON.stringify({
          title: document.title || '',
          url: window.location ? window.location.href : '',
          textPreview: bodyText.replace(/\\s+/g, ' ').trim().slice(0, 1000),
          elements: [],
          totalElementCount: 0
        });
      }

      const isVisible = (el) => {
        if (!el || !el.isConnected) return false;
        const style = window.getComputedStyle(el);
        if (!style || style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') {
          return false;
        }
        if (el.tagName && el.tagName.toLowerCase() === 'input' && el.type === 'hidden') {
          return false;
        }
        const rects = el.getClientRects();
        return rects.length > 0 && (el.offsetWidth > 0 || el.offsetHeight > 0 || rects[0].width > 0 || rects[0].height > 0);
      };

      const inferRole = (el) => {
        const explicit = el.getAttribute('role');
        if (explicit && explicit.trim()) return explicit.trim().toLowerCase();
        const tag = el.tagName.toLowerCase();
        if (tag === 'a') return 'link';
        if (tag === 'button') return 'button';
        if (tag === 'textarea') return 'textbox';
        if (tag === 'select') return 'combobox';
        if (tag === 'input') {
          const t = (el.getAttribute('type') || 'text').toLowerCase();
          if (t === 'submit' || t === 'button' || t === 'reset') return 'button';
          if (t === 'checkbox') return 'checkbox';
          if (t === 'radio') return 'radio';
          if (t === 'search') return 'searchbox';
          return 'textbox';
        }
        if (el.isContentEditable) return 'textbox';
        return tag;
      };

      const inferName = (el) => {
        const aria = el.getAttribute('aria-label');
        if (aria && aria.trim()) return aria.trim().slice(0, 160);
        const labelledBy = el.getAttribute('aria-labelledby');
        if (labelledBy) {
          const text = labelledBy.split(/\\s+/)
            .map((id) => document.getElementById(id))
            .filter(Boolean)
            .map((n) => (n.innerText || n.textContent || '').trim())
            .join(' ')
            .trim();
          if (text) return text.slice(0, 160);
        }
        if (el.id) {
          const label = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
          if (label && (label.innerText || '').trim()) {
            return label.innerText.trim().slice(0, 160);
          }
        }
        const placeholder = el.getAttribute('placeholder');
        if (placeholder && placeholder.trim()) return placeholder.trim().slice(0, 160);
        const title = el.getAttribute('title');
        if (title && title.trim()) return title.trim().slice(0, 160);
        const inner = (el.innerText || el.textContent || '').replace(/\\s+/g, ' ').trim();
        if (inner) return inner.slice(0, 160);
        const nameAttr = el.getAttribute('name');
        if (nameAttr && nameAttr.trim()) return nameAttr.trim().slice(0, 160);
        return '';
      };

      const buildSelector = (el) => {
        if (el.id) return '#' + CSS.escape(el.id);
        const tag = el.tagName.toLowerCase();
        const nameAttr = el.getAttribute('name');
        if (nameAttr) return tag + '[name="' + nameAttr.replace(/"/g, '\\\\"') + '"]';
        return tag;
      };

      const readValue = (el) => {
        const tag = el.tagName.toLowerCase();
        if (tag === 'input') {
          const t = (el.getAttribute('type') || 'text').toLowerCase();
          if (t === 'password') return el.value ? '••••••' : '';
          if (t === 'checkbox' || t === 'radio') return el.checked ? 'checked' : 'unchecked';
          return typeof el.value === 'string' ? el.value.slice(0, 200) : '';
        }
        if (tag === 'textarea' || tag === 'select') {
          return typeof el.value === 'string' ? el.value.slice(0, 200) : '';
        }
        if (el.isContentEditable) {
          return (el.innerText || '').trim().slice(0, 200);
        }
        return null;
      };

      const seen = new Set();
      const candidates = Array.from(root.querySelectorAll(selector));
      const elements = [];
      let totalElementCount = 0;

      for (const el of candidates) {
        if (seen.has(el) || !isVisible(el)) continue;
        seen.add(el);
        totalElementCount += 1;
        if (elements.length >= maxElements) continue;
        const ref = '@e' + totalElementCount;
        el.setAttribute('data-vapor-ref', ref);
        const value = readValue(el);
        const item = {
          ref,
          role: inferRole(el),
          name: inferName(el),
          selector: buildSelector(el),
          tag: el.tagName.toLowerCase(),
          disabled: Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true')
        };
        if (value !== null) {
          item.value = value;
        }
        elements.push(item);
      }

      const textRoot = (scopeSelector && root instanceof Element) ? root : document.body;
      const bodyText = textRoot ? (textRoot.innerText || '') : '';
      const textPreview = bodyText.replace(/\\s+/g, ' ').trim().slice(0, 1000);

      return JSON.stringify({
        title: document.title || '',
        url: window.location ? window.location.href : '',
        textPreview,
        elements,
        totalElementCount
      });
    })();
    """
}

/// Default `snapshotExtractionJS` constant for backwards compatibility with existing callers.
public let snapshotExtractionJS: String = snapshotExtractionJS(selector: nil, maxElements: 150)

/// Generates a safe, injection-proof JavaScript snippet that clicks the element
/// tagged with `data-vapor-ref="<ref>"`.
public func clickRefJS(ref: String) -> String {
    let refLiteral = jsStringLiteral(ref)
    return """
    (() => {
      const ref = \(refLiteral);
      const all = document.querySelectorAll('[data-vapor-ref]');
      let target = null;
      for (const el of all) {
        if (el.getAttribute('data-vapor-ref') === ref) {
          target = el;
          break;
        }
      }
      if (!target) {
        return JSON.stringify({ ok: false, error: 'Element not found for ref ' + ref });
      }
      if (target.disabled || target.getAttribute('aria-disabled') === 'true') {
        return JSON.stringify({ ok: false, error: 'Element ' + ref + ' is disabled' });
      }
      if (typeof target.scrollIntoView === 'function') {
        target.scrollIntoView({ block: 'center', inline: 'center' });
      }
      if (typeof target.focus === 'function') {
        target.focus();
      }
      target.click();
      return JSON.stringify({ ok: true, ref, tag: target.tagName.toLowerCase() });
    })();
    """
}

/// Generates a safe, injection-proof JavaScript snippet that types `text` into
/// the element tagged with `data-vapor-ref="<ref>"`, optionally submitting.
public func typeRefJS(ref: String, text: String, submit: Bool = false) -> String {
    let refLiteral = jsStringLiteral(ref)
    let textLiteral = jsStringLiteral(text)
    let submitLiteral = submit ? "true" : "false"
    return """
    (() => {
      const ref = \(refLiteral);
      const text = \(textLiteral);
      const shouldSubmit = \(submitLiteral);
      const all = document.querySelectorAll('[data-vapor-ref]');
      let target = null;
      for (const el of all) {
        if (el.getAttribute('data-vapor-ref') === ref) {
          target = el;
          break;
        }
      }
      if (!target) {
        return JSON.stringify({ ok: false, error: 'Element not found for ref ' + ref });
      }
      if (target.disabled || target.getAttribute('aria-disabled') === 'true') {
        return JSON.stringify({ ok: false, error: 'Element ' + ref + ' is disabled' });
      }
      if (typeof target.scrollIntoView === 'function') {
        target.scrollIntoView({ block: 'center', inline: 'center' });
      }
      if (typeof target.focus === 'function') {
        target.focus();
      }

      const tag = target.tagName.toLowerCase();
      if (tag === 'input' || tag === 'textarea') {
        const proto = tag === 'textarea' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
        const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
        if (descriptor && descriptor.set) {
          descriptor.set.call(target, text);
        } else {
          target.value = text;
        }
        target.dispatchEvent(new Event('input', { bubbles: true }));
        target.dispatchEvent(new Event('change', { bubbles: true }));
      } else if (tag === 'select') {
        target.value = text;
        target.dispatchEvent(new Event('change', { bubbles: true }));
      } else if (target.isContentEditable) {
        target.textContent = text;
        target.dispatchEvent(new Event('input', { bubbles: true }));
      } else {
        return JSON.stringify({ ok: false, error: 'Element ' + ref + ' is not editable' });
      }

      if (shouldSubmit) {
        const enterInit = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
        target.dispatchEvent(new KeyboardEvent('keydown', enterInit));
        target.dispatchEvent(new KeyboardEvent('keypress', enterInit));
        target.dispatchEvent(new KeyboardEvent('keyup', enterInit));
        if (target.form) {
          if (typeof target.form.requestSubmit === 'function') {
            target.form.requestSubmit();
          } else {
            target.form.submit();
          }
        }
      }

      return JSON.stringify({ ok: true, ref, tag, submitted: shouldSubmit });
    })();
    """
}

/// Generates a safe JavaScript snippet that clicks at viewport coordinates `(x, y)`
/// via `document.elementFromPoint(x, y)` and dispatches pointer/mouse events + focus/click.
public func clickXYJS(x: Double, y: Double) -> String {
    let xStr = x.isFinite ? String(x) : "0"
    let yStr = y.isFinite ? String(y) : "0"
    return """
    (() => {
      const x = \(xStr);
      const y = \(yStr);
      const target = document.elementFromPoint(x, y);
      if (!target) {
        return JSON.stringify({ ok: false, error: 'No element at (' + x + ', ' + y + ')' });
      }
      const opts = { bubbles: true, cancelable: true, clientX: x, clientY: y, view: window };
      if (typeof PointerEvent === 'function') {
        target.dispatchEvent(new PointerEvent('pointerdown', opts));
      }
      target.dispatchEvent(new MouseEvent('mousedown', opts));
      if (typeof target.focus === 'function') {
        target.focus();
      }
      if (typeof PointerEvent === 'function') {
        target.dispatchEvent(new PointerEvent('pointerup', opts));
      }
      target.dispatchEvent(new MouseEvent('mouseup', opts));
      target.dispatchEvent(new MouseEvent('click', opts));
      return JSON.stringify({ ok: true, x, y, tag: target.tagName.toLowerCase() });
    })();
    """
}

/// Generates a safe, injection-proof JavaScript snippet that dispatches a keyboard key press
/// (`keydown`/`keypress`/`keyup`) on `document.activeElement || document.body`, with
/// `Escape`-friendly dialog/blur handling.
public func pressKeyJS(key: String) -> String {
    let keyLiteral = jsStringLiteral(key)
    return """
    (() => {
      const key = \(keyLiteral);
      const code = key.length === 1 ? ('Key' + key.toUpperCase()) : key;
      const target = (document.activeElement && document.activeElement !== document.body)
        ? document.activeElement
        : (document.body || document.documentElement);
      if (!target) {
        return JSON.stringify({ ok: false, error: 'No target element for key press' });
      }
      const init = { key, code, bubbles: true, cancelable: true };
      target.dispatchEvent(new KeyboardEvent('keydown', init));
      target.dispatchEvent(new KeyboardEvent('keypress', init));
      target.dispatchEvent(new KeyboardEvent('keyup', init));
      if (key === 'Escape') {
        const openDialog = document.querySelector('dialog[open]');
        if (openDialog && typeof openDialog.close === 'function') {
          openDialog.close();
        } else if (document.activeElement && typeof document.activeElement.blur === 'function') {
          document.activeElement.blur();
        }
      }
      return JSON.stringify({ ok: true, key, tag: target.tagName.toLowerCase() });
    })();
    """
}

/// Generates a safe, injection-proof JavaScript predicate returning `true` iff
/// `selector` (when provided) matches an element and `text` (when provided) appears
/// in `document.body.innerText`.
public func waitConditionJS(selector: String?, text: String?) -> String {
    let selectorLiteral = selector.flatMap { $0.isEmpty ? nil : $0 }.map(jsStringLiteral) ?? "null"
    let textLiteral = text.flatMap { $0.isEmpty ? nil : $0 }.map(jsStringLiteral) ?? "null"
    return """
    (() => {
      const sel = \(selectorLiteral);
      const txt = \(textLiteral);
      if (sel !== null && !document.querySelector(sel)) {
        return false;
      }
      if (txt !== null) {
        const bodyText = document.body ? (document.body.innerText || '') : '';
        if (!bodyText.includes(txt)) {
          return false;
        }
      }
      return true;
    })();
    """
}

/// JavaScript snippet that renders a non-interactive `#__vapor_annotate_overlay__` container
/// with high-contrast `#e85d2a` `@eN` badges over every visible `[data-vapor-ref]` element.
public let annotateOverlayJS: String = """
(() => {
  const existing = document.getElementById('__vapor_annotate_overlay__');
  if (existing) existing.remove();

  const overlay = document.createElement('div');
  overlay.id = '__vapor_annotate_overlay__';
  overlay.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:2147483647;overflow:hidden;';

  const els = document.querySelectorAll('[data-vapor-ref]');
  for (const el of els) {
    const ref = el.getAttribute('data-vapor-ref');
    if (!ref) continue;
    const rect = el.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) continue;
    if (rect.bottom < 0 || rect.right < 0 || rect.top > window.innerHeight || rect.left > window.innerWidth) continue;

    const badge = document.createElement('div');
    badge.textContent = ref;
    badge.style.cssText = [
      'position:fixed',
      'left:' + Math.max(0, Math.round(rect.left)) + 'px',
      'top:' + Math.max(0, Math.round(rect.top)) + 'px',
      'background:#e85d2a',
      'color:#ffffff',
      'font:700 11px/1.2 ui-monospace,SFMono-Regular,Menlo,monospace',
      'padding:1px 4px',
      'border-radius:3px',
      'box-shadow:0 1px 2px rgba(0,0,0,0.45)',
      'pointer-events:none',
      'white-space:nowrap'
    ].join(';');
    overlay.appendChild(badge);
  }

  (document.body || document.documentElement).appendChild(overlay);
  return true;
})();
"""

/// JavaScript snippet that removes the `#__vapor_annotate_overlay__` container if present.
public let removeAnnotateOverlayJS: String = """
(() => {
  const existing = document.getElementById('__vapor_annotate_overlay__');
  if (existing) existing.remove();
  return true;
})();
"""

/// Embedded concise CLI-first `SKILL.md` document for `vapor-browser skill`.
public enum VaporSkillDocument {
    public static let markdown: String = """
    ---
    name: vapor-browser
    description: Drive persistent, isolated macOS WKWebView browser profiles via the `vapor-browser` CLI (prefer over raw MCP in terminal agents).
    ---

    # vapor-browser (CLI-First)

    Prefer the `vapor-browser` CLI over raw MCP in terminal coding agents (Claude Code, Codex, OpenCode, Antigravity): 4×–10× fewer tokens and zero tool-schema tax. The daemon auto-starts locally on `127.0.0.1:7846` (set `VAPOR_BROWSER_URL` for a remote daemon over `rex forward` or Tailscale).

    ## Core Loop

    1. **Open / navigate** (profiles isolate cookies & storage: `default`, `work`, `staging`, `claude:<id>`; add `--ephemeral` for a non-persistent clean-room tab):
       ```bash
       vapor-browser open https://example.com --profile work
       vapor-browser open https://example.com --ephemeral
       vapor-browser navigate <tabId> https://example.com/dashboard
       vapor-browser back <tabId>      # or: vapor-browser reload <tabId>
       ```
    2. **Wait for SPA / async UI** before snapshotting (`--timeout` is in seconds):
       ```bash
       vapor-browser wait <tabId> --selector "[data-ready]" --timeout 10
       vapor-browser wait <tabId> --text "Dashboard"
       ```
    3. **Snapshot** compact interactive refs (`@e1`, `@e2`, …) + monotonic `epoch` (use `--out` for large pages):
       ```bash
       vapor-browser snapshot <tabId> --selector "main" --max-elements 150
       ```
    4. **Act** with `@eN` + `--epoch <N>` (stale epochs fail closed—re-snapshot after navigation or DOM shifts):
       ```bash
       vapor-browser click <tabId> @e3 --epoch <N>
       vapor-browser type <tabId> @e5 "query" --epoch <N> --submit
       vapor-browser press <tabId> Escape
       ```
    5. **Diagnose** console errors, uncaught exceptions, or failed requests when something breaks:
       ```bash
       vapor-browser logs <tabId> [--clear]
       ```

    ## Vision Escape Hatch (`<canvas>` / Custom Widgets)
    When DOM refs are missing or insufficient, capture an annotated screenshot and click by coordinates:
    ```bash
    vapor-browser screenshot <tabId> --annotate --out /tmp/page.png
    vapor-browser click <tabId> --xy 420 260
    ```

    ## Human Handoff (SSO, 2FA, Passkeys, CAPTCHAs)
    Never type credentials or bypass CAPTCHAs—open the native WebKit window for the human.
    Whenever handing off a login, 2FA, CAPTCHA, or visual check to the human, **ALWAYS** pass `--message "<clear, specific 1-sentence instruction telling the human exactly what to do and what account to use>"` (and `--wait` on `show` when waiting for human completion):
    ```bash
    vapor-browser login work https://dash.cloudflare.com --message "Sign in to your account, then choose Return to agent"
    vapor-browser show <tabId> --message "Complete two-factor verification, then choose Return to agent" --wait
    vapor-browser show <tabId> --hide   # conceal without closing the tab
    ```
    `login` and `show --wait` display a high-legibility action footer (`Return to agent` / `Cancel`) below the page and return structured JSON `{ "status": "done" | "cancelled", "tabId": "...", "url": "...", "title": "..." }`. Return to agent completes the wait and leaves the page open with inactive Returned and Hide controls. Cancel or closing an active handoff hides it and returns cancelled. Calling `show` again starts a fresh handoff or updates the current instructions.

    ## Daemon & Packaging
    - Installed via `./scripts/install.sh` as `~/Applications/VaporBrowser.app` (`town.vapor.browser`) with `~/.local/bin/vapor-browser` symlinked to its executable (keeps `WKWebsiteDataStore`, Passkeys, and AutoFill stable).
    - Manage the background macOS `LaunchAgent`: `vapor-browser service install | status | uninstall`.
    - Tune tab lifecycle manually: `vapor-browser serve --max-tabs 16 --idle-ttl 30m` (idle reaper, LRU tab cap, and macOS memory-pressure eviction).

    ## Tips
    - Reuse open tabs with `vapor-browser tabs [--profile <name>]`; clean up with `vapor-browser close <tabId>`.
    - Use `vapor-browser eval <tabId> "<js>"` for targeted read-only DOM extraction when a snapshot is overkill.
    """
}
