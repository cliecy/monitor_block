import AppKit
import MonitorBlockCore

/// 可成为 key window 的无边框面板：接收键盘输入，Esc 关闭。
private final class MenuBarPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// 代替 NSPopover 的菜单栏弹出面板。
///
/// NSPopover 只保证不越出所有屏幕的并集，状态项靠近主屏右端时面板会跨到相邻显示器上；
/// 它也不允许在保留箭头的同时平移面板本体。因此改用自己定位的面板：位置由
/// `MenuBarPanelPlacement` 计算并夹在状态项所在屏幕的 visibleFrame 内。
/// 保留原 popover 的行为：点击面板外任意位置（含其他 App）或按 Esc 关闭、弹出即获得键盘焦点、
/// 使用 popover 材质背景并跟随系统深色/浅色外观。
@MainActor
final class MenuBarPanelController: NSObject {
    private let panel: MenuBarPanel
    private let hostingController: NSViewController
    private var anchorProvider: (() -> (rect: CGRect, screen: NSScreen?)?)?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var sizeObservation: NSKeyValueObservation?
    private var notificationObservers: [NSObjectProtocol] = []
    /// 状态项按钮所在窗口：点它由按钮自己的 action 负责开关，不能被「点外部关闭」抢先关掉。
    weak var statusButtonWindow: NSWindow?

    private static let cornerRadius: CGFloat = 10

    init(contentViewController: NSViewController) {
        hostingController = contentViewController
        panel = MenuBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 404, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.onCancel = { [weak self] in self?.close() }

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.cornerRadius
        background.layer?.masksToBounds = true
        panel.contentView = background

        let contentView = contentViewController.view
        contentView.translatesAutoresizingMaskIntoConstraints = true
        contentView.autoresizingMask = [.width, .height]
        contentView.frame = background.bounds
        background.addSubview(contentView)

        // 内容高度随页签切换变化：重新计算位置并保持顶部贴在状态项下方
        sizeObservation = contentViewController.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.isShown else { return }
                self.reposition()
            }
        }
    }

    /// 逻辑上的打开状态（淡出动画期间已为 false，可立即再次打开）。
    private(set) var isShown = false
    private var generation = 0

    /// - Parameter anchor: 每次定位时调用，返回状态项按钮的屏幕坐标与所在屏幕。
    func show(anchor: @escaping () -> (rect: CGRect, screen: NSScreen?)?) {
        anchorProvider = anchor
        guard reposition() else { return }

        isShown = true
        generation += 1
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        installDismissMonitors()
    }

    func close() {
        guard isShown else { return }
        isShown = false
        removeDismissMonitors()
        let panel = self.panel
        let closingGeneration = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                // 淡出期间可能又被重新打开，此时不要把它收起
                guard let self, self.generation == closingGeneration, !self.isShown else { return }
                panel.orderOut(nil)
            }
        })
    }

    // MARK: - Layout

    private func contentSize() -> CGSize {
        hostingController.view.layoutSubtreeIfNeeded()
        let preferred = hostingController.preferredContentSize
        if preferred.width > 0, preferred.height > 0 { return preferred }
        let fitting = hostingController.view.fittingSize
        return CGSize(width: max(fitting.width, 1), height: max(fitting.height, 1))
    }

    @discardableResult
    private func reposition() -> Bool {
        guard let anchor = anchorProvider?() else { return false }
        let screens = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        guard let visible = anchor.screen?.visibleFrame
            ?? MenuBarPanelPlacement.visibleFrame(containing: anchor.rect, screens: screens)
            ?? NSScreen.main?.visibleFrame
        else { return false }

        let frame = MenuBarPanelPlacement.frame(
            panelSize: contentSize(),
            anchorRect: anchor.rect,
            visibleFrame: visible
        )
        panel.setFrame(frame, display: true)
        return true
    }

    // MARK: - Dismissal

    private func installDismissMonitors() {
        removeDismissMonitors()
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        // 点击其他 App（含桌面、其他菜单栏项）
        // 较新的 macOS 上状态项按钮由系统进程托管，点它也会先到全局监听：此时交给按钮自己的 action 去开关，
        // 否则这里先关、按钮 mouseUp 再开，图标就无法用来收起面板。
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDown) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isMouseOnStatusItem() else { return }
                self.close()
            }
        }
        // 点击本 App 的其他窗口（主窗口等）；菜单弹出层与状态项按钮除外
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDown) { [weak self] event in
            guard let self else { return event }
            if let window = event.window,
               window !== self.panel,
               window !== self.statusButtonWindow,
               window.level < .popUpMenu,
               !self.isMouseOnStatusItem() {
                self.close()
            }
            return event
        }

        let center = NotificationCenter.default
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        notificationObservers = [
            workspaceCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.close() }
            },
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.close() }
            },
        ]
    }

    private func isMouseOnStatusItem() -> Bool {
        guard let rect = anchorProvider?()?.rect else { return false }
        return rect.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        notificationObservers = []
    }
}
