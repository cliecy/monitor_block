import Foundation

/// 菜单栏状态图标的展示内容（SF Symbol 名 + 悬停提示）。
///
/// 抽成可比较的值类型，是为了让 AppDelegate 只在内容真的变化时才写回
/// `NSStatusBarButton.image / toolTip`：每次写 `toolTip` AppKit 都会移除并重建该视图的
/// tooltip 跟踪区，写 `image` 还会让 variableLength 状态项重新布局。刷新（音频设备变化、
/// 显示器重配置、DDC 探测完成等）频繁触发时，若恰好发生在系统 tooltip 已弹出或待弹出期间，
/// NSToolTipManager 会丢失对应跟踪区、收不到 mouseExited，导致 tooltip 窗口残留在屏幕上。
public struct StatusBarPresentation: Equatable, Sendable {
    public let symbolName: String
    public let tooltip: String

    public init(symbolName: String, tooltip: String) {
        self.symbolName = symbolName
        self.tooltip = tooltip
    }

    public init(displays: [DisplayInfo]) {
        let externals = displays.filter { !$0.isBuiltin }
        let enabledCount = displays.filter(\.isEnabledForDisplay).count
        let mirroredCount = displays.filter { $0.usageMode.isMirrored }.count

        if externals.isEmpty {
            self.init(symbolName: "laptopcomputer", tooltip: "MonitorBlock：仅内置显示器")
        } else if mirroredCount > 0 {
            self.init(symbolName: "rectangle.on.rectangle", tooltip: "MonitorBlock：多屏镜像中（\(enabledCount) 块活跃）")
        } else if enabledCount > 1 {
            self.init(symbolName: "display.2", tooltip: "MonitorBlock：多屏拓展中（\(enabledCount) 块活跃）")
        } else if externals.contains(where: \.isEnabledForDisplay) {
            self.init(symbolName: "display", tooltip: "MonitorBlock：仅外接显示器使用中（内置屏已停用）")
        } else {
            self.init(symbolName: "laptopcomputer", tooltip: "MonitorBlock：外接显示器已停用")
        }
    }
}
