import Foundation

/// 输入口异步回读任务回写 UI 前的有效性判定。
///
/// Apple Silicon 的 DDC 端点索引（dispextN）会在热插拔 / 重连 / 合盖后被复用：
/// 一个在途的探测任务可能拿着旧的「端点索引 ↔ 显示器」对应关系返回，
/// 把回读结果写到另一台屏上。因此每次回写前必须确认该端点此刻
/// 仍属于发起探测时的那台显示器 UUID；无法核对时一律不写。
public enum InputProbeWriteGuard {
    public static func canWrite(
        endpointIndex: Int,
        displayUUID: String?,
        currentMapping: [String: Int]
    ) -> Bool {
        guard let uuid = displayUUID, !uuid.isEmpty else { return false }
        return currentMapping[uuid] == endpointIndex
    }

    /// 同一显示器上只接受「最新发起」的异步操作结果；反序完成的旧请求一律丢弃。
    /// `current` 为 nil 表示该屏从未发起过操作，不应写入。
    public static func isLatest(captured: UInt64, current: UInt64?) -> Bool {
        captured == (current ?? 0)
    }

    /// 只接受比「上次成功记录」更新的成功操作，避免旧成功回调晚到并覆盖新记录
    /// （例如同屏先切 HDMI、再切 DP，HDMI 的回调最后返回）。
    /// 普通刷新不推进操作序号，因此成功操作仍可正常保存「上次记录」。
    public static func shouldRecord(captured: UInt64, lastRecorded: UInt64?) -> Bool {
        captured > (lastRecorded ?? 0)
    }

    /// 切换 / 校准 / 单屏重读回调的有效性判定。
    /// 刻意只依赖「拓扑版本 + 该屏请求序号 + UUID↔端点映射」，不依赖全局探测轮次：
    /// 另一台显示器发起切换只应推进自己的序号，不该让本屏的成功回调被作废而继续显示旧输入口。
    public static func canApplyInputOperation(
        capturedTopologyVersion: UInt64,
        currentTopologyVersion: UInt64,
        capturedSequence: UInt64,
        currentSequence: UInt64?,
        endpointIndex: Int,
        displayUUID: String?,
        currentMapping: [String: Int]
    ) -> Bool {
        capturedTopologyVersion == currentTopologyVersion
            && isLatest(captured: capturedSequence, current: currentSequence)
            && canWrite(endpointIndex: endpointIndex, displayUUID: displayUUID, currentMapping: currentMapping)
    }

    /// 下发 DDC 切换 / 校准命令前的准入判定。
    /// 必须在当前拓扑映射里找到该显示器 UUID 对应的端点，并确认端点未被另一台屏占用；
    /// 调用方携带的旧端点索引一律不作为兜底——重连后它可能已属于另一台屏，
    /// 命令一旦发出，回调里的校验再严也无法撤回。找不到目标就返回 nil，由调用方取消操作。
    public static func resolveCommandTarget(
        displayUUID: String?,
        currentMapping: [String: Int]
    ) -> Int? {
        guard let uuid = displayUUID, !uuid.isEmpty,
              let index = currentMapping[uuid] else { return nil }
        guard currentMapping.allSatisfy({ $0.key == uuid || $0.value != index }) else { return nil }
        return index
    }
}
