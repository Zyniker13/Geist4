import Foundation
import Tar
import XCTest

/// M6 safe extraction: every archive in `Tests/Fixtures/unsafe-archives.json`
/// must either be refused with the recorded error (nothing written outside the
/// destination) or extract to the recorded tree.
///
/// The oracle is a real `tarfile.extractall(filter="data")` run recorded by
/// `scripts/gen-unsafe-fixtures.py` with umask pinned to 0o022.
final class TarExtractorTests: XCTestCase {
    private var repoRoot: URL!

    override func setUpWithError() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        repoRoot = url
    }

    func testUnsafeArchives() throws {
        let jsonURL = repoRoot.appendingPathComponent("Tests/Fixtures/unsafe-archives.json")
        let data = try Data(contentsOf: jsonURL)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cases = obj["cases"] as? [String: [String: Any]] else {
            XCTFail("unsafe-archives.json has unexpected shape")
            return
        }
        var failures: [String] = []
        var checked = 0
        for (slug, spec) in cases.sorted(by: { $0.key < $1.key }) {
            guard let file = spec["file"] as? String else {
                failures.append("\(slug): no file")
                continue
            }
            let arcURL = repoRoot.appendingPathComponent("Tests/Fixtures/\(file)")
            guard let arc = try? Data(contentsOf: arcURL) else {
                failures.append("\(slug): \(file) missing on disk")
                continue
            }
            let entries = (try? TarReader().read([UInt8](arc))) ?? []
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("swift-tar-m6-\(slug)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dest) }
            if let wantError = spec["error"] as? String {
                do {
                    try TarExtractor().extract(entries, to: dest)
                    failures.append("\(slug): extracted, want \(wantError)")
                } catch let e as TarExtractionError {
                    if Self.errorName(e) == wantError {
                        checked += 1
                    } else {
                        failures.append("\(slug): \(Self.errorName(e)), want \(wantError)")
                    }
                } catch {
                    failures.append("\(slug): \(error), want \(wantError)")
                }
            } else if let wantTree = spec["tree"] as? [[String: Any]] {
                do {
                    try TarExtractor().extract(entries, to: dest)
                    if let f = Self.compareTree(dest: dest, want: wantTree) {
                        failures.append("\(slug): \(f)")
                    } else {
                        checked += 1
                    }
                } catch {
                    failures.append("\(slug): \(error), want tree")
                }
            }
        }
        print("== M6 unsafe archives: \(checked) checked ==")
        if !failures.isEmpty {
            XCTFail("M6 extraction failures:\n" + failures.joined(separator: "\n"))
        }
    }

    /// Each committed fixture must extract to the tree tarfile produces under
    /// the data filter (specials skipped, recorded in the fixtures section of
    /// unsafe-archives.json). The extractor must reproduce kind, mode,
    /// linkname, content, and mtime for every entry.
    func testFixturesExtractToOracleTree() throws {
        let jsonURL = repoRoot.appendingPathComponent("Tests/Fixtures/unsafe-archives.json")
        let data = try Data(contentsOf: jsonURL)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fixtures = obj["fixtures"] as? [String: [[String: Any]]] else {
            XCTFail("unsafe-archives.json has no fixtures section")
            return
        }
        var failures: [String] = []
        var checked = 0
        for (fmt, wantTree) in fixtures.sorted(by: { $0.key < $1.key }) {
            let url = repoRoot.appendingPathComponent("Tests/Fixtures/\(fmt).tar")
            guard let arc = try? Data(contentsOf: url) else {
                failures.append("\(fmt).tar: missing on disk")
                continue
            }
            let all = (try? TarReader().read([UInt8](arc))) ?? []
            // The oracle tree skips specials (the data filter refuses them);
            // the extractor must produce the same tree from the rest.
            let entries = all.filter { entry in
                entry.typeFlag != 0x33 && entry.typeFlag != 0x34 && entry.typeFlag != 0x36
            }
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("swift-tar-m6-\(fmt)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dest) }
            do {
                try TarExtractor().extract(entries, to: dest)
                if let f = Self.compareTree(dest: dest, want: wantTree) {
                    failures.append("\(fmt).tar: \(f)")
                } else {
                    checked += wantTree.count
                }
            } catch {
                failures.append("\(fmt).tar: \(error), want tree")
            }
        }
        print("== M6 fixture trees: \(checked) entries compared ==")
        if !failures.isEmpty {
            XCTFail("M6 fixture-tree failures:\n" + failures.joined(separator: "\n"))
        }
    }

    /// The committed fixture archives contain a FIFO and device files, which
    /// the data filter refuses. TarExtractor must refuse them too, with
    /// specialFile, before writing anything.
    func testFixturesRefusedBecauseOfSpecials() throws {
        var failures: [String] = []
        for fmt in ["ustar", "gnu", "pax"] {
            let url = repoRoot.appendingPathComponent("Tests/Fixtures/\(fmt).tar")
            guard let arc = try? Data(contentsOf: url) else {
                failures.append("\(fmt).tar: missing on disk")
                continue
            }
            let entries = (try? TarReader().read([UInt8](arc))) ?? []
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("swift-tar-m6-\(fmt)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dest) }
            do {
                try TarExtractor().extract(entries, to: dest)
                failures.append("\(fmt).tar: extracted, want specialFile")
            } catch let e as TarExtractionError {
                guard case .specialFile = e else {
                    failures.append("\(fmt).tar: \(Self.errorName(e)), want specialFile")
                    continue
                }
            } catch {
                failures.append("\(fmt).tar: \(error), want specialFile")
            }
            // Nothing may have been written: the refusal happens in phase 1.
            if FileManager.default.fileExists(atPath: dest.path) {
                failures.append("\(fmt).tar: destination created despite refusal")
            }
        }
        if !failures.isEmpty {
            XCTFail("M6 fixture refusals:\n" + failures.joined(separator: "\n"))
        }
    }

    /// With allowSpecials, FIFOs and device files are extracted as empty
    /// files instead of refused; the caller explicitly opted in.
    func testAllowSpecialsExtractsThemAsFiles() throws {
        let url = repoRoot.appendingPathComponent("Tests/Fixtures/unsafe/fifo.tar")
        guard let arc = try? Data(contentsOf: url) else {
            XCTFail("fifo.tar missing")
            return
        }
        let entries = (try? TarReader().read([UInt8](arc))) ?? []
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-tar-m6-specials-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dest) }
        do {
            try TarExtractor(options: TarExtractOptions(allowSpecials: true))
                .extract(entries, to: dest)
        } catch {
            XCTFail("allowSpecials extraction threw: \(error)")
            return
        }
        let pipe = dest.appendingPathComponent("pipe")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: pipe.path) else {
            XCTFail("pipe not extracted")
            return
        }
        let type = attrs[.type] as? FileAttributeType
        guard type == .typeRegular else {
            XCTFail("pipe is \(String(describing: type)), want regular file")
            return
        }
        let size = (attrs[.size] as? Int) ?? -1
        guard size == 0 else {
            XCTFail("pipe size \(size), want 0")
            return
        }
    }

    // MARK: - Helpers

    private static func errorName(_ e: TarExtractionError) -> String {
        switch e {
        case .outsideDestination: return "outsideDestination"
        case .absolutePath: return "absolutePath"
        case .absoluteLink: return "absoluteLink"
        case .linkOutside: return "linkOutside"
        case .specialFile: return "specialFile"
        }
    }

    /// Compare the extracted tree against the recorded manifest. Only the
    /// manifest-listed paths are compared (side-effect parent directories are
    /// not archive members). Symlink mtimes are not compared: the extractor
    /// does not set them, matching tarfile, so they are creation time.
    private static func compareTree(dest: URL, want: [[String: Any]]) -> String? {
        let fm = FileManager.default
        for rec in want {
            guard let path = rec["path"] as? String else { continue }
            let url = dest.appendingPathComponent(path)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path) else {
                return "\(path): missing"
            }
            if let wantKind = rec["kind"] as? String {
                let kind: String
                if let type = attrs[.type] as? FileAttributeType {
                    switch type {
                    case .typeDirectory: kind = "dir"
                    case .typeSymbolicLink: kind = "symlink"
                    default: kind = "file"
                    }
                } else {
                    kind = "other"
                }
                if kind != wantKind {
                    return "\(path): kind \(kind), want \(wantKind)"
                }
            }
            if wantKindIsSymlink(rec) {
                // Symlink modes are platform-dependent (lchmod is not
                // portable); skip the mode check for symlinks.
            } else if let wantMode = rec["mode"] as? Int,
                      let gotMode = attrs[.posixPermissions] as? Int,
                      gotMode != wantMode {
                return "\(path): mode \(String(gotMode, radix: 8)), want \(String(wantMode, radix: 8))"
            }
            if let wantLink = rec["linkname"] as? String {
                let gotLink = try? fm.destinationOfSymbolicLink(atPath: url.path)
                guard gotLink == wantLink else {
                    return "\(path): linkname \(String(describing: gotLink)), want \(wantLink)"
                }
            }
            if let wantHex = rec["content_hex"] as? String {
                let gotData = (try? Data(contentsOf: url)) ?? Data()
                let gotHex = gotData.map { String(format: "%02x", $0) }.joined()
                if gotHex != wantHex {
                    return "\(path): content mismatch"
                }
            }
            if let wantMtime = rec["mtime"] as? Int, wantKindIsSymlink(rec) == false {
                // FileManager caches directory attributes on macOS; read the
                // mtime with stat(2) so the check sees the real value.
                let gotMtime = Self.fileMtime(url.path)
                if gotMtime != wantMtime {
                    return "\(path): mtime \(gotMtime ?? -1), want \(wantMtime)"
                }
            }
        }
        return nil
    }

    private static func wantKindIsSymlink(_ rec: [String: Any]) -> Bool {
        (rec["kind"] as? String) == "symlink"
    }

    /// Read a file's mtime with stat(2). FileManager caches directory
    /// attributes on macOS, so the test must not trust attributesOfItem here.
    private static func fileMtime(_ path: String) -> Int? {
        #if canImport(Darwin) || canImport(Glibc)
        var st = stat()
        if path.withCString({ stat($0, &st) }) != 0 {
            return nil
        }
        #if canImport(Darwin)
        return Int(st.st_mtimespec.tv_sec)
        #elseif canImport(Glibc)
        return Int(st.st_mtim.tv_sec)
        #else
        return nil
        #endif
        #else
        return nil
        #endif
    }
}
