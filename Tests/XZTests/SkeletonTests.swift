import Foundation
import XZ
import XCTest

/// M0 skeleton test: the package builds and the placeholder type exists.
final class SkeletonTests: XCTestCase {
    func testPackageBuilds() {
        let xz = XZLibrary()
        _ = xz
    }
}
