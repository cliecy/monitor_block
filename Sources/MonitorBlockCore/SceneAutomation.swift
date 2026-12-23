import Foundation

/// 记录当前接着哪一组显示器，只在「这组屏幕本身」变化时报告，本工具开关屏幕不算变化。
struct ConnectedDisplayTracker {
    enum Presence: Equatable {
        case live
        /// 被本工具停用，系统已不再列出
        case switchedOff
        /// 本工具刚重新开启、尚未上线
        case comingBack(since: Date)
    }

    static let comingBackLimit: TimeInterval = 20

    private(set) var known: [String: Presence] = [:]

    var connected: Set<String> { Set(known.keys) }

    /// 以当前状态为准，之前的变化一笔勾销。
    mutating func reset(to displays: [DisplayInfo], now: Date) {
        _ = update(with: displays, now: now)
    }

    /// 返回这组屏幕是否变化。
    /// - Parameter ignoringReconnects: 唤醒后系统可能自行点亮被停用的屏幕，那不是重新接线。
    mutating func update(with displays: [DisplayInfo], now: Date, ignoringReconnects: Bool = false) -> Bool {
        let previous = known
        var next = Self.presences(of: displays)
        var changed = false

        for (uuid, old) in previous where next[uuid] == nil {
            switch old {
            case .live:
                changed = true
            case .switchedOff:
                // 只有本工具会清除停用标记：它正在被重新开启
                next[uuid] = .comingBack(since: now)
            case .comingBack(let since):
                // 一直没上线，说明早已拔掉；这不是刚发生的变化
                if now.timeIntervalSince(since) < Self.comingBackLimit { next[uuid] = old }
            }
        }
        for (uuid, new) in next where new == .live {
            if previous[uuid] == nil {
                changed = true
            } else if previous[uuid] == .switchedOff, !ignoringReconnects {
                // 停用中的屏幕自己回来了：重新插过线
                changed = true
            }
        }
        known = next
        return changed
    }

    /// 场景自己造成的开关不算变化，但应用期间真实发生的插拔要留给下一次 `update`。
    mutating func absorbPowerChanges(from displays: [DisplayInfo], now: Date) {
        let current = Self.presences(of: displays)
        for (uuid, old) in known {
            if let new = current[uuid] {
                known[uuid] = new
            } else if old == .switchedOff {
                known[uuid] = .comingBack(since: now)
            }
        }
    }

    private static func presences(of displays: [DisplayInfo]) -> [String: Presence] {
        Dictionary(
            displays.filter(\.isConnected).map { ($0.uuid, $0.isEnabledForDisplay ? .live : .switchedOff) },
            uniquingKeysWith: { first, second in first == .live ? first : second }
        )
    }
}

/// 决定何时自动应用场景。规则只有一条：接着的这组显示器变了，且恰好等于某个自动场景的那组，就应用一次。
///
/// 与其他规则的先后：
/// - 用户的手动操作最大。操作之后保持原样，直到这组显示器再次变化。
/// - 应用场景时「关闭后」布局规则不触发，排列以场景为准；手动关闭某块屏时规则照常生效，且不会引出场景。
/// - 黑屏兜底始终运行，不受场景影响。
@MainActor
public final class SceneAutomation {
    /// 扩展坞上的几块屏会陆续上线，等这组屏幕稳定后再判断。
    static let settleDelay = 2.0
    /// 唤醒后外接屏恢复较慢，给足时间再与睡眠前比较。
    static let wakeSettleDelay = 8.0

    private let manager: DisplayManager
    private let apply: @MainActor (LayoutPreset) -> Void
    private let now: () -> Date
    private let enqueue: (Double, DispatchWorkItem) -> Void
    private var tracker = ConnectedDisplayTracker()
    private var pending: DispatchWorkItem?
    private var isAsleep = false
    private var wakeSettlesAt: Date?
    private var isApplying = false

    public convenience init(manager: DisplayManager, apply: @escaping @MainActor (LayoutPreset) -> Void) {
        self.init(manager: manager, now: Date.init, enqueue: { delay, item in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }, apply: apply)
    }

    init(
        manager: DisplayManager,
        now: @escaping () -> Date,
        enqueue: @escaping (Double, DispatchWorkItem) -> Void,
        apply: @escaping @MainActor (LayoutPreset) -> Void
    ) {
        self.manager = manager
        self.now = now
        self.enqueue = enqueue
        self.apply = apply
        // 启动时只记住现状：重启本应用不会改动用户的屏幕
        tracker.reset(to: manager.listDisplays(includeBuiltin: true), now: now())
    }

    /// 系统报告显示器配置有变化（包括本应用造成的）。
    public func displaysDidChange() {
        guard !isAsleep, !isApplying else { return }
        var delay = Self.settleDelay
        if let wakeSettlesAt {
            delay = max(delay, wakeSettlesAt.timeIntervalSince(now()))
        }
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        pending = item
        enqueue(delay, item)
    }

    /// 用户手动改了显示器，或自己选了场景。
    public func userDidChangeDisplays() {
        pending?.cancel()
        pending = nil
        isApplying = false
        tracker.reset(to: manager.listDisplays(includeBuiltin: true), now: now())
    }

    public func sceneWillApply() {
        isApplying = true
        pending?.cancel()
        pending = nil
    }

    public func sceneDidApply() {
        isApplying = false
        tracker.absorbPowerChanges(from: manager.listDisplays(includeBuiltin: true), now: now())
        displaysDidChange()
    }

    public func screensDidSleep() {
        isAsleep = true
        pending?.cancel()
        pending = nil
    }

    public func screensDidWake() {
        isAsleep = false
        wakeSettlesAt = now().addingTimeInterval(Self.wakeSettleDelay)
        displaysDidChange()
    }

    private func evaluate() {
        pending = nil
        guard !isAsleep, !isApplying else { return }
        let displays = manager.listDisplays(includeBuiltin: true)
        let changed = tracker.update(with: displays, now: now(), ignoringReconnects: wakeSettlesAt != nil)
        wakeSettlesAt = nil
        guard changed else { return }

        // 停用后拔走的外接屏系统不会告知，仍算作接着；找不到对应场景时再按不含它们的那组找一次
        let withoutHiddenExternals = Set(displays.filter {
            $0.isConnected && ($0.isEnabledForDisplay || $0.isBuiltin)
        }.map(\.uuid))
        if let scene = manager.automaticScene(forDisplays: tracker.connected)
            ?? manager.automaticScene(forDisplays: withoutHiddenExternals) {
            apply(scene)
        }
    }
}
