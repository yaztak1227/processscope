import Foundation
import XCTest
@testable import ProcessScope
import ProcessCore

final class ProcessHistoryViewTests: XCTestCase {
    func testPlotLayoutSeparatesTitlePlotTimeAndLegendAtMinimumGraphHeight() {
        // The minimum-window/detail-open probe gives each of the two charts
        // roughly half of a 178pt graph view after outer padding.
        let layout = ProcessHistoryPlotLayout(rect: NSRect(x: 0, y: 0, width: 779, height: 75))

        XCTAssertTrue(layout.regionsDoNotOverlap)
        XCTAssertGreaterThan(layout.plotRect.width, 0)
        XCTAssertGreaterThan(layout.plotRect.height, 0)
        XCTAssertLessThanOrEqual(layout.maximumValueRect.maxX, layout.plotRect.minX)
        XCTAssertLessThanOrEqual(layout.minimumValueRect.maxX, layout.plotRect.minX)
    }

    func testHistoryAxisUsesObservedTimestampBounds() {
        let start = Date(timeIntervalSince1970: 10_000)
        let points = [
            ProcessHistoryPoint(timestamp: start, cpuPercent: 1),
            ProcessHistoryPoint(timestamp: start.addingTimeInterval(15), cpuPercent: 2),
            ProcessHistoryPoint(timestamp: start.addingTimeInterval(40), cpuPercent: nil)
        ]

        let axis = ProcessHistoryTimeAxis(points: points, fallbackEnd: start.addingTimeInterval(600))

        XCTAssertEqual(axis.minimumDate, start)
        XCTAssertEqual(axis.maximumDate, start.addingTimeInterval(40))
        XCTAssertEqual(axis.span, 40, accuracy: 0.001)
        XCTAssertEqual(axis.fraction(for: start), 0, accuracy: 0.001)
        XCTAssertEqual(axis.fraction(for: start.addingTimeInterval(40)), 1, accuracy: 0.001)
    }

    func testHistoryAxisPadsOneObservationWithoutInventingAtenMinuteRange() {
        let observed = Date(timeIntervalSince1970: 20_000)
        let axis = ProcessHistoryTimeAxis(
            points: [ProcessHistoryPoint(timestamp: observed, footprintBytes: 1)],
            fallbackEnd: observed.addingTimeInterval(600)
        )

        XCTAssertEqual(axis.span, 60, accuracy: 0.001)
        XCTAssertEqual(axis.fraction(for: observed), 0.5, accuracy: 0.001)
    }

    func testMemoryScaleUsesNumericByteValuesForMaximumAndPlotFraction() throws {
        let mebibyte = UInt64(1024 * 1024)
        let points = [
            ProcessHistoryPoint(timestamp: Date(), footprintBytes: 80 * mebibyte, residentBytes: 204 * mebibyte)
        ]

        let footprint = ProcessHistoryValueScale.memoryValue(points[0].footprintBytes)
        let maximum = ProcessHistoryValueScale.maximumMemory(points: points)

        XCTAssertEqual(footprint, 80 * Double(mebibyte))
        XCTAssertEqual(maximum, 204 * Double(mebibyte))
        let fraction = try XCTUnwrap(ProcessHistoryValueScale.normalizedFraction(value: footprint, maximum: maximum))
        XCTAssertEqual(fraction, 80.0 / 204.0, accuracy: 0.000_001)
        XCTAssertNil(ProcessHistoryValueScale.memoryValue(nil))
        XCTAssertNil(ProcessHistoryValueScale.normalizedFraction(value: nil, maximum: maximum))
    }
}
