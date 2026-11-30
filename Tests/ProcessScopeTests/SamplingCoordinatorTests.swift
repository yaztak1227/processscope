import Dispatch
import Foundation
import XCTest
@testable import ProcessScope
import ProcessCore

final class SamplingCoordinatorTests: XCTestCase {
    private final class DelayedDelivery {
        private let lock = NSLock()
        private var work: [() -> Void] = []

        func enqueue(_ block: @escaping () -> Void) {
            lock.lock()
            work.append(block)
            lock.unlock()
        }

        func drain() {
            lock.lock()
            let pending = work
            work.removeAll()
            lock.unlock()
            pending.forEach { $0() }
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return work.count
        }
    }

    private func snapshot(_ sequence: Int) -> ProcessSnapshot {
        ProcessSnapshot(
            processes: [],
            timestamp: Date(timeIntervalSince1970: TimeInterval(sequence)),
            collectionMilliseconds: 0
        )
    }

    private func waitUntil(_ predicate: @escaping () -> Bool,
                           file: StaticString = #filePath,
                           line: UInt = #line) {
        let deadline = Date().addingTimeInterval(1)
        while !predicate(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.001))
        }
        XCTAssertTrue(predicate(), file: file, line: line)
    }

    func testDelayedSnapshotIsRejectedAcrossPauseHideAndStop() {
        for invalidate in [
            { (coordinator: SamplingCoordinator) in coordinator.setPaused(true) },
            { (coordinator: SamplingCoordinator) in coordinator.setVisible(false) },
            { (coordinator: SamplingCoordinator) in coordinator.stop() }
        ] {
            let delivery = DelayedDelivery()
            var delivered: [ProcessSnapshot] = []
            let coordinator = SamplingCoordinator(
                queue: DispatchQueue(label: "SamplingCoordinatorTests.invalidate"),
                sample: { self.snapshot(1) },
                deliver: delivery.enqueue,
                onSnapshot: { delivered.append($0) }
            )

            coordinator.start()
            waitUntil { delivery.count == 1 }
            invalidate(coordinator)
            delivery.drain()
            XCTAssertTrue(delivered.isEmpty)
            coordinator.stop()
        }
    }

    func testPauseHideAndStopResumeResetBaselineAndDoNotReviveOldSnapshot() {
        let transitions: [(SamplingCoordinator) -> Void] = [
            { coordinator in
                coordinator.setPaused(true)
                coordinator.setPaused(false)
            },
            { coordinator in
                coordinator.setVisible(false)
                coordinator.setVisible(true)
            },
            { coordinator in
                coordinator.stop()
                coordinator.start()
            }
        ]

        for resume in transitions {
            let delivery = DelayedDelivery()
            let sampleLock = NSLock()
            var sequence = 0
            var baselineResets = 0
            var delivered: [Int] = []
            let coordinator = SamplingCoordinator(
                queue: DispatchQueue(label: "SamplingCoordinatorTests.resume"),
                sample: {
                    sampleLock.lock()
                    sequence += 1
                    let value = sequence
                    sampleLock.unlock()
                    return self.snapshot(value)
                },
                resetBaselines: { baselineResets += 1 },
                deliver: delivery.enqueue,
                onSnapshot: { delivered.append(Int($0.timestamp.timeIntervalSince1970)) }
            )

            coordinator.start()
            waitUntil { delivery.count == 1 }
            resume(coordinator)
            waitUntil { delivery.count == 2 }
            delivery.drain()

            XCTAssertEqual(delivered, [2])
            XCTAssertEqual(baselineResets, 2)
            coordinator.stop()
        }
    }

    func testQueuedRefreshBeforePauseResumeOrHideShowDoesNotCrossBaselineReset() {
        let transitions: [(SamplingCoordinator) -> Void] = [
            { coordinator in
                coordinator.setPaused(true)
                coordinator.setPaused(false)
            },
            { coordinator in
                coordinator.setVisible(false)
                coordinator.setVisible(true)
            }
        ]

        for transition in transitions {
            let delivery = DelayedDelivery()
            let queue = DispatchQueue(label: "SamplingCoordinatorTests.queued-refresh")
            let queueEntered = DispatchSemaphore(value: 0)
            let releaseQueue = DispatchSemaphore(value: 0)
            var sequence = 0
            var baselineResets = 0
            var delivered: [Int] = []
            let coordinator = SamplingCoordinator(
                queue: queue,
                sample: {
                    sequence += 1
                    return self.snapshot(sequence)
                },
                resetBaselines: { baselineResets += 1 },
                deliver: delivery.enqueue,
                onSnapshot: { delivered.append(Int($0.timestamp.timeIntervalSince1970)) }
            )

            coordinator.start()
            waitUntil { delivery.count == 1 }
            delivery.drain()
            XCTAssertEqual(delivered, [1])

            queue.async {
                queueEntered.signal()
                releaseQueue.wait()
            }
            XCTAssertEqual(queueEntered.wait(timeout: .now() + 1), .success)

            coordinator.refreshNow()
            transition(coordinator)
            releaseQueue.signal()

            waitUntil { delivery.count == 2 }
            delivery.drain()

            XCTAssertEqual(delivered, [1, 3])
            XCTAssertEqual(baselineResets, 2)
            coordinator.stop()
        }
    }

    func testRepeatedVisibleAndPausedValuesDoNotInvalidatePendingDelivery() {
        let delivery = DelayedDelivery()
        var delivered = 0
        var baselineResets = 0
        let coordinator = SamplingCoordinator(
            queue: DispatchQueue(label: "SamplingCoordinatorTests.same-value"),
            sample: { self.snapshot(1) },
            resetBaselines: { baselineResets += 1 },
            deliver: delivery.enqueue,
            onSnapshot: { _ in delivered += 1 }
        )

        coordinator.start()
        waitUntil { delivery.count == 1 }
        coordinator.setVisible(true)
        coordinator.setPaused(false)
        delivery.drain()

        XCTAssertEqual(delivered, 1)
        XCTAssertEqual(baselineResets, 1)
        coordinator.stop()
    }

    func testChangingIntervalWhilePausedDoesNotRestartSampling() {
        let delivery = DelayedDelivery()
        let sampleLock = NSLock()
        var sampleCount = 0
        let coordinator = SamplingCoordinator(
            queue: DispatchQueue(label: "SamplingCoordinatorTests.paused-interval"),
            sample: {
                sampleLock.lock()
                sampleCount += 1
                let value = sampleCount
                sampleLock.unlock()
                return self.snapshot(value)
            },
            deliver: delivery.enqueue,
            onSnapshot: { _ in }
        )

        coordinator.start()
        waitUntil { delivery.count == 1 }
        delivery.drain()
        coordinator.setPaused(true)
        coordinator.setInterval(1)

        RunLoop.current.run(until: Date().addingTimeInterval(1.15))
        sampleLock.lock()
        let countWhilePaused = sampleCount
        sampleLock.unlock()
        XCTAssertEqual(countWhilePaused, 1, "changing interval must preserve the paused state")

        coordinator.setPaused(false)
        waitUntil { delivery.count == 1 }
        delivery.drain()
        sampleLock.lock()
        let countAfterResume = sampleCount
        sampleLock.unlock()
        XCTAssertEqual(countAfterResume, 2)
        coordinator.stop()
    }
}
