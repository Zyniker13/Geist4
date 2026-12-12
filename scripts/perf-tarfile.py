#!/usr/bin/env python3
"""M7 Python tarfile benchmark: the same 200 MB mixed archive, read and
written with tarfile, for the docs/PERF.md comparison.

Usage: python3 scripts/perf-tarfile.py [archive.tar]
"""

import io
import os
import sys
import tarfile
import time


def mb(b):
    return b / 1_000_000.0


def main():
    if len(sys.argv) > 1:
        path = sys.argv[1]
    else:
        scratch = os.environ.get(
            "PERF_SCRATCH", "/Volumes/BITS-m02-e01/hermes/geist4/scratch"
        )
        target = os.environ.get("PERF_TARGET_BYTES", "200000000")
        path = os.path.join(scratch, f"perf-{int(target) // 1_000_000}mb.tar")
    size = os.path.getsize(path)
    print(f"archive: {path} ({mb(size):.1f} MB)")

    # Read (extract to memory) with tarfile.
    start = time.time()
    n = 0
    with tarfile.open(path, "r") as tf:
        for m in tf:
            if m.isreg():
                f = tf.extractfile(m)
                if f:
                    n += len(f.read())
    elapsed = time.time() - start
    print(f"read: {mb(n):.1f} MB in {elapsed:.3f} s = {mb(n) / elapsed:.1f} MB/s")

    # Write: build an equivalent archive from the same member metadata.
    start = time.time()
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as tf:
        with tarfile.open(path, "r") as src:
            for m in src:
                m2 = tarfile.TarInfo(name=m.name)
                m2.mode = m.mode
                m2.uid = m.uid
                m2.gid = m.gid
                m2.mtime = m.mtime
                m2.type = m.type
                m2.linkname = m.linkname
                if m.isreg():
                    m2.size = m.size
                    f = src.extractfile(m)
                    tf.addfile(m2, f)
                else:
                    tf.addfile(m2)
    elapsed = time.time() - start
    out = buf.tell()
    print(f"write: {mb(out):.1f} MB in {elapsed:.3f} s = {mb(out) / elapsed:.1f} MB/s")


if __name__ == "__main__":
    main()
