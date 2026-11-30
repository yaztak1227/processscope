import Foundation
import ProcessCore

/// Owns the sampler and timer on one serial queue.
///
/// A DispatchSourceTimer is deliberately used instead of a UI timer.  The
/// timer only requests work on the serial queue, so a slow sample cannot
/// overlap the next sample or block AppKit's main thread.
final class SamplingCoordinator {
    typealias SnapshotHandler = (ProcessSnapshot) -> Void
    typealias Sample = () -> ProcessSnapshot
    typealias Delivery = (@escaping () -> Void) -> Void

    private struct DeliveryState {
        var generation: UInt64 = 0
        var isStarted = false
        var isVisible = false
        var isPausedByUser = false
    }

    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<Void>()
    private let sampler: ProcessSampler?
    private let sample: Sample
    private let resetBaselines: () -> Void
    private let deliver: Delivery
    private let onSnapshot: SnapshotHandler
    private let deliveryStateLock = NSLock()
    private var deliveryState = DeliveryState()

    private var timer: DispatchSourceTimer?
    private var interval: TimeInterval = 2
    private var isStarted = false
    private var isVisible = false
    private var isPausedByUser = false
    private var isSampling = false
    private var samplingGeneration: UInt64 = 0

    init(onSnapshot: @escaping SnapshotHandler) {
        let sampler = ProcessSampler()
        let queue = DispatchQueue(label: "com.processscope.sampling", qos: .utility)
        self.queue = queue
        self.sampler = sampler
        self.sample = sampler.sample
        self.resetBaselines = sampler.resetCPUBaselines
        self.deliver = { work in DispatchQueue.main.async(execute: work) }
        self.onSnapshot = onSnapshot
        queue.setSpecific(key: queueKey, value: ())
    }

    init(queue: DispatchQueue,
         sample: @escaping Sample,
         resetBaselines: @escaping () -> Void = {},
         deliver: @escaping Delivery,
         onSnapshot: @escaping SnapshotHandler) {
        self.queue = queue
        self.sampler = nil
        self.sample = sample
        self.resetBaselines = resetBaselines
        self.deliver = deliver
        self.onSnapshot = onSnapshot
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        let pendingTimer = timer
        timer = nil
        let cleanup = {
            pendingTimer?.setEventHandler {}
            pendingTimer?.cancel()
        }
        // A timer callback can be the last owner of the coordinator.  Calling
        // sync on the same serial queue from that callback deadlocks.  Clean
        // up inline when already on the sampling queue and synchronize only
        // when destruction happens elsewhere.
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            cleanup()
        } else {
            queue.sync(execute: cleanup)
        }
    }

    func start() {
        guard let generation = updateDeliveryState({ state in
            guard !state.isStarted else { return false }
            state.isStarted = true
            state.isVisible = true
            return true
        }) else { return }
        queue.async { [weak self] in
            guard let self, !self.isStarted else { return }
            self.samplingGeneration = generation
            self.isStarted = true
            self.isVisible = true
            self.resumeSamplingLocked(resetBaseline: true)
        }
    }

    func stop() {
        guard let generation = updateDeliveryState({ state in
            guard state.isStarted || state.isVisible else { return false }
            state.isStarted = false
            state.isVisible = false
            return true
        }) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.samplingGeneration = generation
            self.isStarted = false
            self.isVisible = false
            self.cancelTimerLocked()
        }
    }

    func setVisible(_ visible: Bool) {
        guard let generation = updateDeliveryState({ state in
            guard state.isVisible != visible else { return false }
            state.isVisible = visible
            return true
        }) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            guard self.isVisible != visible else { return }
            self.samplingGeneration = generation
            self.isVisible = visible
            if visible {
                guard self.isStarted else { return }
                self.resumeSamplingLocked(resetBaseline: true)
            } else {
                self.cancelTimerLocked()
            }
        }
    }

    func setPaused(_ paused: Bool) {
        guard let generation = updateDeliveryState({ state in
            guard state.isPausedByUser != paused else { return false }
            state.isPausedByUser = paused
            return true
        }) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            guard self.isPausedByUser != paused else { return }
            self.samplingGeneration = generation
            self.isPausedByUser = paused
            if paused {
                self.cancelTimerLocked()
            } else if self.isStarted, self.isVisible {
                self.resumeSamplingLocked(resetBaseline: true)
            }
        }
    }

    func setInterval(_ seconds: TimeInterval) {
        queue.async { [weak self] in
            guard let self else { return }
            self.interval = min(max(seconds, 1), 5)
            guard self.isStarted, self.isVisible, !self.isPausedByUser else { return }
            self.scheduleTimerLocked()
        }
    }

    func refreshNow() {
        queue.async { [weak self] in
            guard let self, self.isStarted, self.isVisible, !self.isPausedByUser else { return }
            self.cancelTimerLocked()
            self.sampleIfNeededLocked()
            self.scheduleTimerLocked()
        }
    }

    private func resumeSamplingLocked(resetBaseline: Bool) {
        guard isStarted, isVisible, !isPausedByUser else { return }
        cancelTimerLocked()
        if resetBaseline {
            resetBaselines()
        }
        sampleIfNeededLocked()
        scheduleTimerLocked()
    }

    private func scheduleTimerLocked() {
        guard isStarted, isVisible, !isPausedByUser else { return }
        cancelTimerLocked()

        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            self?.sampleIfNeededLocked()
        }
        source.resume()
        timer = source
    }

    private func cancelTimerLocked() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
    }

    private func sampleIfNeededLocked() {
        guard isStarted, isVisible, !isPausedByUser, !isSampling else { return }
        let generation = samplingGeneration
        isSampling = true
        let snapshot = sample()
        isSampling = false

        deliver { [weak self] in
            guard let self else { return }
            guard self.canDeliver(generation: generation) else { return }
            self.onSnapshot(snapshot)
        }
    }

    private func updateDeliveryState(_ update: (inout DeliveryState) -> Bool) -> UInt64? {
        deliveryStateLock.lock()
        defer { deliveryStateLock.unlock() }
        guard update(&deliveryState) else { return nil }
        deliveryState.generation &+= 1
        return deliveryState.generation
    }

    private func canDeliver(generation: UInt64) -> Bool {
        deliveryStateLock.lock()
        defer { deliveryStateLock.unlock() }
        return deliveryState.generation == generation
            && deliveryState.isStarted
            && deliveryState.isVisible
            && !deliveryState.isPausedByUser
    }
}
