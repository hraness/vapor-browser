#!/usr/bin/env bash
# Code-enforced repo hygiene & supply-chain pinning gate for hraness/vapor-browser.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

python3 - <<'PY'
import pathlib, re, sys

root = pathlib.Path(".")
errors = []

for wf in sorted(root.glob(".github/workflows/*.y*ml")):
    text = wf.read_text(encoding="utf-8")
    if not re.search(r"(?m)^permissions:\s*$", text):
        errors.append(f"{wf}: missing top-level `permissions:` block")
    for idx, line in enumerate(text.splitlines(), 1):
        m = re.match(r"^\s*-?\s*uses:\s*([^\s#]+)", line)
        if m:
            ref = m.group(1)
            if ref.startswith("./") or ref.startswith("hraness/.github/"):
                continue
            if not re.search(r"@[0-9a-f]{40}$", ref):
                errors.append(f"{wf}:{idx}: action `{ref}` is not pinned to a 40-char commit SHA")

for swift_file in sorted((root / "Sources").rglob("*.swift")):
    text = swift_file.read_text(encoding="utf-8")
    if "/Users/" in text:
        errors.append(f"{swift_file}: contains hardcoded `/Users/` path")

if errors:
    print("verify-repo FAILED:", file=sys.stderr)
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)

print("verify-repo OK (workflows SHA-pinned with permissions; no personal paths).")
PY
