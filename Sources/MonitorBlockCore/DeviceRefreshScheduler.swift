import Dispatch

/// 同类通知合并处理。拔屏也会触发音频切换，不能让它取消显示器安全检查。
@MainActor
public final class DeviceRefreshScheduler {
    public enum Event {
        case displayChange, wake, audioChange
    }

    private var pendingDisplay: DispatchWorkItem?
    private var pendingAudio: DispatchWorkItem?
    private let enqueue: (Double, DispatchWorkItem) -> Void

    public init() {
        enqueue = { delay, item in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    init(enqueue: @escaping (Double, DispatchWorkItem) -> Void) {
        self.enqueue = enqueue
    }

    public func schedule(_ event: Event, displayManager: DisplayManager, refresh: @escaping @MainActor (Event) -> Void) {
        let item = DispatchWorkItem {
            if event != .audioChange {
                displayManager.ensureBuiltinActiveIfNoExternalActive()
            }
            refresh(event)
        }
        switch event {
        case .displayChange, .wake:
            pendingDisplay?.cancel()
            pendingDisplay = item
            // 等 HDMI / HDCP / 转接头握手完成后再探测 DDC。
            enqueue(event == .wake ? 1.3 : 1.1, item)
        case .audioChange:
            pendingAudio?.cancel()
            pendingAudio = item
            enqueue(0.15, item)
        }
    }
}
