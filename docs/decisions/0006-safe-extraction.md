# 0006. Safe extraction (M6)

## Context

M6 requires an extractor that mirrors Python's `tarfile.extractall(filter="data")`:
files, directories, symbolic and hard links, modes masked by a caller-set mask,
and mtimes, refusing everything in `unsafe-archives.json` before it writes
outside the folder, and refusing device files and FIFOs unless the caller allows
them.

I read the CPython 3.15 `tarfile` source (`_get_filtered_attrs`,
`data_filter`, `_extract_member`, `makedir`, `makefile`, `makelink_with_filter`,
`chmod`, `chown`, `utime`) and measured the resulting modes on this machine.

## Decision

The extractor is two-phase: **validate every entry against the destination
before writing anything**, then write. A refusal in phase 1 leaves nothing on
disk.

Validation mirrors `data_filter` / `_get_filtered_attrs` exactly:

- Strip a leading `/` from the member name (tar's directory separator). A name
  that is still absolute after stripping is refused (`absolutePath`).
- If the name contains a `..` component, normalize it (`.` and `..` folding).
  The resolved path must stay inside the destination; otherwise refuse
  (`outsideDestination`).
- A link member whose normalized name is `.` (the destination itself) is
  refused (`outsideDestination`): it would replace the destination with a link.
- Modes are masked by a caller-set mask (default `0o755`): `m = mode & mask`.
  For regular files and hard links, if `m` has no user-exec bit, clear all exec
  bits, then set owner read/write (`m |= 0o600`). For directories and symlinks
  the member mode is ignored. Devices and FIFOs are refused (`specialFile`)
  unless the caller allows them.
- Ownership is never set: the filter nulls `uid`/`gid`/`uname`/`gname`, so
  extracted files carry the running user's ids.
- Symlink and hard-link targets are checked: an absolute target is refused
  (`absoluteLink`); a target that resolves outside the destination is refused
  (`linkOutside`). Symlink targets are resolved relative to the member's own
  directory; hard-link targets relative to the destination.
- mtime is preserved (never touched by the filter).

Write phase:

- Create missing parent directories as needed (mirrors
  `tarfile._extract_member`'s `os.makedirs`), with mode `0o755`.
- Directories are created with mode `0o755` and symlinks are created with mode
  `0o755`. This is fixed, not inherited from the process umask, so the
  extracted tree is identical on every platform. Python's `filter="data"`
  leaves directory modes umask-dependent (`os.mkdir` with no mode) and symlink
  modes platform-dependent, so the committed oracle manifest is generated on a
  machine pinned to umask `0o022` (where both come out `0o755`) and the Swift
  extractor reproduces that fixed value.
- Regular files and hard links get the masked mode from validation.
- mtimes are set to the member's `modTimeSec` (nanoseconds ignored, matching
  `os.utime`'s second-granularity application).

## Consequences

- The extracted tree is deterministic and platform-independent for the
  committed fixtures.
- The comparison test compares the manifest-listed entries (not side-effect
  parent directories, which are not archive members).
- Sparse entries are materialized before writing (the content contract holds
  the full logical content for the fixture sizes used).
