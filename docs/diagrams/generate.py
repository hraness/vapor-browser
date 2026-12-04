#!/usr/bin/env python3
"""Generate dark and light architecture SVG diagrams for vapor-browser.

Pure Python 3 stdlib (zero external dependencies).
Outputs:
  - docs/diagrams/architecture-dark.svg
  - docs/diagrams/architecture-light.svg
"""

from __future__ import annotations

from dataclasses import dataclass
from html import escape
from pathlib import Path

FONT_MONO = "ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace"


@dataclass(frozen=True)
class Theme:
    name: str
    canvas: str
    card: str
    subcard: str
    border: str
    grid: str
    accent: str
    accent_soft: str
    ok: str
    warn: str
    text: str
    muted: str


DARK = Theme(
    name="dark",
    canvas="#121212",
    card="#1c1c1c",
    subcard="#232323",
    border="#343434",
    grid="#1b1b1b",
    accent="#e85d2a",
    accent_soft="#2c1b15",
    ok="#2fa36b",
    warn="#d49b27",
    text="#f2f2f0",
    muted="#a3a39e",
)

LIGHT = Theme(
    name="light",
    canvas="#ededeb",
    card="#ffffff",
    subcard="#e2e2df",
    border="#cfcfca",
    grid="#e3e3e0",
    accent="#e85d2a",
    accent_soft="#fbe9e2",
    ok="#238756",
    warn="#b88214",
    text="#141414",
    muted="#5c5c58",
)


def txt(
    x: float,
    y: float,
    content: str,
    *,
    fill: str,
    size: float = 11,
    weight: str = "400",
    anchor: str = "start",
    letter_spacing: float | None = None,
) -> str:
    extra = f' letter-spacing="{letter_spacing}"' if letter_spacing is not None else ""
    return (
        f'<text x="{x:g}" y="{y:g}" fill="{fill}" font-family="{FONT_MONO}" '
        f'font-size="{size:g}" font-weight="{weight}" text-anchor="{anchor}"{extra}>'
        f"{escape(content)}</text>"
    )


def rect(
    x: float,
    y: float,
    w: float,
    h: float,
    *,
    fill: str,
    stroke: str | None = None,
    stroke_width: float = 1,
    rx: float = 10,
) -> str:
    s = f' stroke="{stroke}" stroke-width="{stroke_width:g}"' if stroke else ' stroke="none"'
    return f'<rect x="{x:g}" y="{y:g}" width="{w:g}" height="{h:g}" rx="{rx:g}" fill="{fill}"{s}/>'


def render_svg(t: Theme) -> str:
    parts: list[str] = [
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 440" '
        'width="960" height="440" role="img" '
        'aria-label="vapor-browser architecture diagram">',
        "  <defs>",
        f'    <pattern id="grid-{t.name}" width="24" height="24" patternUnits="userSpaceOnUse">',
        f'      <path d="M 24 0 L 0 0 0 24" fill="none" stroke="{t.grid}" stroke-width="1"/>',
        "    </pattern>",
        f'    <marker id="arrow-ok-{t.name}" viewBox="0 0 10 10" refX="8" refY="5" '
        'markerWidth="7" markerHeight="7" orient="auto-start-reverse">',
        f'      <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="{t.ok}"/>',
        "    </marker>",
        f'    <marker id="arrow-accent-{t.name}" viewBox="0 0 10 10" refX="8" refY="5" '
        'markerWidth="7" markerHeight="7" orient="auto-start-reverse">',
        f'      <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="{t.accent}"/>',
        "    </marker>",
        f'    <marker id="arrow-muted-{t.name}" viewBox="0 0 10 10" refX="8" refY="5" '
        'markerWidth="7" markerHeight="7" orient="auto-start-reverse">',
        f'      <path d="M 0 1.5 L 8.5 5 L 0 8.5 z" fill="{t.muted}"/>',
        "    </marker>",
        "  </defs>",
        "",
        "  <!-- Canvas & subtle grid -->",
        f'  <rect x="0" y="0" width="960" height="440" fill="{t.canvas}"/>',
        f'  <rect x="0" y="0" width="960" height="440" fill="url(#grid-{t.name})"/>',
        "",
        "  <!-- Header -->",
        f'  <circle cx="30" cy="32" r="4" fill="{t.accent}"/>',
        "  "
        + txt(
            42,
            36,
            "VAPOR-BROWSER ARCHITECTURE  ·  vapor.town",
            fill=t.text,
            size=11,
            weight="700",
            letter_spacing=1.2,
        ),
        "  "
        + rect(756, 20, 180, 24, fill=t.card, stroke=t.border, stroke_width=1, rx=12),
        "  "
        + txt(
            846,
            35.5,
            "macOS WKWebView · MCP",
            fill=t.muted,
            size=10,
            weight="600",
            anchor="middle",
        ),
        "",
        "  <!-- Column 1: Coding Agents (Local or Remote) -->",
        "  " + rect(24, 60, 264, 356, fill=t.card, stroke=t.border, stroke_width=1.25, rx=14),
        "  " + txt(38, 82, "CLIENTS · LOCAL OR REMOTE", fill=t.muted, size=9.5, weight="700", letter_spacing=0.8),
        "  " + txt(38, 101, "Any Coding Agent", fill=t.text, size=13, weight="700"),
        "  " + txt(38, 117, "Share profiles across tools & hosts", fill=t.muted, size=10),
        "",
        "  <!-- Subcard 1A: Supported agents -->",
        "  " + rect(38, 130, 236, 86, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        "  " + txt(50, 148, "SUPPORTED MCP CLIENTS", fill=t.muted, size=9.5, weight="700", letter_spacing=0.6),
        "  " + txt(50, 168, "Claude Code · Codex", fill=t.text, size=10.5, weight="600"),
        "  " + txt(50, 186, "Antigravity · OpenCode", fill=t.text, size=10.5, weight="600"),
        "  " + txt(50, 204, "Cursor · Windsurf · Zed · Goose", fill=t.text, size=10, weight="600"),
        "",
        "  <!-- Subcard 1B: Local stdio transport -->",
        "  " + rect(38, 228, 236, 76, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        "  " + rect(38, 238, 3.5, 56, fill=t.ok, rx=1.75),
        "  " + txt(52, 246, "LOCAL · STDIO MCP", fill=t.ok, size=9.5, weight="700", letter_spacing=0.6),
        "  " + txt(52, 266, "vapor-browser mcp", fill=t.text, size=11, weight="700"),
        "  " + txt(52, 285, "Same Mac · bridges to /mcp", fill=t.muted, size=10),
        "",
        "  <!-- Subcard 1C: Remote Streamable HTTP transport -->",
        "  " + rect(38, 316, 236, 86, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        "  " + rect(38, 326, 3.5, 66, fill=t.accent, rx=1.75),
        "  " + txt(52, 334, "REMOTE · STREAMABLE HTTP", fill=t.accent, size=9.5, weight="700", letter_spacing=0.6),
        "  " + txt(52, 353, "POST /mcp", fill=t.text, size=11, weight="700"),
        "  " + txt(52, 371, "Mac, Linux devbox, or cloud VM", fill=t.muted, size=10),
        "  " + txt(52, 388, "via rex forward or Tailscale", fill=t.muted, size=10),
        "",
        "  <!-- Arrows: Column 1 -> Column 2 -->",
        f'  <path d="M 288 266 L 336 266" fill="none" stroke="{t.ok}" stroke-width="2" '
        f'marker-end="url(#arrow-ok-{t.name})"/>',
        "  " + txt(312, 257, "stdio", fill=t.ok, size=9.5, weight="700", anchor="middle"),
        f'  <path d="M 288 359 L 336 359" fill="none" stroke="{t.accent}" stroke-width="2" '
        f'marker-end="url(#arrow-accent-{t.name})"/>',
        "  " + txt(312, 350, "HTTP", fill=t.accent, size=9.5, weight="700", anchor="middle"),
        "",
        "  <!-- Column 2: macOS Daemon (Accent Highlight) -->",
        "  " + rect(340, 60, 296, 356, fill=t.card, stroke=t.accent, stroke_width=2, rx=14),
        "  " + txt(354, 82, "MACOS DAEMON", fill=t.accent, size=9.5, weight="700", letter_spacing=0.8),
        "  " + txt(354, 101, "vapor-browser serve", fill=t.text, size=13, weight="700"),
        "  " + rect(354, 111, 268, 22, fill=t.accent_soft, stroke=t.accent, stroke_width=1, rx=6),
        "  "
        + txt(
            488,
            125.5,
            "127.0.0.1:7846 · /mcp /rpc /health",
            fill=t.text,
            size=9.5,
            weight="600",
            anchor="middle",
        ),
        "",
        "  <!-- Subcard 2A: Pure BrowserSessionLedger -->",
        "  " + rect(354, 144, 268, 86, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        "  " + txt(366, 162, "TLA+ VERIFIED · 100-SEED DST", fill=t.ok, size=9.5, weight="700", letter_spacing=0.6),
        "  " + txt(366, 181, "BrowserSessionLedger", fill=t.text, size=11.5, weight="700"),
        "  " + txt(366, 199, "Strict profile isolation per tab", fill=t.muted, size=10),
        "  " + txt(366, 216, "Monotonic @eN epochs · stale guard", fill=t.muted, size=10),
        "",
        "  <!-- Subcard 2B: Accessibility / DOM Snapshotter -->",
        "  " + rect(354, 242, 268, 74, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        "  " + txt(366, 260, "ACCESSIBILITY / DOM SNAPSHOTTER", fill=t.accent, size=9.5, weight="700", letter_spacing=0.6),
        "  " + txt(366, 279, "Compact @e1, @e2, ... Tree", fill=t.text, size=11.5, weight="700"),
        "  " + txt(366, 297, "Token-efficient refs + epoch check", fill=t.muted, size=10),
        "",
        "  <!-- Subcard 2C: Interactive Human Handoff -->",
        "  " + rect(354, 328, 268, 74, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        "  " + txt(366, 346, "INTERACTIVE HANDOFF", fill=t.warn, size=9.5, weight="700", letter_spacing=0.6),
        "  " + txt(366, 365, "login <profile>  /  show", fill=t.text, size=11.5, weight="700"),
        "  " + txt(366, 383, "SSO, passkeys, 2FA in native window", fill=t.muted, size=10),
        "",
        "  <!-- Orthogonal Bus Arrows: Column 2 -> Column 3 -->",
        f'  <path d="M 636 266 L 660 266" fill="none" stroke="{t.muted}" stroke-width="1.75"/>',
        f'  <path d="M 660 176 L 660 359" fill="none" stroke="{t.muted}" stroke-width="1.75"/>',
        f'  <path d="M 660 176 L 680 176" fill="none" stroke="{t.muted}" stroke-width="1.75" '
        f'marker-end="url(#arrow-muted-{t.name})"/>',
        f'  <path d="M 660 266 L 680 266" fill="none" stroke="{t.muted}" stroke-width="1.75" '
        f'marker-end="url(#arrow-muted-{t.name})"/>',
        f'  <path d="M 660 359 L 680 359" fill="none" stroke="{t.muted}" stroke-width="1.75" '
        f'marker-end="url(#arrow-muted-{t.name})"/>',
        "",
        "  <!-- Column 3: Isolated Persistent WKWebsiteDataStore Profiles -->",
        "  " + rect(684, 60, 252, 356, fill=t.card, stroke=t.border, stroke_width=1.25, rx=14),
        "  " + txt(698, 82, "NATIVE MACOS WKWEBVIEW", fill=t.ok, size=9.5, weight="700", letter_spacing=0.8),
        "  " + txt(698, 101, "WKWebsiteDataStore", fill=t.text, size=12.5, weight="700"),
        "  " + txt(698, 117, "Zero Chrome profile hacks", fill=t.muted, size=10),
        "",
        "  <!-- Subcard 3A: default / work -->",
        "  " + rect(698, 136, 224, 80, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        f'  <circle cx="711" cy="154" r="4" fill="{t.ok}"/>',
        "  " + txt(722, 158, "default / work", fill=t.text, size=11.5, weight="700"),
        "  " + txt(710, 178, "Shared across all agents", fill=t.muted, size=10),
        "  " + txt(710, 195, "& account rotations", fill=t.muted, size=10),
        "",
        "  <!-- Subcard 3B: staging / personal -->",
        "  " + rect(698, 226, 224, 80, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        f'  <circle cx="711" cy="244" r="4" fill="{t.warn}"/>',
        "  " + txt(722, 248, "staging / personal", fill=t.text, size=11.5, weight="700"),
        "  " + txt(710, 268, "Separate cookie jars &", fill=t.muted, size=10),
        "  " + txt(710, 285, "localStorage containers", fill=t.muted, size=10),
        "",
        "  <!-- Subcard 3C: claude:<id> -->",
        "  " + rect(698, 316, 224, 86, fill=t.subcard, stroke=t.border, stroke_width=1, rx=10),
        f'  <circle cx="711" cy="334" r="4" fill="{t.accent}"/>',
        "  " + txt(722, 338, "claude:<id>", fill=t.text, size=11.5, weight="700"),
        "  " + txt(710, 358, "Shared UUIDv5 namespace with", fill=t.muted, size=10),
        "  " + txt(710, 376, "vapor-plugin-claude-reset", fill=t.text, size=10, weight="600"),
        "</svg>",
        "",
    ]
    return "\n".join(parts)


def main() -> None:
    out_dir = Path(__file__).resolve().parent
    for theme in (DARK, LIGHT):
        out_path = out_dir / f"architecture-{theme.name}.svg"
        out_path.write_text(render_svg(theme), encoding="utf-8")
        print(f"Wrote {out_path}")


if __name__ == "__main__":
    main()
