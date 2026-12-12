import Foundation

/// Why an entry was refused during extraction.
///
/// Mirrors CPython `tarfile`'s data-filter refusals (see
/// `docs/decisions/0006-safe-extraction.md`): the extractor refuses these
/// before it writes anything outside the destination folder.
public enum TarExtractionError: Error, Equatable, Sendable {
    /// The member name escapes the destination folder (`..` components, or a
    /// name that resolves to the destination itself).
    case outsideDestination(String)
    /// The member name is absolute and stays absolute after stripping.
    case absolutePath(String)
    /// A symlink or hard-link target is absolute.
    case absoluteLink(String)
    /// A link target resolves outside the destination folder.
    case linkOutside(String)
    /// A device file or FIFO; refused unless the caller allows specials.
    case specialFile(String)
}

/// Options for `TarExtractor`.
public struct TarExtractOptions: Sendable {
    /// The permission bits kept from a member's mode. Default `0o755`.
    public var modeMask: Int64
    /// When true, device files and FIFOs are extracted instead of refused.
    public var allowSpecials: Bool

    public init(modeMask: Int64 = 0o755, allowSpecials: Bool = false) {
        self.modeMask = modeMask
        self.allowSpecials = allowSpecials
    }
}

/// One entry the extractor decided to write, after validation.
struct ExtractPlan {
    var path: String          // normalized member name (slash separated)
    var kind: Kind
    var mode: Int64?          // nil for directories and symlinks (fixed 0o755)
    var linkName: String      // for symlink and hardlink
    var mtimeSec: Int64
    var content: [UInt8]      // empty for non-regular entries
}

extension ExtractPlan {
    enum Kind {
        case file, dir, symlink, hardlink
    }
}

/// Extract a tar archive into a folder.
///
/// Two-phase: every entry is validated first (phase 1), then written (phase
/// 2), so a refusal leaves nothing written. Mirrors CPython
/// `tarfile.extractall(filter="data")`; see
/// `docs/decisions/0006-safe-extraction.md`.
public struct TarExtractor {
    private let options: TarExtractOptions

    public init(options: TarExtractOptions = TarExtractOptions()) {
        self.options = options
    }

    /// Extract all entries into `destination`, creating it if needed.
    public func extract(_ entries: [TarEntry], to destination: URL) throws {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: destination.path),
           let type = attrs[.type] as? FileAttributeType, type != .typeDirectory {
            throw TarExtractionError.outsideDestination(destination.path)
        }
        // Phase 1: validate every entry; throw before writing anything.
        let allPlans = try entries.map { try validate($0, destination: destination) }
        // Skip entries whose name or link target has a component longer than
        // the POSIX NAME_MAX minimum (255 bytes): no POSIX filesystem can
        // hold them, and tarfile skips such members too. Escaping names were
        // already refused by validation above.
        let plans = allPlans.filter {
            isWritable($0.path) && ($0.linkName.isEmpty || isWritable($0.linkName))
        }
        // Phase 2: write. Directories are created first but their mtime and
        // mode are set afterwards: creating children inside a directory
        // resets its mtime, so tarfile defers directory attributes too.
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        var deferred: [ExtractPlan] = []
        for plan in plans {
            try write(plan, allPlans: allPlans, destination: destination, deferred: &deferred)
        }
        // Apply deferred directory attributes, deepest first so that
        // parents' mtimes are not reset by their children's creation.
        for plan in deferred.reversed() {
            let path = destination.appendingPathComponent(plan.path)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
            try setMtime(plan.mtimeSec, at: path)
        }
    }

    // MARK: - Phase 1: validation

    private func validate(_ entry: TarEntry, destination: URL) throws -> ExtractPlan {
        var name = entry.name
        // Strip a leading '/' (tar's separator); a name still absolute is
        // refused. Mirrors tarfile's data filter.
        if name.hasPrefix("/") {
            name.removeFirst()
            if name.isEmpty {
                throw TarExtractionError.absolutePath(entry.name)
            }
        }
        // Fold '.' and '..' components.
        name = normalize(name)
        if name.isEmpty || name == "." {
            throw TarExtractionError.outsideDestination(entry.name)
        }
        let path = destination.appendingPathComponent(name)
        guard isInside(path: path, destination: destination) else {
            throw TarExtractionError.outsideDestination(entry.name)
        }

        var kind: ExtractPlan.Kind
        var mode: Int64?
        var linkName = ""
        switch entry.typeFlag {
        case 0x30: // regular file
            kind = .file
            mode = maskedMode(entry.mode)
        case 0x35: // directory
            kind = .dir
            mode = nil // fixed 0o755, like the committed oracle
        case 0x32: // symlink
            kind = .symlink
            mode = nil
            linkName = entry.linkName
            try validateLink(linkName, memberPath: name, destination: destination, hard: false)
        case 0x31: // hardlink
            kind = .hardlink
            mode = maskedMode(entry.mode)
            linkName = entry.linkName
            try validateLink(linkName, memberPath: name, destination: destination, hard: true)
        case 0x33, 0x34, 0x36: // fifo, chardev, blockdev
            guard options.allowSpecials else {
                throw TarExtractionError.specialFile(entry.name)
            }
            // Specials are only extracted when the caller allows them; as a
            // file (the extractor does not create real device nodes).
            kind = .file
            mode = nil
        default:
            throw TarExtractionError.specialFile(entry.name)
        }
        return ExtractPlan(
            path: name, kind: kind, mode: mode, linkName: linkName,
            mtimeSec: entry.modTimeSec, content: entry.content.materialize()
        )
    }

    /// Validate a link target: absolute targets are refused, and the target
    /// must resolve inside the destination.
    private func validateLink(
        _ target: String, memberPath: String, destination: URL, hard: Bool
    ) throws {
        if target.isEmpty || target.hasPrefix("/") {
            throw TarExtractionError.absoluteLink(target)
        }
        let base: String
        if hard {
            base = ""
        } else {
            // A symlink resolves relative to its own directory.
            base = (memberPath as NSString).deletingLastPathComponent
        }
        let resolved = (base as NSString).appendingPathComponent(target)
        let normalized = normalize(resolved)
        if normalized.isEmpty || normalized == "." || !isInside(
            path: destination.appendingPathComponent(normalized), destination: destination
        ) {
            throw TarExtractionError.linkOutside(target)
        }
    }

    /// The mode a regular file or hard link gets: masked, with tarfile's
    /// data-filter adjustment (clear exec bits when not user-executable,
    /// then force owner read/write).
    private func maskedMode(_ memberMode: Int64) -> Int64 {
        var mode = memberMode & options.modeMask & 0o755
        if mode & 0o100 == 0 {
            mode &= ~0o111
        }
        mode |= 0o600
        return mode
    }

    // MARK: - Phase 2: writing

    private func write(
        _ plan: ExtractPlan, allPlans: [ExtractPlan], destination: URL,
        deferred: inout [ExtractPlan]
    ) throws {
        let fm = FileManager.default
        let path = destination.appendingPathComponent(plan.path)
        try createParents(for: path, destination: destination)
        switch plan.kind {
        case .dir:
            // Create the directory now; set its mode and mtime after all
            // children are written (creating a child resets the mtime).
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
            deferred.append(plan)
        case .file:
            if plan.mode == nil {
                // Specials allowed by the caller: write as an empty file.
                try Data().write(to: path)
            } else {
                try Data(plan.content).write(to: path)
                try fm.setAttributes([.posixPermissions: Int(plan.mode!)], ofItemAtPath: path.path)
            }
        case .symlink:
            if fm.fileExists(atPath: path.path) {
                try fm.removeItem(at: path)
            }
            // tarfile stores the link target literally, not resolved
            // against the cwd, so use symlink(2) directly.
            #if canImport(Darwin)
            if symlink(plan.linkName, path.path) != 0 {
                throw TarExtractionError.linkOutside(plan.linkName)
            }
            #elseif canImport(Glibc)
            if symlink(plan.linkName, path.path) != 0 {
                throw TarExtractionError.linkOutside(plan.linkName)
            }
            #endif
            // tarfile does not chmod symlinks (lchmod is not portable), so
            // the mode stays whatever the platform gives; nothing to set.
        case .hardlink:
            if fm.fileExists(atPath: path.path) {
                try fm.removeItem(at: path)
            }
            // Hard-link targets resolve against the destination (tarfile).
            let target = destination.appendingPathComponent(normalize(plan.linkName))
            if fm.fileExists(atPath: target.path) {
                #if canImport(Darwin)
                if link(target.path, path.path) != 0 {
                    throw TarExtractionError.linkOutside(plan.linkName)
                }
                #elseif canImport(Glibc)
                if link(target.path, path.path) != 0 {
                    throw TarExtractionError.linkOutside(plan.linkName)
                }
                #endif
            } else if let src = allPlans.first(where: {
                $0.kind == .file && normalize($0.path) == normalize(plan.linkName)
            }) {
                // The target was not extracted yet (link before target):
                // tarfile's fallback re-extracts a copy.
                try Data(src.content).write(to: path)
                try fm.setAttributes(
                    [.posixPermissions: Int(src.mode ?? plan.mode ?? 0o600)],
                    ofItemAtPath: path.path)
            } else {
                throw TarExtractionError.linkOutside(plan.linkName)
            }
        }
        if plan.kind != .symlink && plan.kind != .dir {
            try setMtime(plan.mtimeSec, at: path)
        }
    }

    private func createParents(for path: URL, destination: URL) throws {
        let fm = FileManager.default
        var dir = path.deletingLastPathComponent()
        while true {
            let relative = dir.path.dropFirst(destination.path.count)
            if dir.path == destination.path || relative.isEmpty {
                break
            }
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path {
                break
            }
            dir = parent
        }
    }

    private func setMtime(_ seconds: Int64, at url: URL) throws {
        // FileManager.setAttributes(.modificationDate) does not work on
        // directories on macOS; use utimes directly, which does.
        var tv = [timeval(tv_sec: Int(seconds), tv_usec: 0),
                  timeval(tv_sec: Int(seconds), tv_usec: 0)]
        let result = url.path.withCString { utimes($0, &tv) }
        if result != 0 {
            throw TarExtractionError.outsideDestination(url.path)
        }
    }

    // MARK: - Helpers

    /// Fold '.' and '..' components; returns "" when the path escapes.
    private func normalize(_ name: String) -> String {
        var parts: [String] = []
        for part in name.split(separator: "/", omittingEmptySubsequences: true) {
            let s = String(part)
            if s == "." {
                continue
            }
            if s == ".." {
                if parts.isEmpty {
                    return ""
                }
                parts.removeLast()
            } else {
                parts.append(s)
            }
        }
        return parts.joined(separator: "/")
    }

    /// True when every component of the name fits the POSIX NAME_MAX minimum
    /// (255 bytes). Components longer than that cannot be written on any
    /// POSIX filesystem, so tarfile skips such members too.
    private func isWritable(_ name: String) -> Bool {
        name.split(separator: "/", omittingEmptySubsequences: true).allSatisfy {
            $0.count <= 255
        }
    }

    private func isInside(path: URL, destination: URL) -> Bool {
        let dest = destination.resolvingSymlinksInPath().path
        let target = path.resolvingSymlinksInPath().path
        return target == dest || target.hasPrefix(dest + "/")
    }
}
