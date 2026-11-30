import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var window: NSWindow?
    private weak var viewController: ProcessScopeViewController?
    private weak var excludeOwnProcessItem: NSMenuItem?
    private weak var backNavigationItem: NSMenuItem?
    private weak var forwardNavigationItem: NSMenuItem?
    private var intervalItems: [NSMenuItem] = []
    private weak var validationMenu: NSMenu?
    private var validationAppearanceItems: [String: NSMenuItem] = [:]
    private var validationWindowItems: [String: NSMenuItem] = [:]

    private var uiValidationEnabled: Bool {
        CommandLine.arguments.contains("--ui-validation")
            || (Bundle.main.object(forInfoDictionaryKey: "ProcessScopeUIValidation") as? Bool) == true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installApplicationIcon()
        installMainMenu()

        let viewController = ProcessScopeViewController()
        self.viewController = viewController
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_380, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = uiValidationEnabled ? "ProcessScope（検証）" : "ProcessScope"
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 1_020, height: 560)
        window.contentViewController = viewController
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func installApplicationIcon() {
        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: iconURL) else {
            return
        }
        icon.isTemplate = false
        NSApplication.shared.applicationIconImage = icon
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "ProcessScope")
        let quitItem = NSMenuItem(
            title: "ProcessScopeを終了",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApp
        applicationMenu.addItem(quitItem)
        applicationItem.submenu = applicationMenu
        mainMenu.addItem(applicationItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(NSMenuItem(title: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "全てを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenu.addItem(NSMenuItem.separator())
        let findItem = NSMenuItem(title: "検索", action: #selector(focusSearch(_:)), keyEquivalent: "f")
        findItem.target = self
        editMenu.addItem(findItem)
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "表示")
        viewMenu.delegate = self
        let excludeItem = NSMenuItem(title: "ProcessScopeを除外", action: #selector(toggleOwnProcessExclusion(_:)), keyEquivalent: "")
        excludeItem.target = self
        viewMenu.addItem(excludeItem)
        excludeOwnProcessItem = excludeItem
        let intervalItem = NSMenuItem(title: "更新間隔", action: nil, keyEquivalent: "")
        let intervalMenu = NSMenu(title: "更新間隔")
        intervalItems = [1.0, 2.0, 5.0].map { seconds in
            let item = NSMenuItem(title: "\(Int(seconds))秒", action: #selector(changeUpdateInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = seconds
            intervalMenu.addItem(item)
            return item
        }
        intervalItem.submenu = intervalMenu
        viewMenu.addItem(intervalItem)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        if uiValidationEnabled {
            let validationItem = NSMenuItem()
            let menu = NSMenu(title: "検証")
            menu.delegate = self
            for (key, title) in [("light", "Light"), ("dark", "Dark"), ("system", "System")] {
                let item = NSMenuItem(title: title, action: #selector(setValidationAppearance(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = key
                menu.addItem(item)
                validationAppearanceItems[key] = item
            }
            menu.addItem(NSMenuItem.separator())
            for (key, title, size) in [
                ("minimum", "最小ウィンドウ (1020×560)", NSSize(width: 1_020, height: 560)),
                ("normal", "通常ウィンドウ (1380×780)", NSSize(width: 1_380, height: 780))
            ] {
                let item = NSMenuItem(title: title, action: #selector(setValidationWindowSize(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [key, size.width, size.height] as [Any]
                menu.addItem(item)
                validationWindowItems[key] = item
            }
            validationItem.submenu = menu
            mainMenu.addItem(validationItem)
            validationMenu = menu
        }

        let navigationItem = NSMenuItem()
        let navigationMenu = NSMenu(title: "移動")
        navigationMenu.delegate = self
        let backItem = NSMenuItem(title: "戻る", action: #selector(navigateBack(_:)), keyEquivalent: "[")
        backItem.target = self
        navigationMenu.addItem(backItem)
        backNavigationItem = backItem
        let forwardItem = NSMenuItem(title: "進む", action: #selector(navigateForward(_:)), keyEquivalent: "]")
        forwardItem.target = self
        navigationMenu.addItem(forwardItem)
        forwardNavigationItem = forwardItem
        navigationItem.submenu = navigationMenu
        mainMenu.addItem(navigationItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "ウィンドウ")
        windowMenu.addItem(NSMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        excludeOwnProcessItem?.state = viewController?.excludesOwnProcess == false ? .off : .on
        let selectedInterval = viewController?.updateInterval ?? 2
        for item in intervalItems {
            item.state = (item.representedObject as? Double) == selectedInterval ? .on : .off
        }
        backNavigationItem?.isEnabled = viewController?.canNavigateBack ?? false
        forwardNavigationItem?.isEnabled = viewController?.canNavigateForward ?? false

        if menu === validationMenu {
            let explicitAppearance = window?.appearance
            validationAppearanceItems["system"]?.state = explicitAppearance == nil ? .on : .off
            if let explicitAppearance {
                switch ProcessScopeAppearance.theme(for: explicitAppearance) {
                case .light: validationAppearanceItems["light"]?.state = .on
                case .dark: validationAppearanceItems["dark"]?.state = .on
                case .system: break
                }
            } else {
                validationAppearanceItems["light"]?.state = .off
                validationAppearanceItems["dark"]?.state = .off
            }
            let size = window?.frame.size ?? .zero
            validationWindowItems["minimum"]?.state = abs(size.width - 1_020) < 0.5 && abs(size.height - 560) < 0.5 ? .on : .off
            validationWindowItems["normal"]?.state = abs(size.width - 1_380) < 0.5 && abs(size.height - 780) < 0.5 ? .on : .off
        }
    }

    @objc private func toggleOwnProcessExclusion(_ sender: NSMenuItem) {
        viewController?.setExcludesOwnProcess(!(viewController?.excludesOwnProcess ?? true))
    }

    @objc private func changeUpdateInterval(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Double else { return }
        viewController?.setUpdateInterval(seconds)
    }

    @objc private func focusSearch(_ sender: Any?) {
        viewController?.focusSearch()
    }

    @objc private func navigateBack(_ sender: Any?) {
        viewController?.navigateBack()
    }

    @objc private func navigateForward(_ sender: Any?) {
        viewController?.navigateForward()
    }

    @objc private func setValidationAppearance(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        switch key {
        case "light": viewController?.setValidationAppearance(.aqua)
        case "dark": viewController?.setValidationAppearance(.darkAqua)
        case "system": viewController?.setValidationAppearance(nil)
        default: break
        }
    }

    @objc private func setValidationWindowSize(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [Any],
              values.count == 3,
              let width = values[1] as? CGFloat,
              let height = values[2] as? CGFloat else { return }
        viewController?.setValidationWindowSize(NSSize(width: width, height: height))
    }

    func applicationDidHide(_ notification: Notification) {
        viewController?.setSamplingVisibility(false)
    }

    func applicationDidUnhide(_ notification: Notification) {
        viewController?.setSamplingVisibility(true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
