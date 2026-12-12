import XCTest
import Tar

/// Keeps the committed `verify-sample-<format>.tar` archives and
/// `verify-manifest.json` in step with the writer.
///
/// The samples are the writer's own output (see `Sources/Tar/VerifySample.swift`
/// and `scripts/gen-verify-sample.swift`). `scripts/gen-fixtures.py --verify`
/// reads them back with Python's `tarfile` and checks every entry against the
/// manifest. This test is the drift guard: it regenerates the archive bytes
/// and the manifest from the library and fails if the committed files no
/// longer match. If a writer change alters the output, this test fails and
/// the samples must be regenerated with `scripts/gen-verify-sample.swift`.
final class TarVerifySampleTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        root = url
    }

    private let formats: [(label: String, format: TarFormat)] = [
        ("ustar", TarFormat.ustar),
        ("gnu", TarFormat.gnu),
        ("pax", TarFormat.pax),
    ]

    /// The committed sample archives are byte-for-byte the writer's output.
    func testCommittedSamplesMatchWriter() throws {
        for (label, format) in formats {
            let url = root.appendingPathComponent("Tests/Fixtures/verify-sample-\(label).tar")
            let committed = try Data(contentsOf: url)
            let expected = try verifySampleArchiveBytes(format: format)
            XCTAssertEqual(
                committed, Data(expected),
                "verify-sample-\(label).tar drifted from the writer; regenerate with scripts/gen-verify-sample.swift"
            )
        }
    }

    /// The manifest's per-format sha256 and entry list match the writer.
    func testManifestMatchesWriter() throws {
        let manifest = try loadManifest()
        let archives = try requireDict(manifest["archives"], "archives")
        let contentSha = try requireString(manifest["content_sha256"], "content_sha256")
        XCTAssertEqual(contentSha, SHA256.hexDigest(verifySampleContent),
                       "manifest content_sha256 does not match verifySampleContent")

        for (label, format) in formats {
            let arc = try requireDict(archives[label], "archives[\(label)]")
            let sha = try requireString(arc["sha256"], "archives[\(label)].sha256")
            let expectedBytes = try verifySampleArchiveBytes(format: format)
            XCTAssertEqual(sha, SHA256.hexDigest(expectedBytes),
                           "manifest sha256 for \(label) does not match the writer output")

            let entries = try requireArray(arc["entries"], "archives[\(label)].entries")
            let kept = verifySampleKeptEntries(format: format)
            XCTAssertEqual(entries.count, kept.count,
                           "manifest entry count for \(label) does not match the writer")
            for (i, s) in kept.enumerated() {
                let got = try requireDict(entries[i], "archives[\(label)].entries[\(i)]")
                XCTAssertEqual(try requireString(got["name"], "name"), s.name,
                               "\(label) entry \(i) name")
                XCTAssertEqual(try requireString(got["kind"], "kind"), s.kind,
                               "\(label) entry \(i) kind")
                XCTAssertEqual(try requireInt(got["mode"], "mode"), s.mode,
                               "\(label) entry \(i) mode")
                XCTAssertEqual(try requireInt(got["uid"], "uid"), s.uid,
                               "\(label) entry \(i) uid")
                XCTAssertEqual(try requireInt(got["gid"], "gid"), s.gid,
                               "\(label) entry \(i) gid")
                let (sec, nan) = verifySampleEffectiveMtime(s, format: format)
                XCTAssertEqual(try requireInt(got["mtime"], "mtime"), sec,
                               "\(label) entry \(i) mtime")
                if let nan {
                    XCTAssertEqual(try requireInt(got["mtime_nan"], "mtime_nan"), nan,
                                   "\(label) entry \(i) mtime_nan")
                } else {
                    XCTAssertNil(got["mtime_nan"], "\(label) entry \(i) should have no mtime_nan")
                }
                let size: Int64 = s.hasContent ? Int64(verifySampleContent.count) : 0
                XCTAssertEqual(try requireInt(got["size"], "size"), size,
                               "\(label) entry \(i) size")
                if !s.linkName.isEmpty {
                    XCTAssertEqual(try requireString(got["linkname"], "linkname"), s.linkName,
                                   "\(label) entry \(i) linkname")
                } else {
                    XCTAssertNil(got["linkname"], "\(label) entry \(i) should have no linkname")
                }
                if s.hasContent {
                    XCTAssertEqual(try requireString(got["content_sha256"], "content_sha256"),
                                   SHA256.hexDigest(verifySampleContent),
                                   "\(label) entry \(i) content_sha256")
                } else {
                    XCTAssertNil(got["content_sha256"], "\(label) entry \(i) should have no content_sha256")
                }
            }
        }
    }

    // MARK: - Helpers

    private func loadManifest() throws -> [String: Any] {
        let url = root.appendingPathComponent("Tests/Fixtures/verify-manifest.json")
        let data = try Data(contentsOf: url)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VerifySampleError.badShape
        }
        return obj
    }

    private func requireDict(_ v: Any?, _ what: String) throws -> [String: Any] {
        guard let d = v as? [String: Any] else { throw VerifySampleError.badShape }
        return d
    }

    private func requireArray(_ v: Any?, _ what: String) throws -> [[String: Any]] {
        guard let a = v as? [[String: Any]] else { throw VerifySampleError.badShape }
        return a
    }

    private func requireString(_ v: Any?, _ what: String) throws -> String {
        guard let s = v as? String else { throw VerifySampleError.badShape }
        return s
    }

    private func requireInt(_ v: Any?, _ what: String) throws -> Int64 {
        guard let n = v as? NSNumber else { throw VerifySampleError.badShape }
        return n.int64Value
    }
}

private enum VerifySampleError: Error {
    case badShape
}
