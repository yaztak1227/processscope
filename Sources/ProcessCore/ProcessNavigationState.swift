import Foundation

public enum ProcessViewTab: String, CaseIterable, Sendable, Equatable {
    case list
    case chain
    case history
}

/// Shared tab and process-focus navigation for the three views.
public struct ProcessNavigationState: Sendable {
    private static let maximumHistoryCount = 50

    public var selectedTab: ProcessViewTab

    private var history: [ProcessIdentity]
    private var historyIndex: Int

    public init() {
        selectedTab = .list
        history = []
        historyIndex = -1
    }

    public var selectedIdentity: ProcessIdentity? {
        guard history.indices.contains(historyIndex) else { return nil }
        return history[historyIndex]
    }

    public var canGoBack: Bool {
        historyIndex > 0 && historyIndex < history.count
    }

    public var canGoForward: Bool {
        historyIndex >= 0 && historyIndex + 1 < history.count
    }

    /// Focuses an identity, replacing the forward branch when navigating back.
    /// Re-focusing the currently selected identity is intentionally a no-op.
    public mutating func focus(_ identity: ProcessIdentity) {
        if selectedIdentity == identity { return }

        if historyIndex >= 0 {
            history.removeSubrange((historyIndex + 1)..<history.count)
        }
        history.append(identity)

        if history.count > Self.maximumHistoryCount {
            history.removeFirst(history.count - Self.maximumHistoryCount)
        }
        historyIndex = history.count - 1
    }

    public mutating func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
    }

    public mutating func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
    }
}
