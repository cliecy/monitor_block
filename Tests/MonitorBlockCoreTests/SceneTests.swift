import CoreGraphics
import Foundation
import Testing
@testable import MonitorBlockCore

/// 模拟一张桌子：停用的屏幕会从系统列表消失，重新开启可能要过一会儿才上线，任何一步之间都可以拔线。
private final class DeskBackend: DisplayBackend {
    struct Screen {
        let id: CGDirectDisplayID
        let uuid: String
        var isBuiltin = false
        var isOn = true
        var isPlugged = true
        var mirrors: CGDirectDisplayID?
        var x = 0
        var y = 0
        var isMain = false
        var wakesAfterReads = 0
    }

    enum Operation: Equatable {
        case power(CGDirectDisplayID, Bool)
        case mirror(CGDirectDisplayID, CGDirectDisplayID?)
        case layout([CGDirectDisplayID: [Int]])
    }

    var screens: [Screen]
    var operations: [Operation] = []
    var options: [CGConfigureOption] = []
    /// 每次操作完成后调用，用来模拟应用场景途中拔线
    var afterOperation: ((Operation) -> Void)?
    var enableDelayReads = 0
    var rejectsPower: Set<CGDirectDisplayID> = []
    let isPrivateAPIAvailable = true

    init(_ screens: [Screen]) { self.screens = screens }

    func fetchDisplays() -> [RawDisplaySnapshot] {
        let result = screens.filter { $0.isPlugged && $0.isOn && $0.wakesAfterReads == 0 }.map {
            RawDisplaySnapshot(
                id: $0.id, uuid: $0.uuid, name: $0.uuid, isBuiltin: $0.isBuiltin, isActive: $0.mirrors == nil,
                isOnline: true, originX: $0.x, originY: $0.y, width: 1000, height: 1000,
                isMain: $0.isMain && $0.mirrors == nil, mirrorMasterID: $0.mirrors
            )
        }
        for index in screens.indices where screens[index].wakesAfterReads > 0 {
            screens[index].wakesAfterReads -= 1
        }
        return result
    }

    private func finish(_ operation: Operation, _ option: CGConfigureOption) {
        operations.append(operation)
        options.append(option)
        afterOperation?(operation)
    }

    private func index(_ id: CGDirectDisplayID) throws -> Int {
        guard let index = screens.firstIndex(where: { $0.id == id && $0.isPlugged }) else {
            throw MonitorBlockError.configurationFailed(1001)
        }
        return index
    }

    func setDisplayEnabled(_ displayID: CGDirectDisplayID, enabled: Bool, option: CGConfigureOption) throws {
        let index = try index(displayID)
        if rejectsPower.contains(displayID) { throw MonitorBlockError.configurationFailed(1000) }
        screens[index].isOn = enabled
        screens[index].wakesAfterReads = enabled ? enableDelayReads : 0
        if !enabled, screens[index].isMain {
            screens[index].isMain = false
            if let next = screens.firstIndex(where: { $0.isOn && $0.isPlugged && $0.mirrors == nil }) {
                screens[next].isMain = true
            }
        }
        finish(.power(displayID, enabled), option)
    }

    func applyLayout(_ updates: [DisplayOriginUpdate], option: CGConfigureOption) throws {
        for update in updates {
            let index = try index(update.displayID)
            screens[index].x = Int(update.x)
            screens[index].y = Int(update.y)
        }
        for index in screens.indices where screens[index].isOn {
            screens[index].isMain = updates.contains { $0.displayID == screens[index].id && $0.x == 0 && $0.y == 0 }
        }
        finish(.layout(Dictionary(uniqueKeysWithValues: updates.map { ($0.displayID, [Int($0.x), Int($0.y)]) })), option)
    }

    func setMirroring(displayID: CGDirectDisplayID, masterID: CGDirectDisplayID?, option: CGConfigureOption) throws {
        screens[try index(displayID)].mirrors = masterID
        finish(.mirror(displayID, masterID), option)
    }

    func startObservingReconfiguration(_ handler: @escaping @Sendable () -> Void) {}
    func stopObservingReconfiguration() {}

    func setPlugged(_ plugged: Bool, _ ids: CGDirectDisplayID...) {
        for index in screens.indices where ids.contains(screens[index].id) {
            screens[index].isPlugged = plugged
            screens[index].isMain = false
            // 重新接上的屏幕总是亮的
            if plugged { screens[index].isOn = true }
        }
        if !screens.contains(where: { $0.isPlugged && $0.isOn && $0.isMain }),
           let next = screens.firstIndex(where: { $0.isPlugged && $0.isOn }) {
            screens[next].isMain = true
        }
    }

    var lit: Set<String> {
        Set(screens.filter { $0.isPlugged && $0.isOn }.map(\.uuid))
    }
}

private func desk() -> DeskBackend {
    DeskBackend([
        .init(id: 1, uuid: "内置", isBuiltin: true, isMain: true),
        .init(id: 2, uuid: "左屏", x: 1000),
        .init(id: 3, uuid: "右屏", x: 2000)
    ])
}

private func placement(_ uuid: String, _ x: Int, main: Bool = false) -> DisplayPlacement {
    DisplayPlacement(uuid: uuid, name: uuid, x: x, y: 0, width: 1000, height: 1000, isMain: main)
}

/// 「办公桌」：关内置屏，左屏为主屏，右屏在其右侧
private func officeScene(automatic: Bool = false) -> LayoutPreset {
    LayoutPreset(
        name: "办公桌",
        placements: [placement("左屏", 0, main: true), placement("右屏", 1000)],
        displays: [
            .init(uuid: "内置", name: "内置", isOn: false),
            .init(uuid: "左屏", name: "左屏", isOn: true),
            .init(uuid: "右屏", name: "右屏", isOn: true)
        ],
        appliesAutomatically: automatic
    )
}

private func manager(_ backend: DeskBackend, _ presets: [LayoutPreset] = []) -> DisplayManager {
    DisplayManager(backend: backend, store: InMemoryStateStore(initial: PersistedAppState(presets: presets)))
}

@Suite("场景")
@MainActor
struct SceneTests {
    @Test("保存后打乱，一次应用即恢复开关、主屏、排列与镜像")
    func roundTrip() async throws {
        let backend = desk()
        let manager = manager(backend)
        try manager.setMirrorDisplay(id: 3, masterID: 2)
        try manager.setAsMainDisplay(id: 2)
        try manager.setDisplay(id: 1, enabled: false)
        let scene = manager.savePreset(name: " 演示 ")
        #expect(scene.name == "演示")
        #expect(scene.displays == [
            .init(uuid: "内置", name: "内置", isOn: false),
            .init(uuid: "左屏", name: "左屏", isOn: true),
            .init(uuid: "右屏", name: "右屏", isOn: true, mirrorOf: "左屏")
        ])

        try manager.stopAllMirroring()
        try manager.setDisplay(id: 1, enabled: true)
        try manager.setAsMainDisplay(id: 1)
        try manager.setDisplay(id: 2, enabled: false)

        #expect(!DisplayManager.isCurrent(scene, on: manager.listDisplays(includeBuiltin: true)))
        let report = try await manager.applyScene(id: scene.id, pause: {})
        #expect(report.isComplete)
        #expect(DisplayManager.isCurrent(scene, on: manager.listDisplays(includeBuiltin: true)))
        #expect(report.message == "已切换到场景「演示」")
        #expect(backend.lit == ["左屏", "右屏"])
        #expect(backend.screens[2].mirrors == 2)
        #expect(backend.screens[1].isMain)
        #expect(backend.options.allSatisfy { $0 == .forSession })
    }

    @Test("先开启并等到上线，最后才关闭；全程至少亮着一块屏")
    func enablesBeforeDisabling() async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        try manager.setDisplay(id: 2, enabled: false)
        try manager.setDisplay(id: 3, enabled: false)
        backend.operations = []
        backend.enableDelayReads = 6
        backend.afterOperation = { [unowned backend] _ in #expect(!backend.lit.isEmpty) }

        let report = try await manager.applyScene(id: scene.id, pause: {})
        #expect(report.isComplete)
        #expect(Array(backend.operations.prefix(3)) == [.power(2, true), .power(3, true), .power(1, false)])
        #expect(backend.lit == ["左屏", "右屏"])
    }

    @Test("需要的屏幕迟迟不上线时不关闭现有屏幕，并如实说明")
    func keepsScreensWhenNothingComesUp() async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        try manager.setDisplay(id: 2, enabled: false)
        try manager.setDisplay(id: 3, enabled: false)
        backend.enableDelayReads = 10_000

        let report = try await manager.applyScene(id: scene.id, pause: {})
        #expect(backend.lit.contains("内置"))
        #expect(!backend.operations.contains(.power(1, false)))
        #expect(report.keptOn == ["内置"])
        #expect(report.missing == ["左屏", "右屏"])
    }

    @Test("缺少部分显示器时应用其余部分并说明缺了哪台")
    func partialScene() async throws {
        let backend = desk()
        backend.setPlugged(false, 3)
        let scene = officeScene()
        let manager = manager(backend, [scene])

        let report = try await manager.applyScene(id: scene.id, pause: {})
        #expect(backend.lit == ["左屏"])
        #expect(backend.screens[1].isMain)
        #expect(report.message == "已切换到场景「办公桌」，但「右屏」未连接")
    }

    @Test("场景中的屏幕一块都没接时不做任何改动")
    func absentSceneChangesNothing() async throws {
        let backend = desk()
        backend.setPlugged(false, 2, 3)
        let scene = officeScene()
        let manager = manager(backend, [scene])
        await #expect(throws: MonitorBlockError.noMatchingActiveDisplaysForLayout) {
            try await manager.applyScene(id: scene.id, pause: {})
        }
        #expect(backend.operations.isEmpty)
    }

    @Test("应用途中拔掉全部外接屏：无论拔在哪一步，内置屏最终都亮着", arguments: 0..<4)
    func unplugDuringApply(step: Int) async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        try manager.setDisplay(id: 2, enabled: false)
        backend.operations = []
        var remaining = step
        var unplugged = false
        backend.afterOperation = { [unowned backend] _ in
            if remaining == 0, !unplugged {
                unplugged = true
                backend.setPlugged(false, 2, 3)
            }
            remaining -= 1
        }

        _ = try await manager.applyScene(id: scene.id, pause: {})
        if !unplugged { backend.setPlugged(false, 2, 3) }
        manager.ensureBuiltinActiveIfNoExternalActive()
        #expect(backend.lit == ["内置"])
    }

    @Test("关闭内置屏的瞬间拔掉外接屏，场景自身就会恢复内置屏并说明")
    func unplugRightAfterBuiltinOff() async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        backend.afterOperation = { [unowned backend] operation in
            if operation == .power(1, false) { backend.setPlugged(false, 2, 3) }
        }
        let report = try await manager.applyScene(id: scene.id, pause: {})
        #expect(backend.lit == ["内置"])
        #expect(report.keptOn == ["内置"])
        #expect(report.missing == ["左屏", "右屏"])
    }

    @Test("等待上线时用户手动操作，场景立即停下，不再改动屏幕")
    func manualChangeStopsScene() async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        try manager.setDisplay(id: 2, enabled: false)
        backend.operations = []
        backend.enableDelayReads = 10_000

        let report = try await manager.applyScene(id: scene.id, pause: { manager.cancelSceneInProgress() })
        #expect(report.wasSuperseded)
        #expect(backend.operations == [.power(2, true)])
    }

    @Test("系统拒绝开关时其余部分照常恢复，并说明失败的屏幕")
    func rejectedPower() async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        try manager.setDisplay(id: 3, enabled: false)
        backend.rejectsPower = [3]
        let report = try await manager.applyScene(id: scene.id, pause: {})
        #expect(report.failed == ["右屏"])
        #expect(backend.lit == ["左屏"])
    }

    @Test("镜像源没接时保持该屏独立显示，不镜像到别的屏")
    func missingMirrorMaster() async throws {
        let backend = desk()
        backend.setPlugged(false, 2)
        let scene = LayoutPreset(name: "演示", placements: [placement("左屏", 0, main: true)], displays: [
            .init(uuid: "左屏", name: "左屏", isOn: true),
            .init(uuid: "右屏", name: "右屏", isOn: true, mirrorOf: "左屏")
        ])
        let manager = manager(backend, [scene])
        let report = try await manager.applyScene(id: scene.id, pause: {})
        #expect(backend.operations.isEmpty)
        #expect(report.missing == ["左屏"])
        #expect(report.failed == ["右屏"])
    }

    @Test("应用场景时排列以场景为准，不触发「关闭后」规则；之后手动开关不会被旧布局覆盖")
    func sceneWinsOverDisableRules() async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        manager.saveDisableRule(DisableLayoutRule(
            targetDisplayUUID: "内置", targetDisplayName: "内置",
            layoutOnDisable: [placement("右屏", 0, main: true), placement("左屏", 1000)]
        ))
        _ = try await manager.applyScene(id: scene.id, pause: {})
        // 内置屏关闭后左屏已是主屏且右屏在其右侧，无需再排列；规则若触发会把右屏设为主屏
        #expect(backend.operations == [.power(1, false)])
        #expect(backend.screens[1].isMain)

        try manager.setDisplay(id: 1, enabled: true)
        #expect(backend.screens[1].isMain)

        // 手动关闭时规则照常生效
        try manager.setDisplay(id: 1, enabled: false)
        #expect(backend.screens[2].isMain)
    }

    @Test("已经处于场景状态时再次应用不会重新配置屏幕")
    func reapplyIsQuiet() async throws {
        let backend = desk()
        let scene = officeScene()
        let manager = manager(backend, [scene])
        _ = try await manager.applyScene(id: scene.id, pause: {})
        backend.operations = []
        #expect(try await manager.applyScene(id: scene.id, pause: {}).isComplete)
        #expect(backend.operations.isEmpty)
    }

    @Test("1.x 的布局预设原样读入，应用时只恢复排列；同名保存后升级为完整场景")
    func legacyPreset() async throws {
        let json = """
        {"presets":[{"id":"7C0B7A8E-6C0E-4C53-9C53-0D1C0C1D2E3F","name":"办公三屏","placements":[
          {"uuid":"内置","name":"内置","x":0,"y":0,"width":1000,"height":1000,"isMain":true},
          {"uuid":"左屏","name":"左屏","x":-1000,"y":0,"width":1000,"height":1000,"isMain":false},
          {"uuid":"家里","name":"家里","x":1000,"y":0,"width":1000,"height":1000,"isMain":false}]}]}
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)
        let backend = desk()
        let manager = DisplayManager(backend: backend, store: FileStateStore(fileURL: url))
        let legacy = try #require(manager.listPresets().first)
        #expect(legacy.displays == nil)
        #expect(!legacy.appliesAutomatically)

        let report = try await manager.applyScene(id: legacy.id, pause: {})
        #expect(backend.operations == [.layout([1: [0, 0], 2: [-1000, 0]])])
        #expect(report.missing == ["家里"])

        let saved = manager.savePreset(name: "办公三屏", brightness: ["左屏": 40], audioOutput: .init(uid: "A", name: "音箱"))
        #expect(saved.id == legacy.id)
        manager.setPreset(id: saved.id, appliesAutomatically: true)
        let reloaded = DisplayManager(backend: backend, store: FileStateStore(fileURL: url)).listPresets()
        #expect(reloaded == manager.listPresets())
        #expect(reloaded.first?.displays?.first { $0.uuid == "左屏" }?.brightness == 40)
        #expect(reloaded.first?.audioOutput?.name == "音箱")
        #expect(reloaded.first?.appliesAutomatically == true)
    }

    @Test("未命名场景不会覆盖已有场景")
    func unnamedScenes() {
        let manager = manager(desk())
        let first = manager.savePreset(name: "")
        manager.savePreset(name: "")
        manager.deletePreset(id: first.id)
        manager.savePreset(name: "")
        #expect(manager.listPresets().count == 2)
    }

    @Test("Mac mini 上唯一亮着的外接屏被拔掉时，点亮被停用的另一台")
    func fallbackToDisabledExternal() throws {
        let backend = DeskBackend([.init(id: 2, uuid: "左屏", isMain: true), .init(id: 3, uuid: "右屏", x: 1000)])
        let manager = manager(backend)
        try manager.setDisplay(id: 3, enabled: false)
        backend.setPlugged(false, 2)

        // 屏幕睡眠时外接屏会暂时离线，不能当成拔线
        manager.areScreensAsleep = true
        manager.ensureBuiltinActiveIfNoExternalActive()
        #expect(backend.lit.isEmpty)
        manager.areScreensAsleep = false
        manager.ensureBuiltinActiveIfNoExternalActive()
        #expect(backend.lit == ["右屏"])
    }

    @Test("停用的屏幕换了 displayID 重新上线后，不再多出一张已停用的重复卡片")
    func reconnectedUnderNewID() throws {
        let backend = desk()
        let manager = manager(backend)
        try manager.setDisplay(id: 2, enabled: false)
        backend.screens[1] = .init(id: 9, uuid: "左屏", x: 1000)
        let left = manager.listDisplays(includeBuiltin: true).filter { $0.uuid == "左屏" }
        #expect(left.map(\.id) == [9])
        #expect(left.first?.isEnabledForDisplay == true)
    }

    @Test("displayID 分给另一台显示器后，不沿用旧显示器的停用标记")
    func reusedDisplayID() throws {
        let backend = desk()
        let manager = manager(backend)
        try manager.setDisplay(id: 2, enabled: false)
        backend.screens[1] = .init(id: 2, uuid: "新屏", mirrors: nil, x: 1000)
        #expect(Set(manager.listDisplays(includeBuiltin: true).map(\.uuid)) == ["内置", "新屏", "右屏"])
    }
}

/// 把自动场景接到模拟的桌子和时钟上，像真实应用一样把每次配置变化都回报给它。
@MainActor
private final class AutomationRig {
    let backend: DeskBackend
    let manager: DisplayManager
    var automation: SceneAutomation!
    var time = Date(timeIntervalSince1970: 0)
    var queue: [(due: Date, item: DispatchWorkItem)] = []
    var applied: [LayoutPreset] = []

    init(_ backend: DeskBackend, _ presets: [LayoutPreset]) {
        self.backend = backend
        manager = DisplayManager(
            backend: backend, store: InMemoryStateStore(initial: PersistedAppState(presets: presets))
        )
        automation = SceneAutomation(manager: manager, now: { [unowned self] in time }, enqueue: { [unowned self] delay, item in
            queue.append((time.addingTimeInterval(delay), item))
        }, apply: { [unowned self] in applied.append($0) })
        backend.afterOperation = { [unowned self] _ in
            MainActor.assumeIsolated { automation.displaysDidChange() }
        }
    }

    /// 让时间前进，执行到期的判断，并真正应用选中的场景
    func advance(_ seconds: Double = 3) async throws {
        time.addTimeInterval(seconds)
        while let index = queue.firstIndex(where: { $0.due <= time }) {
            let before = applied.count
            queue.remove(at: index).item.perform()
            if applied.count > before, let scene = applied.last {
                automation.sceneWillApply()
                _ = try await manager.applyScene(id: scene.id, pause: {})
                automation.sceneDidApply()
            }
            #expect(applied.count < 20, "自动场景陷入循环")
        }
    }

    func plug(_ plugged: Bool, _ ids: CGDirectDisplayID...) {
        for id in ids { backend.setPlugged(plugged, id) }
        manager.ensureBuiltinActiveIfNoExternalActive()
        automation.displaysDidChange()
    }

    func byHand(_ change: (DisplayManager) throws -> Void) rethrows {
        try change(manager)
        automation.userDidChangeDisplays()
    }
}

@Suite("自动场景")
@MainActor
struct SceneAutomationTests {
    private func undockedRig(automatic: Bool = true) -> AutomationRig {
        let backend = desk()
        backend.setPlugged(false, 2, 3)
        return AutomationRig(backend, [officeScene(automatic: automatic)])
    }

    @Test("接上那一组显示器时应用一次，自己造成的变化不会再次触发")
    func docking() async throws {
        let rig = undockedRig()
        rig.plug(true, 2)
        try await rig.advance(1)
        rig.plug(true, 3)
        try await rig.advance()
        #expect(rig.backend.lit == ["左屏", "右屏"])
        for _ in 0..<5 {
            rig.automation.displaysDidChange()
            try await rig.advance(30)
        }
        #expect(rig.applied.count == 1)
    }

    @Test("默认关闭：未开启自动应用的场景不会自己切换")
    func offByDefault() async throws {
        #expect(!LayoutPreset(name: "", placements: []).appliesAutomatically)
        let rig = undockedRig(automatic: false)
        rig.plug(true, 2, 3)
        try await rig.advance()
        #expect(rig.applied.isEmpty)
    }

    @Test("只差一台或多出一台都不应用")
    func requiresExactSet() async throws {
        let rig = undockedRig()
        rig.plug(true, 2)
        try await rig.advance()
        #expect(rig.applied.isEmpty)

        let extra = desk()
        extra.screens.append(.init(id: 4, uuid: "投影仪", x: 3000))
        extra.setPlugged(false, 4, 3)
        let other = AutomationRig(extra, [officeScene(automatic: true)])
        other.plug(true, 3, 4)
        try await other.advance()
        #expect(other.applied.isEmpty)
    }

    @Test("启动时已经接好的显示器不会触发")
    func launchIsQuiet() async throws {
        let rig = AutomationRig(desk(), [officeScene(automatic: true)])
        rig.automation.displaysDidChange()
        try await rig.advance()
        #expect(rig.applied.isEmpty)
    }

    @Test("手动改动保持不变，直到这组显示器再次变化")
    func manualChangeStays() async throws {
        let rig = undockedRig()
        rig.plug(true, 2, 3)
        try await rig.advance()

        try rig.byHand { try $0.setDisplay(id: 1, enabled: true) }
        try rig.byHand { try $0.setDisplay(id: 3, enabled: false) }
        rig.automation.displaysDidChange()
        try await rig.advance(60)
        #expect(rig.applied.count == 1)
        #expect(rig.backend.lit == ["内置", "左屏"])

        rig.plug(false, 2, 3)
        try await rig.advance()
        rig.plug(true, 2, 3)
        try await rig.advance()
        #expect(rig.applied.count == 2)
        #expect(rig.backend.lit == ["左屏", "右屏"])
    }

    @Test("刚接上就手动操作，自动场景不再插手")
    func manualChangeBeforeSettling() async throws {
        let rig = undockedRig()
        rig.plug(true, 2, 3)
        try rig.byHand { try $0.setAsMainDisplay(id: 3) }
        rig.automation.displaysDidChange()
        try await rig.advance()
        #expect(rig.applied.isEmpty)
        #expect(rig.backend.screens[2].isMain)
    }

    @Test("手动重新开启、过几秒才上线的屏幕不算重新连接")
    func slowManualEnable() async throws {
        let rig = AutomationRig(desk(), [officeScene(automatic: true)])
        try rig.byHand { try $0.setDisplay(id: 3, enabled: false) }
        rig.backend.enableDelayReads = 8
        try rig.byHand { try $0.setDisplay(id: 3, enabled: true) }
        for _ in 0..<12 {
            rig.automation.displaysDidChange()
            try await rig.advance()
        }
        #expect(rig.backend.lit.count == 3)
        #expect(rig.applied.isEmpty)
    }

    @Test("唯一的外接屏停用后拔走再接回，算作重新连接")
    func replugDisabledDisplay() async throws {
        let backend = DeskBackend([.init(id: 1, uuid: "内置", isBuiltin: true, isMain: true), .init(id: 2, uuid: "左屏", x: 1000)])
        let scene = LayoutPreset(name: "家", placements: [placement("左屏", 0, main: true), placement("内置", 1000)], displays: [
            .init(uuid: "内置", name: "内置", isOn: true), .init(uuid: "左屏", name: "左屏", isOn: true)
        ], appliesAutomatically: true)
        let rig = AutomationRig(backend, [scene])
        try rig.byHand { try $0.setDisplay(id: 2, enabled: false) }
        rig.plug(false, 2)
        try await rig.advance()
        #expect(rig.applied.isEmpty)
        rig.plug(true, 2)
        try await rig.advance()
        #expect(rig.applied.count == 1)
    }

    @Test("睡眠与唤醒时外接屏短暂离线不算变化，睡眠中换了桌子则在唤醒后应用")
    func sleepAndWake() async throws {
        let rig = AutomationRig(desk(), [officeScene(automatic: true)])
        rig.automation.screensDidSleep()
        rig.plug(false, 2, 3)
        try await rig.advance(600)
        rig.automation.screensDidWake()
        rig.automation.displaysDidChange()
        try await rig.advance(3)
        rig.plug(true, 2, 3)
        try await rig.advance(10)
        #expect(rig.applied.isEmpty)

        let moved = undockedRig()
        moved.automation.screensDidSleep()
        moved.plug(true, 2, 3)
        moved.automation.screensDidWake()
        try await moved.advance(10)
        #expect(moved.applied.count == 1)
    }

    @Test("应用途中真的拔线，拔线后的那组显示器仍会得到处理")
    func unplugWhileApplying() async throws {
        let backend = desk()
        backend.setPlugged(false, 2, 3)
        let single = LayoutPreset(name: "只剩左屏", placements: [placement("左屏", 0, main: true)], displays: [
            .init(uuid: "内置", name: "内置", isOn: false), .init(uuid: "左屏", name: "左屏", isOn: true)
        ], appliesAutomatically: true)
        let rig = AutomationRig(backend, [officeScene(automatic: true), single])
        rig.plug(true, 2, 3)
        let notify = backend.afterOperation
        backend.afterOperation = { operation in
            if operation == .power(1, false), backend.screens[2].isPlugged { backend.setPlugged(false, 3) }
            notify?(operation)
        }
        try await rig.advance()
        try await rig.advance()
        #expect(rig.applied.map(\.name) == ["办公桌", "只剩左屏"])
        #expect(backend.lit == ["左屏"])
    }

    @Test("同一组显示器只保留一个自动场景")
    func oneAutomaticScenePerSet() {
        let manager = DisplayManager(backend: desk(), store: InMemoryStateStore())
        let work = manager.savePreset(name: "办公")
        let film = manager.savePreset(name: "电影")
        manager.setPreset(id: work.id, appliesAutomatically: true)
        manager.setPreset(id: film.id, appliesAutomatically: true)
        #expect(manager.listPresets().filter(\.appliesAutomatically).map(\.name) == ["电影"])
        // 更新场景内容时保留自动应用设置
        #expect(manager.savePreset(name: "电影").appliesAutomatically)
    }
}
