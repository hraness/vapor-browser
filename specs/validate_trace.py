#!/usr/bin/env python3
"""
Zero-dependency trace validator for vapor-browser's `BrowserSession.tla` specification.

Reads a JSONL file of session trace events emitted by `vapor-browser` / DST
and verifies every step against the `BrowserSession.tla` transition relation and
safety invariants:
  - TypeOK
  - ProfileIsolation
  - MonotonicEpoch
  - NoStaleRefAction
  - ClosedTabImmutable

Usage:
  python3 specs/validate_trace.py path/to/trace.jsonl
  python3 specs/validate_trace.py --self-test
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable

VALID_EVENTS = frozenset(
    {
        "open_tab",
        "navigate",
        "snapshot",
        "action_ok",
        "action_rejected_stale",
        "action_rejected_closed",
        "close_tab",
    }
)


class TraceViolation(Exception):
    """Raised when a trace step violates the TLA+ spec or a safety invariant."""

    def __init__(self, step: Any, invariant: str, detail: str) -> None:
        self.step = step
        self.invariant = invariant
        self.detail = detail
        super().__init__(f"step {step}: invariant {invariant} violated: {detail}")


@dataclass
class ValidatorState:
    last_step: int = -1
    open_tabs: dict[str, str] = field(default_factory=dict)
    tab_epoch: dict[str, int] = field(default_factory=dict)
    tab_refs: dict[str, frozenset[str]] = field(default_factory=dict)
    closed_tabs: set[str] = field(default_factory=set)
    seen_profiles: dict[str, str] = field(default_factory=dict)


def _is_nonneg_int(val: Any) -> bool:
    return isinstance(val, int) and not isinstance(val, bool) and val >= 0


def _is_nonempty_str(val: Any) -> bool:
    return isinstance(val, str) and len(val) > 0


def _check_profile_if_present(
    state: ValidatorState, step: int, tab: str, event: dict[str, Any]
) -> None:
    if "profile" not in event or event["profile"] is None:
        return
    profile = event["profile"]
    if not _is_nonempty_str(profile):
        raise TraceViolation(step, "TypeOK", f"profile must be non-empty string, got {profile!r}")
    if tab in state.open_tabs and state.open_tabs[tab] != profile:
        raise TraceViolation(
            step,
            "ProfileIsolation",
            f"tab {tab!r} profile mutated from {state.open_tabs[tab]!r} to {profile!r}",
        )
    if tab in state.seen_profiles and state.seen_profiles[tab] != profile:
        raise TraceViolation(
            step,
            "ProfileIsolation",
            f"tab {tab!r} profile changed from historical {state.seen_profiles[tab]!r} to {profile!r}",
        )


def _check_post_invariants(state: ValidatorState, step: int) -> None:
    overlap = set(state.open_tabs.keys()) & state.closed_tabs
    if overlap:
        raise TraceViolation(
            step,
            "ProfileIsolation",
            f"open_tabs and closed_tabs overlap: {sorted(overlap)}",
        )
    for tab in state.closed_tabs:
        if state.tab_refs.get(tab, frozenset()):
            raise TraceViolation(
                step,
                "ClosedTabImmutable",
                f"closed tab {tab!r} still has active refs",
            )


def validate_step(state: ValidatorState, event: dict[str, Any], line_no: int) -> None:
    if not isinstance(event, dict):
        raise TraceViolation(line_no, "TypeOK", "event must be a JSON object")

    step = event.get("step", line_no)
    if not _is_nonneg_int(step):
        raise TraceViolation(step, "TypeOK", f"step must be non-negative int, got {step!r}")
    if step <= state.last_step:
        raise TraceViolation(
            step, "TypeOK", f"step must strictly increase (last={state.last_step}, got={step})"
        )
    state.last_step = step

    kind = event.get("event")
    if kind not in VALID_EVENTS:
        raise TraceViolation(step, "TypeOK", f"unknown event type {kind!r}")

    tab = event.get("tab")
    if not _is_nonempty_str(tab):
        raise TraceViolation(step, "TypeOK", f"tab must be non-empty string, got {tab!r}")

    if kind == "open_tab":
        profile = event.get("profile")
        if not _is_nonempty_str(profile):
            raise TraceViolation(step, "TypeOK", f"open_tab requires non-empty profile, got {profile!r}")
        if tab in state.closed_tabs:
            raise TraceViolation(
                step,
                "ClosedTabImmutable",
                f"cannot reopen closed tab {tab!r}",
            )
        if tab in state.open_tabs:
            if state.open_tabs[tab] != profile:
                raise TraceViolation(
                    step,
                    "ProfileIsolation",
                    f"tab {tab!r} already open under profile {state.open_tabs[tab]!r}; cannot rebind to {profile!r}",
                )
            raise TraceViolation(
                step,
                "ProfileIsolation",
                f"tab {tab!r} is already open",
            )
        epoch = event.get("epoch", 0)
        if not _is_nonneg_int(epoch):
            raise TraceViolation(step, "TypeOK", f"epoch must be non-negative int, got {epoch!r}")
        prev_epoch = state.tab_epoch.get(tab, 0)
        if epoch < prev_epoch:
            raise TraceViolation(
                step,
                "MonotonicEpoch",
                f"tab {tab!r} epoch regressed from {prev_epoch} to {epoch}",
            )
        state.open_tabs[tab] = profile
        state.seen_profiles[tab] = profile
        state.tab_epoch[tab] = epoch
        state.tab_refs[tab] = frozenset()

    elif kind == "navigate":
        if tab in state.closed_tabs:
            raise TraceViolation(
                step, "ClosedTabImmutable", f"cannot navigate closed tab {tab!r}"
            )
        if tab not in state.open_tabs:
            raise TraceViolation(
                step, "TypeOK", f"cannot navigate unopened tab {tab!r}"
            )
        _check_profile_if_present(state, step, tab, event)
        epoch = event.get("epoch")
        if not _is_nonneg_int(epoch):
            raise TraceViolation(step, "TypeOK", f"navigate requires non-negative int epoch, got {epoch!r}")
        prev_epoch = state.tab_epoch[tab]
        if epoch <= prev_epoch:
            raise TraceViolation(
                step,
                "MonotonicEpoch",
                f"navigate on tab {tab!r} must strictly increase epoch (prev={prev_epoch}, got={epoch})",
            )
        state.tab_epoch[tab] = epoch
        state.tab_refs[tab] = frozenset()

    elif kind == "snapshot":
        if tab in state.closed_tabs:
            raise TraceViolation(
                step, "ClosedTabImmutable", f"cannot snapshot closed tab {tab!r}"
            )
        if tab not in state.open_tabs:
            raise TraceViolation(
                step, "TypeOK", f"cannot snapshot unopened tab {tab!r}"
            )
        _check_profile_if_present(state, step, tab, event)
        epoch = event.get("epoch")
        if not _is_nonneg_int(epoch):
            raise TraceViolation(step, "TypeOK", f"snapshot requires non-negative int epoch, got {epoch!r}")
        prev_epoch = state.tab_epoch[tab]
        if epoch <= prev_epoch:
            raise TraceViolation(
                step,
                "MonotonicEpoch",
                f"snapshot on tab {tab!r} must strictly increase epoch (prev={prev_epoch}, got={epoch})",
            )
        refs = event.get("refs")
        if not isinstance(refs, list) or not all(_is_nonempty_str(r) for r in refs):
            raise TraceViolation(step, "TypeOK", f"snapshot refs must be list of non-empty strings, got {refs!r}")
        state.tab_epoch[tab] = epoch
        state.tab_refs[tab] = frozenset(refs)

    elif kind == "action_ok":
        if tab in state.closed_tabs:
            raise TraceViolation(
                step, "ClosedTabImmutable", f"action_ok succeeded on closed tab {tab!r}"
            )
        if tab not in state.open_tabs:
            raise TraceViolation(
                step, "NoStaleRefAction", f"action_ok succeeded on unopened tab {tab!r}"
            )
        _check_profile_if_present(state, step, tab, event)
        ref = event.get("ref")
        if not _is_nonempty_str(ref):
            raise TraceViolation(step, "TypeOK", f"action_ok requires non-empty ref, got {ref!r}")
        expected_epoch = event.get("expected_epoch")
        if not _is_nonneg_int(expected_epoch):
            raise TraceViolation(
                step, "TypeOK", f"action_ok requires non-negative int expected_epoch, got {expected_epoch!r}"
            )
        cur_epoch = state.tab_epoch[tab]
        if expected_epoch != cur_epoch:
            raise TraceViolation(
                step,
                "NoStaleRefAction",
                f"action_ok on tab {tab!r} accepted stale epoch {expected_epoch} (current={cur_epoch})",
            )
        cur_refs = state.tab_refs[tab]
        if ref not in cur_refs:
            raise TraceViolation(
                step,
                "NoStaleRefAction",
                f"action_ok on tab {tab!r} accepted unknown ref {ref!r} (current refs={sorted(cur_refs)})",
            )

    elif kind in ("action_rejected_stale", "action_rejected_closed"):
        ref = event.get("ref")
        if not _is_nonempty_str(ref):
            raise TraceViolation(step, "TypeOK", f"{kind} requires non-empty ref, got {ref!r}")
        expected_epoch = event.get("expected_epoch")
        if not _is_nonneg_int(expected_epoch):
            raise TraceViolation(
                step, "TypeOK", f"{kind} requires non-negative int expected_epoch, got {expected_epoch!r}"
            )
        # Rejection is valid iff at least one validity condition fails.
        is_valid_action = (
            tab in state.open_tabs
            and expected_epoch == state.tab_epoch.get(tab)
            and ref in state.tab_refs.get(tab, frozenset())
        )
        if is_valid_action:
            raise TraceViolation(
                step,
                "NoStaleRefAction",
                f"{kind} rejected a valid fresh ref {ref!r} at current epoch {expected_epoch} on open tab {tab!r}",
            )

    elif kind == "close_tab":
        if tab in state.closed_tabs:
            raise TraceViolation(
                step, "ClosedTabImmutable", f"cannot close already-closed tab {tab!r}"
            )
        if tab not in state.open_tabs:
            raise TraceViolation(
                step, "TypeOK", f"cannot close unopened tab {tab!r}"
            )
        _check_profile_if_present(state, step, tab, event)
        del state.open_tabs[tab]
        state.closed_tabs.add(tab)
        state.tab_refs[tab] = frozenset()

    _check_post_invariants(state, step)


def validate_events(events: Iterable[dict[str, Any]]) -> int:
    state = ValidatorState()
    count = 0
    for idx, event in enumerate(events, start=1):
        validate_step(state, event, idx)
        count += 1
    return count


def validate_file(path: Path) -> int:
    events: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8") as fh:
        for line_no, raw in enumerate(fh, start=1):
            stripped = raw.strip()
            if not stripped:
                continue
            try:
                obj = json.loads(stripped)
            except json.JSONDecodeError as exc:
                raise TraceViolation(line_no, "TypeOK", f"invalid JSON: {exc}") from exc
            events.append(obj)
    return validate_events(events)


def _run_self_test() -> None:
    # 1. Valid multi-profile trace exercising all actions and safe rejections.
    valid_trace = [
        {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
        {"step": 2, "event": "open_tab", "tab": "t2", "profile": "personal"},
        {"step": 3, "event": "navigate", "tab": "t1", "profile": "work", "epoch": 1},
        {"step": 4, "event": "snapshot", "tab": "t1", "profile": "work", "epoch": 2, "refs": ["@e1", "@e2"]},
        {"step": 5, "event": "action_ok", "tab": "t1", "profile": "work", "ref": "@e1", "expected_epoch": 2},
        # Stale epoch rejected
        {"step": 6, "event": "action_rejected_stale", "tab": "t1", "ref": "@e1", "expected_epoch": 1},
        # Unknown ref rejected
        {"step": 7, "event": "action_rejected_stale", "tab": "t1", "ref": "@e9", "expected_epoch": 2},
        # Navigate invalidates prior refs
        {"step": 8, "event": "navigate", "tab": "t1", "epoch": 3},
        {"step": 9, "event": "action_rejected_stale", "tab": "t1", "ref": "@e1", "expected_epoch": 3},
        # Independent profile t2 unaffected
        {"step": 10, "event": "snapshot", "tab": "t2", "profile": "personal", "epoch": 1, "refs": ["@e1"]},
        {"step": 11, "event": "action_ok", "tab": "t2", "profile": "personal", "ref": "@e1", "expected_epoch": 1},
        # Close t1 and verify post-close rejection
        {"step": 12, "event": "close_tab", "tab": "t1", "profile": "work"},
        {"step": 13, "event": "action_rejected_stale", "tab": "t1", "ref": "@e1", "expected_epoch": 3},
    ]
    count = validate_events(valid_trace)
    assert count == len(valid_trace), f"expected {len(valid_trace)} steps, got {count}"

    # 2. Injected violations — each must fail with the expected invariant.
    negative_cases: list[tuple[str, str, list[dict[str, Any]]]] = [
        (
            "profile mutation on open tab",
            "ProfileIsolation",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "navigate", "tab": "t1", "profile": "personal", "epoch": 1},
            ],
        ),
        (
            "duplicate open_tab rebinding profile",
            "ProfileIsolation",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "open_tab", "tab": "t1", "profile": "personal"},
            ],
        ),
        (
            "epoch regression on navigate",
            "MonotonicEpoch",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "navigate", "tab": "t1", "epoch": 2},
                {"step": 3, "event": "navigate", "tab": "t1", "epoch": 1},
            ],
        ),
        (
            "non-increasing epoch on snapshot",
            "MonotonicEpoch",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "navigate", "tab": "t1", "epoch": 1},
                {"step": 3, "event": "snapshot", "tab": "t1", "epoch": 1, "refs": ["@e1"]},
            ],
        ),
        (
            "stale-epoch ref acceptance",
            "NoStaleRefAction",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "snapshot", "tab": "t1", "epoch": 1, "refs": ["@e1"]},
                {"step": 3, "event": "navigate", "tab": "t1", "epoch": 2},
                {"step": 4, "event": "action_ok", "tab": "t1", "ref": "@e1", "expected_epoch": 1},
            ],
        ),
        (
            "unknown-ref acceptance at current epoch",
            "NoStaleRefAction",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "snapshot", "tab": "t1", "epoch": 1, "refs": ["@e1"]},
                {"step": 3, "event": "action_ok", "tab": "t1", "ref": "@e2", "expected_epoch": 1},
            ],
        ),
        (
            "acting on closed tab",
            "ClosedTabImmutable",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "snapshot", "tab": "t1", "epoch": 1, "refs": ["@e1"]},
                {"step": 3, "event": "close_tab", "tab": "t1"},
                {"step": 4, "event": "action_ok", "tab": "t1", "ref": "@e1", "expected_epoch": 1},
            ],
        ),
        (
            "navigating closed tab",
            "ClosedTabImmutable",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "close_tab", "tab": "t1"},
                {"step": 3, "event": "navigate", "tab": "t1", "epoch": 1},
            ],
        ),
        (
            "reopening closed tab",
            "ClosedTabImmutable",
            [
                {"step": 1, "event": "open_tab", "tab": "t1", "profile": "work"},
                {"step": 2, "event": "close_tab", "tab": "t1"},
                {"step": 3, "event": "open_tab", "tab": "t1", "profile": "work"},
            ],
        ),
    ]

    for name, expected_inv, trace in negative_cases:
        try:
            validate_events(trace)
        except TraceViolation as exc:
            if exc.invariant != expected_inv:
                raise AssertionError(
                    f"case '{name}': expected {expected_inv}, got {exc.invariant}: {exc}"
                ) from exc
        else:
            raise AssertionError(f"case '{name}': expected {expected_inv} violation, but trace passed")

    print(
        f"self-test passed: 1 valid trace ({count} steps) and "
        f"{len(negative_cases)} injected violation cases verified."
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate vapor-browser JSONL traces against BrowserSession.tla."
    )
    parser.add_argument("trace", nargs="?", type=Path, help="Path to JSONL trace file")
    parser.add_argument("--self-test", action="store_true", help="Run built-in positive/negative self-tests")
    args = parser.parse_args(argv)

    if args.self_test:
        _run_self_test()
        return 0

    if args.trace is None:
        parser.error("provide a trace path or pass --self-test")

    try:
        count = validate_file(args.trace)
    except TraceViolation as exc:
        print(f"TRACE VIOLATION: {exc}", file=sys.stderr)
        return 1

    print(f"OK: validated {count} trace steps in {args.trace}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
