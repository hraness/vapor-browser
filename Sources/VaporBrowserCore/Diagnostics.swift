import Foundation

/// Category of passive diagnostic event captured from a browser tab.
public enum DiagnosticKind: String, Codable, Equatable, Hashable, Sendable {
    case consoleError = "console_error"
    case consoleWarn = "console_warn"
    case pageError = "page_error"
    case networkError = "network_error"
    case dialog = "dialog"
}

/// A single diagnostic event recorded from a tab (console error/warning, uncaught error, failed network request, or JS dialog).
public struct DiagnosticEntry: Codable, Equatable, Hashable, Sendable {
    public let timestampMs: UInt64
    public let kind: DiagnosticKind
    public let message: String
    public let url: String?
    public let status: Int?

    public init(
        timestampMs: UInt64,
        kind: DiagnosticKind,
        message: String,
        url: String? = nil,
        status: Int? = nil
    ) {
        self.timestampMs = timestampMs
        self.kind = kind
        self.message = message
        self.url = url
        self.status = status
    }
}

/// Pure, bounded FIFO ring buffer storing recent `DiagnosticEntry` events for a tab.
/// Evicts the oldest entry when appending beyond `capacity`.
public struct TabDiagnosticBuffer: Equatable, Sendable {
    public let capacity: Int
    private var storage: [DiagnosticEntry] = []

    public init(capacity: Int = 100) {
        self.capacity = max(1, capacity)
    }

    /// Appends a new diagnostic entry, evicting the oldest entry if at capacity.
    public mutating func append(_ entry: DiagnosticEntry) {
        if storage.count >= capacity {
            let overflow = storage.count - capacity + 1
            storage.removeFirst(overflow)
        }
        storage.append(entry)
    }

    /// Returns all buffered diagnostic entries in chronological (FIFO) order.
    public func entries() -> [DiagnosticEntry] {
        storage
    }

    /// Returns the number of error-severity entries (`consoleError`, `pageError`, `networkError`).
    public func errorCount() -> Int {
        storage.reduce(into: 0) { count, entry in
            switch entry.kind {
            case .consoleError, .pageError, .networkError:
                count += 1
            case .consoleWarn, .dialog:
                break
            }
        }
    }

    /// Removes all buffered entries.
    public mutating func clear() {
        storage.removeAll(keepingCapacity: true)
    }

    /// Returns `nil` when empty, or a concise single-line summary such as
    /// `"! 2 console errors · 1 failed request"`.
    public func summaryLine() -> String? {
        guard !storage.isEmpty else { return nil }

        var consoleErrors = 0
        var consoleWarns = 0
        var pageErrors = 0
        var networkErrors = 0
        var dialogs = 0

        for entry in storage {
            switch entry.kind {
            case .consoleError: consoleErrors += 1
            case .consoleWarn: consoleWarns += 1
            case .pageError: pageErrors += 1
            case .networkError: networkErrors += 1
            case .dialog: dialogs += 1
            }
        }

        var parts: [String] = []
        if consoleErrors > 0 {
            parts.append("\(consoleErrors) console \(consoleErrors == 1 ? "error" : "errors")")
        }
        if pageErrors > 0 {
            parts.append("\(pageErrors) page \(pageErrors == 1 ? "error" : "errors")")
        }
        if networkErrors > 0 {
            parts.append("\(networkErrors) failed \(networkErrors == 1 ? "request" : "requests")")
        }
        if consoleWarns > 0 {
            parts.append("\(consoleWarns) console \(consoleWarns == 1 ? "warning" : "warnings")")
        }
        if dialogs > 0 {
            parts.append("\(dialogs) \(dialogs == 1 ? "dialog" : "dialogs")")
        }

        return "! " + parts.joined(separator: " · ")
    }
}

/// Defensive `.atDocumentStart` user script that passively captures console errors/warnings,
/// uncaught page errors, unhandled promise rejections, and failed `fetch`/`XMLHttpRequest` calls,
/// forwarding `{ kind, message, url, status }` to `window.webkit.messageHandlers.vaporDiag`.
public let diagnosticsUserScriptJS: String = """
(() => {
  if (window.__vaporDiagInstalled) return;
  window.__vaporDiagInstalled = true;

  const MAX_LEN = 500;
  const safeStr = (v) => {
    try {
      if (typeof v === 'string') return v.slice(0, MAX_LEN);
      if (v instanceof Error) return ((v.name || 'Error') + ': ' + (v.message || '')).slice(0, MAX_LEN);
      if (v === null || v === undefined) return String(v);
      const s = JSON.stringify(v);
      return (typeof s === 'string' ? s : String(v)).slice(0, MAX_LEN);
    } catch (_) {
      try { return String(v).slice(0, MAX_LEN); } catch (__) { return '[unserializable]'; }
    }
  };
  const fmtArgs = (args) => {
    try { return Array.prototype.map.call(args, safeStr).join(' ').slice(0, MAX_LEN); }
    catch (_) { return ''; }
  };
  const emit = (kind, message, url, status) => {
    try {
      const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vaporDiag;
      if (h && typeof h.postMessage === 'function') {
        h.postMessage({
          kind,
          message: safeStr(message),
          url: typeof url === 'string' && url ? url.slice(0, MAX_LEN) : null,
          status: typeof status === 'number' ? status : null
        });
      }
    } catch (_) {}
  };

  if (typeof console !== 'undefined') {
    const origError = console.error;
    if (typeof origError === 'function') {
      console.error = function(...args) {
        emit('console_error', fmtArgs(args), window.location ? window.location.href : null, null);
        return origError.apply(this, args);
      };
    }
    const origWarn = console.warn;
    if (typeof origWarn === 'function') {
      console.warn = function(...args) {
        emit('console_warn', fmtArgs(args), window.location ? window.location.href : null, null);
        return origWarn.apply(this, args);
      };
    }
  }

  window.addEventListener('error', (ev) => {
    const msg = (ev && (ev.message || (ev.error && ev.error.message))) || 'Script error';
    const url = (ev && ev.filename) || (window.location ? window.location.href : null);
    emit('page_error', msg, url, null);
  });

  window.addEventListener('unhandledrejection', (ev) => {
    const reason = ev ? ev.reason : 'Unhandled promise rejection';
    emit('page_error', 'Unhandled rejection: ' + safeStr(reason), window.location ? window.location.href : null, null);
  });

  if (typeof window.fetch === 'function') {
    const origFetch = window.fetch;
    window.fetch = function(input, init) {
      const reqUrl = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : '');
      return origFetch.apply(this, arguments).then(
        (res) => {
          if (res && res.status >= 400) {
            emit('network_error', 'HTTP ' + res.status + ' ' + (res.statusText || ''), res.url || reqUrl, res.status);
          }
          return res;
        },
        (err) => {
          emit('network_error', 'Fetch failed: ' + safeStr(err), reqUrl, null);
          throw err;
        }
      );
    };
  }

  if (typeof window.XMLHttpRequest === 'function' && window.XMLHttpRequest.prototype) {
    const origOpen = window.XMLHttpRequest.prototype.open;
    const origSend = window.XMLHttpRequest.prototype.send;
    window.XMLHttpRequest.prototype.open = function(method, url) {
      try { this.__vaporUrl = typeof url === 'string' ? url : String(url || ''); } catch (_) {}
      return origOpen.apply(this, arguments);
    };
    window.XMLHttpRequest.prototype.send = function() {
      try {
        this.addEventListener('load', () => {
          if (this.status >= 400) {
            emit('network_error', 'XHR HTTP ' + this.status, this.responseURL || this.__vaporUrl || '', this.status);
          }
        });
        this.addEventListener('error', () => {
          emit('network_error', 'XHR network error', this.__vaporUrl || '', null);
        });
      } catch (_) {}
      return origSend.apply(this, arguments);
    };
  }
})();
"""
