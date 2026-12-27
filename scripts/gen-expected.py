#!/usr/bin/env python3
"""Generate Tests/Conformance/expected.json from the vendored reference test
files (M0).

For every file in vendor/xz/tests/files/, run the built reference `xz -t` and
record the outcome (ok / error) beside the README's description of the file.
The outcome is the oracle the conformance harness checks against: every
`good-*` and `unsupported-*` file must decode (or give the unsupported error),
and every `bad-*` file must fail.

The reference tool must be built first (scripts/build-reference.sh).

Usage: python3 scripts/gen-expected.py [xz-path]
"""

import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FILES = os.path.join(ROOT, "vendor", "xz", "tests", "files")
README = os.path.join(FILES, "README")
OUT = os.path.join(ROOT, "Tests", "Conformance", "expected.json")


def read_descriptions():
    """Parse the README's per-file descriptions into {name: description}."""
    desc = {}
    if not os.path.exists(README):
        return desc
    text = open(README, encoding="utf-8", errors="replace").read()
    # Each description starts with a line like "    good-0-empty.xz has ...".
    # Collect until a blank line or the next filename line.
    lines = text.splitlines()
    i = 0
    name_re = re.compile(r"^\s{4}([A-Za-z0-9._-]+\.(?:xz|lzma|lz|tz|tzst))\s+(.*)$")
    while i < len(lines):
        m = name_re.match(lines[i])
        if m:
            name = m.group(1)
            parts = [m.group(2).strip()]
            i += 1
            # Continuation lines are indented and not a new filename.
            while i < len(lines):
                nxt = lines[i]
                if not nxt.strip():
                    break
                if name_re.match(nxt):
                    break
                if nxt.startswith("    ") and not nxt.startswith("     " * 3):
                    parts.append(nxt.strip())
                    i += 1
                else:
                    break
            desc[name] = " ".join(parts)
        else:
            i += 1
    return desc


def classify(name):
    if name.startswith("good-"):
        return "good"
    if name.startswith("bad-"):
        return "bad"
    if name.startswith("unsupported-"):
        return "unsupported"
    return "other"


def main():
    xz = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        ROOT, ".build", "reference", "xz")
    if not os.path.exists(xz):
        print(f"gen-expected: reference xz not found at {xz}; "
              "run scripts/build-reference.sh first", file=sys.stderr)
        return 1

    desc = read_descriptions()
    expected = {}
    names = sorted(n for n in os.listdir(FILES)
                   if n != "README" and os.path.isfile(os.path.join(FILES, n)))
    for name in names:
        path = os.path.join(FILES, name)
        kind = classify(name)
        # Run the reference tool: xz -t tests integrity.
        proc = subprocess.run([xz, "-t", path],
                              capture_output=True, text=True)
        ok = proc.returncode == 0
        if kind == "good":
            outcome = "ok" if ok else "ERROR (expected ok)"
        elif kind == "bad":
            outcome = "error" if not ok else "OK (expected error)"
        elif kind == "unsupported":
            # Unsupported files are good files with headers the current spec
            # does not support; the reference tool may decode or reject them.
            outcome = "ok" if ok else "error"
        else:
            outcome = "ok" if ok else "error"
        expected[name] = {
            "kind": kind,
            "reference_ok": ok,
            "outcome": outcome,
            "description": desc.get(name, ""),
        }

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as fh:
        json.dump(expected, fh, indent=2, ensure_ascii=False)
        fh.write("\n")

    # Report any mismatches between the kind and the reference outcome.
    mismatches = [n for n, e in expected.items()
                  if e["outcome"].startswith("ERROR") or e["outcome"].startswith("OK (")]
    print(f"wrote {OUT} ({len(expected)} files)")
    if mismatches:
        print("MISMATCHES (reference disagrees with the file kind):")
        for m in mismatches:
            print(f"  {m}: {expected[m]['outcome']}")
    else:
        print("all files match their kind")
    return 0


if __name__ == "__main__":
    sys.exit(main())
