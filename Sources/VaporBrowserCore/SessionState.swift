import Foundation

/// Immutable snapshot of a browser tab's state inside `BrowserSessionLedger`.
public struct TabRecord: Codable, Equatable, Sendable {
    public let tabId: String
    public let profile: String
    public var url: String
    public var title: String
    public var epoch: UInt64
    public var knownRefs: Set<String>

    public init(
        tabId: String,
        profile: String,
        url: String,
        title: String = "",
        epoch: UInt64 = 0,
        knownRefs: Set<String> = []
    ) {
        self.tabId = tabId
        self.profile = profile
        self.url = url
        self.title = title
        self.epoch = epoch
        self.knownRefs = knownRefs
    }
}

/// Errors enforcing the formal safety invariants of `BrowserSessionLedger`.
public enum SessionError: Error, Equatable, LocalizedError, Sendable {
    case invalidProfile(String)
    case duplicateTab(tabId: String)
    case tabNotFound(tabId: String)
    case tabClosed(tabId: String)
    case profileMismatch(tabId: String, expectedProfile: String, actualProfile: String)
    case staleEpoch(tabId: String, expectedEpoch: UInt64, currentEpoch: UInt64)
    case unknownRef(tabId: String, ref: String, currentEpoch: UInt64)

    public var errorDescription: String? {
        switch self {
        case .invalidProfile(let reason):
            return "Invalid profile: \(reason)"
        case .duplicateTab(let tabId):
            return "Tab '\(tabId)' already exists."
        case .tabNotFound(let tabId):
            return "Tab '\(tabId)' does not exist."
        case .tabClosed(let tabId):
            return "Tab '\(tabId)' is closed and cannot be used."
        case .profileMismatch(let tabId, let expectedProfile, let actualProfile):
            return "Profile isolation violation: tab '\(tabId)' belongs to profile '\(actualProfile)', not '\(expectedProfile)'."
        case .staleEpoch(let tabId, let expectedEpoch, let currentEpoch):
            return "Stale snapshot epoch for tab '\(tabId)' (expected epoch \(expectedEpoch), current epoch is \(currentEpoch)). Call browser_snapshot to get fresh refs before acting."
        case .unknownRef(let tabId, let ref, let currentEpoch):
            return "Unknown element ref '\(ref)' for tab '\(tabId)' at epoch \(currentEpoch). Call browser_snapshot to inspect available refs."
        }
    }
}

/// Structured trace event kinds matching `specs/BrowserSession.tla`.
public enum TraceEventKind: String, Codable, Equatable, Sendable {
    case openTab = "open_tab"
    case navigate = "navigate"
    case snapshot = "snapshot"
    case actionOk = "action_ok"
    case actionRejectedStale = "action_rejected_stale"
    case closeTab = "close_tab"
}

/// Structured trace event emitted by `BrowserSessionLedger` for formal trace validation and DST.
public struct TraceEvent: Codable, Equatable, Sendable {
    public let seq: UInt64
    public let kind: TraceEventKind
    public let tabId: String
    public let profile: String
    public let epoch: UInt64
    public let expectedEpoch: UInt64?
    public let ref: String?
    public let refs: [String]?
    public let url: String?
    public let reason: String?

    enum CodingKeys: String, CodingKey {
        case seq = "step"
        case kind = "event"
        case tabId = "tab"
        case profile
        case epoch
        case expectedEpoch = "expected_epoch"
        case ref
        case refs
        case url
        case reason
    }

    public init(
        seq: UInt64,
        kind: TraceEventKind,
        tabId: String,
        profile: String,
        epoch: UInt64,
        expectedEpoch: UInt64? = nil,
        ref: String? = nil,
        refs: [String]? = nil,
        url: String? = nil,
        reason: String? = nil
    ) {
        self.seq = seq
        self.kind = kind
        self.tabId = tabId
        self.profile = profile
        self.epoch = epoch
        self.expectedEpoch = expectedEpoch
        self.ref = ref
        self.refs = refs
        self.url = url
        self.reason = reason
    }
}

/// Pure, zero-I/O state machine enforcing formal browser session invariants:
///
/// - **ProfileIsolation**: Every tab is permanently bound to its creation `profile`;
///   operations on `tabId` never cross profiles.
/// - **MonotonicSnapshotEpoch**: Every `navigate` or `recordSnapshot` increments
///   `tab.epoch` strictly monotonically.
/// - **NoStaleRefAction**: `validateAction(tabId:ref:expectedEpoch:)` rejects closed tabs,
///   unknown refs, or any `expectedEpoch != tab.epoch`.
/// - **TabLifecycleConservation**: Closed tabs are removed from `openTabs`, added to
///   `closedTabs`, and cannot be navigated, snapshotted, or acted on.
public struct BrowserSessionLedger: Sendable, Equatable {
    public private(set) var openTabs: [String: TabRecord] = [:]
    public private(set) var closedTabs: Set<String> = []
    /// Permanent creation-time binding of every tab ID to its normalized profile.
    public private(set) var tabProfiles: [String: String] = [:]
    /// Highest observed epoch for every tab ID (open or closed).
    public private(set) var maxEpochByTab: [String: UInt64] = [:]
    /// Append-only trace of state transitions matching `specs/BrowserSession.tla`.
    public private(set) var trace: [TraceEvent] = []

    /// Whether state transitions are appended to `trace`.
    /// Set to `false` in long-running daemons to prevent unbounded memory growth.
    public let recordTrace: Bool

    private var nextTabNumber: UInt64 = 1
    private var nextEventSeq: UInt64 = 1

    public init(recordTrace: Bool = true) {
        self.recordTrace = recordTrace
    }

    /// Opens a new tab bound permanently to `profile` (or an isolated `"ephemeral:<tabId>"`
    /// identity when `ephemeral == true`).
    @discardableResult
    public mutating func openTab(
        profile rawProfile: String?,
        url: String = "about:blank",
        title: String = "",
        tabId explicitTabId: String? = nil,
        ephemeral: Bool = false
    ) throws -> TabRecord {
        if ephemeral {
            if let rawProfile, !rawProfile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SessionError.invalidProfile(
                    "Cannot specify both 'profile' ('\(rawProfile)') and 'ephemeral: true'; they are mutually exclusive."
                )
            }
        }

        let preValidatedProfile: String?
        if ephemeral {
            preValidatedProfile = nil
        } else {
            do {
                preValidatedProfile = try StoreId.normalizeProfile(rawProfile)
            } catch let err as StoreIdError {
                throw SessionError.invalidProfile(err.localizedDescription)
            }
        }

        let tabId: String
        if let explicitTabId {
            guard openTabs[explicitTabId] == nil && !closedTabs.contains(explicitTabId) else {
                throw SessionError.duplicateTab(tabId: explicitTabId)
            }
            tabId = explicitTabId
        } else {
            var candidate = "tab_\(nextTabNumber)"
            while openTabs[candidate] != nil || closedTabs.contains(candidate) {
                nextTabNumber += 1
                candidate = "tab_\(nextTabNumber)"
            }
            nextTabNumber += 1
            tabId = candidate
        }

        let profile = preValidatedProfile ?? "ephemeral:\(tabId)"

        let record = TabRecord(
            tabId: tabId,
            profile: profile,
            url: url,
            title: title,
            epoch: 0,
            knownRefs: []
        )
        openTabs[tabId] = record
        tabProfiles[tabId] = profile
        maxEpochByTab[tabId] = 0

        appendTrace(
            kind: .openTab,
            tabId: tabId,
            profile: profile,
            epoch: 0,
            url: url
        )
        return record
    }

    /// Convenience overload matching `(url:profile:ephemeral:)` parameter order.
    @discardableResult
    public mutating func openTab(
        url: String,
        profile: String? = nil,
        ephemeral: Bool = false
    ) throws -> TabRecord {
        try openTab(profile: profile, url: url, title: "", tabId: nil, ephemeral: ephemeral)
    }

    /// Navigates an open tab to `url`, strictly incrementing `tab.epoch` and invalidating
    /// all previously captured element refs.
    @discardableResult
    public mutating func navigate(
        tabId: String,
        url: String,
        expectedProfile: String? = nil
    ) throws -> TabRecord {
        var record = try requireOpenTab(tabId: tabId, expectedProfile: expectedProfile)
        record.url = url
        record.epoch += 1
        record.knownRefs = []
        openTabs[tabId] = record
        maxEpochByTab[tabId] = record.epoch

        appendTrace(
            kind: .navigate,
            tabId: tabId,
            profile: record.profile,
            epoch: record.epoch,
            url: url
        )
        return record
    }

    /// Records a newly captured DOM snapshot for an open tab, strictly incrementing `tab.epoch`
    /// and updating `knownRefs`.
    @discardableResult
    public mutating func recordSnapshot(
        tabId: String,
        url: String,
        title: String,
        refs: [String],
        expectedProfile: String? = nil
    ) throws -> TabRecord {
        var record = try requireOpenTab(tabId: tabId, expectedProfile: expectedProfile)
        record.url = url
        record.title = title
        record.epoch += 1
        record.knownRefs = Set(refs.compactMap { SnapshotRef.parse($0) ?? $0 })
        openTabs[tabId] = record
        maxEpochByTab[tabId] = record.epoch

        appendTrace(
            kind: .snapshot,
            tabId: tabId,
            profile: record.profile,
            epoch: record.epoch,
            refs: Array(record.knownRefs).sorted(),
            url: url
        )
        return record
    }

    /// Validates an action targeting `(tabId, ref)` captured at `expectedEpoch`.
    ///
    /// Rejects closed tabs, unknown tabs, profile mismatches, stale epochs, and unknown refs.
    /// Emits `action_ok` on success and `action_rejected_stale` when rejected due to stale
    /// epoch or unknown ref.
    @discardableResult
    public mutating func validateAction(
        tabId: String,
        ref: String,
        expectedEpoch: UInt64,
        expectedProfile: String? = nil
    ) throws -> TabRecord {
        if closedTabs.contains(tabId) {
            let boundProfile = tabProfiles[tabId] ?? StoreId.defaultProfile
            let lastEpoch = maxEpochByTab[tabId] ?? 0
            appendTrace(
                kind: .actionRejectedStale,
                tabId: tabId,
                profile: boundProfile,
                epoch: lastEpoch,
                expectedEpoch: expectedEpoch,
                ref: ref,
                reason: "tab_closed"
            )
            throw SessionError.tabClosed(tabId: tabId)
        }

        let record = try requireOpenTab(tabId: tabId, expectedProfile: expectedProfile)
        let canonicalRef = SnapshotRef.parse(ref) ?? ref

        guard expectedEpoch == record.epoch else {
            appendTrace(
                kind: .actionRejectedStale,
                tabId: tabId,
                profile: record.profile,
                epoch: record.epoch,
                expectedEpoch: expectedEpoch,
                ref: canonicalRef,
                reason: "stale_epoch"
            )
            throw SessionError.staleEpoch(
                tabId: tabId,
                expectedEpoch: expectedEpoch,
                currentEpoch: record.epoch
            )
        }

        guard record.knownRefs.contains(canonicalRef) else {
            appendTrace(
                kind: .actionRejectedStale,
                tabId: tabId,
                profile: record.profile,
                epoch: record.epoch,
                expectedEpoch: expectedEpoch,
                ref: canonicalRef,
                reason: "unknown_ref"
            )
            throw SessionError.unknownRef(
                tabId: tabId,
                ref: canonicalRef,
                currentEpoch: record.epoch
            )
        }

        appendTrace(
            kind: .actionOk,
            tabId: tabId,
            profile: record.profile,
            epoch: record.epoch,
            expectedEpoch: expectedEpoch,
            ref: canonicalRef
        )
        return record
    }

    /// Closes an open tab, removing it from `openTabs` and recording it in `closedTabs`.
    @discardableResult
    public mutating func closeTab(
        tabId: String,
        expectedProfile: String? = nil
    ) throws -> TabRecord {
        let record = try requireOpenTab(tabId: tabId, expectedProfile: expectedProfile)
        openTabs.removeValue(forKey: tabId)
        closedTabs.insert(tabId)

        appendTrace(
            kind: .closeTab,
            tabId: tabId,
            profile: record.profile,
            epoch: record.epoch
        )
        return record
    }

    /// Returns currently open tabs (optionally filtered by profile), sorted deterministically by `tabId`.
    public func listTabs(profile rawProfile: String? = nil) -> [TabRecord] {
        let filterProfile: String?
        if let rawProfile {
            if StoreId.isEphemeralProfile(rawProfile) {
                filterProfile = rawProfile.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                filterProfile = try? StoreId.normalizeProfile(rawProfile)
            }
        } else {
            filterProfile = nil
        }
        return openTabs.values
            .filter { filterProfile == nil || $0.profile == filterProfile }
            .sorted { $0.tabId < $1.tabId }
    }

    /// Returns an open tab record by ID if present.
    public func tab(for tabId: String) -> TabRecord? {
        openTabs[tabId]
    }

    /// Verifies all formal invariants on the current ledger state and trace.
    /// Returns an empty array when every invariant holds.
    public func checkInvariants() -> [String] {
        var violations: [String] = []

        // 1. TabLifecycleConservation: openTabs and closedTabs must be disjoint,
        // and their union must equal tabProfiles.keys.
        for tabId in openTabs.keys where closedTabs.contains(tabId) {
            violations.append("TabLifecycleConservation: tab '\(tabId)' is both open and closed")
        }
        let allKnown = Set(openTabs.keys).union(closedTabs)
        let profileKeys = Set(tabProfiles.keys)
        if allKnown != profileKeys {
            violations.append("TabLifecycleConservation: tabProfiles keys mismatch open ∪ closed")
        }

        // 2. ProfileIsolation: every open tab matches its immutable creation profile,
        // and every trace event for a tab matches its creation profile.
        for (tabId, record) in openTabs {
            if tabProfiles[tabId] != record.profile {
                violations.append("ProfileIsolation: open tab '\(tabId)' profile '\(record.profile)' != bound '\(tabProfiles[tabId] ?? "nil")'")
            }
        }

        // 3. MonotonicSnapshotEpoch + NoStaleRefAction over the full trace.
        var seenEpoch: [String: UInt64] = [:]
        var seenClosed: Set<String> = []
        for event in trace {
            if let bound = tabProfiles[event.tabId], event.profile != bound {
                violations.append("ProfileIsolation: trace seq \(event.seq) tab '\(event.tabId)' profile '\(event.profile)' != '\(bound)'")
            }

            switch event.kind {
            case .openTab:
                if seenEpoch[event.tabId] != nil {
                    violations.append("TabLifecycleConservation: duplicate open_tab for '\(event.tabId)' at seq \(event.seq)")
                }
                seenEpoch[event.tabId] = event.epoch
            case .navigate, .snapshot:
                if seenClosed.contains(event.tabId) {
                    violations.append("TabLifecycleConservation: \(event.kind.rawValue) on closed tab '\(event.tabId)' at seq \(event.seq)")
                }
                if let prev = seenEpoch[event.tabId], event.epoch <= prev {
                    violations.append("MonotonicSnapshotEpoch: \(event.kind.rawValue) on '\(event.tabId)' did not strictly increase (\(prev) -> \(event.epoch)) at seq \(event.seq)")
                }
                seenEpoch[event.tabId] = event.epoch
            case .actionOk:
                if seenClosed.contains(event.tabId) {
                    violations.append("NoStaleRefAction: action_ok on closed tab '\(event.tabId)' at seq \(event.seq)")
                }
                if let expected = event.expectedEpoch, expected != event.epoch {
                    violations.append("NoStaleRefAction: action_ok with expectedEpoch \(expected) != epoch \(event.epoch) at seq \(event.seq)")
                }
                if let prev = seenEpoch[event.tabId], event.epoch != prev {
                    violations.append("NoStaleRefAction: action_ok epoch \(event.epoch) != current \(prev) at seq \(event.seq)")
                }
            case .actionRejectedStale:
                break
            case .closeTab:
                if seenClosed.contains(event.tabId) {
                    violations.append("TabLifecycleConservation: duplicate close_tab for '\(event.tabId)' at seq \(event.seq)")
                }
                seenClosed.insert(event.tabId)
            }
        }

        return violations
    }

    /// Exports the recorded trace as deterministic JSONL (sorted keys, one JSON object per line).
    public func exportTraceJSONL() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines: [String] = try trace.map { event in
            let data = try encoder.encode(event)
            return String(decoding: data, as: UTF8.self)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    private func requireOpenTab(tabId: String, expectedProfile: String?) throws -> TabRecord {
        if closedTabs.contains(tabId) {
            throw SessionError.tabClosed(tabId: tabId)
        }
        guard let record = openTabs[tabId] else {
            throw SessionError.tabNotFound(tabId: tabId)
        }
        if let expectedProfile {
            let normalizedExpected: String
            if StoreId.isEphemeralProfile(expectedProfile) {
                normalizedExpected = expectedProfile.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                do {
                    normalizedExpected = try StoreId.normalizeProfile(expectedProfile)
                } catch let err as StoreIdError {
                    throw SessionError.invalidProfile(err.localizedDescription)
                }
            }
            if record.profile != normalizedExpected {
                throw SessionError.profileMismatch(
                    tabId: tabId,
                    expectedProfile: normalizedExpected,
                    actualProfile: record.profile
                )
            }
        }
        return record
    }

    private mutating func appendTrace(
        kind: TraceEventKind,
        tabId: String,
        profile: String,
        epoch: UInt64,
        expectedEpoch: UInt64? = nil,
        ref: String? = nil,
        refs: [String]? = nil,
        url: String? = nil,
        reason: String? = nil
    ) {
        guard recordTrace else { return }
        let event = TraceEvent(
            seq: nextEventSeq,
            kind: kind,
            tabId: tabId,
            profile: profile,
            epoch: epoch,
            expectedEpoch: expectedEpoch,
            ref: ref,
            refs: refs,
            url: url,
            reason: reason
        )
        nextEventSeq += 1
        trace.append(event)
    }
}
