import XCTest
@testable import ProcessScope
import ProcessCore

final class ProcessScopeLayoutTests: XCTestCase {
    func testMinimumWindowSizesProducePositiveTableFrameAndVisibleRows() {
        let columnWidth: CGFloat = 1_950
        let cases: [(CGSize, CGSize)] = [
            (CGSize(width: 1_020, height: 560), CGSize(width: 800, height: 410)),
            (CGSize(width: 1_380, height: 780), CGSize(width: 1_160, height: 630))
        ]

        for (_, viewport) in cases {
            let frame = ProcessScopeLayoutMetrics.tableDocumentSize(
                viewport: viewport,
                columnsWidth: columnWidth,
                rowCount: 32
            )
            XCTAssertGreaterThan(frame.width, 0, "table width must be positive")
            XCTAssertGreaterThan(frame.height, 0, "table height must be positive")
            XCTAssertGreaterThan(ProcessScopeLayoutMetrics.visibleRowCount(viewportHeight: viewport.height), 0)
            XCTAssertTrue(ProcessScopeLayoutMetrics.hasUsableTableFrame(
                viewport: viewport,
                columnsWidth: columnWidth,
                rowCount: 32
            ))
        }
    }

    func testDocumentWidthPreservesColumnsForHorizontalScrolling() {
        let viewport = CGSize(width: 800, height: 410)
        let frame = ProcessScopeLayoutMetrics.tableDocumentSize(
            viewport: viewport,
            columnsWidth: 1_950,
            rowCount: 32
        )
        XCTAssertEqual(frame.width, 1_950, accuracy: 0.01)
        XCTAssertGreaterThan(frame.height, viewport.height)
    }

    func testPresetWidthShrinkClampsHorizontalScrollOrigin() {
        let origin = CGPoint(x: 1_100, y: 900)
        let clamped = ProcessScopeLayoutMetrics.clampedScrollOrigin(
            origin,
            documentSize: CGSize(width: 900, height: 700),
            viewport: CGSize(width: 800, height: 400)
        )
        XCTAssertEqual(clamped.x, 100, accuracy: 0.01)
        XCTAssertEqual(clamped.y, 300, accuracy: 0.01)
    }

    func testHistoryProbeRequiresBothGraphAndEmptyEventViewport() {
        let detailRect = ProcessScopeLayoutProbeRect(CGRect(x: 0, y: 0, width: 780, height: 40))
        let detailViewport = ProcessScopeLayoutProbeRect(CGRect(x: 0, y: 0, width: 780, height: 108))
        let detailDocument = ProcessScopeLayoutProbeRect(CGRect(x: 0, y: 0, width: 780, height: 220))
        let longText = ProcessScopeLongTextLayoutProbe(
            viewportFrame: detailViewport,
            contentFrame: detailDocument,
            endMarkerFrame: detailRect,
            bottomVisibleRect: detailViewport,
            hasVerticalScroller: true,
            hasOverflow: true,
            bottomReached: true
        )
        let detailGeometry = ProcessScopeDetailLayoutProbe(
            viewportFrame: detailViewport,
            documentFrame: detailDocument,
            titleFrame: detailRect,
            metadataFrame: detailRect,
            noteFrame: detailRect,
            initialVisibleRect: detailViewport,
            bottomVisibleRect: detailViewport,
            titleFullyVisible: true,
            metadataVisibleHeight: 40,
            metadataLineHeight: 12,
            initialMetadataVisible: true,
            bottomNoteFullyVisible: true,
            bottomNoteVisible: true,
            longText: longText
        )

        func result(graphHeight: Double = 188, clipHeight: Double = 80) -> ProcessScopeLayoutProbeResult {
            ProcessScopeLayoutProbeResult(
                resourceMode: .overview,
                tab: .history,
                detailsExpanded: true,
                detailsVisible: true,
                windowWidth: 1_020,
                windowHeight: 560,
                rootWidth: 1_020,
                contentWidth: 831,
                activeViewWidth: 799,
                activeViewHeight: 298,
                clipWidth: 799,
                clipHeight: clipHeight,
                tableWidth: 797,
                tableHeight: 24,
                visibleRows: 0,
                rowCount: 0,
                detailHeight: 120,
                footerWidth: 799,
                footerHeight: 32,
                footerMeterBarWidths: [90, 90, 90],
                historyGraphWidth: 799,
                historyGraphHeight: graphHeight,
                detailGeometry: detailGeometry
            )
        }

        XCTAssertTrue(result().hasUsableFrame, "an empty event list is valid when its real viewport is positive")
        XCTAssertFalse(result(graphHeight: 0).hasUsableFrame, "a collapsed history graph must fail the probe")
        XCTAssertFalse(result(clipHeight: 0).hasUsableFrame, "a collapsed event viewport must fail the probe")
    }

    @MainActor
    func testDetailPanelKeepsLongContentReachableAtMinimumWindow() {
        let controller = ProcessScopeViewController()
        let results = controller.layoutProbe(windowSize: CGSize(width: 1_020, height: 560))
        let values = controller.detailLayoutProbeValues()
        let expectedStateCount = ProcessResourceMode.allCases.count
            * ProcessScopeLayoutProbeTab.allCases.count * 2

        XCTAssertEqual(ProcessResourceMode.allCases.count, 4)
        XCTAssertEqual(ProcessScopeLayoutProbeTab.allCases.count, 3)
        XCTAssertEqual(expectedStateCount, 24)
        XCTAssertEqual(results.count, expectedStateCount)
        XCTAssertEqual(values.panelHeight, 120, accuracy: 0.5)
        XCTAssertGreaterThan(values.viewportHeight, 0)
        XCTAssertGreaterThan(values.documentHeight, 0)
        XCTAssertTrue(values.hasVerticalScroller)

        let allExpanded = results.filter(\.detailsExpanded)
        XCTAssertEqual(allExpanded.count, expectedStateCount / 2)
        XCTAssertTrue(allExpanded.allSatisfy { $0.windowWidth == 1_020 })
        XCTAssertTrue(allExpanded.allSatisfy { $0.windowHeight == 560 })
        for result in allExpanded {
            guard let geometry = result.detailGeometry else {
                XCTFail("expanded detail must expose real geometry")
                continue
            }
            XCTAssertTrue(geometry.hasUsableFrame, "detail geometry: \(geometry)")
            XCTAssertGreaterThan(
                geometry.documentFrame.height,
                geometry.viewportFrame.height + Double(ProcessScopeLayoutMetrics.minimumDetailScrollOverflow)
            )
            XCTAssertTrue(geometry.initialVisibleRect.intersects(geometry.titleFrame))
            XCTAssertTrue(geometry.initialVisibleRect.intersects(geometry.metadataFrame))
            XCTAssertGreaterThan(geometry.metadataFrame.height, 0)
            XCTAssertFalse(geometry.initialVisibleRect.intersects(geometry.noteFrame))
            XCTAssertTrue(geometry.bottomVisibleRect.intersects(geometry.noteFrame), "detail geometry: \(geometry)")
            XCTAssertTrue(geometry.bottomNoteVisible, "detail geometry: \(geometry)")
            XCTAssertTrue(geometry.longText.hasUsableFrame, "long text geometry: \(geometry.longText)")
            XCTAssertLessThanOrEqual(
                result.controllerFittingHeight,
                result.windowContentLayoutHeight + 0.5,
                "detail fitting size must fit the normal minimum window: \(result)"
            )
            if result.tab == .history {
                XCTAssertGreaterThanOrEqual(
                    result.historyGraphHeight ?? 0,
                    Double(ProcessHistoryLayoutMetrics.minimumGraphHeight)
                )
                XCTAssertGreaterThanOrEqual(
                    result.clipHeight,
                    Double(ProcessHistoryLayoutMetrics.minimumEventViewportHeight)
                )
                XCTAssertLessThanOrEqual(
                    (result.historyGraphHeight ?? 0)
                        + result.clipHeight
                        + Double(ProcessHistoryLayoutMetrics.fixedVerticalBands),
                    result.activeViewHeight + 0.5,
                    "both graph bands and the event viewport must remain inside the history view"
                )
            }
        }
    }

    @MainActor
    func testDetailLifecycleKeepsInitialMetadataAndUserScrollInAppDelegateWindow() {
        let controller = ProcessScopeViewController()
        let probe = controller.detailLifecycleProbe(windowSize: ProcessScopeLayoutMetrics.minimumWindowFrameSize)

        XCTAssertEqual(probe.windowWidth, 1_020, accuracy: 0.5)
        XCTAssertEqual(probe.windowHeight, 560, accuracy: 0.5)
        XCTAssertEqual(probe.windowHeightBeforeDetail, 560, accuracy: 0.5)
        XCTAssertEqual(probe.windowHeightAfterDetail, 560, accuracy: 0.5,
                       "opening detail must not negotiate a taller window")
        XCTAssertLessThanOrEqual(
            probe.controllerFittingHeight,
            probe.windowContentLayoutHeight + 0.5,
            "detail fitting size must fit the normal minimum window"
        )
        XCTAssertEqual(probe.detailHeightConstraintConstant, 120, accuracy: 0.5)
        XCTAssertTrue(probe.initialGeometry.hasUsableFrame, "initial geometry: \(probe.initialGeometry)")
        XCTAssertTrue(probe.initialGeometry.titleFullyVisible)
        XCTAssertTrue(probe.initialGeometry.initialMetadataVisible)
        XCTAssertGreaterThanOrEqual(
            probe.initialGeometry.metadataVisibleHeight + 0.5,
            min(probe.initialGeometry.metadataLineHeight, probe.initialGeometry.metadataFrame.height)
        )
        XCTAssertFalse(probe.initialGeometry.initialVisibleRect.intersects(probe.initialGeometry.noteFrame),
                       "the initial observation must happen before the probe scrolls to the note")
        XCTAssertTrue(probe.initialGeometry.bottomNoteFullyVisible)
        XCTAssertTrue(probe.userScrollIsIntermediate,
                      "the regression must use a middle clip origin: user=\(probe.userScrollOriginY), range=\(probe.userScrollMinimumOriginY)...\(probe.userScrollMaximumOriginY)")
        XCTAssertTrue(probe.refreshPreservedUserScroll,
                      "same-target refresh must preserve the user's internal detail scroll")
        XCTAssertTrue(probe.refreshPreservedDocumentGeometry,
                      "same-target refresh must not change the detail document geometry")
        XCTAssertTrue(probe.appearancePreservedUserScroll,
                      "appearance changes must preserve the user's internal detail scroll")
        XCTAssertTrue(probe.appearancePreservedDocumentGeometry,
                      "appearance changes must not change the detail document geometry")
        XCTAssertTrue(probe.changedTargetTitleFullyVisible)
        XCTAssertTrue(probe.changedTargetMetadataLineVisible)
    }

    func testMinimumHistoryGraphHeightRetainsTwoDrawablePlotBands() {
        let bandHeight = ProcessHistoryLayoutMetrics.bandHeight(
            forGraphHeight: ProcessHistoryLayoutMetrics.minimumGraphHeight
        )
        let plotHeight = bandHeight
            - ProcessHistoryLayoutMetrics.plotTitleHeight
            - ProcessHistoryLayoutMetrics.plotFooterHeight
            - ProcessHistoryLayoutMetrics.plotChromeSpacing

        XCTAssertEqual(plotHeight, ProcessHistoryLayoutMetrics.minimumPlotHeight, accuracy: 0.01)
    }

    func testGraphRowsKeepIndividualValuesAndFocusedBranchCanBeAggregated() {
        let now = Date()
        func record(_ pid: Int32, parent: Int32, cpu: Double) -> ProcessRecord {
            let identity = ProcessIdentity(pid: pid, startMicroseconds: UInt64(pid))
            return ProcessRecord(
                identity: identity,
                parentPID: parent,
                name: "p\(pid)",
                user: "tester",
                cpuPercent: cpu,
                footprintBytes: 100,
                residentBytes: 80,
                threadCount: 1,
                startDate: now,
                executablePath: "/tmp/p\(pid)",
                commandLine: "p\(pid)",
                status: "running"
            )
        }

        let root = record(1, parent: 0, cpu: 1)
        let child = record(2, parent: 1, cpu: 2)
        let snapshot = ProcessSnapshot(processes: [root, child], timestamp: now, collectionMilliseconds: 1)
        let state = ProcessScopeUIState()
        state.snapshot = snapshot
        state.graph = ProcessGraphIndex(snapshot: snapshot)
        state.navigation.focus(root.identity)
        state.filter = .all

        let rows = state.rows()
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(state.graph?.aggregate(of: root.identity).processCount, 2)
        XCTAssertEqual(state.graph?.aggregate(of: root.identity).cpuKnownCount, 2)

        let cycleA = record(3, parent: 4, cpu: 3)
        let cycleB = record(4, parent: 3, cpu: 4)
        let cycleSnapshot = ProcessSnapshot(processes: [cycleA, cycleB], timestamp: now, collectionMilliseconds: 1)
        state.snapshot = cycleSnapshot
        state.graph = ProcessGraphIndex(snapshot: cycleSnapshot)
        state.navigation = ProcessNavigationState()
        state.navigation.focus(cycleA.identity)
        let cycleRows = state.rows()
        XCTAssertEqual(cycleRows.count, 2)
        XCTAssertEqual(state.graph?.aggregate(of: cycleA.identity).processCount, 2)
    }
}
