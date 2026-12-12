import XCTest
@testable import Tar

final class SkeletonTests: XCTestCase {
    func testArchiveSkeleton() {
        let archive = TarArchive(entries: [
            TarEntry(name: "a", size: 1, content: TarContent(inline: [1])),
        ])
        XCTAssertEqual(archive.entries.count, 1)
        XCTAssertEqual(archive.entries[0].name, "a")
    }
}
