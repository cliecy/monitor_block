import CoreGraphics
import Foundation

/// 菜单栏面板（点击状态栏图标弹出的面板）的屏幕坐标计算。
///
/// 面板宽约 400+ pt。NSPopover 只保证不越出「所有屏幕的并集」，状态项靠近主屏右端时，
/// 面板会越过主屏右边缘、落到相邻（例如右侧竖放的）显示器上，看起来像被截断。
/// 这里把位置计算抽成纯函数：先在状态项正下方水平居中，再夹到「状态项所在屏幕」的
/// visibleFrame 内，保证面板完整留在这一块屏幕上。坐标系与 AppKit 屏幕坐标一致（y 向上）。
public enum MenuBarPanelPlacement {
    /// 面板与屏幕边缘保持的最小间距。
    public static let defaultScreenMargin: CGFloat = 8
    /// 面板顶部与状态项按钮底部之间的间隙。
    public static let defaultGap: CGFloat = 4

    /// 计算面板应占据的屏幕坐标 frame。
    /// - Parameters:
    ///   - panelSize: 面板尺寸。
    ///   - anchorRect: 状态项按钮在屏幕坐标中的 frame。
    ///   - visibleFrame: 状态项所在屏幕的 visibleFrame（不含菜单栏与 Dock）。
    public static func frame(
        panelSize: CGSize,
        anchorRect: CGRect,
        visibleFrame: CGRect,
        gap: CGFloat = defaultGap,
        margin: CGFloat = defaultScreenMargin
    ) -> CGRect {
        let width = panelSize.width
        let height = panelSize.height

        // 水平：先以按钮中心居中，再夹到屏幕可见区域内（左右各留 margin）
        var x = anchorRect.midX - width / 2
        let minX = visibleFrame.minX + margin
        let maxX = visibleFrame.maxX - margin - width
        if maxX < minX {
            // 面板比屏幕还宽：贴左边缘，至少保证起点可见
            x = visibleFrame.minX
        } else {
            x = min(max(x, minX), maxX)
        }

        // 垂直：顶部贴在按钮下方；菜单栏按钮底部通常就是 visibleFrame.maxY
        let top = min(anchorRect.minY - gap, visibleFrame.maxY)
        var y = max(top - height, visibleFrame.minY + margin)
        if y + height > visibleFrame.maxY {
            // 面板比屏幕还高：优先保证顶部（标题与页签）可见
            y = visibleFrame.maxY - height
        }

        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 从多块屏幕中选出包含状态项按钮的那块，返回其 visibleFrame。
    /// - Parameter screens: 每块屏幕的 (frame, visibleFrame)。
    /// - Returns: 包含按钮中点的屏幕；都不包含时选与按钮相交面积最大的；仍没有则 nil。
    public static func visibleFrame(
        containing anchorRect: CGRect,
        screens: [(frame: CGRect, visibleFrame: CGRect)]
    ) -> CGRect? {
        let mid = CGPoint(x: anchorRect.midX, y: anchorRect.midY)
        if let hit = screens.first(where: { $0.frame.contains(mid) }) {
            return hit.visibleFrame
        }
        let best = screens
            .map { ($0.visibleFrame, $0.frame.intersection(anchorRect)) }
            .filter { !$0.1.isNull && !$0.1.isEmpty }
            .max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
        return best?.0
    }
}

/// 状态项位置迁移：为状态项设置固定 autosaveName 后，macOS 会改用新的 defaults 键记录位置。
///
/// 未设置 autosaveName 时，系统把用户拖动后的位置记在 `NSStatusItem Preferred Position Item-0`；
/// 改名后改用 `NSStatusItem Preferred Position <autosaveName>`。首次以新名字启动时若新键不存在，
/// 把旧值复制过去，图标就会留在用户拖好的位置。旧键保留不删，方便回退旧版本。
public enum StatusItemPositionMigration {
    public static let legacyAutosaveName = "Item-0"

    static let keyPrefixes = [
        "NSStatusItem Preferred Position ",
        "NSStatusItem Visible ",
    ]

    public static func preferredPositionKey(for autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    /// 执行迁移，返回实际复制过的新键名。
    @discardableResult
    public static func migrate(
        defaults: UserDefaults,
        to autosaveName: String,
        from legacyName: String = legacyAutosaveName
    ) -> [String] {
        guard autosaveName != legacyName else { return [] }
        var migrated: [String] = []
        for prefix in keyPrefixes {
            let newKey = prefix + autosaveName
            let oldKey = prefix + legacyName
            guard defaults.object(forKey: newKey) == nil,
                  let oldValue = defaults.object(forKey: oldKey) else { continue }
            defaults.set(oldValue, forKey: newKey)
            migrated.append(newKey)
        }
        return migrated
    }
}
