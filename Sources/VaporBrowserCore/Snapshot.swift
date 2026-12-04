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

    public init(
        tabId: String,
        profile: String,
        url: String,
        title: String,
        epoch: UInt64,
        elements: [SnapshotElement],
        textPreview: String
    ) {
        self.tabId = tabId
        self.profile = profile
        self.url = url
        self.title = title
        self.epoch = epoch
        self.elements = elements
        self.textPreview = textPreview
    }
}

/// Raw JSON payload returned by `snapshotExtractionJS` inside WebKit.
public struct RawSnapshotPayload: Codable, Equatable, Sendable {
    public let title: String
    public let url: String
    public let textPreview: String
    public let elements: [SnapshotElement]

    public init(
        title: String,
        url: String,
        textPreview: String,
        elements: [SnapshotElement]
    ) {
        self.title = title
        self.url = url
        self.textPreview = textPreview
        self.elements = elements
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

    let preview = sanitizeInlineText(snapshot.textPreview)
    if !preview.isEmpty {
        lines.append("")
        lines.append("Text preview: \(preview)")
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

/// Self-contained JavaScript snippet that walks visible interactive elements,
/// assigns `data-vapor-ref="@eN"`, and returns a JSON string matching `RawSnapshotPayload`.
public let snapshotExtractionJS: String = """
(() => {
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
  const candidates = Array.from(document.querySelectorAll(selector));
  const elements = [];
  let idx = 0;

  for (const el of candidates) {
    if (seen.has(el) || !isVisible(el)) continue;
    seen.add(el);
    idx += 1;
    const ref = '@e' + idx;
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

  const bodyText = document.body ? (document.body.innerText || '') : '';
  const textPreview = bodyText.replace(/\\s+/g, ' ').trim().slice(0, 1000);

  return JSON.stringify({
    title: document.title || '',
    url: window.location ? window.location.href : '',
    textPreview,
    elements
  });
})();
"""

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
