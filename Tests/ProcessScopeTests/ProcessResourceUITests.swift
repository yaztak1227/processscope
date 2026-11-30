import XCTest
@testable import ProcessScope
import ProcessCore

private struct TestColumnPersistenceState: Codable {
    struct Column: Codable {
        var identifier: String
        var width: Double
        var isHidden: Bool
    }

    var columns: [Column]
}

final class ProcessResourceUITests: XCTestCase {
    func testRowActivationUsesClickedIndexRatherThanSelectedIdentity() {
        let selected = ProcessIdentity(pid: 10, startMicroseconds: 1)
        let clicked = ProcessIdentity(pid: 20, startMicroseconds: 2)
        let identities = [selected, clicked]

        XCTAssertEqual(ProcessRowActionTarget.identity(at: 1, in: identities), clicked)
        XCTAssertNotEqual(ProcessRowActionTarget.identity(at: 1, in: identities), selected)
        XCTAssertNil(ProcessRowActionTarget.identity(at: -1, in: identities))
        XCTAssertNil(ProcessRowActionTarget.identity(at: 2, in: identities))
    }

    func testEmptyStatesDistinguishWaitingNoDataAndFilteredResults() {
        XCTAssertEqual(ProcessListEmptyState.make(hasSnapshot: false, observedCount: 0, displayedCount: 0, query: "", filter: .all), .waiting)
        XCTAssertEqual(ProcessListEmptyState.make(hasSnapshot: true, observedCount: 0, displayedCount: 0, query: "", filter: .all), .noData)
        XCTAssertEqual(ProcessListEmptyState.make(hasSnapshot: true, observedCount: 4, displayedCount: 0, query: "x", filter: .all), .noMatches(canReset: true))
        XCTAssertEqual(ProcessListEmptyState.make(hasSnapshot: true, observedCount: 4, displayedCount: 0, query: "", filter: .all), .noMatches(canReset: false))
        XCTAssertEqual(ProcessListEmptyState.make(hasSnapshot: true, observedCount: 4, displayedCount: 1, query: "x", filter: .active), .hidden)
    }

    func testResetClearsOnlySearchAndFilter() {
        let state = ProcessScopeUIState()
        let pinned = ProcessIdentity(pid: 42, startMicroseconds: 8)
        state.query = "WindowServer"
        state.filter = .active
        state.resourceMode = .gpu
        state.excludesOwnProcess = false
        state.pinned = [pinned]

        state.resetQueryAndFilter()

        XCTAssertEqual(state.query, "")
        XCTAssertEqual(state.filter, .all)
        XCTAssertEqual(state.resourceMode, .gpu)
        XCTAssertFalse(state.excludesOwnProcess)
        XCTAssertEqual(state.pinned, [pinned])
    }

    private func record(_ pid: Int32,
                        parent: Int32 = 1,
                        user: String = "tester",
                        cpu: Double? = nil,
                        gpu: Double? = nil,
                        gpuTime: UInt64? = nil,
                        footprint: UInt64? = nil,
                        resident: UInt64? = nil) -> ProcessRecord {
        ProcessRecord(
            identity: ProcessIdentity(pid: pid, startMicroseconds: UInt64(pid)),
            parentPID: parent,
            name: "p\(pid)",
            user: user,
            cpuPercent: cpu,
            footprintBytes: footprint,
            residentBytes: resident,
            threadCount: 1,
            startDate: Date(timeIntervalSinceReferenceDate: 1),
            executablePath: nil,
            commandLine: nil,
            status: "running",
            gpuPercent: gpu,
            gpuTimeNanoseconds: gpuTime
        )
    }

    private func state(records: [ProcessRecord]) -> ProcessScopeUIState {
        let state = ProcessScopeUIState()
        let snapshot = ProcessSnapshot(processes: records, timestamp: Date(), collectionMilliseconds: 1)
        state.snapshot = snapshot
        state.graph = ProcessGraphIndex(snapshot: snapshot)
        state.excludesOwnProcess = false
        return state
    }

    private func cpuCellValue(_ cell: (text: String, help: String?)?) throws -> Double {
        let text = try XCTUnwrap(cell?.text)
        return try XCTUnwrap(Double(text.replacingOccurrences(of: "%", with: "")))
    }

    @MainActor
    private func makeColumnList(defaults: UserDefaults,
                                autosaveName: String,
                                native: Bool) -> ProcessListViewController {
        let list = ProcessListViewController()
        list.columnPreferencesDefaults = defaults
        list.columnAutosaveName = autosaveName
        list.usesNativeColumnAutosave = native
        list.view.frame = NSRect(x: 0, y: 0, width: 1_020, height: 400)
        let window = NSWindow(contentRect: list.view.frame,
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        window.contentViewController = list
        window.layoutIfNeeded()
        return list
    }

    @MainActor
    private func columnPersistenceState(_ list: ProcessListViewController) -> TestColumnPersistenceState {
        let visibility = Dictionary(uniqueKeysWithValues: list.interactionProbeColumnVisibility().map {
            ($0.identifier, $0.isHidden)
        })
        return TestColumnPersistenceState(columns: list.interactionProbeColumnState().map {
            TestColumnPersistenceState.Column(
                identifier: $0.identifier,
                width: Double($0.width),
                isHidden: visibility[$0.identifier] ?? false
            )
        })
    }

    private func nativeColumnArchive(_ state: TestColumnPersistenceState,
                                     topKey: String = "Array") throws -> Data {
        let rows = state.columns.map { column in
            NSDictionary(dictionary: [
                "Identifier": column.identifier,
                "Width": NSNumber(value: column.width),
                "Hidden": NSNumber(value: column.isHidden)
            ])
        }
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.encode(NSArray(array: rows), forKey: topKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    func testAllResourceModesHaveStableLabels() {
        XCTAssertEqual(ProcessResourceMode.allCases.map(\.title), ["全般", "CPU", "GPU", "メモリ"])
    }

    func testResourcePresetsPutPrimaryMetricsFirst() {
        XCTAssertEqual(Array(ProcessResourceColumnPreset.listOrder(for: .cpu).prefix(2)), ["name", "cpu"])
        XCTAssertEqual(Array(ProcessResourceColumnPreset.listOrder(for: .gpu).prefix(4)), ["name", "gpu", "gpuTime", "cpu"])
        XCTAssertEqual(Array(ProcessResourceColumnPreset.listOrder(for: .memory).prefix(3)), ["name", "footprint", "resident"])
        XCTAssertEqual(Array(ProcessResourceColumnPreset.chainOrder(for: .gpu).prefix(3)), ["name", "gpu", "cpu"])
        XCTAssertEqual(ProcessListNamePresentation.text(name: "parent", hasSubtreeTotal: true, showsSubtreeTotalMarker: false), "parent")
        XCTAssertTrue(ProcessListNamePresentation.text(name: "parent", hasSubtreeTotal: true).hasSuffix("[計]"))
    }

    @MainActor
    func testInitialSortedHeadersFitMeasuredTitlesAndPreserveCustomizedColumns() throws {
        let root = record(95, parent: 0, cpu: 12, gpu: 3, footprint: 100, resident: 80)
        let state = state(records: [root])
        let snapshot = try XCTUnwrap(state.snapshot)
        let suiteName = "ProcessScopeTests.ResourceColumns.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let list = ProcessListViewController()
        list.columnPreferencesDefaults = defaults
        list.usesNativeColumnAutosave = false
        list.view.frame = NSRect(x: 0, y: 0, width: 1_020, height: 400)
        let window = NSWindow(contentRect: list.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = list
        window.layoutIfNeeded()

        state.resourceMode = .cpu
        list.setResourceMode(.cpu)
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        let cpu = try XCTUnwrap(list.interactionProbeHeaderLayout(identifier: "cpu"))
        XCTAssertEqual(cpu.sortKey, "cpu")
        XCTAssertGreaterThanOrEqual(cpu.width, cpu.requiredWidth)

        state.filter = .applications
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        let applicationCPU = try XCTUnwrap(list.interactionProbeHeaderLayout(identifier: "cpu"))
        XCTAssertEqual(list.interactionProbeHeader(identifier: "cpu")?.title, "CPU % 合計")
        XCTAssertGreaterThanOrEqual(applicationCPU.width, applicationCPU.requiredWidth)

        state.filter = .all
        state.resourceMode = .gpu
        list.setResourceMode(.gpu)
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        let gpu = try XCTUnwrap(list.interactionProbeHeaderLayout(identifier: "gpu"))
        XCTAssertEqual(gpu.sortKey, "gpu")
        XCTAssertGreaterThanOrEqual(gpu.width, gpu.requiredWidth)

        let beforeCustomization = list.interactionProbeColumnState()
        list.interactionProbeCustomizeColumn(identifier: "gpu", width: 143, moveTo: 0)
        let customized = list.interactionProbeColumnState()
        list.setResourceMode(.cpu)
        list.setResourceMode(.gpu)
        let restored = list.interactionProbeColumnState()
        XCTAssertEqual(restored.count, customized.count)
        for (actual, expected) in zip(restored, customized) {
            XCTAssertEqual(actual.identifier, expected.identifier)
            XCTAssertEqual(actual.width, expected.width, accuracy: 0.5)
        }
        XCTAssertNotEqual(beforeCustomization.map(\.identifier), customized.map(\.identifier))
    }

    @MainActor
    func testColumnCustomizationPersistsAcrossControllerRecreationWithoutProductionDefaults() throws {
        let root = record(96, parent: 0, cpu: 12, gpu: 3, footprint: 100, resident: 80)
        let initialState = state(records: [root])
        let snapshot = try XCTUnwrap(initialState.snapshot)
        let suiteName = "ProcessScopeTests.ResourceColumnsRestart.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let autosaveName = "ProcessScopeTests.Columns.\(UUID().uuidString)"
        let productionKey = "ProcessScope.ProcessList.columns.v1"
        let productionValueBefore = UserDefaults.standard.object(forKey: productionKey) as? Data
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            XCTAssertEqual(UserDefaults.standard.object(forKey: productionKey) as? Data, productionValueBefore)
        }

        func makeList() -> ProcessListViewController {
            let list = ProcessListViewController()
            list.columnPreferencesDefaults = defaults
            list.columnAutosaveName = autosaveName
            list.usesNativeColumnAutosave = false
            list.view.frame = NSRect(x: 0, y: 0, width: 1_020, height: 400)
            let window = NSWindow(contentRect: list.view.frame,
                                  styleMask: [.titled],
                                  backing: .buffered,
                                  defer: false)
            window.contentViewController = list
            window.layoutIfNeeded()
            return list
        }

        let list = makeList()
        list.update(snapshot: snapshot, graph: initialState.graph, state: initialState)
        list.setResourceMode(.gpu)
        list.interactionProbeCustomizeColumn(identifier: "gpu", width: 143, moveTo: 0)
        list.interactionProbeCustomizeColumn(identifier: "user", width: 95)
        list.interactionProbeCustomizeColumn(identifier: "command", width: 2_048)
        list.interactionProbeSetColumnHidden(identifier: "gpuTime", hidden: true)
        let savedState = list.interactionProbeColumnState()
        let savedVisibility = list.interactionProbeColumnVisibility()
        XCTAssertNotNil(
            defaults.data(forKey: "ProcessScope.ProcessList.columns.v1"),
            "a real resize/move notification must persist the explicit column state"
        )

        let restarted = makeList()
        let restoredBeforeSwitch = restarted.interactionProbeColumnState()
        XCTAssertEqual(restoredBeforeSwitch.count, savedState.count)
        for (actual, expected) in zip(restoredBeforeSwitch, savedState) {
            XCTAssertEqual(actual.identifier, expected.identifier)
            XCTAssertEqual(actual.width, expected.width, accuracy: 0.5, "\(actual.identifier) restored=\(actual.width) saved=\(expected.width)")
        }
        XCTAssertEqual(restarted.interactionProbeColumnVisibility().map(\.identifier), savedVisibility.map(\.identifier))
        XCTAssertEqual(restarted.interactionProbeColumnVisibility().map(\.isHidden), savedVisibility.map(\.isHidden))

        restarted.setResourceMode(.cpu)
        let restoredAfterSwitch = restarted.interactionProbeColumnState()
        for (actual, expected) in zip(restoredAfterSwitch, savedState) {
            XCTAssertEqual(actual.identifier, expected.identifier)
            XCTAssertEqual(actual.width, expected.width, accuracy: 0.5, "\(actual.identifier) restored=\(actual.width) saved=\(expected.width)")
        }
        XCTAssertEqual(restarted.interactionProbeColumnVisibility().map(\.isHidden), savedVisibility.map(\.isHidden))

        let freshDefaults = try XCTUnwrap(UserDefaults(suiteName: "\(suiteName).fresh"))
        defer { freshDefaults.removePersistentDomain(forName: "\(suiteName).fresh") }
        let firstUser = ProcessListViewController()
        firstUser.columnPreferencesDefaults = freshDefaults
        firstUser.columnAutosaveName = "\(autosaveName).fresh"
        firstUser.usesNativeColumnAutosave = false
        _ = firstUser.view
        firstUser.setResourceMode(.cpu)
        XCTAssertEqual(
            Array(firstUser.interactionProbeColumnState().map(\.identifier).prefix(2)),
            ["name", "cpu"],
            "a user without saved columns must still receive the CPU preset"
        )
    }

    @MainActor
    func testInvalidSavedColumnStateIsRejectedBeforeAnyColumnIsRestored() throws {
        let suiteName = "ProcessScopeTests.ResourceColumnsInvalid.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let template = makeColumnList(defaults: defaults,
                                      autosaveName: "ProcessScopeTests.Invalid.\(UUID().uuidString)",
                                      native: false)
        let valid = columnPersistenceState(template)

        func assertRejected(_ saved: TestColumnPersistenceState,
                            _ message: String,
                            rejectsPartialCPUWidth: Bool = false) throws {
            defaults.set(try JSONEncoder().encode(saved), forKey: "ProcessScope.ProcessList.columns.v1")
            let restored = makeColumnList(defaults: defaults,
                                          autosaveName: "ProcessScopeTests.Invalid.\(UUID().uuidString)",
                                          native: false)
            XCTAssertEqual(
                Array(restored.interactionProbeColumnState().map(\.identifier).prefix(3)),
                ["name", "cpu", "gpu"],
                message
            )
            if rejectsPartialCPUWidth {
                let restoredCPU = try XCTUnwrap(restored.interactionProbeColumnState().first(where: {
                    $0.identifier == "cpu"
                }))
                XCTAssertGreaterThan(abs(restoredCPU.width - 333), 0.01, message)
            }
            for column in restored.interactionProbeColumnState() {
                XCTAssertTrue(column.width.isFinite, message)
                XCTAssertLessThanOrEqual(column.width, 4_096, message)
            }
        }

        var extreme = valid
        let cpuIndex = try XCTUnwrap(extreme.columns.firstIndex(where: { $0.identifier == "cpu" }))
        let gpuIndex = try XCTUnwrap(extreme.columns.firstIndex(where: { $0.identifier == "gpu" }))
        extreme.columns[cpuIndex].width = 333
        extreme.columns[gpuIndex].width = 1e308
        extreme.columns.swapAt(0, 1)
        try assertRejected(extreme, "an extreme later width must reject the entire JSON state", rejectsPartialCPUWidth: true)

        var duplicate = valid
        duplicate.columns[duplicate.columns.count - 1].identifier = "cpu"
        try assertRejected(duplicate, "duplicate/missing identifiers must reject the entire JSON state")

        var hiddenName = valid
        let nameIndex = try XCTUnwrap(hiddenName.columns.firstIndex(where: { $0.identifier == "name" }))
        hiddenName.columns[nameIndex].isHidden = true
        try assertRejected(hiddenName, "the required name column cannot be restored hidden")
    }

    @MainActor
    func testNativeColumnMigrationDistinguishesDefaultsCustomAndInvalidLayouts() throws {
        let suiteName = "ProcessScopeTests.NativeColumns.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let explicitKey = "ProcessScope.ProcessList.columns.v1"
        let autosaveNames = (0..<7).map { "ProcessScopeTests.NativeColumns.\(UUID().uuidString).\($0)" }

        func start(_ name: String) -> ProcessListViewController {
            return makeColumnList(defaults: defaults, autosaveName: name, native: true)
        }

        let currentDefaultName = autosaveNames[0]
        defaults.removeObject(forKey: explicitKey)
        let currentDefaultSource = start(currentDefaultName)
        currentDefaultSource.setResourceMode(.gpu)
        let currentDefaultArchive = try nativeColumnArchive(columnPersistenceState(currentDefaultSource))
        let archivePropertyList = try PropertyListSerialization.propertyList(
            from: currentDefaultArchive,
            options: [],
            format: nil
        )
        let archiveDictionary = try XCTUnwrap(archivePropertyList as? NSDictionary)
        let archiveTop = try XCTUnwrap(archiveDictionary["$top"] as? NSDictionary)
        XCTAssertNotNil(archiveTop["Array"], "the native fixture must encode rows at the top-level Array key")
        XCTAssertNil(archiveTop["root"], "the native fixture must not use a root-object wrapper")
        let currentDefaultKey = "NSTableView Columns v3 \(currentDefaultName)"
        defaults.set(currentDefaultArchive, forKey: currentDefaultKey)
        defaults.removeObject(forKey: explicitKey)
        let currentDefaultRestart = start(currentDefaultName)
        currentDefaultRestart.setResourceMode(.cpu)
        XCTAssertEqual(Array(currentDefaultRestart.interactionProbeColumnState().map(\.identifier).prefix(2)), ["name", "cpu"])
        currentDefaultRestart.setResourceMode(.gpu)
        XCTAssertEqual(Array(currentDefaultRestart.interactionProbeColumnState().map(\.identifier).prefix(4)), ["name", "gpu", "gpuTime", "cpu"])
        XCTAssertNil(defaults.data(forKey: explicitKey), "a current default archive must not become an explicit customization")
        XCTAssertEqual(defaults.data(forKey: currentDefaultKey), currentDefaultArchive)

        let legacyName = autosaveNames[1]
        defaults.removeObject(forKey: explicitKey)
        let legacySource = start(legacyName)
        legacySource.setResourceMode(.cpu)
        var legacyState = columnPersistenceState(legacySource)
        legacyState.columns[try XCTUnwrap(legacyState.columns.firstIndex(where: { $0.identifier == "cpu" }))].width = 104
        legacyState.columns[try XCTUnwrap(legacyState.columns.firstIndex(where: { $0.identifier == "gpu" }))].width = 82
        let legacyArchive = try nativeColumnArchive(legacyState)
        let legacyKey = "NSTableView Columns \(legacyName)"
        defaults.set(legacyArchive, forKey: legacyKey)
        defaults.removeObject(forKey: explicitKey)
        let legacyRestart = start(legacyName)
        XCTAssertEqual(Array(legacyRestart.interactionProbeColumnState().map(\.identifier).prefix(3)), ["name", "cpu", "gpu"])
        legacyRestart.setResourceMode(.cpu)
        let currentCPU = try XCTUnwrap(legacyRestart.interactionProbeHeaderLayout(identifier: "cpu"))
        XCTAssertGreaterThanOrEqual(currentCPU.width, currentCPU.requiredWidth)
        XCTAssertGreaterThan(abs(currentCPU.width - 104), 0.01)
        legacyRestart.setResourceMode(.gpu)
        XCTAssertEqual(Array(legacyRestart.interactionProbeColumnState().map(\.identifier).prefix(4)), ["name", "gpu", "gpuTime", "cpu"])
        let currentGPU = try XCTUnwrap(legacyRestart.interactionProbeHeaderLayout(identifier: "gpu"))
        XCTAssertGreaterThanOrEqual(currentGPU.width, currentGPU.requiredWidth)
        XCTAssertGreaterThan(abs(currentGPU.width - 82), 0.01)
        XCTAssertNil(defaults.data(forKey: explicitKey), "legacy 104/82 defaults must remain preset-driven")
        XCTAssertEqual(defaults.data(forKey: legacyKey), legacyArchive)

        let customName = autosaveNames[2]
        defaults.removeObject(forKey: explicitKey)
        let customSource = start(customName)
        customSource.setResourceMode(.cpu)
        customSource.interactionProbeCustomizeColumn(identifier: "gpu", width: 143, moveTo: 0)
        let customArchive = try nativeColumnArchive(columnPersistenceState(customSource))
        let customKey = "NSTableView Columns v3 \(customName)"
        defaults.set(customArchive, forKey: customKey)
        defaults.removeObject(forKey: explicitKey)
        let customRestart = start(customName)
        XCTAssertEqual(customRestart.interactionProbeColumnState().first?.identifier, "gpu")
        XCTAssertEqual(try XCTUnwrap(customRestart.interactionProbeHeaderLayout(identifier: "gpu")).width, 143, accuracy: 0.5)
        XCTAssertNotNil(defaults.data(forKey: explicitKey), "a valid native-only custom layout must be migrated")
        let customState = customRestart.interactionProbeColumnState()
        customRestart.setResourceMode(.gpu)
        for (actual, expected) in zip(customRestart.interactionProbeColumnState(), customState) {
            XCTAssertEqual(actual.identifier, expected.identifier)
            XCTAssertEqual(actual.width, expected.width, accuracy: 0.5)
        }
        let explicitRestart = start(customName)
        for (actual, expected) in zip(explicitRestart.interactionProbeColumnState(), customState) {
            XCTAssertEqual(actual.identifier, expected.identifier)
            XCTAssertEqual(actual.width, expected.width, accuracy: 0.5)
        }
        XCTAssertEqual(defaults.data(forKey: customKey), customArchive, "migration must not rewrite the old native value")

        let invalidName = autosaveNames[3]
        defaults.removeObject(forKey: explicitKey)
        let invalidSource = start(invalidName)
        invalidSource.setResourceMode(.cpu)
        var invalidState = columnPersistenceState(invalidSource)
        invalidState.columns[try XCTUnwrap(invalidState.columns.firstIndex(where: { $0.identifier == "gpu" }))].width = 5_000
        let invalidArchive = try nativeColumnArchive(invalidState)
        let invalidKey = "NSTableView Columns v3 \(invalidName)"
        defaults.set(invalidArchive, forKey: invalidKey)
        defaults.removeObject(forKey: explicitKey)
        let invalidRestart = start(invalidName)
        let invalidGPU = try XCTUnwrap(invalidRestart.interactionProbeHeaderLayout(identifier: "gpu"))
        XCTAssertTrue(invalidGPU.width.isFinite)
        XCTAssertLessThanOrEqual(invalidGPU.width, 4_096)
        XCTAssertEqual(Array(invalidRestart.interactionProbeColumnState().map(\.identifier).prefix(3)), ["name", "cpu", "gpu"])
        XCTAssertNil(defaults.data(forKey: explicitKey))
        XCTAssertEqual(defaults.data(forKey: invalidKey), invalidArchive)

        let corruptName = autosaveNames[4]
        defaults.removeObject(forKey: explicitKey)
        let corruptData = Data([0xde, 0xad, 0xbe, 0xef])
        let corruptKey = "NSTableView Columns v3 \(corruptName)"
        defaults.set(corruptData, forKey: corruptKey)
        let corruptRestart = start(corruptName)
        corruptRestart.setResourceMode(.gpu)
        XCTAssertEqual(Array(corruptRestart.interactionProbeColumnState().map(\.identifier).prefix(4)), ["name", "gpu", "gpuTime", "cpu"])
        XCTAssertNil(defaults.data(forKey: explicitKey))
        XCTAssertEqual(defaults.data(forKey: corruptKey), corruptData)

        let unknownName = autosaveNames[5]
        defaults.removeObject(forKey: explicitKey)
        let unknownArchive = try nativeColumnArchive(columnPersistenceState(invalidSource), topKey: "Columns")
        let unknownKey = "NSTableView Columns v3 \(unknownName)"
        defaults.set(unknownArchive, forKey: unknownKey)
        let unknownRestart = start(unknownName)
        unknownRestart.setResourceMode(.cpu)
        XCTAssertEqual(Array(unknownRestart.interactionProbeColumnState().map(\.identifier).prefix(2)), ["name", "cpu"])
        XCTAssertNil(defaults.data(forKey: explicitKey))
        XCTAssertEqual(defaults.data(forKey: unknownKey), unknownArchive)

        let oversizedName = autosaveNames[6]
        defaults.removeObject(forKey: explicitKey)
        let oversizedArchive = Data(repeating: 0, count: 1_048_577)
        let oversizedKey = "NSTableView Columns v3 \(oversizedName)"
        defaults.set(oversizedArchive, forKey: oversizedKey)
        let oversizedRestart = start(oversizedName)
        oversizedRestart.setResourceMode(.gpu)
        XCTAssertEqual(Array(oversizedRestart.interactionProbeColumnState().map(\.identifier).prefix(4)), ["name", "gpu", "gpuTime", "cpu"])
        XCTAssertNil(defaults.data(forKey: explicitKey))
        XCTAssertEqual(defaults.data(forKey: oversizedKey), oversizedArchive)
    }

    func testFilterSelectionReturnsToListWithoutChangingQueryOrFocus() {
        let state = ProcessScopeUIState()
        let focused = ProcessIdentity(pid: 88, startMicroseconds: 9)
        state.query = "Chrome"
        state.navigation.focus(focused)
        state.navigation.selectedTab = .chain

        state.showList(for: .applications)

        XCTAssertEqual(state.filter, .applications)
        XCTAssertEqual(state.query, "Chrome")
        XCTAssertEqual(state.navigation.selectedIdentity, focused)
        XCTAssertEqual(state.navigation.selectedTab, .list)
    }

    func testFooterKeepsDriverAndDiagnosticsOutOfPrimaryText() {
        let device = GPUDeviceMetrics(
            name: "AGXAcceleratorG13X",
            deviceUtilizationPercent: 58,
            rendererUtilizationPercent: nil,
            tilerUtilizationPercent: nil
        )
        let snapshot = ProcessSnapshot(
            processes: [record(90, gpu: nil)],
            timestamp: Date(),
            collectionMilliseconds: 12,
            gpuDevices: [device],
            gpuMonitoringAvailable: true,
            gpuCollectionMilliseconds: 3,
            hostMetrics: HostMetrics(cpuPercent: 42, memory: HostMemoryMetrics(
                pages: HostMemoryPages(pageSize: 1, freePages: 0, speculativePages: 0,
                                       internalPages: 40, purgeablePages: 0,
                                       wiredPages: 20, compressorPages: 10, externalPages: 30),
                totalBytes: 100
            ))
        )

        let footer = ProcessFooterPresentation.make(snapshot: snapshot, displayedCount: 1, paused: false)

        XCTAssertEqual(footer.statusText, "監視中 · 一覧 1/1件 · Mac全体")
        XCTAssertEqual(footer.cpu.percent, 42)
        XCTAssertEqual(footer.memory.percent, 70)
        XCTAssertEqual(footer.gpu.percent, 58)
        XCTAssertFalse(footer.statusText.contains(device.name))
        XCTAssertFalse(footer.statusText.contains("欠損"))
        XCTAssertTrue(footer.toolTip.contains(device.name))
        XCTAssertTrue(footer.toolTip.contains("internal 40"))
        XCTAssertTrue(footer.memory.help.contains("メモリプレッシャー"))
    }

    func testFooterDoesNotUseDriverNameAsWholeMacGPUValue() {
        let device = GPUDeviceMetrics(
            name: "AGXAcceleratorG13X",
            deviceUtilizationPercent: nil,
            rendererUtilizationPercent: nil,
            tilerUtilizationPercent: nil
        )
        let snapshot = ProcessSnapshot(
            processes: [],
            timestamp: Date(),
            collectionMilliseconds: 1,
            gpuDevices: [device],
            gpuMonitoringAvailable: true
        )
        let footer = ProcessFooterPresentation.make(snapshot: snapshot, displayedCount: 0, paused: false)
        XCTAssertNil(footer.gpu.percent)
        XCTAssertEqual(footer.gpu.valueText, "—")
        XCTAssertFalse(footer.statusText.contains(device.name))
    }

    func testFooterUsesGlobalGPUWhenPerProcessMonitoringIsUnavailable() {
        let device = GPUDeviceMetrics(name: "GlobalOnly", deviceUtilizationPercent: 37,
                                      rendererUtilizationPercent: nil, tilerUtilizationPercent: nil)
        let snapshot = ProcessSnapshot(processes: [], timestamp: Date(), collectionMilliseconds: 1,
                                       gpuDevices: [device], gpuMonitoringAvailable: false)
        let footer = ProcessFooterPresentation.make(snapshot: snapshot, displayedCount: 0, paused: false)
        XCTAssertEqual(footer.gpu.percent, 37)
    }

    func testFooterGPUHelpExplainsSystemDrawingAndNonAdditiveProcessRates() {
        let device = GPUDeviceMetrics(name: "GPU", deviceUtilizationPercent: 63,
                                      rendererUtilizationPercent: nil, tilerUtilizationPercent: nil)
        let snapshot = ProcessSnapshot(processes: [], timestamp: Date(), collectionMilliseconds: 1,
                                       gpuDevices: [device], gpuMonitoringAvailable: true)
        let help = ProcessFooterPresentation.make(
            snapshot: snapshot,
            displayedCount: 0,
            paused: false
        ).gpu.help

        XCTAssertTrue(help.contains("WindowServer"))
        XCTAssertTrue(help.contains("足してこの値になるとは限りません"))
        XCTAssertTrue(help.contains("GPUメモリ、帯域、電力ではありません"))
    }

    func testFivePracticalFiltersAndOwnProcessExclusion() throws {
        let own = record(10, user: "tester", cpu: 2)
        let app = record(11, user: "other")
        let state = state(records: [own, app])
        state.ownPID = own.pid
        state.excludesOwnProcess = true
        state.applicationPIDs = [app.pid]
        state.pinned = [app.identity]
        let rows = state.rows()
        let ownRow = try XCTUnwrap(rows.first { $0.identity == own.identity })
        let appRow = try XCTUnwrap(rows.first { $0.identity == app.identity })

        XCTAssertEqual(ProcessScopeFilter.allCases.count, 5)
        state.filter = .all
        XCTAssertFalse(state.includes(ownRow))
        XCTAssertTrue(state.includes(appRow))
        state.filter = .applications
        XCTAssertTrue(state.includes(appRow))
        state.filter = .user
        XCTAssertFalse(state.includes(appRow, currentUser: "tester"))
        state.filter = .pinned
        XCTAssertTrue(state.includes(appRow))
    }

    func testDisplayedProcessCountTracksAllDisplayOnlyStateWithoutChangingSnapshot() {
        let own = record(40, user: "tester", cpu: 2)
        let app = record(41, user: "other", cpu: 0.2)
        let pinned = record(42, user: "tester", cpu: 0.2)
        let state = state(records: [own, app, pinned])
        state.ownPID = own.pid
        state.excludesOwnProcess = false

        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 3)
        state.query = "no-match"
        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 0)
        state.query = ""

        state.filter = .applications
        state.applicationPIDs = [app.pid]
        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 1)

        state.filter = .pinned
        state.pinned = [pinned.identity]
        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 1)
        state.pinned = []
        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 0)

        state.filter = .all
        state.excludesOwnProcess = true
        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 2)

        state.filter = .active
        state.excludesOwnProcess = false
        state.resourceMode = .cpu
        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 1)
        state.resourceMode = .memory
        XCTAssertEqual(state.displayedProcessCount(currentUser: "tester"), 0)
        XCTAssertEqual(state.snapshot?.processes.count, 3, "display-only changes must retain the shared snapshot")
    }

    func testActiveThresholdsKeepMissingDistinctFromZero() throws {
        let missing = record(20)
        let cpu = record(21, cpu: 1)
        let childOnlyParent = record(24, parent: 0, cpu: 0)
        let childOnlyLoad = record(25, parent: 24, cpu: 30)
        let gpu = record(22, gpu: 0.1)
        let memory = record(23, footprint: 200 * 1_024 * 1_024)
        let state = state(records: [missing, cpu, childOnlyParent, childOnlyLoad, gpu, memory])
        state.filter = .active
        let rows = Dictionary(uniqueKeysWithValues: state.rows().map { ($0.record.pid, $0) })

        for mode in ProcessResourceMode.allCases {
            state.resourceMode = mode
            XCTAssertFalse(state.includes(rows[20]!))
        }
        state.resourceMode = .cpu
        XCTAssertTrue(state.includes(rows[21]!))
        state.resourceMode = .gpu
        XCTAssertTrue(state.includes(rows[22]!))
        state.resourceMode = .memory
        XCTAssertTrue(state.includes(rows[23]!))
        state.resourceMode = .overview
        XCTAssertTrue(state.includes(rows[21]!))
        XCTAssertTrue(state.includes(rows[22]!))
        XCTAssertTrue(state.includes(rows[23]!))

        state.resourceMode = .cpu
        XCTAssertFalse(state.includes(rows[24]!), "CPU active uses the parent's own value, not a child-only subtotal")
        XCTAssertTrue(state.includes(rows[25]!))
        state.resourceMode = .overview
        XCTAssertFalse(state.includes(rows[24]!), "overview CPU condition also uses the parent's own value")
    }

    func testGPUDescendingPlacesMissingLastAndFormatsMissingAsDash() {
        let records = [record(30, gpu: nil), record(31, gpu: 5), record(32, gpu: 20)]
        XCTAssertEqual(records.sorted(by: ProcessResourceSortPolicy.gpuDescending).map(\.pid), [32, 31, 30])
        XCTAssertEqual(UIFormat.gpu(nil), UIFormat.missing)
        XCTAssertEqual(UIFormat.gpuTime(nil), UIFormat.missing)
        XCTAssertEqual(UIFormat.gpu(0), "0.0%")
    }

    func testApplicationSearchAndActiveFiltersRetainHiddenDescendantTotals() throws {
        let root = record(500, parent: 0, cpu: 0, gpu: 0, footprint: 1, resident: 10)
        let helper = record(501, parent: 500, cpu: 5, gpu: 2, footprint: 300 * 1_024 * 1_024, resident: 20)
        let state = state(records: [root, helper])
        state.applicationPIDs = [root.pid]
        let rootRow = try XCTUnwrap(state.rows().first { $0.identity == root.identity })

        XCTAssertEqual(rootRow.aggregate.cpuPercent, 5)
        XCTAssertEqual(rootRow.aggregate.gpuPercent, 2)
        XCTAssertEqual(rootRow.aggregate.residentBytes, 30)
        state.filter = .applications
        XCTAssertTrue(state.includes(rootRow))
        XCTAssertEqual(state.displayedProcessCount(), 1)
        state.query = "p500"
        XCTAssertEqual(state.displayedProcessCount(), 1, "search-hidden helper still contributes")
        state.query = ""
        state.filter = .active
        state.resourceMode = .overview
        XCTAssertTrue(state.includes(rootRow), "the child GPU and memory totals still make the parent active in overview")
        state.resourceMode = .cpu
        XCTAssertFalse(state.includes(rootRow), "a child-only CPU load must not make the parent active")
        state.resourceMode = .gpu
        XCTAssertTrue(state.includes(rootRow))
        state.resourceMode = .memory
        XCTAssertTrue(state.includes(rootRow))

        state.ownPID = helper.pid
        state.excludesOwnProcess = true
        XCTAssertEqual(state.aggregate(for: root.identity).processCount, 1)
        XCTAssertEqual(state.aggregate(for: root.identity).cpuPercent, 0)
        state.excludesOwnProcess = false
        XCTAssertEqual(state.aggregate(for: root.identity).cpuPercent, 5)
    }

    @MainActor
    func testRealListAndChainCellsShowOwnCPUAndReferenceSubtreeTotalsAcrossCollapse() throws {
        let root = record(600, parent: 0, cpu: 10, gpu: 1, footprint: 100, resident: 100)
        let child = record(601, parent: 600, cpu: 20, gpu: 2, footprint: nil, resident: 200)
        let leaf = record(602, parent: 601, cpu: 30, gpu: 3, footprint: 300, resident: 300)
        let competitor = record(603, parent: 0, cpu: 70, gpu: 0, footprint: 1, resident: 1)
        let state = state(records: [root, child, leaf, competitor])
        state.navigation.focus(root.identity)
        let snapshot = try XCTUnwrap(state.snapshot)

        let suiteName = "ProcessScopeTests.RealResourceCells.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let list = ProcessListViewController()
        list.columnPreferencesDefaults = defaults
        list.usesNativeColumnAutosave = false
        let chain = ProcessChainViewController()
        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        list.view.frame = NSRect(x: 0, y: 250, width: 900, height: 250)
        chain.view.frame = NSRect(x: 0, y: 0, width: 900, height: 250)
        host.view.addSubview(list.view)
        host.view.addSubview(chain.view)
        let window = NSWindow(contentRect: host.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = host
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        chain.update(snapshot: snapshot, graph: state.graph, state: state)
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
        chain.view.layoutSubtreeIfNeeded()

        let listCPU = try XCTUnwrap(list.interactionProbeCell(identity: root.identity, column: "cpu"))
        XCTAssertEqual(listCPU.text, "10.0%")
        let listChildCPU = try XCTUnwrap(list.interactionProbeCell(identity: child.identity, column: "cpu"))
        let listLeafCPU = try XCTUnwrap(list.interactionProbeCell(identity: leaf.identity, column: "cpu"))
        XCTAssertEqual(listChildCPU.text, "20.0%")
        XCTAssertEqual(listLeafCPU.text, "30.0%")
        XCTAssertEqual(try cpuCellValue(listCPU) + cpuCellValue(listChildCPU) + cpuCellValue(listLeafCPU), 60)
        XCTAssertEqual(state.aggregate(for: root.identity).cpuPercent, 60)
        XCTAssertEqual(state.aggregate(for: child.identity).cpuPercent, 50)
        XCTAssertTrue(listCPU.help?.contains("表示値（自身） 10.0%") == true)
        XCTAssertTrue(listCPU.help?.contains("サブツリー小計（参考・行/子行と加算不可） 60.0%") == true)
        let partial = try XCTUnwrap(list.interactionProbeCell(identity: root.identity, column: "footprint"))
        XCTAssertTrue(partial.text.hasSuffix("※"))
        XCTAssertTrue(partial.help?.contains("取得 2/3") == true)
        state.resourceMode = .memory
        list.setResourceMode(.memory)
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(
            list.interactionProbeColumnVisibility().first(where: { $0.identifier == "resident" })?.isHidden,
            false
        )
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "resident")?.text, UIFormat.memory(600))

        let chainRootCPU = try XCTUnwrap(chain.interactionProbeCell(identity: root.identity, column: "cpu"))
        XCTAssertEqual(chainRootCPU.text, "10.0%")
        chain.interactionProbeSetExpanded(false, identity: root.identity)
        XCTAssertEqual(chain.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "10.0%")
        chain.interactionProbeSetExpanded(true, identity: root.identity)
        let chainChildCPU = try XCTUnwrap(chain.interactionProbeCell(identity: child.identity, column: "cpu"))
        XCTAssertEqual(chainChildCPU.text, "20.0%")
        chain.interactionProbeSetExpanded(true, identity: child.identity)
        let chainLeafCPU = try XCTUnwrap(chain.interactionProbeCell(identity: leaf.identity, column: "cpu"))
        XCTAssertEqual(chainLeafCPU.text, "30.0%")
        XCTAssertEqual(try cpuCellValue(chainRootCPU) + cpuCellValue(chainChildCPU) + cpuCellValue(chainLeafCPU), 60)

        let overviewName = try XCTUnwrap(chain.interactionProbeCell(identity: root.identity, column: "name"))
        XCTAssertTrue(overviewName.text.contains("[計]"))
        state.resourceMode = .cpu
        chain.update(snapshot: snapshot, graph: state.graph, state: state)
        let cpuModeName = try XCTUnwrap(chain.interactionProbeCell(identity: root.identity, column: "name"))
        XCTAssertFalse(cpuModeName.text.contains("[計]"))

        state.filter = .all
        state.query = "p600"
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "10.0%")
        state.query = ""

        list.setResourceMode(.cpu)
        XCTAssertEqual(list.interactionProbeIdentityOrder().first, competitor.identity)
        let changedChild = record(601, parent: 600, cpu: 50, gpu: 2, footprint: nil, resident: 200)
        let changedSnapshot = ProcessSnapshot(processes: [root, changedChild, leaf, competitor], timestamp: snapshot.timestamp.addingTimeInterval(1), collectionMilliseconds: 1)
        state.snapshot = changedSnapshot
        state.graph = ProcessGraphIndex(snapshot: changedSnapshot)
        list.update(snapshot: changedSnapshot, graph: state.graph, state: state)
        XCTAssertEqual(list.interactionProbeIdentityOrder().first, competitor.identity, "child-only value change must not re-sort the parent by a subtree total")
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "10.0%", "display cache must read the changed row's own CPU value")
    }

    @MainActor
    func testMissingParentCPUDoesNotBorrowChildSubtotalInListOrChain() throws {
        let root = record(700, parent: 0, cpu: nil, gpu: 0, footprint: 100, resident: 100)
        let child = record(701, parent: 700, cpu: 30, gpu: 0, footprint: 100, resident: 100)
        let state = state(records: [root, child])
        state.navigation.focus(root.identity)
        let snapshot = try XCTUnwrap(state.snapshot)

        let list = ProcessListViewController()
        let chain = ProcessChainViewController()
        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        list.view.frame = NSRect(x: 0, y: 250, width: 900, height: 250)
        chain.view.frame = NSRect(x: 0, y: 0, width: 900, height: 250)
        host.view.addSubview(list.view)
        host.view.addSubview(chain.view)
        let window = NSWindow(contentRect: host.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = host
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        chain.update(snapshot: snapshot, graph: state.graph, state: state)
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
        chain.view.layoutSubtreeIfNeeded()

        let listCPU = try XCTUnwrap(list.interactionProbeCell(identity: root.identity, column: "cpu"))
        XCTAssertEqual(listCPU.text, UIFormat.missing)
        XCTAssertTrue(listCPU.help?.contains("表示値（自身） —") == true)
        XCTAssertTrue(listCPU.help?.contains("サブツリー小計（参考・行/子行と加算不可） 30.0%") == true)
        XCTAssertEqual(chain.interactionProbeCell(identity: root.identity, column: "cpu")?.text, UIFormat.missing)
        XCTAssertTrue(chain.interactionProbeCell(identity: root.identity, column: "cpu")?.help?.contains("表示値（自身） —") == true)
    }

    @MainActor
    func testCPUSortUsesOwnValuesAndKeepsParentRankWhenOnlyDescendantChanges() throws {
        let root = record(710, parent: 0, cpu: 16)
        let child = record(711, parent: 710, cpu: 30)
        let competitor = record(712, parent: 0, cpu: 20)
        let state = state(records: [root, child, competitor])
        let snapshot = try XCTUnwrap(state.snapshot)
        let list = ProcessListViewController()
        list.view.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
        let window = NSWindow(contentRect: list.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = list
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        list.setResourceMode(.cpu)
        window.layoutIfNeeded()

        let firstOrder = list.interactionProbeIdentityOrder()
        XCTAssertEqual(state.aggregate(for: root.identity).cpuPercent, 46)
        XCTAssertEqual(firstOrder.first, child.identity)
        XCTAssertEqual(firstOrder.firstIndex(of: competitor.identity).map { $0 < (firstOrder.firstIndex(of: root.identity) ?? .max) }, true)

        let changedChild = record(711, parent: 710, cpu: 90)
        let changedSnapshot = ProcessSnapshot(processes: [root, changedChild, competitor], timestamp: snapshot.timestamp.addingTimeInterval(1), collectionMilliseconds: 1)
        state.snapshot = changedSnapshot
        state.graph = ProcessGraphIndex(snapshot: changedSnapshot)
        list.update(snapshot: changedSnapshot, graph: state.graph, state: state)

        let changedOrder = list.interactionProbeIdentityOrder()
        XCTAssertEqual(changedOrder.first, changedChild.identity)
        XCTAssertEqual(changedOrder.firstIndex(of: competitor.identity).map { $0 < (changedOrder.firstIndex(of: root.identity) ?? .max) }, true)
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "16.0%")
    }

    func testCPUFormattingPreservesZeroAndValuesOverOneHundred() {
        XCTAssertEqual(UIFormat.cpu(0), "0.0%")
        XCTAssertEqual(UIFormat.cpu(150), "150.0%")
        XCTAssertEqual(UIFormat.cpu(nil), UIFormat.missing)
    }

    func testCPUHelpSeparatesDisplayedOwnValueFromReferenceSubtotal() {
        let help = UIFormat.cpuHelp(own: "16.0%", total: "46.0%", known: 2, members: 2)
        XCTAssertTrue(help.contains("表示値（自身） 16.0%"))
        XCTAssertTrue(help.contains("サブツリー小計（参考・行/子行と加算不可） 46.0%"))
        XCTAssertTrue(UIFormat.aggregateHelp(metric: "Footprint", own: "100 B", total: "200 B", known: 2, members: 2).contains("名前横の[計]はGPU/メモリ"))
        XCTAssertTrue(UIFormat.resourceTotalsTooltip.contains("CPUのサブツリー小計は参考値"))
    }

    @MainActor
    func testOwnCPUCellIsStableAcrossResourceModesAndFilters() throws {
        let currentUser = NSUserName()
        let root = record(720, parent: 0, user: currentUser, cpu: 16, gpu: 0.2, footprint: 300 * 1_024 * 1_024, resident: 100)
        let child = record(721, parent: 720, user: currentUser, cpu: 30, gpu: 0, footprint: 100, resident: 100)
        let state = state(records: [root, child])
        state.applicationPIDs = [root.pid]
        state.pinned = [root.identity]
        state.navigation.focus(root.identity)
        let snapshot = try XCTUnwrap(state.snapshot)
        let list = ProcessListViewController()
        let chain = ProcessChainViewController()
        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        list.view.frame = NSRect(x: 0, y: 250, width: 900, height: 250)
        chain.view.frame = NSRect(x: 0, y: 0, width: 900, height: 250)
        host.view.addSubview(list.view)
        host.view.addSubview(chain.view)
        let window = NSWindow(contentRect: host.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = host
        window.layoutIfNeeded()

        state.filter = .all
        state.resourceMode = .overview
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        chain.update(snapshot: snapshot, graph: state.graph, state: state)
        let listRootCPU = try XCTUnwrap(list.interactionProbeCell(identity: root.identity, column: "cpu"))
        let listChildCPU = try XCTUnwrap(list.interactionProbeCell(identity: child.identity, column: "cpu"))
        XCTAssertEqual(listRootCPU.text, "16.0%")
        XCTAssertEqual(listChildCPU.text, "30.0%")
        XCTAssertEqual(try cpuCellValue(listRootCPU) + cpuCellValue(listChildCPU), 46)
        let chainRootCPU = try XCTUnwrap(chain.interactionProbeCell(identity: root.identity, column: "cpu"))
        let chainChildCPU = try XCTUnwrap(chain.interactionProbeCell(identity: child.identity, column: "cpu"))
        XCTAssertEqual(chainRootCPU.text, "16.0%")
        XCTAssertEqual(chainChildCPU.text, "30.0%")
        XCTAssertEqual(try cpuCellValue(chainRootCPU) + cpuCellValue(chainChildCPU), 46)

        state.query = "p720"
        list.update(snapshot: snapshot, graph: state.graph, state: state)
        XCTAssertEqual(list.interactionProbeCell(identity: root.identity, column: "cpu")?.text, "16.0%")
        state.query = ""

        for mode in ProcessResourceMode.allCases {
            state.resourceMode = mode
            list.setResourceMode(mode)
            chain.update(snapshot: snapshot, graph: state.graph, state: state)
            for filter in ProcessScopeFilter.allCases {
                state.filter = filter
                list.update(snapshot: snapshot, graph: state.graph, state: state)
                let expectedCPU = filter == .applications
                    ? UIFormat.aggregateCPU(
                        state.aggregate(for: root.identity).cpuPercent,
                        known: state.aggregate(for: root.identity).cpuKnownCount,
                        total: state.aggregate(for: root.identity).processCount
                    )
                    : "16.0%"
                XCTAssertEqual(
                    list.interactionProbeCell(identity: root.identity, column: "cpu")?.text,
                    expectedCPU,
                    filter == .applications
                        ? "app filter CPU cell must be the child-inclusive total in \(mode)"
                        : "list CPU cell must remain own-valued in \(mode)/\(filter)"
                )
            }
            XCTAssertEqual(
                chain.interactionProbeCell(identity: root.identity, column: "cpu")?.text,
                "16.0%",
                "chain CPU cell must remain own-valued in \(mode)"
            )
            let chainName = try XCTUnwrap(chain.interactionProbeCell(identity: root.identity, column: "name"))
            if mode == .cpu {
                XCTAssertFalse(chainName.text.contains("[計]"))
            } else {
                XCTAssertTrue(chainName.text.contains("[計]"))
            }
        }
    }
}
