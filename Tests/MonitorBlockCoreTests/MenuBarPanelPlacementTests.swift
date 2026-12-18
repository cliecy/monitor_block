import CoreGraphics
import Foundation
import Testing
@testable import MonitorBlockCore

@Suite("MenuBarPanelPlacement")
struct MenuBarPanelPlacementTests {
    // 主屏 1920x1080（点），菜单栏 25pt，无 Dock 占位
    private let mainFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let mainVisible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
    private let panelSize = CGSize(width: 430, height: 520)
    private let margin = MenuBarPanelPlacement.defaultScreenMargin

    private func button(atMidX midX: CGFloat, screenTop: CGFloat = 1080) -> CGRect {
        CGRect(x: midX - 12, y: screenTop - 24, width: 24, height: 24)
    }

    private func assertInside(_ rect: CGRect, _ visible: CGRect) {
        #expect(rect.minX >= visible.minX + margin)
        #expect(rect.maxX <= visible.maxX - margin)
        #expect(rect.minY >= visible.minY)
        #expect(rect.maxY <= visible.maxY)
    }

    @Test("状态项靠近右边缘：面板向左平移，完整留在屏幕内")
    func nearRightEdge() {
        // 按钮中心距右边缘 145pt：居中时右侧会越界约 70pt
        let anchor = button(atMidX: 1920 - 145)
        let f = MenuBarPanelPlacement.frame(panelSize: panelSize, anchorRect: anchor, visibleFrame: mainVisible)
        assertInside(f, mainVisible)
        #expect(f.maxX == 1920 - margin)
        #expect(f.size == panelSize)
        // 面板仍覆盖按钮正下方
        #expect(f.minX <= anchor.midX && anchor.midX <= f.maxX)
    }

    @Test("状态项靠近左边缘：面板向右平移")
    func nearLeftEdge() {
        let anchor = button(atMidX: 60)
        let f = MenuBarPanelPlacement.frame(panelSize: panelSize, anchorRect: anchor, visibleFrame: mainVisible)
        assertInside(f, mainVisible)
        #expect(f.minX == margin)
    }

    @Test("状态项在中间：面板以按钮为中心、顶部贴在按钮下方")
    func centered() {
        let anchor = button(atMidX: 960)
        let f = MenuBarPanelPlacement.frame(panelSize: panelSize, anchorRect: anchor, visibleFrame: mainVisible)
        assertInside(f, mainVisible)
        #expect(f.midX == anchor.midX)
        #expect(f.maxY == anchor.minY - MenuBarPanelPlacement.defaultGap)
    }

    @Test("多显示器：右侧相邻竖屏时，面板不越过主屏右边缘")
    func multiMonitorNeighbourToTheRight() {
        // 右侧竖放 1080x1920 的屏幕，顶部高于主屏
        let portraitFrame = CGRect(x: 1920, y: -420, width: 1080, height: 1920)
        let portraitVisible = CGRect(x: 1920, y: -420, width: 1080, height: 1895)
        let anchor = button(atMidX: 1920 - 145)
        let screens = [(frame: portraitFrame, visibleFrame: portraitVisible), (frame: mainFrame, visibleFrame: mainVisible)]

        let visible = MenuBarPanelPlacement.visibleFrame(containing: anchor, screens: screens)
        #expect(visible == mainVisible)

        let f = MenuBarPanelPlacement.frame(panelSize: panelSize, anchorRect: anchor, visibleFrame: visible!)
        assertInside(f, mainVisible)
        #expect(f.intersection(portraitFrame).isEmpty || f.intersection(portraitFrame).width == 0)
    }

    @Test("多显示器：状态项在右侧屏的菜单栏上时，使用该屏的可见区域")
    func anchorOnSecondaryScreen() {
        let rightFrame = CGRect(x: 1920, y: 0, width: 1440, height: 900)
        let rightVisible = CGRect(x: 1920, y: 0, width: 1440, height: 875)
        let anchor = button(atMidX: 1920 + 1440 - 30, screenTop: 900)
        let visible = MenuBarPanelPlacement.visibleFrame(
            containing: anchor,
            screens: [(frame: mainFrame, visibleFrame: mainVisible), (frame: rightFrame, visibleFrame: rightVisible)]
        )
        #expect(visible == rightVisible)
        let f = MenuBarPanelPlacement.frame(panelSize: panelSize, anchorRect: anchor, visibleFrame: rightVisible)
        assertInside(f, rightVisible)
        #expect(f.maxX == rightVisible.maxX - margin)
    }

    @Test("面板比屏幕还高时优先保留顶部")
    func tallerThanScreen() {
        let small = CGRect(x: 0, y: 0, width: 1280, height: 400)
        let anchor = button(atMidX: 640, screenTop: 400)
        let f = MenuBarPanelPlacement.frame(panelSize: panelSize, anchorRect: anchor, visibleFrame: small)
        #expect(f.maxY == small.maxY)
    }
}

@Suite("StatusItemPositionMigration")
struct StatusItemPositionMigrationTests {
    private let newName = "MonitorBlockStatusItem"

    private func freshDefaults() -> (UserDefaults, String) {
        let suite = "MonitorBlockTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    @Test("新键不存在时复制旧的 Item-0 位置")
    func copiesLegacyPosition() {
        let (d, suite) = freshDefaults()
        defer { d.removePersistentDomain(forName: suite) }
        d.set(400.0, forKey: "NSStatusItem Preferred Position Item-0")

        let migrated = StatusItemPositionMigration.migrate(defaults: d, to: newName)

        #expect(migrated == ["NSStatusItem Preferred Position MonitorBlockStatusItem"])
        #expect(d.double(forKey: StatusItemPositionMigration.preferredPositionKey(for: newName)) == 400)
        // 旧键保留，便于回退旧版本
        #expect(d.double(forKey: "NSStatusItem Preferred Position Item-0") == 400)
    }

    @Test("新键已存在时不覆盖")
    func doesNotOverwriteExisting() {
        let (d, suite) = freshDefaults()
        defer { d.removePersistentDomain(forName: suite) }
        d.set(400.0, forKey: "NSStatusItem Preferred Position Item-0")
        d.set(250.0, forKey: "NSStatusItem Preferred Position MonitorBlockStatusItem")

        let migrated = StatusItemPositionMigration.migrate(defaults: d, to: newName)

        #expect(migrated.isEmpty)
        #expect(d.double(forKey: StatusItemPositionMigration.preferredPositionKey(for: newName)) == 250)
    }

    @Test("没有旧位置时什么都不写")
    func noLegacyValue() {
        let (d, suite) = freshDefaults()
        defer { d.removePersistentDomain(forName: suite) }

        #expect(StatusItemPositionMigration.migrate(defaults: d, to: newName).isEmpty)
        #expect(d.object(forKey: StatusItemPositionMigration.preferredPositionKey(for: newName)) == nil)
    }

    @Test("可见性键一并迁移；重复执行是幂等的")
    func migratesVisibilityAndIsIdempotent() {
        let (d, suite) = freshDefaults()
        defer { d.removePersistentDomain(forName: suite) }
        d.set(400.0, forKey: "NSStatusItem Preferred Position Item-0")
        d.set(true, forKey: "NSStatusItem Visible Item-0")

        let first = StatusItemPositionMigration.migrate(defaults: d, to: newName)
        #expect(Set(first) == [
            "NSStatusItem Preferred Position MonitorBlockStatusItem",
            "NSStatusItem Visible MonitorBlockStatusItem",
        ])
        #expect(d.bool(forKey: "NSStatusItem Visible MonitorBlockStatusItem"))

        // 用户之后在新键下拖动了位置，再次启动不能被旧值覆盖回去
        d.set(120.0, forKey: "NSStatusItem Preferred Position MonitorBlockStatusItem")
        #expect(StatusItemPositionMigration.migrate(defaults: d, to: newName).isEmpty)
        #expect(d.double(forKey: "NSStatusItem Preferred Position MonitorBlockStatusItem") == 120)
    }
}
