//
//  TestFixtures.swift
//  SimpleScriptureTests
//
//  Reads the files captured from the live SWORD engine, which is gone.
//

import XCTest

/// `Tests/Fixtures`, from the test bundle it is copied into.
///
/// Not from the source tree by `#filePath`: that path is there only on the Mac
/// that compiled the tests. Xcode Cloud builds on one machine and tests on
/// another, which gets the built products alone. There four tests failed and
/// nine more skipped, so the run reported green for comparisons it never made
/// (build 50, 2026-12-30).
enum TestFixtures {
    private final class BundleToken {}

    /// Throws where the file is missing, which fails the test. Don't make it a
    /// skip: a fixture cannot be captured again, so one that is not there is a
    /// gate that has stopped running.
    static func text(_ name: String) throws -> String {
        let bundle = Bundle(for: BundleToken.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"),
            "The test bundle has no Fixtures/\(name)."
        )
        return try String(contentsOf: url, encoding: .utf8)
    }
}
