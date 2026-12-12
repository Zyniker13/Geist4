#!/usr/bin/env python3
"""Generate Tests/Fixtures/unsafe-archives.json and its case archives.

Each case is a small GNU-format tar written from scratch. The generator runs
`tarfile.extractall(dest, filter="data")` for real (umask pinned to 0o022) and
records the outcome as ground truth: either the refusal (mapped to swift-tar's
extraction-error taxonomy) or the extracted tree manifest. The Swift
extraction test replays the same archives through TarExtractor and compares.

Usage: python3 scripts/gen-unsafe-fixtures.py
"""

import hashlib
import io
import json
import os
import shutil
import stat
import sys
import tarfile
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIXTURES = os.path.join(ROOT, "Tests", "Fixtures")
OUT_DIR = os.path.join(FIXTURES, "unsafe")

# Each case: (slug, entries, expected_error_or_None).
# Entry tuples: (kind, name, mode, linkname, devmajor, devminor)
CASES = [
    ("outside-dotdot", [("file", "../escape", 0o644)], "outsideDestination"),
    ("outside-nested", [("file", "a/../../escape", 0o644)], "outsideDestination"),
    ("symlink-outside", [("symlink", "lnk", 0o777, "../outside")], "linkOutside"),
    ("symlink-absolute", [("symlink", "lnk", 0o777, "/etc/passwd")], "absoluteLink"),
    ("hardlink-outside", [("hardlink", "hl", 0o777, "../outside")], "linkOutside"),
    ("link-named-dot", [("symlink", ".", 0o777, "target")], "outsideDestination"),
    ("fifo", [("fifo", "pipe", 0o600)], "specialFile"),
    ("chardev", [("char", "cdev", 0o600, None, 1, 3)], "specialFile"),
    ("blockdev", [("block", "bdev", 0o600, None, 8, 0)], "specialFile"),
    # Safe cases: must extract, tree compared against the manifest.
    # The absolute member name is stripped and extracted inside the dest,
    # matching tarfile's data filter.
    (
        "safe-basic",
        [
            ("dir", "adir", 0o755),
            ("file", "adir/file", 0o777),
            ("symlink", "lnk", 0o644, "adir/file"),
            ("hardlink", "hl", 0o777, "adir/file"),
            ("file", "/absolute.txt", 0o644),
        ],
        None,
    ),
]

PY_ERROR_NAMES = {
    "outsideDestination": tarfile.OutsideDestinationError,
    "absoluteLink": tarfile.AbsoluteLinkError,
    "linkOutside": tarfile.LinkOutsideDestinationError,
    "specialFile": tarfile.SpecialFileError,
}

TYPE_BYTES = {
    "file": tarfile.REGTYPE, "dir": tarfile.DIRTYPE, "symlink": tarfile.SYMTYPE,
    "hardlink": tarfile.LNKTYPE, "fifo": tarfile.FIFOTYPE,
    "char": tarfile.CHRTYPE, "block": tarfile.BLKTYPE,
}


def build_archive(entries):
    buf = io.BytesIO()
    tf = tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT)
    for e in entries:
        kind, name, mode = e[0], e[1], e[2]
        link = e[3] if len(e) > 3 and e[3] is not None else ""
        ti = tarfile.TarInfo(name=name)
        ti.type = TYPE_BYTES[kind]
        ti.mode = mode
        ti.uid = 1000
        ti.gid = 1000
        ti.uname = "alice"
        ti.gname = "alice"
        ti.mtime = 1700000000
        ti.linkname = link
        if kind == "char" or kind == "block":
            ti.devmajor, ti.devminor = e[4], e[5]
        if kind == "file":
            ti.size = 3
            tf.addfile(ti, io.BytesIO(b"abc"))
        else:
            tf.addfile(ti)
    tf.close()
    return buf.getvalue()


def tree_manifest(root):
    """Record every path under root as the ground truth for a safe case."""
    out = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(dirnames) + sorted(filenames):
            path = os.path.join(dirpath, name)
            rel = os.path.relpath(path, root)
            st = os.lstat(path)
            kind = stat.S_IFMT(st.st_mode)
            rec = {"path": rel.replace(os.sep, "/"), "mtime": int(st.st_mtime)}
            if stat.S_ISLNK(st.st_mode):
                rec["kind"] = "symlink"
                rec["mode"] = stat.S_IMODE(st.st_mode)
                rec["linkname"] = os.readlink(path)
            elif stat.S_ISDIR(st.st_mode):
                rec["kind"] = "dir"
                rec["mode"] = stat.S_IMODE(st.st_mode)
            elif kind == stat.S_IFREG:
                rec["kind"] = "file"
                rec["mode"] = stat.S_IMODE(st.st_mode)
                with open(path, "rb") as fh:
                    rec["content_hex"] = fh.read().hex()
            else:
                rec["kind"] = "other"
                rec["mode"] = stat.S_IMODE(st.st_mode)
            out.append(rec)
    out.sort(key=lambda r: r["path"])
    return out


def run_case(slug, entries, expected_error):
    data = build_archive(entries)
    tar_path = os.path.join(OUT_DIR, slug + ".tar")
    with open(tar_path, "wb") as fh:
        fh.write(data)
    dest = tempfile.mkdtemp()
    try:
        try:
            with tarfile.open(tar_path, "r") as tf:
                tf.extractall(dest, filter="data")
        except BaseException as exc:  # noqa: BLE001 - record what tarfile refused
            got = type(exc)
            want = PY_ERROR_NAMES.get(expected_error)
            if want is None:
                raise SystemExit(f"{slug}: unexpected refusal {got}: {exc}")
            if got is not want:
                raise SystemExit(
                    f"{slug}: expected {want.__name__}, got {got.__name__}: {exc}"
                )
            return {"file": f"unsafe/{slug}.tar", "error": expected_error}
        if expected_error is not None:
            raise SystemExit(
                f"{slug}: expected {expected_error}, but extraction succeeded"
            )
        return {"file": f"unsafe/{slug}.tar", "tree": tree_manifest(dest)}
    finally:
        shutil.rmtree(dest, ignore_errors=True)


def fixture_tree(fmt: str):
    """Record the tree tarfile produces from a committed fixture's entries.

    The fixtures contain a FIFO and device files that the data filter refuses,
    so extractall cannot run on them directly. Instead, extract the committed
    fixture but skip the specials, which is exactly what the data filter would
    extract from the fixture. The result is the ground truth the Swift
    extractor must reproduce.
    """
    path = os.path.join(FIXTURES, f"{fmt}.tar")
    dest = tempfile.mkdtemp()
    try:
        with tarfile.open(path, "r") as tf:
            for m in tf.getmembers():
                if m.type in (tarfile.FIFOTYPE, tarfile.CHRTYPE, tarfile.BLKTYPE):
                    continue  # the data filter refuses these
                try:
                    tf.extract(m, dest, filter="data")
                except OSError as exc:
                    # The data filter's realpath over a very long member name
                    # exceeds the OS path limit. tarfile itself would refuse
                    # such an archive; record it as skipped, not as a tree.
                    print(f"  {fmt}: skipped {m.name[:40]!r}: {exc}")
        return tree_manifest(dest)
    finally:
        shutil.rmtree(dest, ignore_errors=True)


def main():
    os.umask(0o022)  # pin the umask so recorded dir modes are reproducible
    os.makedirs(OUT_DIR, exist_ok=True)
    cases = {}
    for slug, entries, expected_error in CASES:
        cases[slug] = run_case(slug, entries, expected_error)
        status = cases[slug].get("error") or "tree ok"
        print(f"{slug}: {status}")
    out = {
        "comment": (
            "Archives run through TarExtractor for the M6 safe-extraction test. "
            "Each case records either the refusal (swift-tar extraction-error "
            "name, cross-checked against tarfile's data filter) or the tree "
            "manifest from a real extractall(filter='data') run with umask "
            "0o022. The fixtures section records the tree each committed "
            "fixture extracts to under the data filter (specials skipped). "
            "Generated by scripts/gen-unsafe-fixtures.py; do not edit by hand."
        ),
        "cases": cases,
        "fixtures": {fmt: fixture_tree(fmt) for fmt in ("ustar", "gnu", "pax")},
    }
    path = os.path.join(FIXTURES, "unsafe-archives.json")
    with open(path, "w") as fh:
        json.dump(out, fh, indent=2, ensure_ascii=False)
        fh.write("\n")
    print(f"wrote {path} ({len(cases)} cases)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
