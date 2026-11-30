import AppKit
import ProcessCore

final class ProcessScopeViewController: NSViewController, NSWindowDelegate {
    private var sampler: SamplingCoordinator!
    private let state = ProcessScopeUIState()
    private let preview = ProcessPreviewController()

    private let rootSplitView = NSSplitView()
    private let sidebar = NSVisualEffectView()
    private let sidebarViewStack = NSStackView()
    private let sidebarFilterTitleLabel = NSTextField(labelWithString: "絞り込み")
    private let sidebarFilterStack = NSStackView()
    private var sidebarFilterButtons: [NSButton] = []
    private var sidebarViewButtons: [NSButton] = []
    private let contentRoot = NSView()
    private let toolbar = NSView()
    private var detailHeightConstraint: NSLayoutConstraint!

    private let searchField = NSSearchField()
    private let filterPopup = NSPopUpButton()
    private let pauseButton = NSButton()
    private let refreshButton = NSButton()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let navigationStack = NSStackView()
    private let resourceControl = NSSegmentedControl(labels: ProcessResourceMode.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let contentContainer = NSView()
    private let detailToggle = NSButton()
    private let detailStack = NSView()
    private let detailScrollView = NSScrollView()
    private let detailContentView = NSView()
    private let detailTitleLabel = NSTextField(labelWithString: "")
    private let detailMetaLabel = NSTextField(labelWithString: "")
    private let detailNoteLabel = NSTextField(labelWithString: "")
    private let ancestorTextView = NSTextView()
    private let commandTextView = NSTextView()
    private let footerView = HostMetersView()

    private let applicationIconProvider = ProcessApplicationIconProvider()
    private let listViewController = ProcessListViewController()
    private let chainViewController = ProcessChainViewController()
    private let historyViewController = ProcessHistoryViewController()

    private var latestSnapshot: ProcessSnapshot?
    private var hasAppeared = false
    private var isLayoutProbe = false
    private var pausedByUser = false
    private(set) var updateInterval: TimeInterval = 2
    private var detailExpanded = false
    private var presentedDetailIdentity: ProcessIdentity?
    private var pendingInitialDetailScrollIdentity: ProcessIdentity?
    private var hoverWork: DispatchWorkItem?
    private var scheduledHoverIdentity: ProcessIdentity?
    private var hoverGeneration = 0
    private var samplingVisible = true
    private var awaitingVisibleSample = false

    private struct NavigationContext {
        let identity: ProcessIdentity?
        let selectedTab: ProcessViewTab
        let detailIdentity: ProcessIdentity?
        let detailExpanded: Bool
        let listSelection: ProcessIdentity?
        let listScrollOrigin: NSPoint
        let chainExpandedIdentities: Set<ProcessIdentity>
        let chainScrollOrigin: NSPoint
        let historyScrollOrigin: NSPoint

        var navigationKey: ProcessScopeNavigationKey {
            ProcessScopeNavigationKey(
                identity: identity,
                selectedTab: selectedTab,
                detailIdentity: detailIdentity
            )
        }
    }

    private var navigationContexts: [NavigationContext] = []
    private var navigationContextHistory = ProcessScopeNavigationHistory()

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        installSampler()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installSampler()
    }

    private func installSampler() {
        sampler = SamplingCoordinator { [weak self] snapshot in
            self?.apply(snapshot: snapshot)
        }
    }

    override func loadView() {
        view = ProcessScopeAppearanceRootView()
        view.wantsLayer = true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let rootView = view as? ProcessScopeAppearanceRootView {
            rootView.onEffectiveAppearanceChange = { [weak self] appearance in
                self?.applyAppearance(appearance)
            }
        }
        configureView()
        configureChildViews()
        applyAppearance(view.effectiveAppearance)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !isLayoutProbe else { return }
        guard !hasAppeared else { return }
        hasAppeared = true
        view.window?.delegate = self
        view.window?.acceptsMouseMovedEvents = true
        sampler.start()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        applyPendingInitialDetailScrollIfNeeded()
    }

    private func configureView() {
        configureSidebar()
        configureToolbar()
        configureDetailPanel()
        configureRootLayout()
    }

    private func configureSidebar() {
        sidebar.material = .sidebar
        sidebar.blendingMode = .withinWindow
        sidebar.state = .followsWindowActiveState
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.setAccessibilityLabel("表示フィルタ")

        sidebarFilterTitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        sidebarFilterTitleLabel.textColor = ProcessScopeAppearance.caption
        sidebarFilterTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        sidebarViewStack.orientation = .vertical
        sidebarViewStack.alignment = .leading
        sidebarViewStack.spacing = ProcessScopeAppearance.Spacing.compact
        sidebarViewStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarViewButtons = ProcessViewTab.allCases.enumerated().map { index, tab in
            let title: String
            let symbol: String
            switch tab {
            case .list: title = "一覧"; symbol = "list.bullet"
            case .chain: title = "チェーン"; symbol = "point.3.connected.trianglepath.dotted"
            case .history: title = "履歴"; symbol = "chart.xyaxis.line"
            }
            let button = makeSidebarButton(title: title, symbol: symbol, tag: index, action: #selector(sidebarViewChanged(_:)))
            sidebarViewStack.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: sidebarViewStack.widthAnchor).isActive = true
            return button
        }

        sidebarFilterStack.orientation = .vertical
        sidebarFilterStack.alignment = .leading
        sidebarFilterStack.spacing = ProcessScopeAppearance.Spacing.compact
        sidebarFilterStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarFilterButtons = ProcessScopeFilter.allCases.enumerated().map { index, filter in
            let button = makeSidebarButton(title: filter.title, symbol: sidebarSymbol(for: filter), tag: index, action: #selector(sidebarFilterChanged(_:)))
            if filter == .active {
                button.toolTip = "全般: CPU 1%以上 / GPU 0.1%以上 / Footprint 200 MiB以上。各資源では対応する閾値。"
            }
            sidebarFilterStack.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: sidebarFilterStack.widthAnchor).isActive = true
            return button
        }
        updateSidebarFilterButtons()

        [sidebarViewStack, sidebarFilterTitleLabel, sidebarFilterStack].forEach {
            sidebar.addSubview($0)
        }
        NSLayoutConstraint.activate([
            sidebarViewStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            sidebarViewStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -8),
            sidebarViewStack.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 12),
            sidebarFilterTitleLabel.leadingAnchor.constraint(equalTo: sidebarViewStack.leadingAnchor, constant: 6),
            sidebarFilterTitleLabel.trailingAnchor.constraint(equalTo: sidebarViewStack.trailingAnchor),
            sidebarFilterTitleLabel.topAnchor.constraint(equalTo: sidebarViewStack.bottomAnchor, constant: 18),
            sidebarFilterStack.leadingAnchor.constraint(equalTo: sidebarViewStack.leadingAnchor),
            sidebarFilterStack.trailingAnchor.constraint(equalTo: sidebarViewStack.trailingAnchor),
            sidebarFilterStack.topAnchor.constraint(equalTo: sidebarFilterTitleLabel.bottomAnchor, constant: 6),
        ])
        updateSidebarViewButtons()
    }

    private func makeSidebarButton(title: String, symbol: String, tag: Int, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .inline
        button.isBordered = false
        button.alignment = .left
        button.font = NSFont.systemFont(ofSize: 15)
        button.tag = tag
        button.controlSize = .regular
        button.translatesAutoresizingMaskIntoConstraints = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.image?.isTemplate = true
        button.image = button.image?.withSymbolConfiguration(.init(pointSize: 19, weight: .regular))
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = ProcessScopeAppearance.secondaryLabel
        button.wantsLayer = true
        button.layer?.cornerRadius = ProcessScopeAppearance.Radius.control
        button.setAccessibilityLabel(title)
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return button
    }

    private func configureToolbar() {
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.setAccessibilityLabel("ツールバー")

        searchField.placeholderString = "プロセスを検索"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.focusRingType = .default
        searchField.setAccessibilityLabel("プロセスを検索")
        searchField.toolTip = "名前、PID、親、ユーザー、実行ファイル、コマンドを検索します。欠損値は — で表示します。"
        searchField.setAccessibilityHelp(searchField.toolTip!)

        filterPopup.addItems(withTitles: ProcessScopeFilter.allCases.map(\.title))
        filterPopup.selectItem(at: 0)
        filterPopup.target = self
        filterPopup.action = #selector(filterChanged(_:))
        filterPopup.toolTip = "一覧の表示範囲"
        filterPopup.isHidden = true

        configureToolbarButton(pauseButton, symbol: "pause.fill", label: "一時停止", action: #selector(togglePause(_:)))
        configureToolbarButton(refreshButton, symbol: "arrow.clockwise", label: "今すぐ更新", action: #selector(refresh(_:)))
        configureToolbarButton(backButton, symbol: "chevron.backward", label: "戻る", action: #selector(goBack(_:)))
        configureToolbarButton(forwardButton, symbol: "chevron.forward", label: "進む", action: #selector(goForward(_:)))
        navigationStack.orientation = .horizontal
        navigationStack.alignment = .centerY
        navigationStack.spacing = ProcessScopeAppearance.Spacing.control
        navigationStack.translatesAutoresizingMaskIntoConstraints = false
        navigationStack.setAccessibilityLabel("対象ナビゲーション")
        navigationStack.addArrangedSubview(backButton)
        navigationStack.addArrangedSubview(forwardButton)
        backButton.toolTip = "以前の対象へ戻る"
        forwardButton.toolTip = "戻った対象から進む"
        backButton.setAccessibilityHelp("以前に表示したプロセスへ戻ります。Command+[ でも操作できます。")
        forwardButton.setAccessibilityHelp("戻る前に表示していたプロセスへ進みます。Command+] でも操作できます。")

        resourceControl.target = self
        resourceControl.action = #selector(resourceModeChanged(_:))
        resourceControl.selectedSegment = 0
        resourceControl.translatesAutoresizingMaskIntoConstraints = false
        resourceControl.focusRingType = .default
        resourceControl.setAccessibilityLabel("資源タブ")
        resourceControl.toolTip = "アプリ一覧のCPU列はアプリ本体と観測中の子プロセスの合計です。その他の一覧とチェーンのCPU列は各プロセス自身、親子小計は参考値です。GPU時間率・Footprint・RSSは子プロセス込みの小計で、[計]は合計、※は一部欠損の目印です。CPUは1コア=100%、GPU時間率はMac全体値と別指標で100%超もあります。メモリ小計は共有ページが重複し得ます。"
        resourceControl.setAccessibilityHelp(resourceControl.toolTip!)

        [searchField, pauseButton, refreshButton, resourceControl].forEach {
            toolbar.addSubview($0)
        }
        searchField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        resourceControl.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            resourceControl.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            resourceControl.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            resourceControl.widthAnchor.constraint(equalToConstant: 224),
            refreshButton.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            refreshButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            refreshButton.widthAnchor.constraint(equalToConstant: 32),
            refreshButton.heightAnchor.constraint(equalToConstant: 32),
            pauseButton.trailingAnchor.constraint(equalTo: refreshButton.leadingAnchor, constant: -4),
            pauseButton.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            pauseButton.widthAnchor.constraint(equalToConstant: 32),
            pauseButton.heightAnchor.constraint(equalToConstant: 32),
            searchField.leadingAnchor.constraint(equalTo: resourceControl.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: pauseButton.leadingAnchor, constant: -8),
            searchField.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 110)
        ])
        updatePauseButtonPresentation()
    }

    private func configureToolbarButton(_ button: NSButton,
                                        symbol: String,
                                        label: String,
                                        action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.image?.isTemplate = true
        button.image = button.image?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        button.imagePosition = .imageOnly
        button.title = ""
        button.bezelStyle = .texturedRounded
        button.isBordered = true
        button.showsBorderOnlyWhileMouseInside = true
        button.controlSize = .regular
        button.target = self
        button.action = action
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue("有効")
        button.focusRingType = .default
        button.contentTintColor = ProcessScopeAppearance.label
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureDetailPanel() {
        detailToggle.title = "詳細"
        detailToggle.bezelStyle = .inline
        detailToggle.isBordered = true
        detailToggle.showsBorderOnlyWhileMouseInside = true
        detailToggle.alignment = .left
        detailToggle.imagePosition = .imageLeading
        detailToggle.imageScaling = .scaleProportionallyDown
        detailToggle.focusRingType = .default
        detailToggle.target = self
        detailToggle.action = #selector(toggleDetails(_:))
        detailToggle.translatesAutoresizingMaskIntoConstraints = false
        detailToggle.setAccessibilityLabel("詳細を表示")
        detailToggle.setAccessibilityValue("折りたたみ")
        setDetailTogglePresentation()

        detailTitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        detailTitleLabel.usesSingleLineMode = false
        detailTitleLabel.lineBreakMode = .byWordWrapping
        detailTitleLabel.maximumNumberOfLines = 0
        detailTitleLabel.setContentHuggingPriority(.required, for: .vertical)
        detailTitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        detailTitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailMetaLabel.font = NSFont.systemFont(ofSize: 10)
        detailMetaLabel.textColor = ProcessScopeAppearance.caption
        detailMetaLabel.usesSingleLineMode = false
        detailMetaLabel.lineBreakMode = .byWordWrapping
        detailMetaLabel.maximumNumberOfLines = 0
        detailMetaLabel.setContentHuggingPriority(.required, for: .vertical)
        detailMetaLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        detailMetaLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailNoteLabel.stringValue = "親関係は現在サンプルの観測事実です。終了済みの親や真の起動者は推定で補完しません。"
        detailNoteLabel.font = NSFont.systemFont(ofSize: 10)
        detailNoteLabel.textColor = ProcessScopeAppearance.caption
        detailNoteLabel.usesSingleLineMode = false
        detailNoteLabel.lineBreakMode = .byWordWrapping
        detailNoteLabel.maximumNumberOfLines = 0
        detailNoteLabel.setContentHuggingPriority(.required, for: .vertical)
        detailNoteLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        detailNoteLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureTextView(ancestorTextView, accessibility: "現在観測された親チェーン")
        configureTextView(commandTextView, accessibility: "実行ファイルとコマンド")

        detailScrollView.translatesAutoresizingMaskIntoConstraints = false
        detailScrollView.documentView = detailContentView
        detailScrollView.hasVerticalScroller = true
        detailScrollView.hasHorizontalScroller = false
        detailScrollView.autohidesScrollers = true
        detailScrollView.borderType = .bezelBorder
        detailScrollView.drawsBackground = false
        detailScrollView.contentView.drawsBackground = false
        detailContentView.translatesAutoresizingMaskIntoConstraints = false

        let ancestorHeading = NSTextField(labelWithString: "現在観測された親チェーン（事実）")
        ancestorHeading.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        ancestorHeading.textColor = ProcessScopeAppearance.caption
        let commandHeading = NSTextField(labelWithString: "実行ファイル / コマンド")
        commandHeading.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        commandHeading.textColor = ProcessScopeAppearance.caption
        let ancestorScroll = makeTextScrollView(ancestorTextView)
        let commandScroll = makeTextScrollView(commandTextView)
        let columns = NSView()
        let left = NSView()
        let right = NSView()
        let note = detailNoteLabel
        for item in [detailTitleLabel, detailMetaLabel, columns, note] { item.translatesAutoresizingMaskIntoConstraints = false; detailContentView.addSubview(item) }
        for item in [left, right] { item.translatesAutoresizingMaskIntoConstraints = false; columns.addSubview(item) }
        for item in [ancestorHeading, ancestorScroll] { item.translatesAutoresizingMaskIntoConstraints = false; left.addSubview(item) }
        for item in [commandHeading, commandScroll] { item.translatesAutoresizingMaskIntoConstraints = false; right.addSubview(item) }
        detailStack.wantsLayer = true
        detailStack.layer?.cornerRadius = ProcessScopeAppearance.Radius.panel
        detailStack.layer?.masksToBounds = true
        detailStack.addSubview(detailScrollView)
        NSLayoutConstraint.activate([
            detailScrollView.leadingAnchor.constraint(equalTo: detailStack.leadingAnchor),
            detailScrollView.trailingAnchor.constraint(equalTo: detailStack.trailingAnchor),
            detailScrollView.topAnchor.constraint(equalTo: detailStack.topAnchor),
            detailScrollView.bottomAnchor.constraint(equalTo: detailStack.bottomAnchor),
            detailContentView.leadingAnchor.constraint(equalTo: detailScrollView.contentView.leadingAnchor, constant: 8),
            detailContentView.trailingAnchor.constraint(equalTo: detailScrollView.contentView.trailingAnchor, constant: -8),
            detailContentView.topAnchor.constraint(equalTo: detailScrollView.contentView.topAnchor, constant: 6),
            detailContentView.widthAnchor.constraint(equalTo: detailScrollView.contentView.widthAnchor, constant: -16),
            detailContentView.heightAnchor.constraint(greaterThanOrEqualTo: detailScrollView.contentView.heightAnchor, constant: -12),
            detailTitleLabel.leadingAnchor.constraint(equalTo: detailContentView.leadingAnchor),
            detailTitleLabel.trailingAnchor.constraint(equalTo: detailContentView.trailingAnchor),
            detailTitleLabel.topAnchor.constraint(equalTo: detailContentView.topAnchor),
            detailMetaLabel.leadingAnchor.constraint(equalTo: detailTitleLabel.leadingAnchor),
            detailMetaLabel.trailingAnchor.constraint(equalTo: detailTitleLabel.trailingAnchor),
            detailMetaLabel.topAnchor.constraint(equalTo: detailTitleLabel.bottomAnchor, constant: 1),
            columns.leadingAnchor.constraint(equalTo: detailContentView.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: detailContentView.trailingAnchor),
            columns.topAnchor.constraint(equalTo: detailMetaLabel.bottomAnchor, constant: 4),
            columns.heightAnchor.constraint(equalToConstant: 70),
            note.leadingAnchor.constraint(equalTo: detailTitleLabel.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: detailTitleLabel.trailingAnchor),
            note.topAnchor.constraint(equalTo: columns.bottomAnchor, constant: 3),
            note.bottomAnchor.constraint(equalTo: detailContentView.bottomAnchor),
            left.leadingAnchor.constraint(equalTo: columns.leadingAnchor),
            left.topAnchor.constraint(equalTo: columns.topAnchor),
            left.bottomAnchor.constraint(equalTo: columns.bottomAnchor),
            left.widthAnchor.constraint(equalTo: columns.widthAnchor, multiplier: 0.5, constant: -5),
            right.trailingAnchor.constraint(equalTo: columns.trailingAnchor),
            right.topAnchor.constraint(equalTo: columns.topAnchor),
            right.bottomAnchor.constraint(equalTo: columns.bottomAnchor),
            right.widthAnchor.constraint(equalTo: columns.widthAnchor, multiplier: 0.5, constant: -5),
            ancestorHeading.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            ancestorHeading.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            ancestorHeading.topAnchor.constraint(equalTo: left.topAnchor),
            ancestorScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            ancestorScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            ancestorScroll.topAnchor.constraint(equalTo: ancestorHeading.bottomAnchor, constant: 2),
            ancestorScroll.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            commandHeading.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            commandHeading.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            commandHeading.topAnchor.constraint(equalTo: right.topAnchor),
            commandScroll.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            commandScroll.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            commandScroll.topAnchor.constraint(equalTo: commandHeading.bottomAnchor, constant: 2),
            commandScroll.bottomAnchor.constraint(equalTo: right.bottomAnchor)
        ])
        detailHeightConstraint = detailStack.heightAnchor.constraint(equalToConstant: 0)
        detailHeightConstraint.isActive = true
        detailStack.isHidden = true

    }

    private func configureRootLayout() {
        rootSplitView.isVertical = true
        rootSplitView.dividerStyle = .thin
        rootSplitView.translatesAutoresizingMaskIntoConstraints = false
        rootSplitView.addArrangedSubview(sidebar)
        rootSplitView.addArrangedSubview(contentRoot)
        sidebar.widthAnchor.constraint(equalToConstant: ProcessScopeLayoutMetrics.sidebarWidth).isActive = true
        contentRoot.translatesAutoresizingMaskIntoConstraints = false

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.wantsLayer = true
        contentContainer.layer?.cornerRadius = ProcessScopeAppearance.Radius.panel
        contentContainer.layer?.borderWidth = 1
        contentContainer.setAccessibilityLabel("プロセス表示")
        detailToggle.translatesAutoresizingMaskIntoConstraints = false
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        for item in [toolbar, contentContainer, detailToggle, detailStack, footerView] { contentRoot.addSubview(item) }
        view.addSubview(rootSplitView)
        NSLayoutConstraint.activate([
            rootSplitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rootSplitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rootSplitView.topAnchor.constraint(equalTo: view.topAnchor),
            rootSplitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            toolbar.leadingAnchor.constraint(equalTo: contentRoot.leadingAnchor, constant: 16),
            toolbar.trailingAnchor.constraint(equalTo: contentRoot.trailingAnchor, constant: -16),
            toolbar.topAnchor.constraint(equalTo: contentRoot.topAnchor, constant: 6),
            toolbar.heightAnchor.constraint(equalToConstant: ProcessScopeLayoutMetrics.toolbarHeight),
            contentContainer.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            contentContainer.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 4),
            contentContainer.bottomAnchor.constraint(equalTo: detailToggle.topAnchor, constant: -4),
            contentContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            detailToggle.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            detailToggle.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            detailToggle.heightAnchor.constraint(equalToConstant: 28),
            backButton.widthAnchor.constraint(equalToConstant: 28),
            backButton.heightAnchor.constraint(equalToConstant: 28),
            forwardButton.widthAnchor.constraint(equalToConstant: 28),
            forwardButton.heightAnchor.constraint(equalToConstant: 28),
            detailStack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            detailStack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            detailStack.topAnchor.constraint(equalTo: detailToggle.bottomAnchor, constant: 2),
            footerView.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            footerView.topAnchor.constraint(equalTo: detailStack.bottomAnchor, constant: 3),
            footerView.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor, constant: -4),
            footerView.heightAnchor.constraint(equalToConstant: 32)
        ])
        updateDetailVisibility()
    }

    private func configureChildViews() {
        listViewController.applicationIconProvider = applicationIconProvider
        chainViewController.applicationIconProvider = applicationIconProvider
        addChild(listViewController)
        addChild(chainViewController)
        addChild(historyViewController)
        for child in [listViewController, chainViewController, historyViewController] {
            let childView = child.view
            childView.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(childView)
            NSLayoutConstraint.activate([
                childView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                childView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                childView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                childView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
            ])
        }
        listViewController.onSelect = { [weak self] id in self?.select(id) }
        listViewController.onFocus = { [weak self] id in self?.focus(id) }
        listViewController.onHover = { [weak self] id, rect, view in self?.scheduleHover(id: id, rect: rect, view: view) }
        listViewController.onHoverEnd = { [weak self] in self?.cancelHover() }
        listViewController.onCopy = { [weak self] _, text in self?.copyToPasteboard(text) }
        listViewController.onShowInFinder = { record in
            guard let path = record.executablePath else { return }
            NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
        }
        listViewController.onTogglePin = { [weak self] id in self?.togglePin(id) }
        listViewController.onShowHistory = { [weak self] id in self?.showHistory(id) }
        listViewController.onShowDetails = { [weak self] id in self?.showDetails(id) }
        listViewController.onResetFilters = { [weak self] in self?.resetSearchAndFilter() }

        chainViewController.onFocus = { [weak self] id in self?.focus(id) }
        chainViewController.onSelect = { [weak self] id in self?.select(id) }
        chainViewController.onHover = { [weak self] id, rect, view in self?.scheduleHover(id: id, rect: rect, view: view) }
        chainViewController.onHoverEnd = { [weak self] in self?.cancelHover() }
        historyViewController.onResume = { [weak self] in
            guard let self, self.pausedByUser else { return }
            self.togglePause(self.pauseButton)
        }
        refreshApplicationPIDs()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(self, selector: #selector(workspaceApplicationsChanged(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(workspaceApplicationsChanged(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        updateVisibleTab()
    }

    private func applyAppearance(_ appearance: NSAppearance) {
        guard isViewLoaded else { return }
        view.layer?.backgroundColor = ProcessScopeAppearance.cgColor(
            ProcessScopeAppearance.windowBackground,
            for: appearance
        )
        detailStack.layer?.backgroundColor = ProcessScopeAppearance.cgColor(
            ProcessScopeAppearance.controlBackground,
            for: appearance
        )
        contentContainer.layer?.backgroundColor = ProcessScopeAppearance.cgColor(
            ProcessScopeAppearance.controlBackground,
            for: appearance
        )
        contentContainer.layer?.borderColor = ProcessScopeAppearance.cgColor(
            ProcessScopeAppearance.separator,
            for: appearance
        )
        sidebarFilterTitleLabel.textColor = ProcessScopeAppearance.caption
        detailMetaLabel.textColor = ProcessScopeAppearance.caption
        sidebarViewButtons.forEach { button in
            button.contentTintColor = button.state == .on
                ? ProcessScopeAppearance.controlAccent
                : ProcessScopeAppearance.secondaryLabel
        }
        sidebarFilterButtons.forEach { button in
            button.contentTintColor = button.state == .on
                ? ProcessScopeAppearance.controlAccent
                : ProcessScopeAppearance.secondaryLabel
        }
        updateSidebarViewButtons()
        updateSidebarFilterButtons()
        updateToolbarButtonAppearance()
        detailToggle.contentTintColor = detailToggle.isEnabled
            ? ProcessScopeAppearance.label
            : ProcessScopeAppearance.disabled
        listViewController.applyAppearance(appearance)
        chainViewController.applyAppearance(appearance)
        historyViewController.applyAppearance(appearance)
        footerView.applyAppearance(appearance)
        preview.applyAppearance(appearance)
    }

    private func updateSidebarViewButtons() {
        for button in sidebarViewButtons {
            let selected = button.tag == ProcessViewTab.allCases.firstIndex(of: state.navigation.selectedTab)
            updateSidebarButton(button, selected: selected)
        }
    }

    private func updateSidebarFilterButtons() {
        for button in sidebarFilterButtons {
            let selected = button.tag == ProcessScopeFilter.allCases.firstIndex(of: state.filter)
            updateSidebarButton(button, selected: selected)
        }
    }

    private func updateSidebarButton(_ button: NSButton, selected: Bool) {
        button.state = selected ? .on : .off
        let appearance = view.effectiveAppearance
        let color = selected
            ? ProcessScopeAppearance.cgColor(ProcessScopeAppearance.selected, for: appearance)
            : NSColor.clear.cgColor
        if button.layer?.backgroundColor != color { button.layer?.backgroundColor = color }
        button.contentTintColor = selected ? ProcessScopeAppearance.controlAccent : ProcessScopeAppearance.secondaryLabel
        button.setAccessibilityValue(selected ? "選択中" : "未選択")
        button.setAccessibilityHelp(selected ? "現在選択中の\(button.title)" : "\(button.title)を表示")
    }

    private func updateToolbarButtonAppearance() {
        [pauseButton, refreshButton, backButton, forwardButton].forEach { button in
            button.contentTintColor = button.isEnabled
                ? ProcessScopeAppearance.label
                : ProcessScopeAppearance.disabled
            if button === pauseButton {
                button.setAccessibilityValue(pausedByUser ? "一時停止中" : "監視中")
            } else {
                button.setAccessibilityValue(button.isEnabled ? "有効" : "無効")
            }
        }
    }

    private func updatePauseButtonPresentation() {
        let paused = pausedByUser
        let label = paused ? "再開" : "一時停止"
        let symbol = paused ? "play.fill" : "pause.fill"
        pauseButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        pauseButton.image?.isTemplate = true
        pauseButton.image = pauseButton.image?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        pauseButton.toolTip = paused ? "再開" : "一時停止"
        pauseButton.setAccessibilityLabel(label)
        pauseButton.setAccessibilityValue(paused ? "一時停止中" : "監視中")
        refreshButton.isEnabled = !paused
        updateToolbarButtonAppearance()
    }

    private func sidebarSymbol(for filter: ProcessScopeFilter) -> String {
        switch filter {
        case .all: return "square.grid.2x2"
        case .applications: return "macwindow"
        case .user: return "person"
        case .active: return "waveform.path.ecg"
        case .pinned: return "pin"
        }
    }

    @objc private func sidebarFilterChanged(_ sender: NSButton) {
        guard ProcessScopeFilter.allCases.indices.contains(sender.tag) else { return }
        state.showList(for: ProcessScopeFilter.allCases[sender.tag])
        filterPopup.selectItem(at: sender.tag)
        updateSidebarFilterButtons()
        cancelHover()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    @objc private func sidebarViewChanged(_ sender: NSButton) {
        guard ProcessViewTab.allCases.indices.contains(sender.tag) else { return }
        state.navigation.selectedTab = ProcessViewTab.allCases[sender.tag]
        cancelHover()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    var excludesOwnProcess: Bool { state.excludesOwnProcess }

    func setExcludesOwnProcess(_ excludes: Bool) {
        guard state.excludesOwnProcess != excludes else { return }
        state.excludesOwnProcess = excludes
        updateDetail()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    func setUpdateInterval(_ seconds: TimeInterval) {
        let supported = [1.0, 2.0, 5.0]
        guard supported.contains(seconds), updateInterval != seconds else { return }
        updateInterval = seconds
        sampler.setInterval(seconds)
    }

    @objc private func workspaceApplicationsChanged(_ notification: Notification) {
        refreshApplicationPIDs()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
    }

    private func refreshApplicationPIDs() {
        let candidates = NSWorkspace.shared.runningApplications.compactMap { application -> ProcessApplicationCandidate? in
            guard application.activationPolicy == .regular,
                  !application.isTerminated else { return nil }
            return ProcessApplicationCandidate(
                pid: application.processIdentifier,
                launchDate: application.launchDate,
                bundleURL: application.bundleURL,
                executableURL: application.executableURL,
                isTerminated: false
            )
        }
        state.setRunningApplicationCandidates(candidates)
    }

    /// Build the same hierarchy used by the app in a temporary window and
    /// return real AppKit frames for every tab with the detail panel both
    /// collapsed and expanded. This is intentionally an internal diagnostic
    /// hook: it uses synthetic in-memory rows, never starts sampling, and
    /// always closes the probe window before returning.
    func layoutProbe(windowSize: NSSize) -> [ProcessScopeLayoutProbeResult] {
        isLayoutProbe = true
        defer { isLayoutProbe = false }
        // Accessing `view` triggers the normal NSViewController load
        // lifecycle on macOS 13 as well (loadViewIfNeeded is macOS 14+).
        _ = view
        let probeSnapshot = makeLayoutProbeSnapshot()
        latestSnapshot = probeSnapshot
        state.snapshot = probeSnapshot
        state.graph = ProcessGraphIndex(snapshot: probeSnapshot)
        state.navigation = ProcessNavigationState()
        navigationContexts.removeAll(keepingCapacity: true)
        navigationContextHistory = ProcessScopeNavigationHistory()
        let rootIdentity = probeSnapshot.processes[0].identity
        state.navigation.focus(rootIdentity)
        state.detailIdentity = rootIdentity
        state.filter = .all
        state.query = ""
        state.history.setTrackedIdentities([rootIdentity])
        state.history.ingest(probeSnapshot)
        state.history.ingest(makeLayoutProbeHistorySnapshot(from: probeSnapshot))
        listViewController.beginLayoutProbe(rowCount: 32)
        defer { listViewController.endLayoutProbe() }
        let probeWindow = makeLayoutProbeWindow(frameSize: windowSize)
        probeWindow.appearance = NSApplication.shared.appearance
        probeWindow.makeKeyAndOrderFront(nil)
        defer {
            probeWindow.orderOut(nil)
            probeWindow.close()
            probeWindow.contentViewController = nil
        }

        var results: [ProcessScopeLayoutProbeResult] = []
        for resourceMode in ProcessResourceMode.allCases {
            state.resourceMode = resourceMode
            resourceControl.selectedSegment = ProcessResourceMode.allCases.firstIndex(of: resourceMode) ?? 0
            listViewController.setResourceMode(resourceMode)
            for tab in ProcessScopeLayoutProbeTab.allCases {
                state.navigation.selectedTab = {
                    switch tab {
                    case .list: return .list
                    case .chain: return .chain
                    case .history: return .history
                    }
                }()
                for detailsExpanded in [false, true] {
                if self.detailExpanded == detailsExpanded {
                    updateDetail()
                } else {
                    toggleDetails(detailToggle)
                }
                updateVisibleTab()
                probeWindow.contentView?.layoutSubtreeIfNeeded()
                view.layoutSubtreeIfNeeded()

                let activeView: NSView = {
                    switch tab {
                    case .list: return listViewController.view
                    case .chain: return chainViewController.view
                    case .history: return historyViewController.view
                    }
                }()
                activeView.layoutSubtreeIfNeeded()
                let detailGeometry = detailsExpanded ? captureDetailLayoutProbe() : nil
                let values: (clipWidth: CGFloat,
                              clipHeight: CGFloat,
                              tableWidth: CGFloat,
                              tableHeight: CGFloat,
                              visibleRows: Int,
                              rowCount: Int,
                              historyGraphWidth: CGFloat?,
                              historyGraphHeight: CGFloat?) = {
                    switch tab {
                    case .list:
                        let value = listViewController.layoutProbeValues()
                        return (value.clipWidth, value.clipHeight, value.tableWidth, value.tableHeight,
                                value.visibleRows, value.rowCount, nil, nil)
                    case .chain:
                        let value = chainViewController.layoutProbeValues()
                        return (value.clipWidth, value.clipHeight, value.tableWidth, value.tableHeight,
                                value.visibleRows, value.rowCount, nil, nil)
                    case .history:
                        let value = historyViewController.layoutProbeValues()
                        return (value.clipWidth, value.clipHeight, value.tableWidth, value.tableHeight,
                                value.visibleRows, value.rowCount, value.graphWidth, value.graphHeight)
                    }
                }()
                results.append(ProcessScopeLayoutProbeResult(
                    resourceMode: resourceMode,
                    tab: tab,
                    detailsExpanded: detailsExpanded,
                    detailsVisible: !detailStack.isHidden,
                    windowWidth: probeWindow.frame.width,
                    windowHeight: probeWindow.frame.height,
                    windowContentHeight: Double(probeWindow.contentView?.frame.height ?? 0),
                    windowContentLayoutHeight: probeWindow.contentLayoutRect.height,
                    windowMinimumHeight: probeWindow.minSize.height,
                    controllerFrameHeight: view.frame.height,
                    controllerFittingHeight: view.fittingSize.height,
                    contentContainerHeight: contentContainer.frame.height,
                    activeViewFittingHeight: activeView.fittingSize.height,
                    detailHeightConstraintConstant: detailHeightConstraint.constant,
                    rootWidth: rootSplitView.frame.width,
                    contentWidth: contentRoot.frame.width,
                    activeViewWidth: activeView.frame.width,
                    activeViewHeight: activeView.frame.height,
                    clipWidth: values.clipWidth,
                    clipHeight: values.clipHeight,
                    tableWidth: values.tableWidth,
                    tableHeight: values.tableHeight,
                    visibleRows: values.visibleRows,
                    rowCount: values.rowCount,
                    detailHeight: detailStack.frame.height,
                    footerWidth: footerView.frame.width,
                    footerHeight: footerView.frame.height,
                    footerMeterBarWidths: footerView.meterBarWidths.map { Double($0) },
                    historyGraphWidth: values.historyGraphWidth.map { Double($0) },
                    historyGraphHeight: values.historyGraphHeight.map { Double($0) },
                    effectiveAppearance: ProcessScopeAppearance.theme(for: view.effectiveAppearance).rawValue,
                    detailGeometry: detailGeometry
                ))
                }
            }
        }
        return results
    }

    /// Constructs diagnostics with the same window chrome, minimum frame,
    /// and initial content geometry as AppDelegate before applying the
    /// requested validation frame. Keeping this setup faithful is important:
    /// the minimum-frame negotiation participates in vertical Auto Layout.
    private func makeLayoutProbeWindow(frameSize: NSSize) -> NSWindow {
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_380, height: 780),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .visible
        window.title = "ProcessScope"
        window.titlebarAppearsTransparent = true
        window.minSize = ProcessScopeLayoutMetrics.minimumWindowFrameSize
        window.isReleasedWhenClosed = false
        window.contentViewController = self
        window.setFrame(NSRect(origin: .zero, size: frameSize), display: false)
        return window
    }

    /// Returns the detail panel's real AppKit scroll geometry after a layout
    /// probe. This is a test/diagnostic hook; it does not start sampling.
    func detailLayoutProbeValues() -> (panelHeight: CGFloat,
                                       viewportHeight: CGFloat,
                                       documentHeight: CGFloat,
                                       hasVerticalScroller: Bool) {
        view.layoutSubtreeIfNeeded()
        return (
            detailStack.frame.height,
            detailScrollView.contentView.bounds.height,
            detailScrollView.documentView?.frame.height ?? 0,
            detailScrollView.hasVerticalScroller
        )
    }

    private func captureDetailLayoutProbe() -> ProcessScopeDetailLayoutProbe {
        view.layoutSubtreeIfNeeded()
        let longText = captureLongTextLayoutProbe()
        let documentFrame = detailContentView.bounds
        let titleFrame = detailTitleLabel.convert(detailTitleLabel.bounds, to: detailContentView)
        let metadataFrame = detailMetaLabel.convert(detailMetaLabel.bounds, to: detailContentView)
        let noteFrame = detailNoteLabel.convert(detailNoteLabel.bounds, to: detailContentView)
        let initialVisibleRect = detailContentView.convert(
            detailScrollView.contentView.bounds,
            from: detailScrollView.contentView
        )
        detailNoteLabel.scrollToVisible(detailNoteLabel.bounds)
        detailScrollView.reflectScrolledClipView(detailScrollView.contentView)
        view.layoutSubtreeIfNeeded()
        let bottomVisibleRect = detailContentView.convert(
            detailScrollView.contentView.bounds,
            from: detailScrollView.contentView
        )

        let viewportFrame = ProcessScopeLayoutProbeRect(initialVisibleRect)
        let documentProbeFrame = ProcessScopeLayoutProbeRect(documentFrame)
        let titleProbeFrame = ProcessScopeLayoutProbeRect(titleFrame)
        let metadataProbeFrame = ProcessScopeLayoutProbeRect(metadataFrame)
        let noteProbeFrame = ProcessScopeLayoutProbeRect(noteFrame)
        let initialProbeRect = ProcessScopeLayoutProbeRect(initialVisibleRect)
        let bottomProbeRect = ProcessScopeLayoutProbeRect(bottomVisibleRect)
        let metadataLineHeight = Double(detailMetaLabel.font?.boundingRectForFont.height ?? 0)
        let metadataVisibleHeight = initialProbeRect.verticalIntersectionHeight(with: metadataProbeFrame)
        let titleFullyVisible = initialProbeRect.verticallyContains(titleProbeFrame)
        let bottomNoteFullyVisible = bottomProbeRect.verticallyContains(noteProbeFrame)
        return ProcessScopeDetailLayoutProbe(
            viewportFrame: viewportFrame,
            documentFrame: documentProbeFrame,
            titleFrame: titleProbeFrame,
            metadataFrame: metadataProbeFrame,
            noteFrame: noteProbeFrame,
            initialVisibleRect: initialProbeRect,
            bottomVisibleRect: bottomProbeRect,
            titleFullyVisible: titleFullyVisible,
            metadataVisibleHeight: metadataVisibleHeight,
            metadataLineHeight: metadataLineHeight,
            initialMetadataVisible: metadataVisibleHeight + 0.5 >= min(metadataLineHeight, metadataProbeFrame.height),
            bottomNoteFullyVisible: bottomNoteFullyVisible,
            bottomNoteVisible: bottomNoteFullyVisible,
            longText: longText
        )
    }

    private func captureLongTextLayoutProbe() -> ProcessScopeLongTextLayoutProbe {
        guard let scrollView = commandTextView.enclosingScrollView,
              let layoutManager = commandTextView.layoutManager,
              let textContainer = commandTextView.textContainer else {
            let empty = ProcessScopeLayoutProbeRect(.zero)
            return ProcessScopeLongTextLayoutProbe(
                viewportFrame: empty,
                contentFrame: empty,
                endMarkerFrame: empty,
                bottomVisibleRect: empty,
                hasVerticalScroller: false,
                hasOverflow: false,
                bottomReached: false
            )
        }

        scrollView.layoutSubtreeIfNeeded()
        commandTextView.layoutSubtreeIfNeeded()
        layoutManager.ensureLayout(for: textContainer)

        let textOrigin = commandTextView.textContainerOrigin
        let contentRect = layoutManager.usedRect(for: textContainer).offsetBy(
            dx: textOrigin.x,
            dy: textOrigin.y
        )
        let initialVisibleRect = commandTextView.convert(
            scrollView.contentView.bounds,
            from: scrollView.contentView
        )

        let characterCount = (commandTextView.string as NSString).length
        let endMarkerRect: NSRect
        if characterCount > 0 {
            let characterRange = NSRange(location: characterCount - 1, length: 1)
            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: characterRange,
                actualCharacterRange: nil
            )
            endMarkerRect = layoutManager.boundingRect(
                forGlyphRange: glyphRange,
                in: textContainer
            ).offsetBy(dx: textOrigin.x, dy: textOrigin.y)
            commandTextView.scrollRangeToVisible(characterRange)
        } else {
            endMarkerRect = .zero
        }

        scrollView.reflectScrolledClipView(scrollView.contentView)
        scrollView.layoutSubtreeIfNeeded()
        let bottomVisibleRect = commandTextView.convert(
            scrollView.contentView.bounds,
            from: scrollView.contentView
        )
        let bottomProbeRect = ProcessScopeLayoutProbeRect(bottomVisibleRect)
        let markerProbeRect = ProcessScopeLayoutProbeRect(endMarkerRect)

        return ProcessScopeLongTextLayoutProbe(
            viewportFrame: ProcessScopeLayoutProbeRect(initialVisibleRect),
            contentFrame: ProcessScopeLayoutProbeRect(contentRect),
            endMarkerFrame: markerProbeRect,
            bottomVisibleRect: bottomProbeRect,
            hasVerticalScroller: scrollView.hasVerticalScroller,
            hasOverflow: contentRect.height > initialVisibleRect.height + 0.5,
            bottomReached: bottomProbeRect.verticallyContains(markerProbeRect)
        )
    }

    /// Runs the normal detail lifecycle in one AppDelegate-equivalent window
    /// without starting sampling or changing persistent application state.
    func detailLifecycleProbe(windowSize: NSSize) -> ProcessScopeDetailLifecycleProbe {
        isLayoutProbe = true
        defer { isLayoutProbe = false }

        _ = view
        let snapshot = makeLayoutProbeSnapshot()
        latestSnapshot = snapshot
        state.snapshot = snapshot
        state.graph = ProcessGraphIndex(snapshot: snapshot)
        state.navigation = ProcessNavigationState()
        navigationContexts.removeAll(keepingCapacity: true)
        navigationContextHistory = ProcessScopeNavigationHistory()
        let rootIdentity = snapshot.processes[0].identity
        state.navigation.focus(rootIdentity)
        state.detailIdentity = rootIdentity
        state.filter = .all
        state.query = ""
        state.resourceMode = .overview
        detailExpanded = false
        presentedDetailIdentity = nil
        pendingInitialDetailScrollIdentity = nil
        resourceControl.selectedSegment = ProcessResourceMode.allCases.firstIndex(of: .overview) ?? 0
        listViewController.setResourceMode(.overview)

        let probeWindow = makeLayoutProbeWindow(frameSize: windowSize)
        probeWindow.appearance = NSAppearance(named: .aqua)
        probeWindow.makeKeyAndOrderFront(nil)
        defer {
            probeWindow.orderOut(nil)
            probeWindow.close()
            probeWindow.contentViewController = nil
        }

        let windowHeightBeforeDetail = probeWindow.frame.height

        updateDetail()
        updateVisibleTab()
        probeWindow.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()

        // Exercise the same action used by the disclosure button.
        toggleDetails(detailToggle)
        probeWindow.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        let windowHeightAfterDetail = probeWindow.frame.height

        let initialGeometry = captureDetailLayoutProbe()
        let userScrolledVisibleRect = setDetailProbeScrollFraction(0.5)
        let userScrolledClipBounds = currentDetailClipBoundsProbeRect()
        let documentFrameBeforeRefresh = currentDetailDocumentFrameProbeRect()
        let userScrollOriginY = Double(detailScrollView.contentView.bounds.origin.y)
        let userScrollMinimumOriginY = Double(detailScrollView.documentView?.bounds.minY ?? 0)
        let userScrollMaximumOriginY = Double(max(
            detailScrollView.documentView?.bounds.minY ?? 0,
            (detailScrollView.documentView?.bounds.maxY ?? 0) - detailScrollView.contentView.bounds.height
        ))

        // Exercise the normal periodic snapshot path for the same identity.
        apply(snapshot: makeLayoutProbeHistorySnapshot(from: snapshot))
        probeWindow.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        let refreshedVisibleRect = currentDetailVisibleProbeRect()
        let refreshedClipBounds = currentDetailClipBoundsProbeRect()
        let documentFrameAfterRefresh = currentDetailDocumentFrameProbeRect()

        // Exercise the same appearance entry point used by validation UI.
        setValidationAppearance(.darkAqua)
        probeWindow.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        let appearanceChangedVisibleRect = currentDetailVisibleProbeRect()
        let appearanceChangedClipBounds = currentDetailClipBoundsProbeRect()
        let documentFrameAfterAppearanceChange = currentDetailDocumentFrameProbeRect()

        let changedIdentity = snapshot.processes.last?.identity ?? rootIdentity
        select(changedIdentity)
        probeWindow.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        let changedTargetVisibleRect = currentDetailVisibleProbeRect()
        let changedTargetTitleFrame = ProcessScopeLayoutProbeRect(
            detailTitleLabel.convert(detailTitleLabel.bounds, to: detailContentView)
        )
        let changedTargetMetadataFrame = ProcessScopeLayoutProbeRect(
            detailMetaLabel.convert(detailMetaLabel.bounds, to: detailContentView)
        )

        return ProcessScopeDetailLifecycleProbe(
            windowWidth: probeWindow.frame.width,
            windowHeight: probeWindow.frame.height,
            windowHeightBeforeDetail: windowHeightBeforeDetail,
            windowHeightAfterDetail: windowHeightAfterDetail,
            windowContentHeight: Double(probeWindow.contentView?.frame.height ?? 0),
            windowContentLayoutHeight: probeWindow.contentLayoutRect.height,
            controllerFrameHeight: view.frame.height,
            controllerFittingHeight: view.fittingSize.height,
            contentContainerHeight: contentContainer.frame.height,
            detailHeightConstraintConstant: detailHeightConstraint.constant,
            initialGeometry: initialGeometry,
            userScrolledVisibleRect: userScrolledVisibleRect,
            refreshedVisibleRect: refreshedVisibleRect,
            appearanceChangedVisibleRect: appearanceChangedVisibleRect,
            changedTargetVisibleRect: changedTargetVisibleRect,
            changedTargetTitleFrame: changedTargetTitleFrame,
            changedTargetMetadataFrame: changedTargetMetadataFrame,
            metadataLineHeight: Double(detailMetaLabel.font?.boundingRectForFont.height ?? 0),
            userScrollOriginY: userScrollOriginY,
            userScrollMinimumOriginY: userScrollMinimumOriginY,
            userScrollMaximumOriginY: userScrollMaximumOriginY,
            userScrolledClipBounds: userScrolledClipBounds,
            refreshedClipBounds: refreshedClipBounds,
            appearanceChangedClipBounds: appearanceChangedClipBounds,
            documentFrameBeforeRefresh: documentFrameBeforeRefresh,
            documentFrameAfterRefresh: documentFrameAfterRefresh,
            documentFrameAfterAppearanceChange: documentFrameAfterAppearanceChange
        )
    }

    private func currentDetailClipBoundsProbeRect() -> ProcessScopeLayoutProbeRect {
        ProcessScopeLayoutProbeRect(detailScrollView.contentView.bounds)
    }

    private func currentDetailDocumentFrameProbeRect() -> ProcessScopeLayoutProbeRect {
        ProcessScopeLayoutProbeRect(detailContentView.bounds)
    }

    private func currentDetailVisibleProbeRect() -> ProcessScopeLayoutProbeRect {
        ProcessScopeLayoutProbeRect(
            detailContentView.convert(
                detailScrollView.contentView.bounds,
                from: detailScrollView.contentView
            )
        )
    }

    private func setDetailProbeScrollFraction(_ fraction: CGFloat) -> ProcessScopeLayoutProbeRect {
        detailScrollView.layoutSubtreeIfNeeded()
        detailContentView.layoutSubtreeIfNeeded()
        guard let documentView = detailScrollView.documentView else {
            return currentDetailVisibleProbeRect()
        }
        let clipBounds = detailScrollView.contentView.bounds
        let minimumY = documentView.bounds.minY
        let maximumY = max(minimumY, documentView.bounds.maxY - clipBounds.height)
        let clampedFraction = min(max(fraction, 0), 1)
        let origin = NSPoint(
            x: clipBounds.origin.x,
            y: minimumY + (maximumY - minimumY) * clampedFraction
        )
        detailScrollView.contentView.scroll(to: origin)
        detailScrollView.reflectScrolledClipView(detailScrollView.contentView)
        return currentDetailVisibleProbeRect()
    }

    /// AppKit-backed interaction setup used by the paused Chain navigation
    /// regression test. It installs one in-memory snapshot and never starts
    /// the sampling coordinator.
    func interactionProbeLoad(snapshot: ProcessSnapshot,
                              focus: ProcessIdentity,
                              paused: Bool) {
        isLayoutProbe = true
        defer { isLayoutProbe = false }

        _ = view
        latestSnapshot = snapshot
        state.snapshot = snapshot
        state.graph = ProcessGraphIndex(snapshot: snapshot)
        state.navigation = ProcessNavigationState()
        state.navigation.focus(focus)
        state.navigation.selectedTab = .chain
        state.detailIdentity = focus
        state.filter = .all
        state.query = ""
        state.resourceMode = .overview
        detailExpanded = false
        pausedByUser = paused
        samplingVisible = true
        awaitingVisibleSample = false
        navigationContexts.removeAll(keepingCapacity: true)
        navigationContextHistory = ProcessScopeNavigationHistory()
        resourceControl.selectedSegment = ProcessResourceMode.allCases.firstIndex(of: .overview) ?? 0
        listViewController.setResourceMode(.overview)

        updateDetail()
        updateVisibleTab()
        updateFooter(snapshot)
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
    }

    func interactionProbeActivateChain(identity: ProcessIdentity) {
        chainViewController.interactionProbeActivate(identity: identity)
    }

    func interactionProbeScrollChain(to origin: NSPoint) {
        chainViewController.interactionProbeScroll(to: origin)
    }

    func interactionProbeChainValues() -> (origin: NSPoint,
                                           rowCount: Int,
                                           nameHeaderVisible: Bool,
                                           nameCellVisible: Bool) {
        chainViewController.interactionProbeNavigationValues()
    }

    func interactionProbeFooterStatusText() -> String {
        footerView.interactionProbeStatusText
    }

    func interactionProbeSelectTab(_ tab: ProcessViewTab) {
        state.navigation.selectedTab = tab
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    func interactionProbeInvokeListMenuAction(title: String,
                                              identity: ProcessIdentity) -> Bool {
        state.navigation.selectedTab = .list
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        return listViewController.interactionProbeInvokeMenuAction(title: title, identity: identity)
    }

    var interactionProbeHistorySummaryText: String {
        historyViewController.interactionProbeSummaryText
    }

    var interactionProbeLatestSnapshotTimestamp: Date? {
        latestSnapshot?.timestamp
    }

    func interactionProbeRefreshVisibleTab() {
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
    }

    /// Test-only AppKit hook that exercises the same root snapshot path used
    /// by SamplingCoordinator without starting a sampler.
    func interactionProbeApply(snapshot: ProcessSnapshot) {
        apply(snapshot: snapshot)
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
    }

    /// Test-only hook for the root-owned hover path. Production event
    /// callbacks use the same private scheduler.
    func interactionProbeScheduleHover(identity: ProcessIdentity,
                                       rect: NSRect,
                                       anchorView: NSView? = nil) {
        scheduleHover(id: identity, rect: rect, view: anchorView ?? view)
    }

    var interactionProbePreviewIdentity: ProcessIdentity? {
        preview.presentedIdentity
    }

    var interactionProbePreviewIsShown: Bool {
        preview.interactionProbeIsShown
    }

    var interactionProbeNavigationIdentity: ProcessIdentity? {
        state.navigation.selectedIdentity
    }

    var interactionProbeDetailIdentity: ProcessIdentity? {
        state.detailIdentity
    }

    /// Public diagnostic hook used by `--appearance-check` and the UI tests.
    /// It deliberately reuses one controller and one window while changing
    /// only the effective appearance. No sampler is started in this path.
    func appearanceValidationProbe() -> ProcessScopeAppearanceValidationResult {
        isLayoutProbe = true
        defer { isLayoutProbe = false }

        _ = view
        let probeSnapshot = makeLayoutProbeSnapshot()
        latestSnapshot = probeSnapshot
        state.snapshot = probeSnapshot
        state.graph = ProcessGraphIndex(snapshot: probeSnapshot)
        state.navigation = ProcessNavigationState()
        navigationContexts.removeAll(keepingCapacity: true)
        navigationContextHistory = ProcessScopeNavigationHistory()
        let rootIdentity = probeSnapshot.processes[0].identity
        state.navigation.focus(rootIdentity)
        state.navigation.selectedTab = .list
        state.detailIdentity = rootIdentity
        state.query = "Probe"
        state.filter = .all
        state.resourceMode = .cpu
        state.history.setTrackedIdentities([rootIdentity])
        state.history.ingest(probeSnapshot)
        state.history.markGap(at: probeSnapshot.timestamp.addingTimeInterval(1))
        pausedByUser = true
        detailExpanded = true

        listViewController.beginLayoutProbe(rowCount: 32)
        defer { listViewController.endLayoutProbe() }

        let probeWindow = makeLayoutProbeWindow(frameSize: ProcessScopeLayoutMetrics.minimumWindowFrameSize)
        probeWindow.makeKeyAndOrderFront(nil)
        defer {
            probeWindow.orderOut(nil)
            probeWindow.close()
            probeWindow.contentViewController = nil
        }

        func setAppearance(_ name: NSAppearance.Name) -> ProcessScopeAppearance.Theme {
            probeWindow.appearance = NSAppearance(named: name)
            applyAppearance(probeWindow.effectiveAppearance)
            updateDetail()
            updateVisibleTab()
            probeWindow.contentView?.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            return ProcessScopeAppearance.theme(for: view.effectiveAppearance)
        }

        updateDetail()
        updateVisibleTab()
        probeWindow.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        listViewController.interactionProbeSelect(rootIdentity)
        listViewController.interactionProbeScroll(to: NSPoint(x: 84, y: 150))
        chainViewController.update(snapshot: latestSnapshot, graph: state.graph, state: state)
        chainViewController.interactionProbeSetExpanded(true, identity: rootIdentity)

        struct CapturedState {
            let query: String
            let selection: ProcessIdentity?
            let tab: ProcessViewTab
            let detailExpanded: Bool
            let paused: Bool
            let scrollOrigin: NSPoint
            let historyPoints: Int
            let historyEvents: Int
            let expanded: Bool
        }

        func captureState() -> CapturedState {
            CapturedState(
                query: state.query,
                selection: listViewController.interactionProbeValues().selectedIdentity,
                tab: state.navigation.selectedTab,
                detailExpanded: detailExpanded,
                paused: pausedByUser,
                scrollOrigin: listViewController.interactionProbeValues().origin,
                historyPoints: state.history.points(for: rootIdentity).count,
                historyEvents: state.history.events.count,
                expanded: chainViewController.interactionProbeIsExpanded(rootIdentity)
            )
        }

        let lightTheme = setAppearance(.aqua)
        let lightState = captureState()
        let darkTheme = setAppearance(.darkAqua)
        let darkState = captureState()
        let returnedLightTheme = setAppearance(.aqua)
        let returnedLightState = captureState()

        func samePoint(_ lhs: NSPoint, _ rhs: NSPoint) -> Bool {
            abs(lhs.x - rhs.x) < 0.5 && abs(lhs.y - rhs.y) < 0.5
        }
        func sameStableState(_ lhs: CapturedState, _ rhs: CapturedState) -> Bool {
            lhs.query == rhs.query
                && lhs.selection == rhs.selection
                && lhs.tab == rhs.tab
                && lhs.detailExpanded == rhs.detailExpanded
                && lhs.paused == rhs.paused
                && lhs.historyPoints == rhs.historyPoints
                && lhs.historyEvents == rhs.historyEvents
                && lhs.expanded == rhs.expanded
        }

        return ProcessScopeAppearanceValidationResult(
            lightTheme: lightTheme,
            darkTheme: darkTheme,
            returnedLightTheme: returnedLightTheme,
            queryPreserved: lightState.query == "Probe"
                && sameStableState(lightState, darkState)
                && sameStableState(lightState, returnedLightState),
            selectionPreserved: lightState.selection == rootIdentity
                && lightState.selection == darkState.selection
                && lightState.selection == returnedLightState.selection,
            expansionPreserved: lightState.expanded
                && lightState.expanded == darkState.expanded
                && lightState.expanded == returnedLightState.expanded,
            scrollPreserved: samePoint(lightState.scrollOrigin, darkState.scrollOrigin)
                && samePoint(lightState.scrollOrigin, returnedLightState.scrollOrigin),
            historyPreserved: lightState.historyPoints > 0
                && lightState.historyPoints == darkState.historyPoints
                && lightState.historyPoints == returnedLightState.historyPoints
                && lightState.historyEvents == darkState.historyEvents
                && lightState.historyEvents == returnedLightState.historyEvents,
            pausePreserved: lightState.paused
                && lightState.paused == darkState.paused
                && lightState.paused == returnedLightState.paused
        )
    }

    private func makeLayoutProbeSnapshot() -> ProcessSnapshot {
        let date = Date(timeIntervalSinceReferenceDate: 1_000)
        let root = ProcessRecord(
            identity: ProcessIdentity(pid: 10_001, startMicroseconds: 1),
            parentPID: 10_000,
            name: "ProcessScopeLayoutProbe-LongExecutable-ParentChain",
            user: "probe-user-with-a-deliberately-long-identity-and-metadata-value-for-detail-scroll-verification",
            cpuPercent: 1,
            footprintBytes: 10_000,
            residentBytes: 8_000,
            threadCount: 1,
            startDate: date.addingTimeInterval(-120),
            executablePath: "/private/var/tmp/ProcessScope/very-long/executable/path/ProcessScopeLayoutProbe.app/Contents/MacOS/ProcessScopeLayoutProbe",
            commandLine: "ProcessScopeLayoutProbe --long-command-line-for-detail-geometry --parent-chain-preservation --metadata-scroll-regression --resource-overview",
            status: "running-with-a-deliberately-long-status-value-for-detail-scroll-verification"
        )
        let children: [ProcessRecord] = (0..<29).map { offset -> ProcessRecord in
            let childPID = Int32(10_002 + offset)
            let childStart = UInt64(2 + offset)
            let childName = "ProbeChild" + String(offset)
            let childCommand = "ProcessScopeLayoutProbe --child " + String(offset) + " --detail-probe"
            return ProcessRecord(
                identity: ProcessIdentity(pid: childPID, startMicroseconds: childStart),
                parentPID: root.pid,
                name: childName,
                user: "probe",
                cpuPercent: 0.5,
                footprintBytes: 5_000,
                residentBytes: 4_000,
                threadCount: 1,
                startDate: date.addingTimeInterval(-60),
                executablePath: "/tmp/ProcessScopeLayoutProbe",
                commandLine: childCommand,
                status: "running"
            )
        }
        let parent = ProcessRecord(
            identity: ProcessIdentity(pid: 10_000, startMicroseconds: 40),
            parentPID: 9_999,
            name: "LongParentSupervisor-Observed-ProcessScope",
            user: "probe",
            cpuPercent: 0.2,
            footprintBytes: 12_000,
            residentBytes: 9_000,
            threadCount: 2,
            startDate: date.addingTimeInterval(-300),
            executablePath: "/private/var/tmp/ProcessScope/parent/supervisor/LongParentSupervisor",
            commandLine: "LongParentSupervisor --observed-parent --detail-geometry",
            status: "running"
        )
        let grandparent = ProcessRecord(
            identity: ProcessIdentity(pid: 9_999, startMicroseconds: 41),
            parentPID: 1,
            name: "LongLaunchContext-Observed",
            user: "probe",
            cpuPercent: 0.1,
            footprintBytes: 14_000,
            residentBytes: 10_000,
            threadCount: 2,
            startDate: date.addingTimeInterval(-600),
            executablePath: "/private/var/tmp/ProcessScope/launch/context/LongLaunchContext",
            commandLine: "LongLaunchContext --observed-root",
            status: "running"
        )
        return ProcessSnapshot(
            processes: [root] + children + [parent, grandparent],
            timestamp: date,
            collectionMilliseconds: 0
        )
    }

    private func makeLayoutProbeHistorySnapshot(from snapshot: ProcessSnapshot) -> ProcessSnapshot {
        guard let first = snapshot.processes.first else { return snapshot }
        let changed = ProcessRecord(
            identity: first.identity,
            // Keep the observation unchanged so the probe verifies that an
            // empty event table still receives a real, positive viewport.
            parentPID: first.parentPID,
            name: first.name,
            user: first.user,
            cpuPercent: first.cpuPercent,
            footprintBytes: first.footprintBytes,
            residentBytes: first.residentBytes,
            threadCount: first.threadCount,
            startDate: first.startDate,
            executablePath: first.executablePath,
            commandLine: first.commandLine,
            status: first.status
        )
        return ProcessSnapshot(
            processes: [changed] + Array(snapshot.processes.dropFirst()),
            timestamp: snapshot.timestamp.addingTimeInterval(1),
            collectionMilliseconds: 0
        )
    }

    private func configureTextView(_ textView: NSTextView, accessibility: String) {
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textColor = ProcessScopeAppearance.label
        textView.font = NSFont.systemFont(ofSize: 11)
        textView.textContainerInset = NSSize(width: 2, height: 3)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(accessibility)
    }

    private func makeTextScrollView(_ textView: NSTextView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    // MARK: Shared snapshots

    private func apply(snapshot: ProcessSnapshot) {
        latestSnapshot = snapshot
        state.snapshot = snapshot
        state.graph = ProcessGraphIndex(snapshot: snapshot)
        invalidateHoverAfterSnapshot()
        state.history.setTrackedIdentities(state.trackedIdentities())
        state.history.ingest(snapshot)
        awaitingVisibleSample = false
        updateDetail()
        updateVisibleTab()
        updateFooter(snapshot)
    }

    private func updateVisibleTab() {
        ensureNavigationContext()
        let tab = state.navigation.selectedTab
        updateNavigationPlacement(for: tab)
        listViewController.view.isHidden = tab != .list
        chainViewController.view.isHidden = tab != .chain
        historyViewController.view.isHidden = tab != .history
        switch tab {
        case .list:
            listViewController.update(snapshot: latestSnapshot, graph: state.graph, state: state)
        case .chain:
            chainViewController.update(snapshot: latestSnapshot, graph: state.graph, state: state)
        case .history:
            historyViewController.update(
                snapshot: latestSnapshot,
                graph: state.graph,
                state: state,
                status: historyDisplayStatus
            )
        }
        backButton.isEnabled = canNavigateBack
        forwardButton.isEnabled = canNavigateForward
        updateToolbarButtonAppearance()
        updateResourceControlAccessibility()
        updateSearchScopePresentation()
        updateSidebarViewButtons()
    }

    private func updateNavigationPlacement(for tab: ProcessViewTab) {
        switch tab {
        case .list:
            // Keep the list dense. Its context-free navigation remains in the
            // native 移動 menu and the Command-[ / Command-] shortcuts.
            navigationStack.removeFromSuperview()
        case .chain:
            chainViewController.installNavigationStack(navigationStack)
        case .history:
            historyViewController.installNavigationStack(navigationStack)
        }
    }

    private func updateResourceControlAccessibility() {
        resourceControl.setAccessibilityValue("\(state.resourceMode.title)を選択中")
        resourceControl.setAccessibilityHelp("\(state.resourceMode.title)の資源別表示。選択すると一覧へ移動します。")
    }

    private func updateSearchScopePresentation() {
        if state.navigation.selectedTab == .list {
            searchField.placeholderString = "一覧を検索"
            searchField.setAccessibilityLabel("一覧を検索")
            searchField.toolTip = "一覧の名前、PID、親、ユーザー、実行ファイル、コマンドを検索します。チェーンと履歴には適用されません。"
        } else {
            searchField.placeholderString = "検索語を保持（一覧のみ）"
            searchField.setAccessibilityLabel("一覧検索（現在の表示には適用されません）")
            searchField.toolTip = "検索語は保持されています。検索は一覧にだけ適用され、現在の\(state.navigation.selectedTab == .chain ? "チェーン" : "履歴")には適用されません。"
        }
        searchField.setAccessibilityHelp(searchField.toolTip ?? "")
    }

    private func updateFooter(_ snapshot: ProcessSnapshot) {
        let scope: ProcessFooterScope
        switch state.navigation.selectedTab {
        case .list:
            scope = .list(displayedCount: state.displayedProcessCount(), observedCount: snapshot.processes.count)
        case .chain:
            scope = .chain(nodeCount: chainViewController.footerNodeCount())
        case .history:
            let counts = historyViewController.footerCounts()
            scope = .history(trackedCount: counts.trackedCount, eventCount: counts.eventCount)
        }
        let presentation = ProcessFooterPresentation.make(
            snapshot: snapshot,
            displayedCount: state.displayedProcessCount(),
            paused: pausedByUser,
            scope: scope,
            samplingState: footerSamplingState,
            lastSampleDate: snapshot.timestamp
        )
        footerView.apply(presentation)
    }

    private var footerSamplingState: ProcessFooterSamplingState {
        if pausedByUser { return .paused }
        if !samplingVisible { return .hidden }
        if awaitingVisibleSample { return .waitingForSample }
        return .monitoring
    }

    private var historyDisplayStatus: ProcessHistoryStatus {
        let tracked = state.trackedIdentities()
        let missing = tracked.filter { state.graph?.record(for: $0) == nil }.count
        let trackedSet = Set(tracked)
        let displayedEvents = state.displayedHistoryEvents()
        let hasDisappearance = displayedEvents.contains {
            trackedSet.contains($0.identity) && $0.message.contains("消失しました")
        }
        return ProcessHistoryStatus.make(
            isPaused: pausedByUser,
            hasSnapshot: latestSnapshot != nil,
            awaitingSample: awaitingVisibleSample,
            trackedCount: tracked.count,
            missingCount: missing,
            hasDisappearanceEvent: hasDisappearance,
            eventCount: displayedEvents.count
        )
    }

    private func updateFooterFromLatestSnapshot() {
        guard let latestSnapshot else { return }
        updateFooter(latestSnapshot)
    }

    private func captureNavigationContext() -> NavigationContext {
        let listValues = listViewController.interactionProbeValues()
        return NavigationContext(
            identity: state.navigation.selectedIdentity,
            selectedTab: state.navigation.selectedTab,
            detailIdentity: state.detailIdentity,
            detailExpanded: detailExpanded,
            listSelection: listValues.selectedIdentity,
            listScrollOrigin: listValues.origin,
            chainExpandedIdentities: chainViewController.navigationExpandedIdentities(),
            chainScrollOrigin: chainViewController.navigationScrollOrigin(),
            historyScrollOrigin: historyViewController.navigationScrollOrigin()
        )
    }

    private func ensureNavigationContext() {
        guard navigationContexts.isEmpty else { return }
        let context = captureNavigationContext()
        navigationContexts = [context]
        navigationContextHistory.reset(context.navigationKey)
    }

    private func replaceCurrentNavigationContext() {
        guard navigationContexts.indices.contains(navigationContextHistory.index) else { return }
        let context = captureNavigationContext()
        navigationContexts[navigationContextHistory.index] = context
        navigationContextHistory.replaceCurrent(with: context.navigationKey)
    }

    private func appendNavigationContext() {
        ensureNavigationContext()
        let next = captureNavigationContext()
        if navigationContextHistory.currentKey == next.navigationKey {
            navigationContexts[navigationContextHistory.index] = next
            navigationContextHistory.replaceCurrent(with: next.navigationKey)
            return
        }
        if navigationContextHistory.index + 1 < navigationContexts.count {
            navigationContexts.removeSubrange((navigationContextHistory.index + 1)..<navigationContexts.count)
        }
        navigationContexts.append(next)
        navigationContextHistory.append(next.navigationKey)
    }

    private func resetNavigationContext() {
        let context = captureNavigationContext()
        navigationContexts = [context]
        navigationContextHistory.reset(context.navigationKey)
    }

    private func restoreNavigationContext(_ context: NavigationContext) {
        state.navigation.selectedTab = context.selectedTab
        state.detailIdentity = context.detailIdentity
        detailExpanded = context.detailExpanded
        listViewController.setResourceMode(state.resourceMode)
        resourceControl.selectedSegment = ProcessResourceMode.allCases.firstIndex(of: state.resourceMode) ?? 0
        updateSidebarFilterButtons()
        updateResourceControlAccessibility()
        updateDetail()
        updateVisibleTab()
        listViewController.restoreNavigationContext(
            selectedIdentity: context.listSelection,
            scrollOrigin: context.listScrollOrigin
        )
        chainViewController.restoreNavigationContext(
            expandedIdentities: context.chainExpandedIdentities,
            scrollOrigin: context.chainScrollOrigin
        )
        historyViewController.restoreNavigationScroll(to: context.historyScrollOrigin)
        updateSearchScopePresentation()
        updateFooterFromLatestSnapshot()
    }

    // MARK: Navigation and selection

    var canNavigateBack: Bool {
        guard navigationContextHistory.canGoBack,
              navigationContexts.indices.contains(navigationContextHistory.index - 1) else { return false }
        return navigationContextIsSafe(navigationContexts[navigationContextHistory.index - 1])
    }

    var canNavigateForward: Bool {
        guard navigationContextHistory.canGoForward,
              navigationContexts.indices.contains(navigationContextHistory.index + 1) else { return false }
        return navigationContextIsSafe(navigationContexts[navigationContextHistory.index + 1])
    }

    private func navigationContextIsSafe(_ context: NavigationContext) -> Bool {
        if let identity = context.identity, state.isHiddenIdentity(identity) { return false }
        if let identity = context.detailIdentity, state.isHiddenIdentity(identity) { return false }
        return true
    }

    private func select(_ identity: ProcessIdentity) {
        guard state.isDisplayableIdentity(identity) else { return }
        ensureNavigationContext()
        state.detailIdentity = identity
        // The first selection seeds the chain root for the established
        // workflow. Later row selection only changes the inspector.
        if state.navigation.selectedIdentity == nil {
            state.navigation.focus(identity)
            resetNavigationContext()
        }
        updateDetail()
        updateVisibleTab()
        replaceCurrentNavigationContext()
    }

    private func focus(_ identity: ProcessIdentity) {
        guard state.isDisplayableIdentity(identity) else { return }
        ensureNavigationContext()
        let previousIdentity = state.navigation.selectedIdentity
        replaceCurrentNavigationContext()
        state.navigation.focus(identity)
        state.detailIdentity = identity
        state.navigation.selectedTab = .chain
        cancelHover()
        updateDetail()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        if previousIdentity == state.navigation.selectedIdentity {
            replaceCurrentNavigationContext()
        } else {
            appendNavigationContext()
        }
    }

    private func showHistory(_ identity: ProcessIdentity) {
        guard state.isDisplayableIdentity(identity) else { return }
        ensureNavigationContext()
        replaceCurrentNavigationContext()
        state.navigation.focus(identity)
        state.detailIdentity = identity
        state.history.setTrackedIdentities(state.trackedIdentities())
        state.navigation.selectedTab = .history
        cancelHover()
        updateDetail()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        appendNavigationContext()
    }

    private func showDetails(_ identity: ProcessIdentity) {
        guard state.isDisplayableIdentity(identity) else { return }
        state.detailIdentity = identity
        detailExpanded = true
        cancelHover()
        updateDetail()
        updateVisibleTab()
        replaceCurrentNavigationContext()
    }

    private func resetSearchAndFilter() {
        state.resetQueryAndFilter()
        if !searchField.stringValue.isEmpty { searchField.stringValue = "" }
        filterPopup.selectItem(at: 0)
        updateSidebarFilterButtons()
        if state.navigation.selectedTab == .list {
            listViewController.update(snapshot: latestSnapshot, graph: state.graph, state: state)
        }
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    func focusSearch() {
        guard let window = view.window else { return }
        window.makeFirstResponder(searchField)
    }

    func setValidationAppearance(_ name: NSAppearance.Name?) {
        guard let window = view.window else { return }
        window.appearance = name.flatMap(NSAppearance.init(named:))
        applyAppearance(window.effectiveAppearance)
    }

    func setValidationWindowSize(_ size: NSSize) {
        guard let window = view.window else { return }
        var frame = window.frame
        frame.size = size
        window.setFrame(frame, display: true, animate: false)
    }

    func navigateBack() {
        goBack(backButton)
    }

    func navigateForward() {
        goForward(forwardButton)
    }

    private func togglePin(_ identity: ProcessIdentity) {
        let result = state.togglePin(identity)
        guard result != .hiddenTarget else { return }
        guard result != .limitReached else {
            let message = ProcessPinFeedback.limitReached
            footerView.showNotice(message)
            NSAccessibility.post(
                element: view,
                notification: .announcementRequested,
                userInfo: [.announcement: message]
            )
            return
        }
        state.history.setTrackedIdentities(state.trackedIdentities())
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
    }

    @objc private func resourceModeChanged(_ sender: NSSegmentedControl) {
        guard ProcessResourceMode.allCases.indices.contains(sender.selectedSegment) else { return }
        state.resourceMode = ProcessResourceMode.allCases[sender.selectedSegment]
        state.navigation.selectedTab = .list
        cancelHover()
        listViewController.setResourceMode(state.resourceMode)
        updateResourceControlAccessibility()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    @objc private func goBack(_ sender: NSButton) {
        guard canNavigateBack else { return }
        replaceCurrentNavigationContext()
        let current = navigationContexts[navigationContextHistory.index]
        guard navigationContexts.indices.contains(navigationContextHistory.index - 1),
              navigationContextIsSafe(navigationContexts[navigationContextHistory.index - 1]) else { return }
        guard navigationContextHistory.goBack() else { return }
        let destination = navigationContexts[navigationContextHistory.index]
        if destination.identity != current.identity {
            state.navigation.goBack()
        }
        cancelHover()
        restoreNavigationContext(destination)
    }

    @objc private func goForward(_ sender: NSButton) {
        guard canNavigateForward else { return }
        replaceCurrentNavigationContext()
        let current = navigationContexts[navigationContextHistory.index]
        guard navigationContexts.indices.contains(navigationContextHistory.index + 1),
              navigationContextIsSafe(navigationContexts[navigationContextHistory.index + 1]) else { return }
        guard navigationContextHistory.goForward() else { return }
        let destination = navigationContexts[navigationContextHistory.index]
        if destination.identity != current.identity {
            state.navigation.goForward()
        }
        cancelHover()
        restoreNavigationContext(destination)
    }

    private func updateDetail() {
        guard let identity = state.detailIdentity ?? state.navigation.selectedIdentity,
              let graph = state.graph,
              let record = graph.record(for: identity),
              !ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(record) else {
            pendingInitialDetailScrollIdentity = nil
            presentedDetailIdentity = nil
            detailToggle.isEnabled = false
            detailTitleLabel.stringValue = "プロセスを選択してください"
            detailMetaLabel.stringValue = ""
            ancestorTextView.string = ""
            commandTextView.string = ""
            updateDetailVisibility()
            return
        }
        detailToggle.isEnabled = true
        detailToggle.title = detailExpanded ? "詳細を隠す" : "詳細を表示"
        guard detailExpanded else {
            updateDetailVisibility()
            return
        }
        let shouldRevealBeginning = detailStack.isHidden || presentedDetailIdentity != identity
        detailTitleLabel.stringValue = "\(record.name) (PID \(UIFormat.pid(record.pid)))"
        let aggregate = state.aggregate(for: identity)
        let uptime = UIFormat.duration(max(0, (latestSnapshot?.timestamp ?? Date()).timeIntervalSince(record.startDate)))
        let meta = "ユーザー \(record.user) · 状態 \(record.status) · 稼働 \(uptime)  ｜  自身 CPU \(UIFormat.cpu(record.cpuPercent)) · GPU \(UIFormat.gpu(record.gpuPercent)) / \(UIFormat.gpuTime(record.gpuTimeNanoseconds)) · Footprint \(UIFormat.memory(record.footprintBytes)) · RSS \(UIFormat.memory(record.residentBytes))  ｜  小計 CPU（参考・行/子行と加算不可） \(UIFormat.aggregateCPU(aggregate.cpuPercent, known: aggregate.cpuKnownCount, total: aggregate.processCount)) · GPU \(UIFormat.aggregateGPU(aggregate.gpuPercent, known: aggregate.gpuKnownCount, total: aggregate.processCount)) · Footprint \(UIFormat.aggregateMemory(aggregate.footprintBytes, known: aggregate.footprintKnownCount, total: aggregate.processCount)) · RSS \(UIFormat.aggregateMemory(aggregate.residentBytes, known: aggregate.residentKnownCount, total: aggregate.processCount))  ｜  名前横の[計]はGPU/メモリ小計の目印"
        if detailMetaLabel.stringValue != meta { detailMetaLabel.stringValue = meta }
        let ancestorDisplay = ProcessScopeDisplayPolicy.ancestorDisplay(of: identity, in: graph)
        var ancestors: [String] = []
        if ancestorDisplay.crossedSystemBoundary { ancestors.append("システム直下") }
        ancestors.append(contentsOf: ancestorDisplay.records.map { "\($0.name) (PID \(UIFormat.pid($0.pid)))" })
        ancestors.append("\(record.name) (PID \(UIFormat.pid(record.pid)))")
        let parentDisplay = ProcessScopeDisplayPolicy.parentDisplay(of: record, in: graph)
        ancestorTextView.string = ancestors.joined(separator: "  ›  ")
        switch parentDisplay.kind {
        case .process, .systemBoundary:
            commandTextView.string = "親: \(parentDisplay.text)\n実行ファイル: \(record.executablePath ?? UIFormat.missing)\nコマンド: \(record.commandLine ?? UIFormat.missing)"
        case .unavailable:
            ancestorTextView.string += "  ›  親PID \(record.parentPID)（今回未取得）"
            commandTextView.string = "親: \(parentDisplay.text)\n実行ファイル: \(record.executablePath ?? UIFormat.missing)\nコマンド: \(record.commandLine ?? UIFormat.missing)"
        }
        updateDetailVisibility()
        presentedDetailIdentity = identity
        if shouldRevealBeginning {
            pendingInitialDetailScrollIdentity = identity
            view.needsLayout = true
        }
    }

    private func setDetailTogglePresentation() {
        let symbol = detailExpanded ? "chevron.down" : "chevron.right"
        detailToggle.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        detailToggle.image?.isTemplate = true
        detailToggle.image = detailToggle.image?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        detailToggle.title = "詳細"
        detailToggle.setAccessibilityLabel(detailExpanded ? "詳細を隠す" : "詳細を表示")
        detailToggle.setAccessibilityValue(detailExpanded ? "展開中" : "折りたたみ")
    }

    private func updateDetailVisibility() {
        let visible = detailExpanded && (state.detailIdentity ?? state.navigation.selectedIdentity) != nil
        if detailStack.isHidden == visible { detailStack.isHidden = !visible }
        let height: CGFloat = visible ? 120 : 0
        if detailHeightConstraint?.constant != height { detailHeightConstraint?.constant = height }
        if !visible { pendingInitialDetailScrollIdentity = nil }
        setDetailTogglePresentation()
    }

    /// Reveal the beginning once after opening or changing targets. Ordinary
    /// same-target refreshes and appearance changes keep the user's native
    /// clip-view position intact.
    private func applyPendingInitialDetailScrollIfNeeded() {
        guard let identity = pendingInitialDetailScrollIdentity else { return }
        guard detailExpanded,
              !detailStack.isHidden,
              (state.detailIdentity ?? state.navigation.selectedIdentity) == identity else {
            pendingInitialDetailScrollIdentity = nil
            return
        }
        pendingInitialDetailScrollIdentity = nil
        detailScrollView.layoutSubtreeIfNeeded()
        detailContentView.layoutSubtreeIfNeeded()
        detailTitleLabel.scrollToVisible(detailTitleLabel.bounds)
        detailScrollView.reflectScrolledClipView(detailScrollView.contentView)
    }

    // MARK: Actions

    @objc private func searchChanged(_ sender: NSSearchField) {
        state.query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if state.navigation.selectedTab == .list {
            listViewController.update(snapshot: latestSnapshot, graph: state.graph, state: state)
        }
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    @objc private func filterChanged(_ sender: NSPopUpButton) {
        let index = min(max(sender.indexOfSelectedItem, 0), ProcessScopeFilter.allCases.count - 1)
        state.showList(for: ProcessScopeFilter.allCases[index])
        updateSidebarFilterButtons()
        cancelHover()
        updateVisibleTab()
        updateFooterFromLatestSnapshot()
        replaceCurrentNavigationContext()
    }

    @objc private func togglePause(_ sender: NSButton) {
        pausedByUser.toggle()
        updatePauseButtonPresentation()
        if pausedByUser {
            state.history.markGap(at: Date())
            awaitingVisibleSample = false
        } else {
            awaitingVisibleSample = true
        }
        sampler.setPaused(pausedByUser)
        if let latestSnapshot { updateFooter(latestSnapshot) }
    }

    @objc private func refresh(_ sender: NSButton) {
        sampler.refreshNow()
    }

    @objc private func toggleDetails(_ sender: NSButton) {
        detailExpanded.toggle()
        updateDetail()
        view.window?.makeFirstResponder(detailToggle)
        replaceCurrentNavigationContext()
    }

    private func copyToPasteboard(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Hover

    private func invalidateHoverAfterSnapshot() {
        let identities = [scheduledHoverIdentity, preview.presentedIdentity].compactMap { $0 }
        guard !identities.isEmpty else { return }
        guard let graph = state.graph else {
            cancelHover()
            return
        }
        let invalid = identities.contains { identity in
            guard let record = graph.record(for: identity) else { return true }
            return ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(record)
        }
        if invalid { cancelHover() }
    }

    private func scheduleHover(id: ProcessIdentity, rect: NSRect, view: NSView) {
        cancelHover(closePopover: false)
        guard state.navigation.selectedTab != .history else { return }
        scheduledHoverIdentity = id
        hoverGeneration += 1
        let generation = hoverGeneration
        let work = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, self.hoverGeneration == generation else { return }
            guard let graph = self.state.graph,
                  let record = graph.record(for: id),
                  !ProcessScopeDisplayPolicy.isGenuineSystemLaunchd(record) else {
                if self.scheduledHoverIdentity == id {
                    self.cancelHover()
                }
                return
            }
            guard self.scheduledHoverIdentity == id else { return }
            self.scheduledHoverIdentity = nil
            self.preview.show(
                record: record,
                aggregate: self.state.aggregate(for: id),
                parentDisplay: ProcessScopeDisplayPolicy.parentDisplay(of: record, in: graph),
                childCount: ProcessScopeDisplayPolicy.visibleChildren(of: record.identity, in: graph).count,
                snapshotDate: self.state.snapshot?.timestamp ?? Date(),
                relativeTo: rect,
                of: view
            )
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: work)
    }

    private func cancelHover(closePopover: Bool = true) {
        hoverGeneration += 1
        hoverWork?.cancel()
        hoverWork = nil
        scheduledHoverIdentity = nil
        if closePopover { preview.close() }
    }

    // MARK: Visibility

    func windowDidMiniaturize(_ notification: Notification) {
        setSamplingVisibility(false)
        cancelHover()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        setSamplingVisibility(true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = view.window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        setSamplingVisibility(visible)
        if !visible { cancelHover() }
    }

    func setSamplingVisibility(_ visible: Bool) {
        guard hasAppeared else { return }
        guard samplingVisible != visible else {
            sampler.setVisible(visible)
            return
        }
        if !visible {
            state.history.markGap(at: Date())
        }
        samplingVisible = visible
        awaitingVisibleSample = visible
        sampler.setVisible(visible)
        if !visible { cancelHover() }
        updateFooterFromLatestSnapshot()
    }

    func windowWillClose(_ notification: Notification) {
        sampler.stop()
        cancelHover()
    }
}
