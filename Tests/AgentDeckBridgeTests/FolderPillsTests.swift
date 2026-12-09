import XCTest
@testable import AgentDeckBridge

final class FolderPillsTests: XCTestCase {
    private let home = "/Users/someone"

    func testFolderAndEverythingBelowItCarryItsName() {
        let pills = FolderPills("/Users/someone/Notes", home: home)
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes", home: home), "Notes")
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes/Daily/2026", home: home), "Notes")
        XCTAssertNil(pills.label(for: "/Users/someone", home: home))
        XCTAssertNil(pills.label(for: "/Users/someone/Code/app", home: home))
    }

    /// A prefix of the name is not the folder.
    func testMatchesWholeComponentsOnly() {
        let pills = FolderPills("/Users/someone/Notes", home: home)
        XCTAssertNil(pills.label(for: "/Users/someone/Notes2", home: home))
        XCTAssertNil(pills.label(for: "/Users/someone/Notes-old/x", home: home))
    }

    /// Compared without case, labelled as it was written.
    func testTildeTrailingSlashAndCase() {
        let pills = FolderPills("~/Notes/", home: home)
        XCTAssertEqual(pills.folders, [.init(path: "/users/someone/notes", label: "Notes")])
        XCTAssertEqual(pills.label(for: "/Users/someone/NOTES/Daily", home: home), "Notes")
        XCTAssertEqual(pills.label(for: "~/notes", home: home), "Notes")
    }

    func testSeveralFoldersStrayEntriesAndNesting() {
        let pills = FolderPills(" ~/Notes : :/Volumes/Writing:/:~/Notes/Book", home: home)
        XCTAssertEqual(pills.folders.map(\.label), ["Notes", "Writing", "Book"])
        XCTAssertEqual(pills.label(for: "/Volumes/Writing/essay", home: home), "Writing")
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes/Book/ch7", home: home), "Book")
        XCTAssertEqual(pills.label(for: "/Users/someone/Notes/Daily", home: home), "Notes")
        XCTAssertNil(pills.label(for: "/Volumes/Other", home: home))
    }

    func testUnsetMatchesNothing() {
        XCTAssertTrue(FolderPills(nil, home: home).isEmpty)
        XCTAssertNil(FolderPills("", home: home).label(for: "/Users/someone/Notes", home: home))
        XCTAssertNil(FolderPills("~/Notes", home: home).label(for: "", home: home))
    }
}
