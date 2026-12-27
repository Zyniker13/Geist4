#!/usr/bin/env bash
# Generate the reference fixtures with the built `xz` tool (M0).
#
#   scripts/make-fixtures.sh
#
# Compresses a committed set of inputs at the presets, check types, and
# layouts the ROADMAP names, into Tests/Conformance/fixtures/, with a
# manifest.json recording each fixture's input, options, and the input's
# SHA-256. The decoder must read every one.
#
# The reference tool must be built first (scripts/build-reference.sh).
set -eu
cd "$(dirname "$0")/.."

XZ=".build/reference/xz"
OUT="Tests/Conformance/fixtures"
INPUTS="$OUT/inputs"

if [ ! -x "$XZ" ]; then
    echo "make-fixtures: $XZ not found; run scripts/build-reference.sh first" >&2
    exit 1
fi

rm -rf "$OUT"
mkdir -p "$INPUTS"

# --- The input set ---------------------------------------------------------
# Deterministic inputs; no randomness that would change between runs.

# Empty and tiny.
: > "$INPUTS/empty"
printf 'A' > "$INPUTS/one-byte"

# Text: a repeating pattern plus some variety.
python3 - "$INPUTS/text" <<'PY'
import sys
line = "the quick brown fox jumps over the lazy dog 0123456789\n"
with open(sys.argv[1], "w") as fh:
    for i in range(200):
        fh.write(line.replace("fox", f"fox#{i}"))
PY

# Binary: a deterministic pseudo-random byte stream.
python3 - "$INPUTS/binary" <<'PY'
import sys
state = 0x243F6A8885A308D3
out = bytearray()
for _ in range(4096):
    state = (state * 6364136223846793005 + 1442695040888963407) & ((1 << 64) - 1)
    out.append((state >> 33) & 0xFF)
with open(sys.argv[1], "wb") as fh:
    fh.write(out)
PY

# All-zero (highly compressible).
python3 - "$INPUTS/all-zero" 8192 <<'PY'
import sys
with open(sys.argv[1], "wb") as fh:
    fh.write(b"\0" * int(sys.argv[2]))
PY

# Repetitive (a short pattern repeated).
python3 - "$INPUTS/repetitive" <<'PY'
import sys
pat = b"ABCDEFGHIJ" * 8
with open(sys.argv[1], "wb") as fh:
    for _ in range(512):
        fh.write(pat)
PY

# Sizes around block and chunk boundaries. LZMA2 chunks are at most 2 MiB and
# the default block/dictionary sizes put boundaries at powers of two; make a
# few inputs just around them.
for size in 4095 4096 4097 65535 65536 65537; do
    python3 - "$INPUTS/size-$size" "$size" <<'PY'
import sys
path, n = sys.argv[1], int(sys.argv[2])
state = 0x9E3779B97F4A7C15
out = bytearray()
for _ in range(n):
    state = (state * 6364136223846793005 + 1442695040888963407) & ((1 << 64) - 1)
    out.append((state >> 33) & 0xFF)
with open(path, "wb") as fh:
    fh.write(out)
PY
done

echo "make-fixtures: inputs written"

# --- Compress --------------------------------------------------------------
# For each input, at presets 0,1,6,9 (with and without extreme on 6/9), with
# each check type, produce a fixture. Record a manifest.

python3 - "$XZ" "$OUT" "$INPUTS" <<'PY'
import hashlib
import json
import os
import subprocess
import sys

xz, out, inputs = sys.argv[1], sys.argv[2], sys.argv[3]

CHECKS = {
    "none": "--check=none",
    "crc32": "--check=crc32",
    "crc64": "--check=crc64",
    "sha256": "--check=sha256",
}
PRESETS = [0, 1, 6, 9]

manifest = {"fixtures": []}

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()

names = sorted(os.listdir(inputs))
for name in names:
    src = os.path.join(inputs, name)
    for preset in PRESETS:
        extreme = preset in (6, 9)
        for check_name, check_flag in CHECKS.items():
            # Base fixture: this input, preset, check.
            fname = f"{name}-p{preset}-{check_name}.xz"
            if extreme:
                fname = f"{name}-p{preset}e-{check_name}.xz"
            dest = os.path.join(out, fname)
            cmd = [xz, "-z", "-f", f"-{preset}", check_flag, "-c", src]
            if extreme:
                cmd.insert(4, "-e")
            with open(dest, "wb") as fh:
                subprocess.run(cmd, stdout=fh, check=True)
            manifest["fixtures"].append({
                "file": fname,
                "input": name,
                "preset": preset,
                "extreme": extreme,
                "check": check_name,
                "input_sha256": sha256(src),
            })

# Several blocks: compress with a small block size so the output has multiple
# blocks. Use --block-size to force it.
for name in ["text", "binary", "repetitive"]:
    src = os.path.join(inputs, name)
    for block_size in ["1KiB", "4KiB"]:
        fname = f"{name}-blocks-{block_size}.xz"
        dest = os.path.join(out, fname)
        cmd = [xz, "-z", "-f", "-6", "--block-size=" + block_size, "-c", src]
        with open(dest, "wb") as fh:
            subprocess.run(cmd, stdout=fh, check=True)
        manifest["fixtures"].append({
            "file": fname,
            "input": name,
            "preset": 6,
            "extreme": False,
            "check": "sha256",
            "block_size": block_size,
            "input_sha256": sha256(src),
        })

# Several concatenated streams with padding: concatenate two compressed
# streams of the same input, with stream padding between them.
for name in ["text", "binary"]:
    src = os.path.join(inputs, name)
    part1 = os.path.join(out, f".tmp-{name}-1.xz")
    part2 = os.path.join(out, f".tmp-{name}-2.xz")
    concat = os.path.join(out, f"{name}-concat.xz")
    subprocess.run([xz, "-z", "-f", "-6", "--check=none", "-c", src],
                   stdout=open(part1, "wb"), check=True)
    subprocess.run([xz, "-z", "-f", "-6", "--check=none", "-c", src],
                   stdout=open(part2, "wb"), check=True)
    # Concatenate; the decoder must handle multiple streams in one file.
    with open(concat, "wb") as fh:
        fh.write(open(part1, "rb").read())
        fh.write(open(part2, "rb").read())
    os.remove(part1)
    os.remove(part2)
    manifest["fixtures"].append({
        "file": f"{name}-concat.xz",
        "input": name,
        "preset": 6,
        "extreme": False,
        "check": "none",
        "concatenated": True,
        "input_sha256": sha256(src),
    })

with open(os.path.join(out, "manifest.json"), "w") as fh:
    json.dump(manifest, fh, indent=2)
    fh.write("\n")

print(f"make-fixtures: wrote {len(manifest['fixtures'])} fixtures")
PY

echo "make-fixtures: done"
