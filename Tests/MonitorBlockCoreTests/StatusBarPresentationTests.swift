import Testing
@testable import MonitorBlockCore

@Suite("StatusBarPresentation")
struct StatusBarPresentationTests {
    private func display(_ id: UInt32, builtin: Bool, active: Bool = true, main: Bool = false) -> DisplayInfo {
        DisplayInfo(id: id, uuid: "uuid-\(id)", name: "D\(id)", isBuiltin: builtin,
                    isActive: active, isOnline: true, width: 1920, height: 1080, isMain: main)
    }

    @Test("三屏拓展显示活跃数量")
    func extendedThreeDisplays() {
        let p = StatusBarPresentation(displays: [
            display(1, builtin: true, main: true), display(2, builtin: false), display(3, builtin: false)
        ])
        #expect(p.symbolName == "display.2")
        #expect(p.tooltip == "MonitorBlock：多屏拓展中（3 块活跃）")
    }

    @Test("相同显示器状态得到相等的展示值，刷新时不会重复写回 toolTip")
    func identicalInputsAreEqual() {
        let displays = [display(1, builtin: true, main: true), display(2, builtin: false)]
        #expect(StatusBarPresentation(displays: displays) == StatusBarPresentation(displays: displays))
    }

    @Test("活跃数量变化时展示值不同，需要更新")
    func changedCountDiffers() {
        let two = StatusBarPresentation(displays: [display(1, builtin: true, main: true), display(2, builtin: false)])
        let one = StatusBarPresentation(displays: [display(1, builtin: true, main: true), display(2, builtin: false, active: false)])
        #expect(two != one)
        #expect(one.tooltip == "MonitorBlock：外接显示器已停用")
    }

    @Test("仅内置屏")
    func builtinOnly() {
        #expect(StatusBarPresentation(displays: [display(1, builtin: true, main: true)]).tooltip == "MonitorBlock：仅内置显示器")
    }
}
