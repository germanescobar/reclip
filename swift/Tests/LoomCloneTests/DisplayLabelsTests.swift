import XCTest
@testable import LoomClone

final class DisplayLabelsTests: XCTestCase {
    func testUniqueNamesAreShownAsIs() {
        let labels = DisplayLabels.labels(for: [
            .init(id: 1, name: "Built-in Retina Display"),
            .init(id: 2, name: "DELL U2720Q"),
        ])

        XCTAssertEqual(labels, [1: "Built-in Retina Display", 2: "DELL U2720Q"])
    }

    func testDisplaysSharingANameAreDisambiguatedByID() {
        let labels = DisplayLabels.labels(for: [
            .init(id: 1, name: "Built-in Retina Display"),
            .init(id: 2, name: "DELL U2720Q"),
            .init(id: 3, name: "DELL U2720Q"),
        ])

        XCTAssertEqual(labels, [
            1: "Built-in Retina Display",
            2: "ID 2 · DELL U2720Q",
            3: "ID 3 · DELL U2720Q",
        ])
    }

    /* The closed picker truncates the tail of long labels, so same-name
       displays must already differ within the first few characters. */
    func testDuplicateLabelsDifferAtTheStartSoTruncationKeepsThemDistinct() {
        let longName = "Apple Studio Display with a very long name"
        let labels = DisplayLabels.labels(for: [
            .init(id: 2, name: longName),
            .init(id: 3, name: longName),
        ])

        let visiblePrefixes = Set(labels.values.map { $0.prefix(6) })
        XCTAssertEqual(visiblePrefixes, ["ID 2 ·", "ID 3 ·"])
    }

    func testDisplayWithoutAScreenNameFallsBackToItsID() {
        let labels = DisplayLabels.labels(for: [.init(id: 7, name: nil)])

        XCTAssertEqual(labels, [7: "Display 7"])
    }
}
