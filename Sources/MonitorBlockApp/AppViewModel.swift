import AppKit
import CoreGraphics
import Foundation
import MonitorBlockCore

@MainActor
final class AppViewModel: ObservableObject {
    enum PopoverTab: String, CaseIterable, Identifiable {
        case displays = "显示器"
        case audio = "声音"
        case layout = "布局"
        var id: String { rawValue }
    }

    enum MainWindowSection: String, CaseIterable, Identifiable {
        case displays = "显示器管理"
        case arrangement = "排列与场景"
        case disableRules = "关闭后规则"
        case audio = "声音与外接音量"
        case settings = "通用设置"

        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .displays: return "display.2"
            case .arrangement: return "rectangle.3.group"
            case .disableRules: return "wand.and.stars"
            case .audio: return "speaker.wave.2.fill"
            case .settings: return "gearshape"
            }
        }
    }

    enum RelativeSide {
        case left, right, top, bottom
    }

    // Navigation
    @Published var popoverTab: PopoverTab = .displays
    @Published var mainSection: MainWindowSection = .displays

    // Display & Layout State
    @Published var displays: [DisplayInfo] = []
    @Published var presets: [LayoutPreset] = []
    /// 屏幕现状符合的场景，在菜单栏面板中高亮
    @Published var currentSceneID: UUID?
    private var lastSceneID: UUID?
    private var sceneDeviceTask: Task<Void, Never>?
    private(set) var sceneAutomation: SceneAutomation!
    @Published var livePlacements: [DisplayPlacement] = []
    @Published var selectedLiveUUID: String?
    @Published var newPresetName: String = ""
    @Published var renameDrafts: [String: String] = [:] // display.uuid -> draft text

    // Disable Rule Editor State
    @Published var selectedRuleTargetUUID: String?
    @Published var rulePlacements: [DisplayPlacement] = []
    @Published var selectedRuleItemUUID: String?
    @Published var restorePreviousOnEnable: Bool = true
    @Published var savedRuleUUIDs: Set<String> = []

    // DDC & Input Source State
    @Published var ddcEndpoints: [DDCDisplayEndpoint] = []
    @Published var displayToDDCIndex: [String: Int] = [:]
    @Published var ddcCapabilities: [Int: DDCCapabilities] = [:]
    @Published var ddcBrightness: [Int: Double] = [:]
    @Published var inputStatuses: [Int: DisplayInputStatus] = [:]
    @Published var switchingInputs: [Int: DisplayInputSource] = [:]
    /// 每个端点上「当前有效切换操作」的独立 token。
    /// 连续两次切到同一个输入口时，仅靠 source 无法区分新旧操作；
    /// 回调只在 token 匹配时清理进行中状态，避免旧回调把新操作的按钮一直禁用/提前解禁。
    private var activeInputSwitchTokens: [Int: UUID] = [:]
    /// 每台显示器（按 UUID）最近一次由用户明确切换或校准的端口。
    /// 仅内存保存：回读失败、刷新或重连时用它重建「上次记录」；重启后无记录则隐藏标注，
    /// 避免把早已过期的硬件回读值冒充为当前输入口。
    private var lastSelectedInputs: [String: DisplayInputSource] = [:]
    /// 异步输入口回读任务的轮次：新一轮探测或显示器拓扑变化时递增，使在途旧任务结果失效
    /// 全局探测轮次：仅在发起新一轮 probe 时递增，只用于旧全局探测互斥
    private var inputProbeGeneration: UInt64 = 0
    /// 拓扑版本：仅在显示器拓扑 / 端点映射确实变化时递增，按屏操作共用
    private var inputTopologyVersion: UInt64 = 0
    private var lastInputProbeTopologyKey: String = ""
    /// 所有会改端口状态的异步操作的全局单调序号（按显示器 UUID 判断新旧）
    private var inputOperationSequence: UInt64 = 0
    private var latestInputOperationSequence: [String: UInt64] = [:]
    private var lastRecordedSwitchSequence: [String: UInt64] = [:]
    @Published var inputProtocolMode: InputSourceProtocolMode = .auto
    @Published var displayInputProtocols: [String: InputSourceProtocolMode] = [:]

    // Audio State
    @Published var audioDevices: [AudioOutputDevice] = []
    @Published var audioToDDCIndex: [UInt32: Int] = [:]
    @Published var volume: Double = 0.5
    @Published var isMuted: Bool = false
    @Published var volumeMode: VolumeControlMode = .unsupported
    @Published var volumeTargetName: String?
    @Published var ddcVolumes: [Int: Double] = [:]
    @Published var ddcMuted: [Int: Bool] = [:]
    @Published var isSoftwareVolumeEnabled: Bool = true
    @Published var softwareVolumeError: String?

    // Preferences & Banner
    @Published var launchAtLoginEnabled: Bool = false
    @Published var autoRestoreOnQuit: Bool = true
    @Published var isPrivateAPIAvailable: Bool = true
    @Published var statusBanner: (text: String, isError: Bool)?

    let liveDragSession = CanvasDragSession()
    let ruleDragSession = CanvasDragSession()

    let displayManager: DisplayManager
    let audioManager: AudioManager
    let launchAtLogin: LaunchAtLoginManager

    private let onOpenMainWindow: (MainWindowSection?) -> Void
    private let onPromptSavePreset: () -> Void
    private let onToggleAutoRestore: () -> Void
    private let onQuit: () -> Void
    private let onStatusChanged: () -> Void
    private let isInterfaceVisible: () -> Bool

    private static let inputProtocolKey = "MonitorBlock.inputProtocolMode"
    private static let softwareVolumeKey = "MonitorBlock.softwareVolumeEnabled"

    private var pendingVolumeWorkItem: DispatchWorkItem?
    private var pendingDDCWorkItems: [Int: DispatchWorkItem] = [:]
    private var pendingBrightnessWorkItems: [Int: DispatchWorkItem] = [:]
    private var bannerClearWorkItem: DispatchWorkItem?

    init(
        displayManager: DisplayManager,
        audioManager: AudioManager,
        launchAtLogin: LaunchAtLoginManager,
        autoRestoreOnQuit: Bool,
        onOpenMainWindow: @escaping (MainWindowSection?) -> Void,
        onPromptSavePreset: @escaping () -> Void,
        onToggleAutoRestore: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onStatusChanged: @escaping () -> Void,
        isInterfaceVisible: @escaping () -> Bool
    ) {
        self.displayManager = displayManager
        self.audioManager = audioManager
        self.launchAtLogin = launchAtLogin
        self.autoRestoreOnQuit = autoRestoreOnQuit
        self.onOpenMainWindow = onOpenMainWindow
        self.onPromptSavePreset = onPromptSavePreset
        self.onToggleAutoRestore = onToggleAutoRestore
        self.onQuit = onQuit
        self.onStatusChanged = onStatusChanged
        self.isInterfaceVisible = isInterfaceVisible

        // 全局协议始终保持 .auto（按每台显示器的 EDID 厂商与 MCCS 0xF3 硬件能力自动分流，避免实验室 DELL 与家里 LG 互相污染）；
        // 清理旧版本可能残留的全局协议覆盖，个别显示器若需固定协议均按 UUID 独立存储在 displayInputProtocols 中。
        self.inputProtocolMode = .auto
        UserDefaults.standard.removeObject(forKey: Self.inputProtocolKey)
        let softVolEnabled: Bool
        if UserDefaults.standard.object(forKey: Self.softwareVolumeKey) == nil {
            softVolEnabled = true
        } else {
            softVolEnabled = UserDefaults.standard.bool(forKey: Self.softwareVolumeKey)
        }
        self.isSoftwareVolumeEnabled = softVolEnabled
        self.audioManager.isSoftwareVolumeEnabled = softVolEnabled
        self.sceneAutomation = SceneAutomation(manager: displayManager) { [weak self] scene in
            self?.applyScene(scene, isAutomatic: true)
        }

        refresh(readHardwareDDC: false)
    }

    // MARK: - Refresh

    func refresh(readHardwareDDC: Bool = false, autoRestoreValue: Bool? = nil) {
        if let autoRestoreValue {
            autoRestoreOnQuit = autoRestoreValue
        }
        isPrivateAPIAvailable = displayManager.isPrivateAPIAvailable
        displays = displayManager.listDisplays(includeBuiltin: true)
        presets = displayManager.listPresets()
        let matching = presets.filter { DisplayManager.isCurrent($0, on: displays) }
        currentSceneID = (matching.first { $0.id == lastSceneID } ?? matching.first)?.id
        livePlacements = displayManager.captureCurrentLayout()
        savedRuleUUIDs = Set(displayManager.listDisableRules().map(\.targetDisplayUUID))
        launchAtLoginEnabled = launchAtLogin.isEnabled

        for display in displays {
            if renameDrafts[display.uuid] == nil {
                renameDrafts[display.uuid] = display.customName ?? display.name
            }
        }

        if selectedLiveUUID == nil || !livePlacements.contains(where: { $0.uuid == selectedLiveUUID }) {
            selectedLiveUUID = livePlacements.first?.uuid
        }
        if selectedRuleTargetUUID == nil || !displays.contains(where: { $0.uuid == selectedRuleTargetUUID }) {
            selectedRuleTargetUUID = displays.first(where: { !$0.isBuiltin })?.uuid ?? displays.first?.uuid
            loadRuleForSelectedTarget()
        }

        audioManager.updateKnownDisplays(displays)

        let rawEndpoints = audioManager.listDDCEndpoints()
        let displayMapping = audioManager.matchAllDDCEndpoints(for: displays, endpoints: rawEndpoints)
        displayToDDCIndex = displayMapping
        invalidateInputProbesIfTopologyChanged()

        // 按显示器物理从左到右的顺序排列 DDC 音量卡片（与「显示器」「布局」页视觉顺序完全一致）
        let displayOrderByDDCIndex: [Int: Int] = {
            var order: [Int: Int] = [:]
            for (pos, display) in displays.enumerated() {
                if let epIdx = displayMapping[display.uuid] {
                    order[epIdx] = pos
                }
            }
            return order
        }()
        ddcEndpoints = rawEndpoints.sorted { lhs, rhs in
            let lPos = displayOrderByDDCIndex[lhs.index] ?? (1000 + lhs.index)
            let rPos = displayOrderByDDCIndex[rhs.index] ?? (1000 + rhs.index)
            if lPos != rPos { return lPos < rPos }
            return lhs.index < rhs.index
        }

        audioDevices = audioManager.listOutputDevices()
        audioToDDCIndex = audioManager.matchAllAudioToDDCEndpoints(
            audioDevices: audioDevices,
            displays: displays,
            endpoints: rawEndpoints
        )
        let snapshot = audioManager.currentVolumeSnapshot(readHardwareDDC: false, activateSoftwareVolumeIfNeeded: false)
        volume = snapshot.volume
        isMuted = snapshot.isMuted
        volumeMode = snapshot.mode
        volumeTargetName = snapshot.deviceName
        softwareVolumeError = audioManager.softwareVolumeLastError

        var perDisplayProtocols: [String: InputSourceProtocolMode] = [:]
        for display in displays where !display.isBuiltin {
            if let overrideMode = audioManager.displayInputProtocol(forDisplayUUID: display.uuid) {
                perDisplayProtocols[display.uuid] = overrideMode
            }
        }
        displayInputProtocols = perDisplayProtocols

        var nextCapabilities: [Int: DDCCapabilities] = [:]
        var nextBrightness: [Int: Double] = [:]
        var nextVolumes: [Int: Double] = [:]
        var nextMuted: [Int: Bool] = [:]
        var nextInputStatuses: [Int: DisplayInputStatus] = [:]

        for ep in ddcEndpoints {
            let matchedUUID = displayMapping.first(where: { $0.value == ep.index })?.key
            if let caps = ep.capabilities {
                nextCapabilities[ep.index] = caps
            }
            if let bright = ep.currentBrightness {
                nextBrightness[ep.index] = Double(bright) / 100.0
            } else {
                nextBrightness[ep.index] = ddcBrightness[ep.index] ?? 0.5
            }
            if let vol = ep.currentVolume {
                nextVolumes[ep.index] = Double(vol) / 100.0
            } else {
                nextVolumes[ep.index] = ddcVolumes[ep.index] ?? 0.5
            }
            nextMuted[ep.index] = ep.isMuted
            // 缓存里的 activeSource 是上一次硬件回读结果，刷新后已过期；
            // 端口值只能来自该显示器上次明确选择/校准的记录，没有记录就隐藏。
            let cachedStatus = audioManager.cachedDisplayInputStatus(endpointIndex: ep.index, displayUUID: matchedUUID)
            nextInputStatuses[ep.index] = recordedInputStatus(
                for: matchedUUID,
                calibratedCodes: cachedStatus?.calibratedCodes
                    ?? inputStatuses[ep.index]?.calibratedCodes
                    ?? [:]
            )
        }

        ddcCapabilities = nextCapabilities
        ddcBrightness = nextBrightness
        ddcVolumes = nextVolumes
        ddcMuted = nextMuted
        inputStatuses = nextInputStatuses

        if readHardwareDDC {
            probeDDCStateAsync()
        }
    }

    func probeDDCStateAsync(forceCapabilities: Bool = false) {
        // 为每个端点分配按屏请求序号：之后该屏发起切换 / 重读时，这次探测的旧结果会自动失效
        let targets: [(index: Int, uuid: String?, key: String, seq: UInt64)] = ddcEndpoints.map { ep in
            let uuid = displayToDDCIndex.first(where: { $0.value == ep.index })?.key
            let key = uuid ?? "endpoint:\(ep.index)"
            return (ep.index, uuid, key, beginInputOperation(for: key))
        }
        guard !targets.isEmpty else { return }
        // 新一轮探测使在途的旧全局探测结果失效（不影响按屏切换回调）
        inputProbeGeneration &+= 1
        let generation = inputProbeGeneration
        let topologyVersion = inputTopologyVersion
        let audioMgr = audioManager

        Task.detached(priority: .userInitiated) {
            var capsMap: [Int: DDCCapabilities] = [:]
            var inputMap: [Int: DisplayInputStatus] = [:]
            for item in targets {
                let caps = audioMgr.probeCapabilitiesAndBrightness(
                    endpointIndex: item.index,
                    displayUUID: item.uuid,
                    force: forceCapabilities
                )
                capsMap[item.index] = caps
                if caps.isReachable {
                    inputMap[item.index] = audioMgr.readDisplayInputStatus(
                        endpointIndex: item.index,
                        displayUUID: item.uuid
                    )
                }
            }
            let updatedEndpoints = audioMgr.listDDCEndpoints()
            let updatedSnapshot = audioMgr.currentVolumeSnapshot(readHardwareDDC: false, activateSoftwareVolumeIfNeeded: false)
            let lastErr = audioMgr.softwareVolumeLastError

            let finalCaps = capsMap
            let finalInputs = inputMap
            let targetUUIDs = Dictionary(uniqueKeysWithValues: targets.map { ($0.index, $0.uuid) })
            let targetOps = Dictionary(uniqueKeysWithValues: targets.map { ($0.index, ($0.key, $0.seq)) })
            await MainActor.run { [weak self] in
                guard let self,
                      generation == self.inputProbeGeneration,
                      topologyVersion == self.inputTopologyVersion else { return }
                for (idx, caps) in finalCaps {
                    self.ddcCapabilities[idx] = caps
                }
                for ep in updatedEndpoints {
                    if let bright = ep.currentBrightness {
                        self.ddcBrightness[ep.index] = Double(bright) / 100.0
                    }
                    if let vol = ep.currentVolume {
                        self.ddcVolumes[ep.index] = Double(vol) / 100.0
                    }
                }
                for idx in targetUUIDs.keys {
                    let uuid = targetUUIDs[idx] ?? nil
                    guard InputProbeWriteGuard.canWrite(
                        endpointIndex: idx,
                        displayUUID: uuid,
                        currentMapping: self.displayToDDCIndex
                    ) else {
                        // 端点已被重连复用或 UUID 无法核对：旧回调直接跳过，绝不删除该索引
                        // 现在可能已属于另一台显示器的状态；旧状态由处理拓扑变化的同步 refresh 全量重建清理
                        continue
                    }
                    if let op = targetOps[idx],
                       !InputProbeWriteGuard.isLatest(
                        captured: op.1,
                        current: self.latestInputOperationSequence[op.0]
                       ) {
                        // 该屏在探测期间发起了更新的切换 / 重读，本次探测结果对这屏已过期
                        continue
                    }
                    if let status = finalInputs[idx] {
                        if status.activeSource != nil {
                            // 本次实时回读成功，可直接标为「已硬件确认」
                            self.inputStatuses[idx] = status
                        } else {
                            // 本次回读失败：改取该显示器上次切换/校准记录，没有记录则隐藏
                            self.inputStatuses[idx] = self.recordedInputStatus(
                                for: uuid,
                                rawRead: status.rawRead,
                                calibratedCodes: status.calibratedCodes
                            )
                        }
                    } else {
                        // DDC 不可达 / 已拔出：清除旧读数，绝不保留上一次的「已确认」
                        self.inputStatuses[idx] = self.recordedInputStatus(
                            for: uuid,
                            calibratedCodes: self.inputStatuses[idx]?.calibratedCodes ?? [:]
                        )
                    }
                }
                self.volume = updatedSnapshot.volume
                self.isMuted = updatedSnapshot.isMuted
                self.volumeMode = updatedSnapshot.mode
                self.volumeTargetName = updatedSnapshot.deviceName
                self.softwareVolumeError = lastErr
            }
        }
    }

    /// 发起一次会改写端口状态的异步操作，返回其单调序号；同一 key 上旧操作自动失效。
    private func beginInputOperation(for key: String) -> UInt64 {
        inputOperationSequence &+= 1
        let seq = inputOperationSequence
        latestInputOperationSequence[key] = seq
        return seq
    }

    /// 仅在显示器拓扑或端点映射确实变化时递增轮次，避免普通 UI 刷新误伤在途探测。
    private func invalidateInputProbesIfTopologyChanged() {
        let key = displays.map { "\($0.uuid):\($0.id):\($0.isActive)" }.sorted().joined(separator: "|")
            + "##" + displayToDDCIndex.map { "\($0.key)->\($0.value)" }.sorted().joined(separator: ",")
        if key != lastInputProbeTopologyKey {
            lastInputProbeTopologyKey = key
            inputTopologyVersion &+= 1
        }
    }

    /// 回读失败 / 刷新重建 / DDC 不可达时的唯一回退来源：
    /// `activeSource` 只取自该显示器上次由用户明确切换或校准的端口；没有记录就返回 nil（UI 隐藏标注）。
    /// 绝不复用过期的硬件回读值——哪怕它上一次曾被标为「已硬件确认」。
    private func recordedInputStatus(
        for displayUUID: String?,
        rawRead: DDCInputReadResult = DDCInputReadResult(),
        calibratedCodes: [DisplayInputSource: DDCInputCode] = [:]
    ) -> DisplayInputStatus {
        DisplayInputStatus.recorded(
            selectedSource: displayUUID.flatMap { lastSelectedInputs[$0] },
            rawRead: rawRead,
            calibratedCodes: calibratedCodes
        )
    }

    func refreshAllInputStatusesAsync() {
        probeDDCStateAsync(forceCapabilities: false)
    }

    func refreshSingleInputStatusAsync(endpointIndex: Int, displayUUID: String) {
        // 单屏重读同样会按端点读硬件并写入缓存；UUID 为空或端点已被复用时直接取消。
        // displayUUID 设为必传：编译器会检查每个入口都拿到目标显示器身份，避免静默跳过刷新。
        guard !displayUUID.isEmpty else { return }
        let latestDisplays = displayManager.listDisplays(includeBuiltin: true)
        audioManager.updateKnownDisplays(latestDisplays)
        let liveMapping = audioManager.matchAllDDCEndpoints(for: latestDisplays)
        guard let readIndex = InputProbeWriteGuard.resolveCommandTarget(
            displayUUID: displayUUID,
            currentMapping: liveMapping
        ) else { return }

        let audioMgr = audioManager
        let topologyVersion = inputTopologyVersion
        let readSeq = beginInputOperation(for: displayUUID)
        Task.detached(priority: .userInitiated) {
            let status = audioMgr.readDisplayInputStatus(endpointIndex: readIndex, displayUUID: displayUUID)
            await MainActor.run { [weak self] in
                guard let self else { return }
                let targetIdx = self.displayToDDCIndex[displayUUID] ?? readIndex
                guard InputProbeWriteGuard.canApplyInputOperation(
                    capturedTopologyVersion: topologyVersion,
                    currentTopologyVersion: self.inputTopologyVersion,
                    capturedSequence: readSeq,
                    currentSequence: self.latestInputOperationSequence[displayUUID],
                    endpointIndex: targetIdx,
                    displayUUID: displayUUID,
                    currentMapping: self.displayToDDCIndex
                ) else { return }
                if status.activeSource != nil {
                    self.inputStatuses[targetIdx] = status
                } else {
                    // 本次回读失败：只认该显示器上次切换/校准记录，绝不降级沿用过期回读值
                    self.inputStatuses[targetIdx] = self.recordedInputStatus(
                        for: displayUUID,
                        rawRead: status.rawRead,
                        calibratedCodes: status.calibratedCodes
                    )
                }
            }
        }
    }

    // MARK: - Computed Properties

    var hasActiveExternal: Bool {
        displays.contains { !$0.isBuiltin && $0.isEnabledForDisplay }
    }

    var hasAnyDisabledDisplay: Bool {
        displays.contains { $0.usageMode == .disabled || $0.disabledByApp }
    }

    var hasAnyMirroredDisplay: Bool {
        displays.contains { $0.usageMode.isMirrored }
    }

    var activeDDCEndpointIndex: Int? {
        if case .ddc(let idx, _) = volumeMode {
            return idx
        }
        return nil
    }

    var isSoftwareVolumeSupported: Bool {
        audioManager.isSoftwareVolumeSupported
    }

    /// 仅返回支持 DDC/CI 硬件音量（或尚未完成能力探测）的外接显示器，隐藏 EIZO / Dell U2718Q 等无效滑块
    var ddcVolumeEndpoints: [DDCDisplayEndpoint] {
        ddcEndpoints.filter { ep in
            guard let caps = ddcCapabilities[ep.index] ?? ep.capabilities else {
                return true
            }
            return caps.isReachable && caps.supportsVolume
        }
    }

    func hasDisableRule(for uuid: String) -> Bool {
        displayManager.disableRule(forDisplayUUID: uuid) != nil
    }

    /// 返回某台显示器可以镜像的目标源屏幕列表（所有除自己外的其他已启用独立屏）
    func availableMirrorMasters(for display: DisplayInfo) -> [DisplayInfo] {
        displays.filter { $0.id != display.id && $0.isIndependentActive }
    }

    // MARK: - Display Power & Role Actions (Main / Extended / Mirrored)

    /// 手动改动屏幕的统一入口：先让进行中的场景停下，改完后告知自动场景保持现状。
    private func changeDisplays(_ success: @autoclosure () -> String?, _ change: () throws -> Void) {
        clearBanner()
        stopSceneInProgress()
        do {
            try change()
            if let text = success() {
                showBanner(text, isError: false)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
        sceneAutomation.userDidChangeDisplays()
        refresh(readHardwareDDC: false)
        onStatusChanged()
    }

    func setDisplay(_ display: DisplayInfo, enabled: Bool) {
        changeDisplays(enabled ? "已开启「\(display.name)」" : "已停用「\(display.name)」") {
            try displayManager.setDisplay(id: display.id, enabled: enabled)
        }
    }

    func setDisplayAsMain(_ display: DisplayInfo) {
        changeDisplays("已将「\(display.name)」设为主屏幕") {
            try displayManager.setAsMainDisplay(id: display.id)
        }
    }

    func setDisplayAsExtended(_ display: DisplayInfo) {
        changeDisplays("已将「\(display.name)」设为拓展显示器") {
            try displayManager.setAsExtendedDisplay(id: display.id)
        }
    }

    func setDisplayAsMirror(_ display: DisplayInfo, master: DisplayInfo) {
        changeDisplays("「\(display.name)」现已镜像「\(master.name)」") {
            try displayManager.setMirrorDisplay(id: display.id, masterID: master.id)
        }
    }

    func stopAllMirroring() {
        var stopped: [CGDirectDisplayID] = []
        changeDisplays(stopped.isEmpty ? nil : "已取消全部屏幕镜像") {
            stopped = try displayManager.stopAllMirroring()
        }
    }

    func disableAllExternal() {
        changeDisplays("已停用全部外接显示器") {
            try displayManager.disableAllExternal()
        }
    }

    func enableAllDisplays() {
        changeDisplays("已恢复全部显示器") {
            try displayManager.enableAllDisplays()
        }
    }

    func identifyDisplays(onlyUUID: String? = nil) {
        var portInfo: [CGDirectDisplayID: (label: String, isConfirmed: Bool)] = [:]
        for item in displays {
            guard !item.isBuiltin,
                  let idx = displayToDDCIndex[item.uuid],
                  ddcCapabilities[idx]?.isReachable != false,
                  let status = inputStatuses[idx],
                  let activeSource = status.activeSource else { continue }
            portInfo[item.id] = (activeSource.label, status.isHardwareConfirmed)
        }
        DisplayIdentifierOverlay.shared.identify(displays: displays, onlyUUID: onlyUUID, inputPortInfo: portInfo)
    }

    // MARK: - Custom Display Naming

    func saveCustomName(for uuid: String) {
        let draft = renameDrafts[uuid] ?? ""
        displayManager.setCustomName(draft, forDisplayUUID: uuid)
        refresh(readHardwareDDC: false)
        if let updated = displays.first(where: { $0.uuid == uuid }) {
            renameDrafts[uuid] = updated.customName ?? updated.name
        }
        showBanner("已更新显示器名称", isError: false)
        onStatusChanged()
    }

    func resetCustomName(for uuid: String) {
        displayManager.setCustomName(nil, forDisplayUUID: uuid)
        refresh(readHardwareDDC: false)
        if let updated = displays.first(where: { $0.uuid == uuid }) {
            renameDrafts[uuid] = updated.name
        }
        showBanner("已恢复系统默认名称", isError: false)
        onStatusChanged()
    }

    // MARK: - Layout Arrangement & Scenes

    func applyLiveLayout() {
        changeDisplays("已应用当前多屏布局") {
            try displayManager.applyLayout(livePlacements)
        }
    }

    /// 把当前的开关、镜像、排列、亮度与声音输出保存为场景；同名场景会被更新。
    func saveScene(name: String, placements: [DisplayPlacement]? = nil) {
        let devices = audioManager.sceneDevices(for: displayManager.listDisplays(includeBuiltin: true))
        let scene = displayManager.savePreset(
            name: name,
            placements: placements,
            brightness: devices.brightness,
            audioOutput: devices.audioOutput
        )
        lastSceneID = scene.id
        refresh(readHardwareDDC: false)
        showBanner("已保存场景「\(scene.name)」", isError: false)
    }

    func saveArrangementAsScene() {
        saveScene(name: newPresetName, placements: livePlacements)
        newPresetName = ""
    }

    func applyScene(_ scene: LayoutPreset, isAutomatic: Bool = false) {
        clearBanner()
        stopSceneInProgress()
        if !isAutomatic {
            sceneAutomation.userDidChangeDisplays()
        }
        sceneAutomation.sceneWillApply()
        let litBefore = Set(displays.filter(\.isEnabledForDisplay).map(\.uuid))

        Task {
            do {
                let report = try await displayManager.applyScene(id: scene.id)
                guard !report.wasSuperseded else { return }
                lastSceneID = scene.id
                sceneDidFinish(text: report.message, isError: !report.isComplete)
                let litNow = Set(displays.filter(\.isEnabledForDisplay).map(\.uuid))
                restoreDevices(of: scene, report: report, afterPowerOn: !litNow.isSubset(of: litBefore))
            } catch {
                sceneDidFinish(text: "无法切换到场景「\(scene.name)」：\(error.localizedDescription)", isError: true)
            }
        }
    }

    private func sceneDidFinish(text: String, isError: Bool) {
        sceneAutomation.sceneDidApply()
        refresh(readHardwareDDC: false)
        onStatusChanged()
        announce(text, isError: isError)
    }

    private func restoreDevices(of scene: LayoutPreset, report: SceneApplyReport, afterPowerOn: Bool) {
        let manager = displayManager
        let audio = audioManager
        sceneDeviceTask?.cancel()
        sceneDeviceTask = Task {
            if afterPowerOn {
                // 刚点亮的显示器会应答 DDC 却不生效，先等它完成启动
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            let issues = await audio.restoreSceneDevices(scene, displays: { manager.listDisplays(includeBuiltin: true) })
            guard !Task.isCancelled else { return }
            refresh(readHardwareDDC: true)
            if !issues.isEmpty {
                var full = report
                full.deviceIssues = issues
                announce(full.message, isError: true)
            }
        }
    }

    private func stopSceneInProgress() {
        displayManager.cancelSceneInProgress()
        sceneDeviceTask?.cancel()
    }

    /// 自动场景触发时面板通常没有打开，结果改在屏幕上短暂显示。
    private func announce(_ text: String, isError: Bool) {
        showBanner(text, isError: isError)
        if !isInterfaceVisible() {
            SceneNoticeOverlay.shared.show(text, isError: isError)
        }
    }

    func setScene(_ scene: LayoutPreset, appliesAutomatically: Bool) {
        displayManager.setPreset(id: scene.id, appliesAutomatically: appliesAutomatically)
        presets = displayManager.listPresets()
    }

    func deletePreset(_ preset: LayoutPreset) {
        displayManager.deletePreset(id: preset.id)
        refresh(readHardwareDDC: false)
        showBanner("已删除场景「\(preset.name)」", isError: false)
    }

    func sceneSummary(_ scene: LayoutPreset) -> String {
        guard let displays = scene.displays else {
            return "\(scene.placements.count) 块屏幕 · 仅排列"
        }
        let on = displays.filter(\.isOn)
        var parts = ["\(on.count) 块屏幕"]
        if on.count < displays.count { parts.append("关闭 \(displays.count - on.count) 块") }
        if on.contains(where: { $0.brightness != nil }) { parts.append("亮度") }
        if let audio = scene.audioOutput { parts.append(audio.name) }
        return parts.joined(separator: " · ")
    }

    func markPlacementAsMain(uuid: String, inLive: Bool) {
        if inLive {
            livePlacements = Self.settingMain(uuid: uuid, in: livePlacements)
        } else {
            rulePlacements = Self.settingMain(uuid: uuid, in: rulePlacements)
        }
    }

    func placeSelected(_ side: RelativeSide, inLive: Bool) {
        let selectedUUID = inLive ? selectedLiveUUID : selectedRuleItemUUID
        guard let selectedUUID else { return }
        var list = inLive ? livePlacements : rulePlacements
        guard let targetIdx = list.firstIndex(where: { $0.uuid == selectedUUID }) else { return }
        guard let anchor = list.first(where: { $0.isMain && $0.uuid != selectedUUID })
                ?? list.first(where: { $0.uuid != selectedUUID }) else {
            return
        }

        let target = list[targetIdx]
        switch side {
        case .left:
            list[targetIdx].x = anchor.x - target.width
            list[targetIdx].y = anchor.y + (anchor.height - target.height) / 2
        case .right:
            list[targetIdx].x = anchor.x + anchor.width
            list[targetIdx].y = anchor.y + (anchor.height - target.height) / 2
        case .top:
            list[targetIdx].x = anchor.x + (anchor.width - target.width) / 2
            list[targetIdx].y = anchor.y - target.height
        case .bottom:
            list[targetIdx].x = anchor.x + (anchor.width - target.width) / 2
            list[targetIdx].y = anchor.y + anchor.height
        }

        let updated = Self.normalized(list)
        if inLive {
            livePlacements = updated
        } else {
            rulePlacements = updated
        }
    }

    static func settingMain(uuid: String, in placements: [DisplayPlacement]) -> [DisplayPlacement] {
        var copy = placements
        for idx in copy.indices {
            copy[idx].isMain = (copy[idx].uuid == uuid)
        }
        return normalized(copy)
    }

    static func normalized(_ placements: [DisplayPlacement]) -> [DisplayPlacement] {
        guard !placements.isEmpty else { return [] }
        var copy = placements
        if !copy.contains(where: \.isMain) {
            copy[0].isMain = true
        }
        let main = copy.first(where: \.isMain) ?? copy[0]
        let dx = main.x
        let dy = main.y
        for idx in copy.indices {
            copy[idx].x -= dx
            copy[idx].y -= dy
        }
        return copy
    }

    // MARK: - Disable Rules Editor

    func selectRuleTarget(uuid: String) {
        selectedRuleTargetUUID = uuid
        loadRuleForSelectedTarget()
    }

    func loadRuleForSelectedTarget() {
        guard let targetUUID = selectedRuleTargetUUID else {
            rulePlacements = []
            selectedRuleItemUUID = nil
            return
        }

        if let existing = displayManager.disableRule(forDisplayUUID: targetUUID) {
            rulePlacements = existing.layoutOnDisable
            restorePreviousOnEnable = existing.restorePreviousOnEnable
        } else {
            let remaining = displays.filter { $0.uuid != targetUUID }
            var placements = remaining.map {
                DisplayPlacement(
                    uuid: $0.uuid,
                    name: $0.name,
                    x: $0.originX,
                    y: $0.originY,
                    width: max($0.width, 1),
                    height: max($0.height, 1),
                    isMain: $0.isMain
                )
            }
            if !placements.isEmpty && !placements.contains(where: \.isMain) {
                placements[0].isMain = true
            }
            rulePlacements = Self.normalized(placements)
            restorePreviousOnEnable = true
        }

        if selectedRuleItemUUID == nil || !rulePlacements.contains(where: { $0.uuid == selectedRuleItemUUID }) {
            selectedRuleItemUUID = rulePlacements.first?.uuid
        }
    }

    func captureCurrentIntoRule() {
        guard let targetUUID = selectedRuleTargetUUID else { return }
        let current = displayManager.captureCurrentLayout().filter { $0.uuid != targetUUID }
        guard !current.isEmpty else {
            showBanner("当前没有可捕获的剩余活跃屏幕", isError: true)
            return
        }
        rulePlacements = Self.normalized(current)
        selectedRuleItemUUID = rulePlacements.first?.uuid
        showBanner("已捕获当前剩余屏幕布局，请点击「保存规则」生效", isError: false)
    }

    func saveRuleForSelectedTarget() {
        guard let targetUUID = selectedRuleTargetUUID,
              let target = displays.first(where: { $0.uuid == targetUUID }) else {
            return
        }
        let normalized = Self.normalized(rulePlacements)
        let rule = DisableLayoutRule(
            targetDisplayUUID: targetUUID,
            targetDisplayName: target.name,
            layoutOnDisable: normalized,
            restorePreviousOnEnable: restorePreviousOnEnable
        )
        displayManager.saveDisableRule(rule)
        rulePlacements = normalized
        savedRuleUUIDs = Set(displayManager.listDisableRules().map(\.targetDisplayUUID))
        showBanner("已保存关闭「\(target.name)」后的布局规则", isError: false)
        onStatusChanged()
    }

    func deleteRuleForSelectedTarget() {
        guard let targetUUID = selectedRuleTargetUUID,
              let target = displays.first(where: { $0.uuid == targetUUID }) else {
            return
        }
        displayManager.deleteDisableRule(forDisplayUUID: targetUUID)
        savedRuleUUIDs = Set(displayManager.listDisableRules().map(\.targetDisplayUUID))
        loadRuleForSelectedTarget()
        showBanner("已清除「\(target.name)」的关闭规则", isError: false)
        onStatusChanged()
    }

    // MARK: - Input Source Actions

    func setInputProtocolMode(_ mode: InputSourceProtocolMode) {
        inputProtocolMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.inputProtocolKey)
        showBanner("全局默认输入源协议已切换为：\(mode.label)", isError: false)
    }

    func setDisplayInputProtocol(_ mode: InputSourceProtocolMode?, for displayUUID: String, displayName: String) {
        audioManager.setDisplayInputProtocol(mode, forDisplayUUID: displayUUID)
        if let mode {
            displayInputProtocols[displayUUID] = mode
            showBanner("已将「\(displayName)」的输入源协议设为：\(mode.label)", isError: false)
        } else {
            displayInputProtocols.removeValue(forKey: displayUUID)
            showBanner("「\(displayName)」已恢复跟随全局默认协议（\(inputProtocolMode.label)）", isError: false)
        }
    }

    func switchInputSource(
        _ source: DisplayInputSource,
        displayUUID: String,
        endpointIndex: Int,
        displayName: String
    ) {
        // 先同步最新在线屏幕拓扑，防止其他屏幕刚切走后 dispextN 索引发生偏移
        let latestDisplays = displayManager.listDisplays(includeBuiltin: true)
        audioManager.updateKnownDisplays(latestDisplays)
        let liveMapping = audioManager.matchAllDDCEndpoints(for: latestDisplays)
        displayToDDCIndex = liveMapping
        // 严禁用调用方传来的旧 endpointIndex 兜底：重连后该索引可能已属于另一台屏，
        // 命令一旦发出，回调校验也无法撤回。
        guard let resolvedIndex = InputProbeWriteGuard.resolveCommandTarget(
            displayUUID: displayUUID,
            currentMapping: liveMapping
        ) else {
            showBanner("「\(displayName)」已不在当前显示器拓扑中，已取消切换以避免误操作其他屏幕。", isError: true)
            return
        }
        // 切换只推进「本屏」请求序号，不碰全局探测轮次：
        // 否则右屏切换会让中屏的成功回调被作废，中屏继续显示旧输入口
        let topologyVersion = inputTopologyVersion
        let operationSeq = beginInputOperation(for: displayUUID)

        let switchToken = UUID()
        switchingInputs[resolvedIndex] = source
        activeInputSwitchTokens[resolvedIndex] = switchToken
        showBanner("正在将「\(displayName)」切换至 \(source.label)…", isError: false, autoClear: false)

        let audioMgr = audioManager
        let mode = inputProtocolMode

        Task.detached(priority: .userInitiated) {
            let ok = audioMgr.setDisplayInputSource(
                source,
                endpointIndex: resolvedIndex,
                protocolMode: mode,
                displayUUID: displayUUID
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                // token 字典只覆盖、不删除：完成回调也需要据此判断自己是否已被新操作取代
                let isCurrentSwitch = (self.activeInputSwitchTokens[resolvedIndex] == switchToken)
                // 仅本次操作仍是当前操作时才清理进行中标记
                if isCurrentSwitch {
                    self.switchingInputs.removeValue(forKey: resolvedIndex)
                }
                // 「用户最后一次明确选择的端口」是操作事实，按显示器 UUID 保存，
                // 不受探测轮次失效影响（普通刷新不会让记录消失）；
                // 但旧成功回调晚到时不得覆盖更新的成功操作（按序号单调判断）
                if ok, InputProbeWriteGuard.shouldRecord(
                    captured: operationSeq,
                    lastRecorded: self.lastRecordedSwitchSequence[displayUUID]
                ) {
                    self.lastSelectedInputs[displayUUID] = source
                    self.lastRecordedSwitchSequence[displayUUID] = operationSeq
                }
                // 操作反馈只由当前有效操作给出，避免旧回调覆盖新操作的「正在切换」提示
                if isCurrentSwitch {
                    if ok {
                        self.showBanner("已发送信号源切换：\(displayName) → \(source.label)", isError: false)
                    } else {
                        self.showBanner("「\(displayName)」切换至 \(source.label) 失败，可点击 ⚙︎ 调整协议或端口编码。", isError: true)
                    }
                }
                // 只有写入 UI 状态才需要轮次 + 端点归属校验
                guard ok,
                      isCurrentSwitch,
                      InputProbeWriteGuard.canApplyInputOperation(
                        capturedTopologyVersion: topologyVersion,
                        currentTopologyVersion: self.inputTopologyVersion,
                        capturedSequence: operationSeq,
                        currentSequence: self.latestInputOperationSequence[displayUUID],
                        endpointIndex: resolvedIndex,
                        displayUUID: displayUUID,
                        currentMapping: self.displayToDDCIndex
                      ) else { return }
                let existing = self.inputStatuses[resolvedIndex]
                // 乐观更新：刚发送切换指令，尚未经硬件回读确认，不得标记为已确认；
                // rawRead 置空以免残留切换前的旧硬件读数误导「硬件读出」展示
                self.inputStatuses[resolvedIndex] = DisplayInputStatus(
                    activeSource: source,
                    rawRead: DDCInputReadResult(),
                    calibratedCodes: existing?.calibratedCodes ?? [:],
                    isHardwareConfirmed: false
                )
            }

            guard ok else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let updatedStatus = audioMgr.readDisplayInputStatus(endpointIndex: resolvedIndex, displayUUID: displayUUID)
            await MainActor.run { [weak self] in
                // 完成回调只写状态，不碰 switchingInputs，避免清除复用同一索引的新操作
                guard let self,
                      self.activeInputSwitchTokens[resolvedIndex] == switchToken,
                      InputProbeWriteGuard.canApplyInputOperation(
                        capturedTopologyVersion: topologyVersion,
                        currentTopologyVersion: self.inputTopologyVersion,
                        capturedSequence: operationSeq,
                        currentSequence: self.latestInputOperationSequence[displayUUID],
                        endpointIndex: resolvedIndex,
                        displayUUID: displayUUID,
                        currentMapping: self.displayToDDCIndex
                      ) else { return }
                let currentIdx = self.displayToDDCIndex[displayUUID] ?? resolvedIndex
                if updatedStatus.activeSource != nil {
                    self.inputStatuses[currentIdx] = updatedStatus
                } else {
                    // 对 0xF4 只写不回读或 0x60 返回 0x00 的 LG 显示器，用「上次切换记录」标注（非硬件确认）
                    self.inputStatuses[currentIdx] = self.recordedInputStatus(
                        for: displayUUID,
                        rawRead: updatedStatus.rawRead,
                        calibratedCodes: updatedStatus.calibratedCodes
                    )
                }
            }
        }
    }

    func calibrateCurrentInput(
        as source: DisplayInputSource,
        displayUUID: String,
        endpointIndex: Int,
        displayName: String
    ) {
        let latestDisplays = displayManager.listDisplays(includeBuiltin: true)
        audioManager.updateKnownDisplays(latestDisplays)
        let liveMapping = audioManager.matchAllDDCEndpoints(for: latestDisplays)
        displayToDDCIndex = liveMapping
        // 校准同样会按端点读取硬件码并绑定到该屏；旧索引被别的屏复用时不得下发
        guard let resolvedIndex = InputProbeWriteGuard.resolveCommandTarget(
            displayUUID: displayUUID,
            currentMapping: liveMapping
        ) else {
            showBanner("「\(displayName)」已不在当前显示器拓扑中，已取消校准以避免读到另一台屏的硬件码。", isError: true)
            return
        }
        showBanner("正在读取「\(displayName)」当前端口硬件码…", isError: false, autoClear: false)
        let audioMgr = audioManager
        let topologyVersion = inputTopologyVersion
        let operationSeq = beginInputOperation(for: displayUUID)

        Task.detached(priority: .userInitiated) {
            let code = audioMgr.calibrateCurrentInputSource(
                as: source,
                endpointIndex: resolvedIndex,
                displayUUID: displayUUID
            )
            let refreshed = audioMgr.cachedDisplayInputStatus(endpointIndex: resolvedIndex, displayUUID: displayUUID)
            await MainActor.run { [weak self] in
                guard let self else { return }
                // 校准成功是用户明确指定当前亮屏端口的操作事实，按 UUID 记录，不受轮次影响；
                // 同样只接受比上次成功记录更新的操作，避免与切换互相乱序覆盖
                if code != nil, InputProbeWriteGuard.shouldRecord(
                    captured: operationSeq,
                    lastRecorded: self.lastRecordedSwitchSequence[displayUUID]
                ) {
                    self.lastSelectedInputs[displayUUID] = source
                    self.lastRecordedSwitchSequence[displayUUID] = operationSeq
                }
                // 反馈始终显示
                if let code {
                    self.showBanner("校准成功：「\(displayName)」的 \(source.label) 已绑定为 \(code.hexSummary)", isError: false)
                } else {
                    self.showBanner("此屏未公开当前端口回读码（如 LG 0xF4 只写固件），可在 ⚙︎ →「手动指定端口硬件码」中直接选择。", isError: true)
                }
                guard InputProbeWriteGuard.canApplyInputOperation(
                    capturedTopologyVersion: topologyVersion,
                    currentTopologyVersion: self.inputTopologyVersion,
                    capturedSequence: operationSeq,
                    currentSequence: self.latestInputOperationSequence[displayUUID],
                    endpointIndex: resolvedIndex,
                    displayUUID: displayUUID,
                    currentMapping: self.displayToDDCIndex
                ) else { return }
                let targetIdx = self.displayToDDCIndex[displayUUID] ?? resolvedIndex
                if code != nil {
                    // 校准成功即一次有效实时回读，可沿用该次确认结果
                    if let refreshed {
                        self.inputStatuses[targetIdx] = refreshed
                    }
                } else {
                    // 校准失败时 refreshed 只是旧缓存，不得沿用其中过期的「已确认」
                    self.inputStatuses[targetIdx] = self.recordedInputStatus(
                        for: displayUUID,
                        calibratedCodes: refreshed?.calibratedCodes ?? [:]
                    )
                }
            }
        }
    }

    func setManualInputCode(
        _ code: DDCInputCode?,
        for source: DisplayInputSource,
        displayUUID: String,
        endpointIndex: Int,
        displayName: String
    ) {
        audioManager.setManualInputCode(code, for: source, endpointIndex: endpointIndex, displayUUID: displayUUID)
        let targetIdx = displayToDDCIndex[displayUUID] ?? endpointIndex
        if let refreshed = audioManager.cachedDisplayInputStatus(endpointIndex: targetIdx, displayUUID: displayUUID) {
            // 手动绑定只改编码映射，缓存里的端口值可能已过期，按「上次记录」重建
            inputStatuses[targetIdx] = recordedInputStatus(
                for: displayUUID,
                calibratedCodes: refreshed.calibratedCodes
            )
        }
        if let code {
            showBanner("已将「\(displayName)」的 \(source.label) 手动绑定为 \(code.hexSummary)", isError: false)
        } else {
            showBanner("已恢复「\(displayName)」的 \(source.label) 默认编码", isError: false)
        }
    }

    func resetInputCalibration(displayUUID: String, endpointIndex: Int, displayName: String) {
        audioManager.resetInputCalibration(endpointIndex: endpointIndex, displayUUID: displayUUID)
        refreshSingleInputStatusAsync(endpointIndex: endpointIndex, displayUUID: displayUUID)
        showBanner("已重置「\(displayName)」的输入源校准", isError: false)
    }

    func resetAllDDCCustomizations() {
        audioManager.resetAllDDCCustomizations()
        inputProtocolMode = .auto
        UserDefaults.standard.removeObject(forKey: Self.inputProtocolKey)
        displayInputProtocols.removeAll()
        refresh(readHardwareDDC: true)
        showBanner("已清除所有历史手动 DDC 绑定与校准，恢复纯自动硬件识别", isError: false)
    }

    func updateDDCBrightness(endpointIndex: Int, displayUUID: String? = nil, value: Double) {
        let clamped = min(max(value, 0.0), 1.0)
        sceneDeviceTask?.cancel()
        ddcBrightness[endpointIndex] = clamped

        pendingBrightnessWorkItems[endpointIndex]?.cancel()
        let audioMgr = audioManager
        let work = DispatchWorkItem {
            let percent = Int((clamped * 100.0).rounded())
            Task.detached(priority: .userInitiated) {
                _ = audioMgr.setDDCBrightness(percent, endpointIndex: endpointIndex, displayUUID: displayUUID)
            }
        }
        pendingBrightnessWorkItems[endpointIndex] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
    }

    // MARK: - Audio Actions

    func selectAudioOutput(_ device: AudioOutputDevice) {
        clearBanner()
        sceneDeviceTask?.cancel()
        softwareVolumeError = nil
        if audioManager.selectOutputDevice(id: device.id) {
            refresh(readHardwareDDC: true)
        } else {
            showBanner("切换音频输出设备「\(device.name)」失败。", isError: true)
        }
    }

    func updateMainVolume(_ newValue: Double) {
        let clamped = min(max(newValue, 0.0), 1.0)
        volume = clamped
        if clamped > 0.001 && isMuted {
            isMuted = false
        }

        switch volumeMode {
        case .coreAudio:
            _ = audioManager.setCurrentVolume(clamped)
        case .ddc(let idx, _):
            ddcVolumes[idx] = clamped
            if clamped > 0.001 {
                ddcMuted[idx] = false
            }
            pendingVolumeWorkItem?.cancel()
            let audioMgr = audioManager
            let work = DispatchWorkItem {
                Task.detached(priority: .userInitiated) {
                    _ = audioMgr.setCurrentVolume(clamped)
                }
            }
            pendingVolumeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
        case .software:
            if audioManager.isSoftwareVolumeActive {
                // 已激活时直接原子更新实时增益，零延迟无卡顿
                _ = audioManager.setCurrentVolume(clamped)
                softwareVolumeError = nil
            } else {
                // 首次拖动合并为单次后台激活，避免并发多次创建 Process Tap
                pendingVolumeWorkItem?.cancel()
                let audioMgr = audioManager
                let work = DispatchWorkItem {
                    Task.detached(priority: .userInitiated) {
                        let ok = audioMgr.setCurrentVolume(clamped)
                        let err = audioMgr.softwareVolumeLastError
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            self.softwareVolumeError = ok ? nil : err
                            if !ok, let err {
                                self.showBanner(err, isError: true)
                            }
                        }
                    }
                }
                pendingVolumeWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
            }
        case .unsupported:
            break
        }
    }

    func toggleMainMute() {
        let nextMuted = !isMuted
        isMuted = nextMuted
        let audioMgr = audioManager

        if case .coreAudio = volumeMode {
            _ = audioMgr.setCurrentMuted(nextMuted)
            let snap = audioMgr.currentVolumeSnapshot(readHardwareDDC: false)
            volume = snap.volume
            isMuted = snap.isMuted
        } else {
            Task.detached(priority: .userInitiated) {
                let ok = audioMgr.setCurrentMuted(nextMuted)
                let err = audioMgr.softwareVolumeLastError
                let snap = audioMgr.currentVolumeSnapshot(readHardwareDDC: false)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.volume = snap.volume
                    self.isMuted = snap.isMuted
                    self.volumeMode = snap.mode
                    self.softwareVolumeError = ok ? nil : err
                    if !ok, let err {
                        self.showBanner(err, isError: true)
                    }
                    if case .ddc(let idx, _) = snap.mode {
                        self.ddcVolumes[idx] = snap.volume
                        self.ddcMuted[idx] = snap.isMuted
                    }
                }
            }
        }
    }

    func updateDDCVolume(endpointIndex: Int, value: Double) {
        let clamped = min(max(value, 0.0), 1.0)
        ddcVolumes[endpointIndex] = clamped
        if clamped > 0.001 {
            ddcMuted[endpointIndex] = false
        }
        if case .ddc(let currentIdx, _) = volumeMode, currentIdx == endpointIndex {
            volume = clamped
            if clamped > 0.001 {
                isMuted = false
            }
        }

        pendingDDCWorkItems[endpointIndex]?.cancel()
        let audioMgr = audioManager
        let work = DispatchWorkItem {
            let percent = Int((clamped * 100.0).rounded())
            Task.detached(priority: .userInitiated) {
                _ = audioMgr.setDDCVolume(percent, endpointIndex: endpointIndex)
            }
        }
        pendingDDCWorkItems[endpointIndex] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
    }

    func toggleDDCMute(endpointIndex: Int) {
        let nextMuted = !(ddcMuted[endpointIndex] ?? false)
        ddcMuted[endpointIndex] = nextMuted
        let audioMgr = audioManager
        Task.detached(priority: .userInitiated) {
            _ = audioMgr.setDDCMuted(nextMuted, endpointIndex: endpointIndex)
            await MainActor.run { [weak self] in
                self?.refresh(readHardwareDDC: false)
            }
        }
    }

    func bindActiveAudioToDDC(endpointIndex: Int) {
        guard let active = audioDevices.first(where: \.isDefault) else { return }
        audioManager.bindDDCEndpoint(endpointIndex, forAudioDeviceUID: active.uid)
        refresh(readHardwareDDC: true)
    }

    func bindDisplay(_ displayUUID: String, toDDCEndpoint endpoint: DDCDisplayEndpoint) {
        audioManager.bindDisplay(displayUUID, toEndpoint: endpoint)
        refresh(readHardwareDDC: true)
        if let name = displays.first(where: { $0.uuid == displayUUID })?.name {
            showBanner("已将「\(name)」绑定至硬件通道 #\(endpoint.index + 1)", isError: false)
        }
    }

    // MARK: - Formatting Helpers

    func displayTitle(for device: AudioOutputDevice) -> String {
        if let epIdx = audioToDDCIndex[device.id],
           let matchedUUID = displayToDDCIndex.first(where: { $0.value == epIdx })?.key,
           let matchedDisplay = displays.first(where: { $0.uuid == matchedUUID }),
           let custom = matchedDisplay.customName, !custom.isEmpty {
            return "\(custom)（\(device.name)）"
        }
        let sameName = audioDevices.filter { $0.name == device.name }
        guard sameName.count > 1,
              let idx = sameName.firstIndex(where: { $0.id == device.id }) else {
            return device.name
        }
        return "\(device.name) #\(idx + 1)"
    }

    func displayTitle(for endpoint: DDCDisplayEndpoint) -> String {
        if let matchedUUID = displayToDDCIndex.first(where: { $0.value == endpoint.index })?.key,
           let matchedDisplay = displays.first(where: { $0.uuid == matchedUUID }) {
            return matchedDisplay.name
        }
        let sameName = ddcEndpoints.filter { $0.name == endpoint.name }
        guard sameName.count > 1,
              let idx = sameName.firstIndex(where: { $0.index == endpoint.index }) else {
            return endpoint.name
        }
        return "\(endpoint.name) #\(idx + 1)"
    }

    func mainTargetDisplayTitle() -> String {
        if let activeIdx = activeDDCEndpointIndex,
           let ep = ddcEndpoints.first(where: { $0.index == activeIdx }) {
            return displayTitle(for: ep)
        }
        if let activeDevice = audioDevices.first(where: \.isDefault) {
            return displayTitle(for: activeDevice)
        }
        return volumeTargetName ?? "无可用输出设备"
    }

    // MARK: - App Window & Preferences

    func toggleLaunchAtLogin() {
        clearBanner()
        do {
            try launchAtLogin.setEnabled(!launchAtLogin.isEnabled)
            launchAtLoginEnabled = launchAtLogin.isEnabled
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func toggleAutoRestore() {
        onToggleAutoRestore()
    }

    func toggleSoftwareVolumeEnabled() {
        isSoftwareVolumeEnabled.toggle()
        UserDefaults.standard.set(isSoftwareVolumeEnabled, forKey: Self.softwareVolumeKey)
        audioManager.isSoftwareVolumeEnabled = isSoftwareVolumeEnabled
        softwareVolumeError = nil
        refresh(readHardwareDDC: false)
        showBanner(
            isSoftwareVolumeEnabled ? "已启用免驱动软件音量" : "已关闭免驱动软件音量",
            isError: false
        )
    }

    func openSystemAudioRecordingSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    func openMainWindow(section: MainWindowSection? = nil) {
        if let section {
            mainSection = section
        }
        onOpenMainWindow(section)
    }

    func promptSavePreset() {
        onPromptSavePreset()
    }

    func quitApp() {
        onQuit()
    }

    // MARK: - Banner

    func showBanner(_ text: String, isError: Bool, autoClear: Bool = true) {
        bannerClearWorkItem?.cancel()
        statusBanner = (text, isError)
        guard autoClear else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.statusBanner = nil
        }
        bannerClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 5.0 : 3.2), execute: work)
    }

    func clearBanner() {
        bannerClearWorkItem?.cancel()
        statusBanner = nil
    }
}
