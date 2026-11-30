import Foundation

/// Geometry used by the AppKit table document view.  Keeping the arithmetic
/// independent from AppKit makes the zero-width regression test deterministic
/// and also gives the diagnostic CLI a useful, display-free check.
public enum ProcessScopeLayoutMetrics {
    /// This is the minimum *window frame* size configured by AppDelegate.
    /// AppKit's title bar means the content view is smaller than this value.
    public static let minimumWindowFrameSize = CGSize(width: 1_020, height: 560)
    /// Kept as a source-compatible alias for arithmetic callers.  New code
    /// should use `minimumWindowFrameSize` to make the coordinate space clear.
    public static let minimumWindowSize = minimumWindowFrameSize
    public static let sidebarWidth: CGFloat = 160
    public static let toolbarHeight: CGFloat = 34
    public static let minimumTableHeight: CGFloat = 220
    public static let minimumDetailScrollOverflow: CGFloat = 8

    public static func tableDocumentSize(viewport: CGSize,
                                         columnsWidth: CGFloat,
                                         rowCount: Int,
                                         rowHeight: CGFloat = 27,
                                         headerHeight: CGFloat = 24) -> CGSize {
        let width = max(1, max(viewport.width, columnsWidth))
        // NSTableView's header is tiled by NSScrollView above the document
        // rows. It is not part of the table document's height. Keeping it in
        // both places makes the clip view's native negative top origin fight
        // the manually-sized document frame.
        let rowViewportHeight = max(1, viewport.height - max(headerHeight, 0))
        let height = max(rowViewportHeight, CGFloat(max(0, rowCount)) * max(1, rowHeight))
        return CGSize(width: width, height: height)
    }

    public static func visibleRowCount(viewportHeight: CGFloat,
                                       rowHeight: CGFloat = 27,
                                       headerHeight: CGFloat = 24) -> Int {
        guard viewportHeight > headerHeight, rowHeight > 0 else { return 0 }
        return max(0, Int((viewportHeight - headerHeight) / rowHeight))
    }

    public static func clampedScrollOrigin(_ origin: CGPoint,
                                           documentSize: CGSize,
                                           viewport: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(0, origin.x), max(0, documentSize.width - viewport.width)),
            y: min(max(0, origin.y), max(0, documentSize.height - viewport.height))
        )
    }

    public static func hasUsableTableFrame(viewport: CGSize,
                                            columnsWidth: CGFloat,
                                            rowCount: Int) -> Bool {
        let frame = tableDocumentSize(viewport: viewport,
                                       columnsWidth: columnsWidth,
                                       rowCount: rowCount)
        return frame.width > 0 && frame.height > 0
    }
}

/// Captured from a real AppKit hierarchy by the display-free diagnostic mode.
/// Widths are kept separate so a zero-width table can be distinguished from a
/// legitimately horizontally scrollable table.
enum ProcessScopeLayoutProbeTab: String, CaseIterable, Encodable {
    case list
    case chain
    case history
}

struct ProcessScopeLayoutProbeResult: Encodable {
    let resourceMode: ProcessResourceMode
    let tab: ProcessScopeLayoutProbeTab
    let detailsExpanded: Bool
    let detailsVisible: Bool
    let windowWidth: Double
    let windowHeight: Double
    let windowContentHeight: Double
    let windowContentLayoutHeight: Double
    let windowMinimumHeight: Double
    let controllerFrameHeight: Double
    let controllerFittingHeight: Double
    let contentContainerHeight: Double
    let activeViewFittingHeight: Double
    let detailHeightConstraintConstant: Double
    let rootWidth: Double
    let contentWidth: Double
    let activeViewWidth: Double
    let activeViewHeight: Double
    let clipWidth: Double
    let clipHeight: Double
    let tableWidth: Double
    let tableHeight: Double
    let visibleRows: Int
    let rowCount: Int
    let detailHeight: Double
    let footerWidth: Double
    let footerHeight: Double
    let footerMeterBarWidths: [Double]
    let historyGraphWidth: Double?
    let historyGraphHeight: Double?
    let effectiveAppearance: String
    let detailGeometry: ProcessScopeDetailLayoutProbe?

    init(resourceMode: ProcessResourceMode,
         tab: ProcessScopeLayoutProbeTab,
         detailsExpanded: Bool,
         detailsVisible: Bool,
         windowWidth: Double,
         windowHeight: Double,
         windowContentHeight: Double = 0,
         windowContentLayoutHeight: Double = 0,
         windowMinimumHeight: Double = 0,
         controllerFrameHeight: Double = 0,
         controllerFittingHeight: Double = 0,
         contentContainerHeight: Double = 0,
         activeViewFittingHeight: Double = 0,
         detailHeightConstraintConstant: Double = 0,
         rootWidth: Double,
         contentWidth: Double,
         activeViewWidth: Double,
         activeViewHeight: Double,
         clipWidth: Double,
         clipHeight: Double,
         tableWidth: Double,
         tableHeight: Double,
         visibleRows: Int,
         rowCount: Int,
         detailHeight: Double,
         footerWidth: Double,
         footerHeight: Double,
         footerMeterBarWidths: [Double],
         historyGraphWidth: Double?,
         historyGraphHeight: Double?,
         effectiveAppearance: String = "",
         detailGeometry: ProcessScopeDetailLayoutProbe? = nil) {
        self.resourceMode = resourceMode
        self.tab = tab
        self.detailsExpanded = detailsExpanded
        self.detailsVisible = detailsVisible
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.windowContentHeight = windowContentHeight
        self.windowContentLayoutHeight = windowContentLayoutHeight
        self.windowMinimumHeight = windowMinimumHeight
        self.controllerFrameHeight = controllerFrameHeight
        self.controllerFittingHeight = controllerFittingHeight
        self.contentContainerHeight = contentContainerHeight
        self.activeViewFittingHeight = activeViewFittingHeight
        self.detailHeightConstraintConstant = detailHeightConstraintConstant
        self.rootWidth = rootWidth
        self.contentWidth = contentWidth
        self.activeViewWidth = activeViewWidth
        self.activeViewHeight = activeViewHeight
        self.clipWidth = clipWidth
        self.clipHeight = clipHeight
        self.tableWidth = tableWidth
        self.tableHeight = tableHeight
        self.visibleRows = visibleRows
        self.rowCount = rowCount
        self.detailHeight = detailHeight
        self.footerWidth = footerWidth
        self.footerHeight = footerHeight
        self.footerMeterBarWidths = footerMeterBarWidths
        self.historyGraphWidth = historyGraphWidth
        self.historyGraphHeight = historyGraphHeight
        self.effectiveAppearance = effectiveAppearance
        self.detailGeometry = detailGeometry
    }

    var hasUsableFrame: Bool {
        let baseFrameIsUsable = rootWidth > 0
            && contentWidth > 0
            && activeViewWidth > 0
            && activeViewHeight > 0
            && clipWidth > 0
            && clipHeight > 0
            && tableWidth > 0
            && tableHeight > 0
            && footerWidth > 0
            && footerHeight >= 30
            && footerHeight <= 34
            && footerMeterBarWidths.count == 3
            && footerMeterBarWidths.allSatisfy { $0 > 0 }
        let listHasRows = tab != .list || visibleRows > 0
        let historyGraphIsUsable = tab != .history
            || ((historyGraphWidth ?? 0) > 0 && (historyGraphHeight ?? 0) > 0)
        let detailIsValid = !detailsExpanded || (detailsVisible && detailHeight > 0 && detailGeometry?.hasUsableFrame == true)
        return baseFrameIsUsable && listHasRows && historyGraphIsUsable && detailIsValid
    }
}

/// A frame captured in one coordinate system by the real AppKit detail probe.
/// The JSON form keeps the diagnostic useful without requiring a screenshot.
struct ProcessScopeLayoutProbeRect: Encodable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: NSRect) {
        x = Double(rect.origin.x)
        y = Double(rect.origin.y)
        width = Double(rect.size.width)
        height = Double(rect.size.height)
    }

    var isNonEmpty: Bool {
        width > 0 && height > 0
    }

    func intersects(_ other: ProcessScopeLayoutProbeRect) -> Bool {
        let horizontal = x < other.x + other.width && other.x < x + width
        let vertical = y < other.y + other.height && other.y < y + height
        return horizontal && vertical
    }

    func verticallyContains(_ other: ProcessScopeLayoutProbeRect,
                            tolerance: Double = 0.5) -> Bool {
        y <= other.y + tolerance
            && y + height + tolerance >= other.y + other.height
    }

    func verticalIntersectionHeight(with other: ProcessScopeLayoutProbeRect) -> Double {
        max(0, min(y + height, other.y + other.height) - max(y, other.y))
    }

    func isApproximatelyEqual(to other: ProcessScopeLayoutProbeRect,
                              tolerance: Double = 0.5) -> Bool {
        abs(x - other.x) <= tolerance
            && abs(y - other.y) <= tolerance
            && abs(width - other.width) <= tolerance
            && abs(height - other.height) <= tolerance
    }
}

/// Geometry captured before and after a real programmatic scroll of the
/// detail document. This intentionally checks frames and reachability rather
/// than only accessibility strings or scroller configuration.
struct ProcessScopeDetailLayoutProbe: Encodable {
    let viewportFrame: ProcessScopeLayoutProbeRect
    let documentFrame: ProcessScopeLayoutProbeRect
    let titleFrame: ProcessScopeLayoutProbeRect
    let metadataFrame: ProcessScopeLayoutProbeRect
    let noteFrame: ProcessScopeLayoutProbeRect
    let initialVisibleRect: ProcessScopeLayoutProbeRect
    let bottomVisibleRect: ProcessScopeLayoutProbeRect
    let titleFullyVisible: Bool
    let metadataVisibleHeight: Double
    let metadataLineHeight: Double
    let initialMetadataVisible: Bool
    let bottomNoteFullyVisible: Bool
    let bottomNoteVisible: Bool
    let longText: ProcessScopeLongTextLayoutProbe

    var hasUsableFrame: Bool {
        viewportFrame.isNonEmpty
            && documentFrame.isNonEmpty
            && titleFrame.isNonEmpty
            && metadataFrame.isNonEmpty
            && noteFrame.isNonEmpty
            && documentFrame.height > viewportFrame.height + Double(ProcessScopeLayoutMetrics.minimumDetailScrollOverflow)
            && titleFullyVisible
            && metadataVisibleHeight + 0.5 >= min(metadataLineHeight, metadataFrame.height)
            && initialMetadataVisible
            && bottomNoteFullyVisible
            && bottomNoteVisible
            && longText.hasUsableFrame
    }
}

/// Reachability evidence for the fixed-height command pane nested inside the
/// detail document. The content extent comes from TextKit, so this verifies a
/// genuinely overflowing long value rather than only the scroller setting.
struct ProcessScopeLongTextLayoutProbe: Encodable {
    let viewportFrame: ProcessScopeLayoutProbeRect
    let contentFrame: ProcessScopeLayoutProbeRect
    let endMarkerFrame: ProcessScopeLayoutProbeRect
    let bottomVisibleRect: ProcessScopeLayoutProbeRect
    let hasVerticalScroller: Bool
    let hasOverflow: Bool
    let bottomReached: Bool

    var hasUsableFrame: Bool {
        viewportFrame.isNonEmpty
            && contentFrame.isNonEmpty
            && endMarkerFrame.isNonEmpty
            && bottomVisibleRect.isNonEmpty
            && hasVerticalScroller
            && hasOverflow
            && bottomReached
    }
}

/// Focused evidence for the normal detail lifecycle. Unlike the all-state
/// layout probe, this follows open -> user intermediate scroll -> same-target
/// refresh -> appearance change -> target change in one real NSWindow.
struct ProcessScopeDetailLifecycleProbe {
    let windowWidth: Double
    let windowHeight: Double
    let windowHeightBeforeDetail: Double
    let windowHeightAfterDetail: Double
    let windowContentHeight: Double
    let windowContentLayoutHeight: Double
    let controllerFrameHeight: Double
    let controllerFittingHeight: Double
    let contentContainerHeight: Double
    let detailHeightConstraintConstant: Double
    let initialGeometry: ProcessScopeDetailLayoutProbe
    let userScrolledVisibleRect: ProcessScopeLayoutProbeRect
    let refreshedVisibleRect: ProcessScopeLayoutProbeRect
    let appearanceChangedVisibleRect: ProcessScopeLayoutProbeRect
    let changedTargetVisibleRect: ProcessScopeLayoutProbeRect
    let changedTargetTitleFrame: ProcessScopeLayoutProbeRect
    let changedTargetMetadataFrame: ProcessScopeLayoutProbeRect
    let metadataLineHeight: Double
    let userScrollOriginY: Double
    let userScrollMinimumOriginY: Double
    let userScrollMaximumOriginY: Double
    let userScrolledClipBounds: ProcessScopeLayoutProbeRect
    let refreshedClipBounds: ProcessScopeLayoutProbeRect
    let appearanceChangedClipBounds: ProcessScopeLayoutProbeRect
    let documentFrameBeforeRefresh: ProcessScopeLayoutProbeRect
    let documentFrameAfterRefresh: ProcessScopeLayoutProbeRect
    let documentFrameAfterAppearanceChange: ProcessScopeLayoutProbeRect

    var userScrollIsIntermediate: Bool {
        abs(userScrollOriginY - userScrolledClipBounds.y) <= 0.5
            && userScrolledClipBounds.y > userScrollMinimumOriginY + 0.5
            && userScrolledClipBounds.y < userScrollMaximumOriginY - 0.5
    }

    var refreshPreservedUserScroll: Bool {
        userScrolledClipBounds.isApproximatelyEqual(to: refreshedClipBounds)
            && userScrolledVisibleRect.isApproximatelyEqual(to: refreshedVisibleRect)
    }

    var appearancePreservedUserScroll: Bool {
        userScrolledClipBounds.isApproximatelyEqual(to: appearanceChangedClipBounds)
            && userScrolledVisibleRect.isApproximatelyEqual(to: appearanceChangedVisibleRect)
    }

    var refreshPreservedDocumentGeometry: Bool {
        documentFrameBeforeRefresh.isApproximatelyEqual(to: documentFrameAfterRefresh)
    }

    var appearancePreservedDocumentGeometry: Bool {
        documentFrameAfterRefresh.isApproximatelyEqual(to: documentFrameAfterAppearanceChange)
    }

    var changedTargetTitleFullyVisible: Bool {
        changedTargetVisibleRect.verticallyContains(changedTargetTitleFrame)
    }

    var changedTargetMetadataLineVisible: Bool {
        changedTargetVisibleRect.verticalIntersectionHeight(with: changedTargetMetadataFrame) + 0.5
            >= min(metadataLineHeight, changedTargetMetadataFrame.height)
    }
}
