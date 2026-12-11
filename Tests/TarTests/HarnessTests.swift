import Foundation
import Tar
import XCTest

/// The M0 conformance harness.
///
/// It loads every fixture and every vendored Go archive, attempts to read each
/// with `TarReader`, and prints the pass count per source and per format. It
/// enforces the `expected-failures.txt` invariant: an archive listed there must
/// still be failing, so the list only ever shrinks. At M0 the reader is a stub,
/// so every archive fails and the starting pass count is zero.
final class HarnessTests: XCTestCase {
    private let reader = TarReader()

    /// A source of archives: a directory, a label, and (for fixtures) the
    /// format each file is written in.
    private struct Source {
        let label: String
        let dir: URL
        /// Format per file name; empty for sources whose format is read from
        /// `expected.json`.
        let format: [String: String]
    }

    /// One line of `expected-failures.txt`.
    private struct ExpectedFailure {
        let name: String
        let reason: String
    }

    private var failures: [String: ExpectedFailure] = [:]
    private var sources: [Source] = []
    private var repoRoot: URL!

    override func setUpWithError() throws {
        repoRoot = Self.repoRoot()
        let fixtures = repoRoot.appendingPathComponent("Tests/Fixtures")
        let go = repoRoot.appendingPathComponent("Tests/Conformance/go")
        sources = [
            Source(label: "fixtures", dir: fixtures,
                   format: ["ustar.tar": "ustar", "gnu.tar": "gnu",
                            "pax.tar": "pax", "empty.tar": "empty"]),
            Source(label: "go", dir: go, format: [:]),
        ]
        failures = try Self.loadExpectedFailures(
            fixtures.appendingPathComponent("expected-failures.txt"))
    }

    /// The repository root, derived from this source file's path so the test
    /// finds the fixtures without SPM resource bundling.
    private static func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        // <root>/Tests/TarTests/HarnessTests.swift -> <root>
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        return url
    }

    private static func loadExpectedFailures(_ url: URL) throws -> [String: ExpectedFailure] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var out: [String: ExpectedFailure] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            // <name>\t<reason>
            let parts = line.components(separatedBy: "\t")
            guard parts.count >= 2 else {
                throw HarnessError.malformedLine(line)
            }
            let name = parts[0]
            let reason = parts.dropFirst().joined(separator: "\t")
            if out[name] != nil {
                throw HarnessError.duplicate(name)
            }
            out[name] = ExpectedFailure(name: name, reason: reason)
        }
        return out
    }

    /// Read one archive and report whether it passed.
    private func attempt(_ data: [UInt8]) -> Bool {
        do {
            _ = try reader.read(data)
            return true
        } catch {
            return false
        }
    }

    func testHarness() throws {
        var perSource: [String: (pass: Int, total: Int)] = [:]
        var perFormat: [String: (pass: Int, total: Int)] = [:]
        var violations: [String] = []
        var missing: [String] = []

        for source in sources {
            let files = try FileManager.default.contentsOfDirectory(atPath: source.dir.path)
                .filter { $0.hasSuffix(".tar") }
                .sorted()
            for file in files {
                let key = "\(source.label)/\(file)"
                let format = source.format[file] ?? Self.formatFromExpected(
                    repoRoot, source.label, file)
                let url = source.dir.appendingPathComponent(file)
                guard let data = try? Data(contentsOf: url) else {
                    missing.append(key)
                    continue
                }
                let passed = attempt([UInt8](data))
                perSource[source.label, default: (0, 0)].pass += passed ? 1 : 0
                perSource[source.label, default: (0, 0)].total += 1
                perFormat[format, default: (0, 0)].pass += passed ? 1 : 0
                perFormat[format, default: (0, 0)].total += 1

                if let expected = failures[key] {
                    // Listed: it must still be failing.
                    if passed {
                        violations.append("\(key) (expected to fail: \(expected.reason))")
                    }
                } else if !passed {
                    // Not listed and failing: allowed while the reader is
                    // incomplete, but recorded so the list can be kept in sync.
                    // (At M0 every archive is listed, so this is empty.)
                }
            }
        }

        // A listed archive that is not on disk is a broken list.
        for key in failures.keys {
            let sourceLabel = key.split(separator: "/").first.map(String.init) ?? ""
            let file = key.split(separator: "/").last.map(String.init) ?? ""
            let dir = sources.first { $0.label == sourceLabel }?.dir
            if let dir, !FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(file).path) {
                missing.append(key)
            }
        }

        // Print the report.
        print("== swift-tar M0 harness ==")
        for (source, c) in perSource.sorted(by: { $0.key < $1.key }) {
            print("  \(source): \(c.pass)/\(c.total) passing")
        }
        print("  by format:")
        for (format, c) in perFormat.sorted(by: { $0.key < $1.key }) {
            print("    \(format): \(c.pass)/\(c.total) passing")
        }

        if !missing.isEmpty {
            XCTFail("archives listed in expected-failures.txt but missing on disk: \(missing)")
        }
        if !violations.isEmpty {
            XCTFail("expected-failures.txt lists archives that now pass (remove them): \(violations)")
        }
    }

    /// The format of a Go archive, from the first entry in `expected.json`.
    private static func formatFromExpected(_ root: URL, _ label: String, _ file: String) -> String {
        guard label == "go" else { return "unknown" }
        let url = root.appendingPathComponent("Tests/Conformance/go/expected.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arc = obj[file] as? [String: Any],
              let entries = arc["entries"] as? [[String: Any]],
              let first = entries.first,
              let format = first["format"] as? String else {
            return "unknown"
        }
        return format
    }
}

private enum HarnessError: Error {
    case malformedLine(String)
    case duplicate(String)
}
