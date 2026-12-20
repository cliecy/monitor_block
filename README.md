<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="MonitorBlock Icon" />
</p>

# MonitorBlock

轻量级 macOS 菜单栏工具，用于在 Apple Silicon Mac 上**随时安全地启用/停用任意显示器（含 MacBook 内置屏与外接屏）、自定义显示器名称、调整多屏布局，并配置关闭屏幕后的自动布局规则**。

## 特性

- **双 UI 并存（菜单栏快捷控制中心 + 完整桌面主窗口）**：
  - 点击菜单栏图标打开 3-Tab 控制中心（`显示器` / `声音` / `布局`），高频操作随手一点即走；
  - 点击「主窗口」或直接再次打开 `MonitorBlock.app` 唤起完整原生 Sidebar 桌面主界面（显示器管理 / 排列与预设 / 关闭后规则 / 声音与外接音量 / 通用设置），支持 `⌘Tab`，关闭窗口自动退回菜单栏常驻。
- **每屏独立模式切换（主屏幕 / 拓展显示器 / 镜像屏幕 / 停用）**：基于公开 CoreGraphics API 随时指定任意屏幕为主屏、拓展屏或镜像任意指定源屏，支持一键取消全部镜像与软断开。
- **MCCS Capabilities (`0xF3`) 自动能力探测与外接屏硬件亮度 (`VCP 0x10`)**：自动读取外接显示器真实硬件能力，每台支持 DDC/CI 的外接显示器卡片内嵌硬件亮度滑块（0%~100%），输入源按钮自动收敛为该显示器真实物理接口，并自动隐藏无 DDC/CI 或不支持 DDC 音量的无效控件。
- **外接屏信号输入源切换（HDMI 1/2、DP 1/2、USB-C）**：内嵌在每台外接显示器卡片中，兼容标准 MCCS `0x60` 与 LG 专有 `0x50/0xF4`，支持一键硬件端口校准；**对支持 DDC/CI 输入源回读的显示器**才可标注当前输入口（显示器机身上的接口，非 Mac 侧接口）。标注严格区分三态：有效硬件回读 → 「已确认」；回读失败但用户曾在该屏切换/校准过 → 「上次记录（未经硬件确认）」；两者都无 → 隐藏。刷新、重连或 DDC 不可达时绝不残留旧的「已确认」，也不会把过期回读值冒充成「上次记录」。
- **三档外接屏音量调节 & 免驱动软件音量（macOS 14.2+）**：一键切换任意系统音频输出设备；按 **CoreAudio 系统音量 → DDC/CI 硬件音量（含可逆静音）→ macOS 原生 Audio Process Tap 免驱动软件音量** 三档自动匹配——即使显示器不支持 DDC `0x62` 音量（如固定电平输出的 Dell / EIZO 显示器），也无需安装任何虚拟声卡即可丝滑调音量与静音。多屏同名设备自动按硬件管线与 EDID UID 1-to-1 对齐。
- **屏幕识别与自定义名称**：一键在每块屏幕正中央闪显名称、分辨率与已标注的显示器输入口（含来源状态），支持按 UUID 自定义名称，轻松区分同型号双屏。
- **实时多屏布局编辑与关闭后自动布局规则**：大画布拖拽排布多屏坐标并保存命名预设；为任意显示器独立设定“关闭它之后剩余屏幕的新布局”，重新开启时自动恢复原布局。
- **开机自启动与安全兜底**：内置开机自启动开关；严格使用 `kCGConfigureForSession`；禁止停用最后一块独立活跃屏；外接屏全部拔出时自动恢复内置屏。

## 构建与运行

```bash
# 运行单元测试
swift test

# 打包为标准 macOS 菜单栏应用
chmod +x scripts/bundle_app.sh
./scripts/bundle_app.sh

# 启动应用
open build/MonitorBlock.app
```

也可以将 `build/MonitorBlock.app` 拖入 `/Applications`，并在“系统设置 -> 通用 -> 登录项”中设为开机自启。

## 应急恢复说明

由于本工具严格使用 `kCGConfigureForSession`：
- 如果遇到任何显示状态异常，**重新拔插显示器线缆**或**注销/重启 macOS**即可恢复默认显示状态，无需修改任何系统文件。

## 维护 / Maintenance

维护流程（构建、测试、发版、Issue 与 PR 处理）见 [AGENTS.md](AGENTS.md)，更新记录见 [CHANGELOG.md](CHANGELOG.md)。

## License

本项目基于 [MIT License](LICENSE) 开源。 / Released under the [MIT License](LICENSE).
