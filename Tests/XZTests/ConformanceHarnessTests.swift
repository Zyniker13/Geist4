import Foundation
import XZ
import XCTest

/// M0 conformance harness: runs every conformance case (the vendored
/// reference test files and the generated fixtures) against the library,
/// counts the passes, and checks the result against
/// `Tests/Conformance/expected-failures.txt`.
///
/// The harness fails on any failing case the list doesn't name, and on any
/// listed case that passes, so the list only ever shrinks. At M0 the decoder
/// is a stub, so every case fails and the list names them all.
final class ConformanceHarnessTests: XCTestCase {
    private var repoRoot: URL!

    override func setUpWithError() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url = url.deletingLastPathComponent() }
        repoRoot = url
    }

    /// Every conformance case, as (name, path, expectedOutcome).
    ///
    /// `expectedOutcome` is "ok" when the case must decode, "error" when it
    /// must fail, and "unsupported" when it must give the unsupported error.
    private func conformanceCases() throws -> [(name: String, path: URL, outcome: String)] {
        var cases: [(String, URL, String)] = []

        // The vendored reference test files, per expected.json.
        let expectedURL = repoRoot.appendingPathComponent("Tests/Conformance/expected.json")
        let expectedData = try Data(contentsOf: expectedURL)
        let expected = try JSONSerialization.jsonObject(with: expectedData) as? [String: [String: Any]] ?? [:]
        let refDir = repoRoot.appendingPathComponent("vendor/xz/tests/files")
        for (name, spec) in expected.sorted(by: { $0.key < $1.key }) {
            guard let kind = spec["kind"] as? String else { continue }
            let path = refDir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            // good -> ok, bad -> error, unsupported -> unsupported.
            let outcome: String
            switch kind {
            case "good": outcome = "ok"
            case "bad": outcome = "error"
            case "unsupported": outcome = "unsupported"
            default: outcome = "error"
            }
            cases.append((name, path, outcome))
        }

        // The generated fixtures, per manifest.json. Every fixture must decode.
        let manifestURL = repoRoot.appendingPathComponent("Tests/Conformance/fixtures/manifest.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any] ?? [:]
        if let fixtures = manifest["fixtures"] as? [[String: Any]] {
            let fxDir = repoRoot.appendingPathComponent("Tests/Conformance/fixtures")
            for f in fixtures.sorted(by: { ($0["file"] as? String ?? "") < ($1["file"] as? String ?? "") }) {
                guard let file = f["file"] as? String else { continue }
                let path = fxDir.appendingPathComponent(file)
                guard FileManager.default.fileExists(atPath: path.path) else { continue }
                cases.append((file, path, "ok"))
            }
        }
        return cases
    }

    /// The set of case names listed in expected-failures.txt.
    private func expectedFailures() throws -> Set<String> {
        let url = repoRoot.appendingPathComponent("Tests/Conformance/expected-failures.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var set = Set<String>()
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            // Format: <name> <reason>
            set.insert(String(trimmed.split(separator: " ", maxSplits: 1)[0]))
        }
        return set
    }

    func testConformanceHarness() throws {
        let cases = try conformanceCases()
        let listed = try expectedFailures()

        var passed: [String] = []
        var failed: [String] = []
        var unlistedFailures: [String] = []
        var listedButPassing: [String] = []

        for c in cases {
            // Decode the case with the real decoder and classify the outcome.
            let result = decodeOutcome(c.path)
            let ok = result == c.outcome
            if ok {
                passed.append(c.name)
                if listed.contains(c.name) { listedButPassing.append(c.name) }
            } else {
                failed.append(c.name)
                if !listed.contains(c.name) { unlistedFailures.append(c.name) }
            }
        }

        print("== M0 conformance harness: \(passed.count)/\(cases.count) passing ==")

        var problems: [String] = []
        if !unlistedFailures.isEmpty {
            problems.append("failing cases not in expected-failures.txt: "
                + unlistedFailures.prefix(10).joined(separator: ", ")
                + (unlistedFailures.count > 10 ? " (+\(unlistedFailures.count - 10) more)" : ""))
        }
        if !listedButPassing.isEmpty {
            problems.append("listed failures that now pass: "
                + listedButPassing.prefix(10).joined(separator: ", ")
                + (listedButPassing.count > 10 ? " (+\(listedButPassing.count - 10) more)" : ""))
        }
        if !problems.isEmpty {
            XCTFail("conformance harness:\n" + problems.joined(separator: "\n"))
        }
    }

    /// Decode a file and classify the outcome: "ok" when it decodes,
    /// "unsupported" when it uses a filter or check this version does not
    /// support, and "error" for any other failure.
    private func decodeOutcome(_ path: URL) -> String {
        guard let data = try? Data(contentsOf: path) else { return "error" }
        do {
            _ = try XZLibrary().decode([UInt8](data))
            return "ok"
        } catch let error as XZError {
            switch error {
            case .unsupportedFilter:
                return "unsupported"
            default:
                return "error"
            }
        } catch {
            return "error"
        }
    }
}
