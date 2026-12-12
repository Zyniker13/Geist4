import Foundation
import Tar
import XCTest

/// M4 fuzz: a seeded fuzz test shows every input reading or failing with an
/// error, never a crash or a hang.
///
/// The test mutates a pool of base archives (the four fixtures and the
/// vendored Go archives) with a seeded PRNG, then reads each mutated archive
/// with both the one-shot `TarReader` and the streaming `TarStreamReader`.
/// Every input must either read cleanly or throw `TarError.malformed` — a
/// crash (a trap) or a hang would fail the test; a hang is additionally
/// caught by the time limit in `scripts/check.sh`.
///
/// The default iteration count is 5,000 (the `scripts/check.sh` budget). Set
/// the `TAR_FUZZ_ITERATIONS` environment variable to run more (100,000 in the
/// full mode).
final class TarFuzzTests: XCTestCase {
    private var repoRoot: URL!
    private var baseArchives: [[UInt8]] = []

    override func setUpWithError() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() } // Tests/TarTests -> repo root
        repoRoot = url
        // Load the base archives: the four fixtures and the Go archives.
        let fixturesDir = repoRoot.appendingPathComponent("Tests/Fixtures")
        for name in ["ustar.tar", "gnu.tar", "pax.tar", "empty.tar"] {
            if let data = try? Data(contentsOf: fixturesDir.appendingPathComponent(name)) {
                baseArchives.append([UInt8](data))
            }
        }
        let goDir = repoRoot.appendingPathComponent("Tests/Conformance/go")
        if let items = try? FileManager.default.contentsOfDirectory(atPath: goDir.path) {
            for name in items where name.hasSuffix(".tar") {
                if let data = try? Data(contentsOf: goDir.appendingPathComponent(name)) {
                    baseArchives.append([UInt8](data))
                }
            }
        }
        // Drop empty archives (mutating them is pointless).
        baseArchives.removeAll { $0.isEmpty }
        if baseArchives.isEmpty {
            throw TarError.malformed("no base archives found for fuzzing")
        }
    }

    /// A small, fast, deterministic PRNG (xorshift64) so the fuzz is seeded
    /// and reproducible.
    private struct Xorshift64 {
        var state: UInt64
        init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        mutating func next(in range: Range<UInt8>) -> UInt8 {
            let span = UInt64(range.upperBound - range.lowerBound)
            return UInt8(truncatingIfNeeded: next() % span) &+ range.lowerBound
        }
    }

    /// Mutate a base archive with the PRNG: set, flip, and swap random bytes,
    /// and occasionally truncate or extend the length.
    private func mutate(_ data: [UInt8], rng: inout Xorshift64) -> [UInt8] {
        var out = data
        let n = out.count
        guard n > 0 else { return out }
        // A handful of random byte edits.
        let edits = Int(rng.next(in: 0..<8)) + 1
        for _ in 0..<edits {
            let i = Int(rng.next() % UInt64(n))
            switch rng.next(in: 0..<3) {
            case 0: out[i] = UInt8(truncatingIfNeeded: rng.next())
            case 1: out[i] ^= 0xFF
            default:
                let j = Int(rng.next() % UInt64(n))
                out.swapAt(i, j)
            }
        }
        // Occasionally truncate or extend.
        switch rng.next(in: 0..<4) {
        case 0:
            let cut = Int(rng.next() % UInt64(n + 1))
            out = Array(out[0..<cut])
        case 1:
            let extra = Int(rng.next() % 1024)
            out.append(contentsOf: [UInt8](repeating: 0, count: extra))
        default:
            break
        }
        return out
    }

    func testSeededFuzz() throws {
        let iterations = Int(ProcessInfo.processInfo.environment["TAR_FUZZ_ITERATIONS"] ?? "") ?? 5000
        var rng = Xorshift64(seed: 0x5EED_2026_1211)
        var readOK = 0
        var errored = 0
        for i in 0..<iterations {
            let base = baseArchives[Int(rng.next() % UInt64(baseArchives.count))]
            let mutated = mutate(base, rng: &rng)
            // One-shot: must read or throw, never crash.
            do {
                _ = try TarReader().read(mutated)
                readOK += 1
            } catch is TarError {
                errored += 1
            } catch {
                XCTFail("iteration \(i): one-shot threw non-TarError: \(error)")
                return
            }
            // Streaming: must read or throw, never crash or hang.
            do {
                var reader = TarStreamReader(source: ChunkedSource(mutated, chunkSize: 1))
                while try reader.next() != nil {
                    while try reader.readContentPiece(maxSize: 4096) != nil {}
                }
                readOK += 1
            } catch is TarError {
                errored += 1
            } catch {
                XCTFail("iteration \(i): streaming threw non-TarError: \(error)")
                return
            }
        }
        XCTAssertEqual(readOK + errored, iterations * 2,
                       "every input must read or error")
    }
}
