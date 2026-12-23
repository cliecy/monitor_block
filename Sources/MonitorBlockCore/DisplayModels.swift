import CoreGraphics
import Foundation

public enum DisplayUsageMode: Equatable, Sendable {
    case main
    case extended
    case mirrored(masterID: CGDirectDisplayID, masterUUID: String, masterName: String)
    case disabled

    public var isMirrored: Bool {
        if case .mirrored = self { return true }
        return false
    }

    public var isEnabled: Bool {
        self != .disabled
    }

    public var shortLabel: String {
        switch self {
        case .main: return "主屏幕"
        case .extended: return "拓展"
        case .mirrored: return "镜像中"
        case .disabled: return "已停用"
        }
    }
}

public struct DisplayInfo: Equatable, Identifiable, Sendable {
    public let id: CGDirectDisplayID
    public let uuid: String
    public let serialNumber: String?
    public let numericSerial: UInt32?
    public let vendorID: UInt32?
    public let modelID: UInt32?
    public let displayPortToken: String?
    public let name: String
    public let systemName: String
    public let customName: String?
    public let isBuiltin: Bool
    public let isActive: Bool
    public let isOnline: Bool
    public let originX: Int
    public let originY: Int
    public let width: Int
    public let height: Int
    public let isMain: Bool
    public let mirrorMasterID: CGDirectDisplayID?
    public let usageMode: DisplayUsageMode
    public let disabledByApp: Bool

    public init(
        id: CGDirectDisplayID,
        uuid: String,
        serialNumber: String? = nil,
        numericSerial: UInt32? = nil,
        vendorID: UInt32? = nil,
        modelID: UInt32? = nil,
        displayPortToken: String? = nil,
        name: String,
        systemName: String? = nil,
        customName: String? = nil,
        isBuiltin: Bool,
        isActive: Bool,
        isOnline: Bool,
        originX: Int = 0,
        originY: Int = 0,
        width: Int,
        height: Int,
        isMain: Bool = false,
        mirrorMasterID: CGDirectDisplayID? = nil,
        usageMode: DisplayUsageMode? = nil,
        disabledByApp: Bool = false
    ) {
        self.id = id
        self.uuid = uuid
        self.serialNumber = serialNumber
        self.numericSerial = numericSerial
        self.vendorID = vendorID
        self.modelID = modelID
        self.displayPortToken = displayPortToken
        self.name = name
        self.systemName = systemName ?? name
        self.customName = customName
        self.isBuiltin = isBuiltin
        self.isActive = isActive
        self.isOnline = isOnline
        self.originX = originX
        self.originY = originY
        self.width = width
        self.height = height
        self.isMain = isMain
        self.mirrorMasterID = mirrorMasterID
        if let usageMode {
            self.usageMode = usageMode
        } else if disabledByApp || (!isActive && mirrorMasterID == nil) {
            self.usageMode = .disabled
        } else if let masterID = mirrorMasterID {
            self.usageMode = .mirrored(masterID: masterID, masterUUID: "", masterName: "显示器 #\(masterID)")
        } else if isMain {
            self.usageMode = .main
        } else {
            self.usageMode = .extended
        }
        self.disabledByApp = disabledByApp
    }

    public var isEnabledForDisplay: Bool {
        usageMode.isEnabled
    }

    /// 拔掉所有实体屏后，WindowServer 可能只留下标识为 'unkn' / 'virt' 的虚拟主屏。
    var isVirtualPlaceholder: Bool {
        !isBuiltin && vendorID == 0x756E6B6E && modelID == 0x76697274
    }

    /// 实际接在这台 Mac 上：正在使用，或被本工具停用。合盖后的内置屏与系统虚拟屏不算。
    public var isConnected: Bool {
        (isEnabledForDisplay || disabledByApp) && !isVirtualPlaceholder
    }

    public var isIndependentActive: Bool {
        usageMode == .main || usageMode == .extended
    }

    public var resolutionText: String? {
        guard width > 0, height > 0 else { return nil }
        return "\(width)×\(height)"
    }
}

/// 单个显示器在逻辑坐标系中的位置与尺寸（以 UUID 作为跨重启稳定标识）
public struct DisplayPlacement: Codable, Equatable, Identifiable, Sendable {
    public var id: String { uuid }
    public let uuid: String
    public var name: String
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var isMain: Bool

    public init(
        uuid: String,
        name: String,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        isMain: Bool
    ) {
        self.uuid = uuid
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.isMain = isMain
    }
}

/// 场景中一台显示器的状态。
public struct SceneDisplay: Codable, Equatable, Identifiable, Sendable {
    public var id: String { uuid }
    public let uuid: String
    public var name: String
    public var isOn: Bool
    /// 镜像源显示器的 UUID；nil 表示独立显示。
    public var mirrorOf: String?
    /// 外接屏硬件亮度（0–100）；读不到时为 nil，应用场景时不改亮度。
    public var brightness: Int?

    public init(uuid: String, name: String, isOn: Bool, mirrorOf: String? = nil, brightness: Int? = nil) {
        self.uuid = uuid
        self.name = name
        self.isOn = isOn
        self.mirrorOf = mirrorOf
        self.brightness = brightness
    }
}

/// 场景的声音输出设备（以跨重启稳定的 CoreAudio UID 识别）。
public struct SceneAudioOutput: Codable, Equatable, Sendable {
    public let uid: String
    public var name: String

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

/// 命名场景。由 1.x 的布局预设扩展而来，仍存于 state.json 的 `presets`；
/// 旧预设没有 `displays`，应用时只恢复排列与主屏，和升级前一致。
public struct LayoutPreset: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var placements: [DisplayPlacement]
    public var displays: [SceneDisplay]?
    public var audioOutput: SceneAudioOutput?
    /// 恰好连接这组显示器时自动应用。
    public var appliesAutomatically: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        placements: [DisplayPlacement],
        displays: [SceneDisplay]? = nil,
        audioOutput: SceneAudioOutput? = nil,
        appliesAutomatically: Bool = false
    ) {
        self.id = id
        self.name = name
        self.placements = placements
        self.displays = displays
        self.audioOutput = audioOutput
        self.appliesAutomatically = appliesAutomatically
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        placements = try container.decode([DisplayPlacement].self, forKey: .placements)
        displays = try container.decodeIfPresent([SceneDisplay].self, forKey: .displays)
        audioOutput = try container.decodeIfPresent(SceneAudioOutput.self, forKey: .audioOutput)
        appliesAutomatically = try container.decodeIfPresent(Bool.self, forKey: .appliesAutomatically) ?? false
    }

    /// 场景对应的整组显示器，包括场景中关闭的屏幕。
    public var displayUUIDs: Set<String> {
        Set(displays?.map(\.uuid) ?? placements.map(\.uuid))
    }
}

/// 关闭某块显示器后自动应用的布局规则
public struct DisableLayoutRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String { targetDisplayUUID }
    public let targetDisplayUUID: String
    public var targetDisplayName: String
    public var layoutOnDisable: [DisplayPlacement]
    public var restorePreviousOnEnable: Bool

    public init(
        targetDisplayUUID: String,
        targetDisplayName: String,
        layoutOnDisable: [DisplayPlacement],
        restorePreviousOnEnable: Bool = true
    ) {
        self.targetDisplayUUID = targetDisplayUUID
        self.targetDisplayName = targetDisplayName
        self.layoutOnDisable = layoutOnDisable
        self.restorePreviousOnEnable = restorePreviousOnEnable
    }
}

public enum MonitorBlockError: Error, LocalizedError, Equatable, Sendable {
    case privateAPINotAvailable
    case displayNotFound(CGDirectDisplayID)
    case displayUUIDNotFound(String)
    case cannotDisableLastActiveDisplay
    case cannotDisableBuiltinDisplay
    case cannotMirrorDisplayToItself
    case cannotUnsetOnlyMainDisplay
    case invalidMirrorMaster(CGDirectDisplayID)
    case presetNotFound(UUID)
    case noMatchingActiveDisplaysForLayout
    case configurationFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .privateAPINotAvailable:
            return "当前 macOS 系统不支持 CGSConfigureDisplayEnabled 私有显示控制接口，无法软断开显示器。"
        case .displayNotFound(let id):
            return "未找到指定的显示器（ID: \(id)），可能已被拔出。"
        case .displayUUIDNotFound(let uuid):
            return "未找到指定的活跃显示器（UUID: \(uuid)）。"
        case .cannotDisableLastActiveDisplay:
            return "无法停用最后一块活跃屏幕，已自动拦截以防止全黑锁死。"
        case .cannotDisableBuiltinDisplay:
            return "为防止误操作，当前不允许停用内置显示器。"
        case .cannotMirrorDisplayToItself:
            return "不能将显示器镜像到它自身。"
        case .cannotUnsetOnlyMainDisplay:
            return "当前只有一块独立活跃屏幕，无法取消其主屏幕身份。"
        case .invalidMirrorMaster(let id):
            return "所选镜像源屏幕（ID: \(id)）当前不可用或已停用。"
        case .presetNotFound:
            return "未找到指定的场景。"
        case .noMatchingActiveDisplaysForLayout:
            return "场景中的显示器都未连接，未做任何更改。"
        case .configurationFailed(let code):
            return "修改显示器配置失败（CoreGraphics 错误码: \(code)）。"
        }
    }
}
