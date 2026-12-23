import CoreGraphics
import Foundation

/// 应用场景后的真实结果，按最终读到的显示器状态得出，而不是按下发过的指令。
public struct SceneApplyReport: Equatable, Sendable {
    public var sceneName: String
    /// 场景需要、但当前没有连接的显示器
    public var missing: [String] = []
    /// 场景要求关闭、但为避免黑屏等原因仍然开着的显示器
    public var keptOn: [String] = []
    /// 已连接，但开启、镜像或排列没有成功的显示器
    public var failed: [String] = []
    /// 亮度或声音输出未能恢复的说明
    public var deviceIssues: [String] = []
    /// 等待显示器上线期间被用户操作或另一个场景取代，后续步骤没有执行
    public var wasSuperseded = false

    public init(sceneName: String) {
        self.sceneName = sceneName
    }

    public var isComplete: Bool {
        missing.isEmpty && keptOn.isEmpty && failed.isEmpty && deviceIssues.isEmpty
    }

    public var message: String {
        func quoted(_ names: [String]) -> String {
            names.map { "「\($0)」" }.joined()
        }
        var parts: [String] = []
        if !missing.isEmpty { parts.append("\(quoted(missing))未连接") }
        if !keptOn.isEmpty { parts.append("\(quoted(keptOn))保持开启") }
        if !failed.isEmpty { parts.append("\(quoted(failed))未能完全恢复") }
        parts += deviceIssues
        let title = "已切换到场景「\(sceneName)」"
        return parts.isEmpty ? title : "\(title)，但" + parts.joined(separator: "，")
    }
}

extension DisplayManager {
    // MARK: - 保存与管理

    public func listPresets() -> [LayoutPreset] {
        presets
    }

    /// 把当前每台显示器的开关、镜像、排列与主屏保存为场景；同名场景会被更新。
    /// - Parameter placements: 主窗口画布上编辑过的排列；nil 表示使用当前实际排列。
    @discardableResult
    public func savePreset(
        name: String,
        placements: [DisplayPlacement]? = nil,
        brightness: [String: Int] = [:],
        audioOutput: SceneAudioOutput? = nil
    ) -> LayoutPreset {
        let current = listDisplays(includeBuiltin: true).filter(\.isConnected)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = presets.firstIndex { $0.name == trimmed }
        var scene = existing.map { presets[$0] }
            ?? LayoutPreset(name: trimmed.isEmpty ? unusedSceneName() : trimmed, placements: [])

        scene.placements = placements ?? captureCurrentLayout(from: current)
        scene.displays = current.map { display in
            var mirrorOf: String?
            if let masterID = display.mirrorMasterID {
                mirrorOf = current.first { $0.id == masterID }?.uuid
            }
            return SceneDisplay(
                uuid: display.uuid,
                name: display.name,
                isOn: display.isEnabledForDisplay,
                mirrorOf: mirrorOf,
                brightness: display.isEnabledForDisplay ? brightness[display.uuid] : nil
            )
        }
        scene.audioOutput = audioOutput

        if let existing {
            presets[existing] = scene
        } else {
            presets.append(scene)
        }
        if scene.appliesAutomatically {
            keepOnlyAutomaticScene(scene)
        }
        persist()
        return scene
    }

    private func unusedSceneName() -> String {
        var number = presets.count + 1
        while presets.contains(where: { $0.name == "场景 \(number)" }) {
            number += 1
        }
        return "场景 \(number)"
    }

    public func deletePreset(id: UUID) {
        presets.removeAll { $0.id == id }
        persist()
    }

    // MARK: - 自动场景

    /// 同一组显示器只能有一个自动场景：开启一个会关闭另一个，不会出现两个场景互相覆盖。
    public func setPreset(id: UUID, appliesAutomatically: Bool) {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[index].appliesAutomatically = appliesAutomatically
        if appliesAutomatically {
            keepOnlyAutomaticScene(presets[index])
        }
        persist()
    }

    private func keepOnlyAutomaticScene(_ scene: LayoutPreset) {
        for index in presets.indices
        where presets[index].id != scene.id && presets[index].displayUUIDs == scene.displayUUIDs {
            presets[index].appliesAutomatically = false
        }
    }

    func automaticScene(forDisplays uuids: Set<String>) -> LayoutPreset? {
        presets.first { $0.appliesAutomatically && !uuids.isEmpty && $0.displayUUIDs == uuids }
    }

    // MARK: - 应用

    /// 只恢复排列与主屏，不改变开关与镜像。1.x 保存的预设一直这样应用。
    public func applyPreset(id: UUID) throws {
        guard let preset = presets.first(where: { $0.id == id }) else {
            throw MonitorBlockError.presetNotFound(id)
        }
        try applyLayout(preset.placements)
    }

    /// 让正在等待显示器上线的场景停下，用户的手动操作优先。
    public func cancelSceneInProgress() {
        sceneRun = UUID()
    }

    /// 应用场景。顺序固定为：先开启 → 等待上线 → 镜像 → 最后才关闭 → 排列 → 安全兜底。
    /// 每一步都重新读取显示器状态，中途拔线时只会少做，不会关掉最后一块可用屏幕。
    @MainActor
    public func applyScene(
        id: UUID,
        pause: @MainActor () async -> Void = { try? await Task.sleep(nanoseconds: 150_000_000) }
    ) async throws -> SceneApplyReport {
        guard let scene = presets.first(where: { $0.id == id }) else {
            throw MonitorBlockError.presetNotFound(id)
        }
        let run = UUID()
        sceneRun = run
        var report = SceneApplyReport(sceneName: scene.name)

        guard let wanted = scene.displays else {
            try applyPreset(id: id)
            let active = displaysByUUID().filter(\.value.isIndependentActive)
            report.missing = scene.placements.filter { active[$0.uuid] == nil }.map(\.name)
            return report
        }

        let on = wanted.filter(\.isOn)
        let before = displaysByUUID()
        guard on.contains(where: { before[$0.uuid] != nil }) else {
            throw MonitorBlockError.noMatchingActiveDisplaysForLayout
        }

        // 1. 先开启需要的屏幕，并等它们真正上线（最多约 3 秒）
        for state in on {
            if let display = before[state.uuid], !display.isEnabledForDisplay {
                _ = try? switchPower(id: display.id, enabled: true)
            }
        }
        let expected = on.map(\.uuid).filter { before[$0] != nil }
        for _ in 0..<20 {
            let now = displaysByUUID()
            if expected.allSatisfy({ now[$0]?.isEnabledForDisplay == true }) { break }
            await pause()
            guard sceneRun == run else {
                report.wasSuperseded = true
                return report
            }
        }

        // 2. 先解除多余的镜像，再建立场景中的镜像；镜像源不可用时保持原样
        for state in on where state.mirrorOf == nil {
            if let display = displaysByUUID()[state.uuid], display.usageMode.isMirrored {
                _ = try? setAsExtendedDisplay(id: display.id)
            }
        }
        for state in on {
            let now = displaysByUUID()
            guard let masterUUID = state.mirrorOf, let display = now[state.uuid],
                  let master = now[masterUUID], master.isIndependentActive,
                  display.isEnabledForDisplay, display.mirrorMasterID != master.id else { continue }
            _ = try? setMirrorDisplay(id: display.id, masterID: master.id)
        }

        // 3. 最后关闭。场景自己的屏幕至少要有一块正在独立显示，否则一块也不关
        for state in wanted where !state.isOn {
            let now = displaysByUUID()
            guard let display = now[state.uuid], display.isEnabledForDisplay,
                  on.contains(where: { now[$0.uuid]?.isIndependentActive == true }) else { continue }
            _ = try? switchPower(id: display.id, enabled: false)
        }

        // 场景已定义完整布局：旧的「关闭前布局」不能在之后手动开启某块屏时把它盖掉
        for state in wanted {
            preDisableSnapshots.removeValue(forKey: state.uuid)
        }
        persist()

        // 4. 排列与主屏；已经符合时不再下发，避免无谓的闪屏
        var layoutFailed = false
        if !Self.isArranged(displaysByUUID(), as: scene.placements) {
            do { try applyLayout(scene.placements) } catch { layoutFailed = true }
        }

        // 5. 应用期间可能刚好拔线
        ensureBuiltinActiveIfNoExternalActive()

        let after = displaysByUUID()
        for state in wanted {
            let display = after[state.uuid]
            if !state.isOn {
                if display?.isEnabledForDisplay == true { report.keptOn.append(state.name) }
                continue
            }
            guard let display else {
                report.missing.append(state.name)
                continue
            }
            let master = display.mirrorMasterID.flatMap { id in after.values.first { $0.id == id }?.uuid }
            if !display.isEnabledForDisplay || master != state.mirrorOf
                || (layoutFailed && display.isIndependentActive) {
                report.failed.append(state.name)
            }
        }
        return report
    }

    /// 屏幕的开关、镜像、排列与主屏是否都和场景一致（不比较亮度与声音）。
    public static func isCurrent(_ scene: LayoutPreset, on displays: [DisplayInfo]) -> Bool {
        let now = byUUID(displays)
        let states = scene.displays ?? scene.placements.map { SceneDisplay(uuid: $0.uuid, name: $0.name, isOn: true) }
        return states.allSatisfy { state in
            guard let display = now[state.uuid], display.isEnabledForDisplay else { return !state.isOn }
            return state.isOn && display.mirrorMasterID == state.mirrorOf.flatMap { now[$0]?.id }
        } && isArranged(now, as: scene.placements)
    }

    private func displaysByUUID() -> [String: DisplayInfo] {
        Self.byUUID(listDisplays(includeBuiltin: true))
    }

    private static func byUUID(_ displays: [DisplayInfo]) -> [String: DisplayInfo] {
        Dictionary(
            displays.filter(\.isConnected).map { ($0.uuid, $0) },
            uniquingKeysWith: { first, second in first.isEnabledForDisplay ? first : second }
        )
    }

    private static func isArranged(_ now: [String: DisplayInfo], as placements: [DisplayPlacement]) -> Bool {
        let matched = placements.compactMap { placement in
            now[placement.uuid].flatMap { $0.isIndependentActive ? (placement, $0) : nil }
        }
        guard let main = matched.first(where: { $0.0.isMain }) ?? matched.first else { return false }
        return main.1.isMain && matched.allSatisfy { placement, display in
            display.originX - main.1.originX == placement.x - main.0.x
                && display.originY - main.1.originY == placement.y - main.0.y
        }
    }
}
