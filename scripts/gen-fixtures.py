#!/usr/bin/env python3
"""Generate the committed test fixtures for swift-tar.

Writes, into Tests/Fixtures/:
  - ustar.tar, gnu.tar, pax.tar, empty.tar
  - manifest.json  (every entry each archive actually holds, as read back by
                    tarfile, with all header fields and the SHA-256 of each
                    file's content, plus the SHA-256 of each archive)
  - SOURCE.md      (the Python version used)

The archives are built from a fixed seed, so the bytes and the manifest are
stable across runs and platforms. Entries that a format cannot represent
(long names, numbers past the octal limits, negative or fractional mtimes)
are omitted from that format's archive; the manifest records only what each
archive actually holds, read back by tarfile, so it is the ground truth the
reader must match.

Usage:
  scripts/gen-fixtures.py            # (re)generate the fixtures
  scripts/gen-fixtures.py --verify   # have tarfile read the committed sample
                                     # of this library's output (M5)
"""

import hashlib
import io
import json
import os
import random
import sys
import tarfile

SEED = 20261211
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIXTURES = os.path.join(ROOT, "Tests", "Fixtures")

TYPE_NAMES = {
    tarfile.REGTYPE: "file",
    tarfile.DIRTYPE: "dir",
    tarfile.SYMTYPE: "symlink",
    tarfile.LNKTYPE: "hardlink",
    tarfile.FIFOTYPE: "fifo",
    tarfile.CHRTYPE: "char",
    tarfile.BLKTYPE: "block",
}


def make_content(index: int, size: int) -> bytes:
    """Deterministic content: a pure function of (SEED, index, size)."""
    rng = random.Random(f"{SEED}:{index}:{size}")
    return bytes(rng.getrandbits(8) for _ in range(size))


def name_of(base: str, length: int) -> str:
    """A name of exactly `length` bytes, starting with `base`."""
    if length < len(base):
        return base[:length]
    return base + "a" * (length - len(base))


def build_entries():
    """The master entry list, in a fixed order.

    Each entry is a dict of the fields to set on a TarInfo. `kind` selects the
    type flag. Content for files is derived from (index, size).
    """
    entries = []

    def add(kind, name, **kw):
        e = {
            "kind": kind,
            "name": name,
            "size": kw.get("size", 0),
            "mode": kw.get("mode", 0o644),
            "uid": kw.get("uid", 1000),
            "gid": kw.get("gid", 1000),
            "uname": kw.get("uname", "alice"),
            "gname": kw.get("gname", "alice"),
            "mtime": kw.get("mtime", 1700000000),
            "linkname": kw.get("linkname", ""),
            "devmajor": kw.get("devmajor", 0),
            "devminor": kw.get("devminor", 0),
        }
        entries.append(e)
        return e

    # Regular files of the required sizes.
    for size in (0, 1, 511, 512, 513, 5000):
        add("file", f"file-size-{size}", size=size)

    # A directory.
    add("dir", "a-directory", mode=0o755)

    # Symbolic and hard links, with short targets.
    add("symlink", "link-short", linkname="file-size-1")
    add("hardlink", "hardlink-short", linkname="file-size-1")

    # FIFO, character device, block device.
    add("fifo", "a-fifo", mode=0o600)
    add("char", "a-chardev", mode=0o600, devmajor=1, devminor=3)
    add("block", "a-blockdev", mode=0o600, devmajor=8, devminor=0)

    # Names of the required byte lengths.
    for length in (99, 100, 101, 155, 256, 1000):
        add("file", name_of("long-name-", length), size=1)

    # Link targets of the required byte lengths.
    for length in (99, 100, 101, 155, 256, 1000):
        add("symlink", f"link-len-{length}", linkname=name_of("long-target-", length))

    # Non-ASCII names.
    add("file", "non-ascii-\u00e9\u4e2d\u6587", size=1)
    add("symlink", "non-ascii-link", linkname="\u00e9\u4e2d\u6587-target")

    # uid and gid past the octal limit (8 octal digits, max 2**21 - 1), so
    # GNU encodes them base-256 and pax carries them in a pax record. A size
    # past the octal limit needs 2**33 bytes of content, which is not
    # commitable, so base-256 size decoding is covered by M1 unit tests and
    # the Go conformance archives instead.
    add("file", "big-uid", size=1, uid=2 ** 40)
    add("file", "big-gid", size=1, gid=2 ** 40)

    # mtimes before 1970 and with fractions of a second.
    add("file", "mtime-negative", size=1, mtime=-5)
    add("file", "mtime-fraction", size=1, mtime=1700000000.5)

    return entries


def write_archive(fmt: int, entries, path: str):
    """Write the entries that `fmt` can hold; report the ones it rejects."""
    buf = io.BytesIO()
    tf = tarfile.open(fileobj=buf, mode="w", format=fmt)
    for index, e in enumerate(entries):
        ti = tarfile.TarInfo(e["name"])
        ti.size = e["size"]
        ti.mode = e["mode"]
        ti.uid = e["uid"]
        ti.gid = e["gid"]
        ti.uname = e["uname"]
        ti.gname = e["gname"]
        ti.mtime = e["mtime"]
        ti.linkname = e["linkname"]
        ti.devmajor = e["devmajor"]
        ti.devminor = e["devminor"]
        ti.type = {
            "file": tarfile.REGTYPE, "dir": tarfile.DIRTYPE,
            "symlink": tarfile.SYMTYPE, "hardlink": tarfile.LNKTYPE,
            "fifo": tarfile.FIFOTYPE, "char": tarfile.CHRTYPE,
            "block": tarfile.BLKTYPE,
        }[e["kind"]]
        try:
            if e["kind"] == "file":
                tf.addfile(ti, io.BytesIO(make_content(index, e["size"])))
            else:
                tf.addfile(ti)
        except Exception as exc:  # noqa: BLE001 - record what the format rejected
            print(f"  {fmt_name(fmt)}: skipped {e['name']!r}: {type(exc).__name__}: {exc}")
    tf.close()
    with open(path, "wb") as fh:
        fh.write(buf.getvalue())


def read_back(path: str):
    """Read an archive back with tarfile and record each member's fields.

    This is the oracle: the manifest lists exactly what tarfile reports, so
    the Swift reader is held to the same values.
    """
    out = []
    with tarfile.open(path, "r") as tf:
        for m in tf.getmembers():
            rec = {
                "name": m.name,
                "kind": TYPE_NAMES.get(m.type, m.type.decode("latin-1")),
                "size": m.size,
                "mode": m.mode,
                "uid": m.uid,
                "gid": m.gid,
                "uname": m.uname,
                "gname": m.gname,
                "mtime": m.mtime,
                "linkname": m.linkname,
                "devmajor": m.devmajor,
                "devminor": m.devminor,
                "content_sha256": None,
            }
            if m.isreg():
                fobj = tf.extractfile(m)
                if fobj is not None:
                    rec["content_sha256"] = hashlib.sha256(fobj.read()).hexdigest()
            out.append(rec)
    return out


def fmt_name(fmt: int) -> str:
    return {tarfile.USTAR_FORMAT: "ustar", tarfile.GNU_FORMAT: "gnu",
            tarfile.PAX_FORMAT: "pax"}[fmt]


def main() -> int:
    os.makedirs(FIXTURES, exist_ok=True)
    entries = build_entries()

    archives = {}
    for fmt in (tarfile.USTAR_FORMAT, tarfile.GNU_FORMAT, tarfile.PAX_FORMAT):
        name = fmt_name(fmt)
        path = os.path.join(FIXTURES, f"{name}.tar")
        write_archive(fmt, entries, path)
        with open(path, "rb") as fh:
            digest = hashlib.sha256(fh.read()).hexdigest()
        members = read_back(path)
        archives[name] = {
            "file": f"{name}.tar",
            "sha256": digest,
            "entries": members,
        }
        print(f"{name}.tar: {len(members)} entries, {digest[:12]}")

    # The empty archive.
    empty_path = os.path.join(FIXTURES, "empty.tar")
    with tarfile.open(empty_path, "w") as tf:
        pass
    with open(empty_path, "rb") as fh:
        empty_digest = hashlib.sha256(fh.read()).hexdigest()
    archives["empty"] = {"file": "empty.tar", "sha256": empty_digest, "entries": []}
    print(f"empty.tar: 0 entries, {empty_digest[:12]}")

    manifest = {"seed": SEED, "python": sys.version.split()[0], "archives": archives}
    with open(os.path.join(FIXTURES, "manifest.json"), "w") as fh:
        json.dump(manifest, fh, indent=2, ensure_ascii=False)
        fh.write("\n")

    with open(os.path.join(FIXTURES, "SOURCE.md"), "w") as fh:
        fh.write(
            "# Fixture source\n\n"
            "These archives are generated by `scripts/gen-fixtures.py` from a "
            f"fixed seed ({SEED}) using Python {sys.version.split()[0]} "
            "`tarfile`, in the `USTAR_FORMAT`, `GNU_FORMAT`, and `PAX_FORMAT` "
            "formats, plus an empty archive.\n\n"
            "`manifest.json` lists every entry each archive actually holds, "
            "read back by `tarfile`, with all header fields and the SHA-256 of "
            "each file's content, and the SHA-256 of each archive. It is the "
            "ground truth the reader is held to.\n\n"
            "Regenerate with `python3 scripts/gen-fixtures.py`. The output is "
            "deterministic, so the committed bytes and manifest are stable.\n"
        )
    print("wrote manifest.json and SOURCE.md")
    return 0


def _expected_mtime(exp: dict) -> float:
    """The mtime tarfile should read back, as a float.

    ustar and gnu store the mtime in an unsigned octal field, so they
    truncate the fraction; pax carries it in a pax record, so the fraction
    survives. The manifest records the intended value as an integer second
    plus an optional nanosecond field; tarfile reads a fractional mtime back
    as a float, so combine them here for the comparison.
    """
    mtime = float(exp["mtime"])
    if "mtime_nan" in exp:
        mtime += exp["mtime_nan"] / 1e9
    return mtime


def _member_kind(m) -> str:
    """The tarfile member type as a plain string, matching the manifest."""
    if m.isreg():
        return "file"
    if m.issym():
        return "symlink"
    if m.islnk():
        return "hardlink"
    if m.isdir():
        return "dir"
    if m.isfifo():
        return "fifo"
    if m.ischr():
        return "char"
    if m.isblk():
        return "block"
    return "unknown"


def _check_entry(tf, m, exp: dict, idx: int, fmt: str) -> list:
    """Compare one tarfile member against one manifest entry; return errors."""
    errors = []
    name = exp["name"]

    checks = [
        ("name", m.name, exp["name"]),
        ("kind", _member_kind(m), exp["kind"]),
        ("mode", m.mode, exp["mode"]),
        ("uid", m.uid, exp["uid"]),
        ("gid", m.gid, exp["gid"]),
        ("size", m.size, exp["size"]),
    ]
    for field, g, e in checks:
        if g != e:
            errors.append(f"{fmt}[{idx}] {name}: {field}={g!r} != {e!r}")

    # mtime: compare as a float (tarfile reads fractional pax mtimes back as
    # floats); a tiny tolerance absorbs any float round-trip.
    if abs(float(m.mtime) - _expected_mtime(exp)) > 1e-6:
        errors.append(f"{fmt}[{idx}] {name}: mtime={m.mtime!r} != {_expected_mtime(exp)!r}")

    if "linkname" in exp:
        if m.linkname != exp["linkname"]:
            errors.append(f"{fmt}[{idx}] {name}: linkname={m.linkname!r} != {exp['linkname']!r}")

    if "content_sha256" in exp:
        f = tf.extractfile(m)
        if f is None:
            errors.append(f"{fmt}[{idx}] {name}: no content to read")
        else:
            digest = hashlib.sha256(f.read()).hexdigest()
            if digest != exp["content_sha256"]:
                errors.append(f"{fmt}[{idx}] {name}: content sha256 {digest} != {exp['content_sha256']}")

    return errors


def verify() -> int:
    """Have tarfile read the committed sample of this library's output (M5).

    The samples are written by the M5 writer (see scripts/gen-verify-sample.swift)
    in each format; verify-manifest.json records the expected entries. This
    reads each sample back with tarfile and checks every entry against the
    manifest, so a writer regression that tarfile would read back wrong is a
    failure here.
    """
    manifest_path = os.path.join(FIXTURES, "verify-manifest.json")
    if not os.path.exists(manifest_path):
        print("no verify-manifest.json yet (written by scripts/gen-verify-sample.swift)")
        return 0
    with open(manifest_path) as fh:
        manifest = json.load(fh)
    total = 0
    errors = []
    for fmt in ("ustar", "gnu", "pax"):
        spec = manifest["archives"][fmt]
        sample = os.path.join(FIXTURES, f"verify-sample-{fmt}.tar")
        if not os.path.exists(sample):
            errors.append(f"{fmt}: missing {os.path.basename(sample)}")
            continue
        with tarfile.open(sample, "r") as tf:
            members = tf.getmembers()
            if len(members) != len(spec["entries"]):
                errors.append(f"{fmt}: {len(members)} members != {len(spec['entries'])} expected")
            for idx, (m, exp) in enumerate(zip(members, spec["entries"])):
                total += 1
                errors.extend(_check_entry(tf, m, exp, idx, fmt))
        print(f"{fmt}: {len(spec['entries'])} entries checked")
    if errors:
        for e in errors:
            print("  FAIL", e)
        print(f"verify: {len(errors)} failures across {total} entries")
        return 1
    print(f"verify: OK ({total} entries across ustar, gnu, pax)")
    return 0


if __name__ == "__main__":
    if "--verify" in sys.argv:
        sys.exit(verify())
    sys.exit(main())
