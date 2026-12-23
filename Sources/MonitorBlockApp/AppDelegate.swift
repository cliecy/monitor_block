import AppKit
import CoreGraphics
import Foundation
import MonitorBlockCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let autoRestoreKey = "MonitorBlock.autoRestoreOnQuit"
    /// 固定的状态项 autosaveName，菜单栏位置记在 "NSStatusItem Preferred Position MonitorBlockStatusItem"。
    static let statusItemAutosaveName = "MonitorBlockStatusItem"

    private let displayManager = DisplayManager()
    private let audioManager = AudioManager()
    private let launchAtLogin = LaunchAtLoginManager()

    private var statusItem: NSStatusItem!
    private var popover: MenuBarPanelController!
    private var appViewModel: AppViewModel!
    private var mainWindowController: MainAppWindowController?
    private var workspaceObservers: [NSObjectProtocol] = []
    private let refreshScheduler = DeviceRefreshScheduler()
    private var lastStatusPresentation: StatusBarPresentation?

    private var autoRestoreOnQuit: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.autoRestoreKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.autoRestoreKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.autoRestoreKey)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // 旧版本未设 autosaveName，位置记在 Item-0；先迁移到新键再创建状态项，图标留在用户拖好的位置
        StatusItemPositionMigration.migrate(defaults: .standard, to: Self.statusItemAutosaveName)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = Self.statusItemAutosaveName
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        appViewModel = AppViewModel(
            displayManager: displayManager,
            audioManager: audioManager,
            launchAtLogin: launchAtLogin,
            autoRestoreOnQuit: autoRestoreOnQuit,
            onOpenMainWindow: { [weak self] section in
                self?.popover.close()
                self?.openMainWindow(section: section)
            },
            onPromptSavePreset: { [weak self] in
                self?.popover.close()
                self?.promptSaveCurrentPreset()
            },
            onToggleAutoRestore: { [weak self] in
                guard let self else { return }
                self.autoRestoreOnQuit.toggle()
                self.appViewModel.refresh(readHardwareDDC: false, autoRestoreValue: self.autoRestoreOnQuit)
            },
            onQuit: {
                NSApp.terminate(nil)
            },
            onStatusChanged: { [weak self] in
                self?.updateStatusIcon()
            },
            isInterfaceVisible: { [weak self] in
                guard let self else { return false }
                return self.popover?.isShown == true || self.mainWindowController?.window?.isVisible == true
            }
        )

        let hostingController = NSHostingController(rootView: MenuBarPopoverView(viewModel: appViewModel))
        hostingController.sizingOptions = [.preferredContentSize]
        popover = MenuBarPanelController(contentViewController: hostingController)
        popover.statusButtonWindow = statusItem.button?.window

        updateStatusIcon()

        // 启动后后台静默探测一次外接屏硬件能力与输入源，无需等首次点开菜单栏才识别
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.appViewModel.probeDDCStateAsync()
        }

        displayManager.startObservingReconfiguration { [weak self] in
            Task { @MainActor in
                self?.scheduleRefresh(.displayChange)
                self?.appViewModel.sceneAutomation.displaysDidChange()
            }
        }

        audioManager.startObservingChanges { [weak self] in
            Task { @MainActor in
                self?.scheduleRefresh(.audioChange)
            }
        }

        observeWorkspace(NSWorkspace.screensDidSleepNotification) { delegate in
            delegate.displayManager.areScreensAsleep = true
            delegate.appViewModel.sceneAutomation.screensDidSleep()
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observeWorkspace(name) { delegate in
                delegate.displayManager.areScreensAsleep = false
                delegate.scheduleRefresh(.wake)
                delegate.appViewModel.sceneAutomation.screensDidWake()
            }
        }
    }

    private func observeWorkspace(_ name: Notification.Name, _ handler: @escaping @MainActor (AppDelegate) -> Void) {
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                handler(self)
            }
        })
    }

    /// 当应用已在菜单栏常驻时，用户再次从 Finder / Spotlight 打开 MonitorBlock.app 直接唤出独立桌面主窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow(section: nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        displayManager.stopObservingReconfiguration()
        audioManager.stopObservingChanges()
        audioManager.stopSoftwareVolume()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        if autoRestoreOnQuit {
            _ = try? displayManager.enableAllDisplays()
        }
    }

    // MARK: - Popover Toggle

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard statusItem.button != nil else { return }
        if popover.isShown {
            popover.close()
        } else {
            appViewModel.refresh(readHardwareDDC: true, autoRestoreValue: autoRestoreOnQuit)
            updateStatusIcon()
            popover.statusButtonWindow = statusItem.button?.window
            popover.show { [weak self] in
                guard let button = self?.statusItem.button, let window = button.window else { return nil }
                let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
                return (rect: rect, screen: window.screen)
            }
        }
    }

    // MARK: - Refresh

    private func scheduleRefresh(_ event: DeviceRefreshScheduler.Event) {
        refreshScheduler.schedule(event, displayManager: displayManager) { [weak self] event in
            guard let self else { return }
            let reprobeDDC = event != .audioChange
            let latestDisplays = self.displayManager.listDisplays(includeBuiltin: true)
            self.audioManager.updateKnownDisplays(latestDisplays)
            self.updateStatusIcon()

            let isMainWindowVisible = self.mainWindowController?.window?.isVisible ?? false
            if self.popover.isShown || isMainWindowVisible || reprobeDDC {
                self.appViewModel.refresh(readHardwareDDC: reprobeDDC, autoRestoreValue: self.autoRestoreOnQuit)
            } else {
                // 即使面板未打开，系统默认输出设备切换时也需立刻释放不再适用的软件音量代理
                _ = self.audioManager.currentVolumeSnapshot(readHardwareDDC: false, activateSoftwareVolumeIfNeeded: false)
            }
        }
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let presentation = StatusBarPresentation(displays: displayManager.listDisplays(includeBuiltin: true))
        // 只在内容变化时写回：重复赋值 toolTip/image 会重建 tooltip 跟踪区并触发状态项重新布局，
        // 若发生在系统 tooltip 显示期间会让 tooltip 窗口失去关闭时机而残留在屏幕上。
        guard presentation != lastStatusPresentation else { return }
        lastStatusPresentation = presentation

        let image = NSImage(systemSymbolName: presentation.symbolName, accessibilityDescription: "MonitorBlock")
        image?.isTemplate = true
        button.image = image
        button.toolTip = presentation.tooltip
    }

    // MARK: - Main Desktop Window & Prompts

    private func openMainWindow(section: AppViewModel.MainWindowSection?) {
        if mainWindowController == nil {
            mainWindowController = MainAppWindowController(viewModel: appViewModel)
        }
        mainWindowController?.showAndActivate(section: section)
    }

    private func promptSaveCurrentPreset() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "把当前设置保存为场景"
        alert.informativeText = "包括屏幕开关、主屏、排列、镜像、亮度与声音输出。同名场景会被更新。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        input.placeholderString = "例如：办公桌 / 演示"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        if alert.runModal() == .alertFirstButtonReturn {
            appViewModel.saveScene(name: input.stringValue)
        }
    }
}
