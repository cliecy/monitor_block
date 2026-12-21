# Changelog

All notable changes to MonitorBlock. Each version lists the changes in Simplified Chinese first, then in English, in the same format as the GitHub release notes. See [AGENTS.md](AGENTS.md#changelog) for how to maintain this file.

v1.5.3 is the first release with hand-written release notes. The entries for v1.0.0 to v1.5.2 were reconstructed from the commit history, because those releases only carried the generic install text.

## Unreleased

### 更新内容

### What's new

## v1.5.5 - 2026-12-21

### 更新内容
- 修复了停用内置屏后拔掉最后一台外接显示器时，系统虚拟屏或音频输出切换可能导致内置屏未自动点亮的问题。
- macOS 发行版开始使用固定自签证书，后续更新沿用同一签名。应用未经 Apple 公证，从旧版升级时可能需要重新授权。

### What's new
- Fixed a black screen that could occur when unplugging the last external display if a virtual display or an audio output change prevented the built-in display from turning back on.
- macOS releases now use a consistent self-signed certificate across updates. Apple has not notarized the app. You may need to grant permissions again when upgrading from an earlier build.

## v1.5.4 - 2026-12-20

### 更新内容
- 菜单栏弹出面板始终完整显示在菜单栏图标所在的屏幕内，不再溢出到相邻的显示器上。
- 菜单栏图标的位置在重新启动后会被记住；升级时自动沿用原来的位置。
- 发布附带的 `.sha256` 校验文件只记录文件名，在下载目录直接运行 `shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256` 即可校验。

### What's new
- The menu bar panel now stays fully on the screen that holds the menu bar icon instead of spilling onto a neighbouring display.
- The menu bar icon keeps its position across relaunches. Upgrading carries over the existing position automatically.
- The release `.sha256` file now records only the file name, so `shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256` works in the download folder.

## v1.5.3 - 2026-12-16

### 更新内容
- 显示器输入端口来源标注：菜单中会标明当前输入端口信息的来源。
- 更稳健的输入源切换：异步写入输入源时更可靠，减少切换失败或状态错乱。
- 修复菜单栏图标的提示文字（tooltip）长时间停留在屏幕上的问题。
- 项目现以 MIT 许可证开源。

### What's new
- Display input-port labels now show where the port information comes from.
- Hardened asynchronous input-source writes for more reliable input switching.
- Fixed the menu bar icon tooltip lingering on screen.
- The project is now released under the MIT License.

## v1.5.2 - 2026-11-28

### 更新内容
- DDC/CI 访问改为串行，偶发的「显示器不可达」会自动重试。
- 当转接器或扩展坞屏蔽 DDC/CI 时，界面会给出提示。

### What's new
- DDC/CI access is serialized, and transient "display unreachable" probes are retried.
- The app now hints when an adapter or dock blocks DDC/CI.

## v1.5.1 - 2026-11-28

### 更新内容
- 「自动」DDC 协议按 EDID 厂商与 MCCS `0xF3` 能力确定，结果稳定。
- 显示器热插拔或 Mac 唤醒后自动重新探测。

### What's new
- Auto DDC mode now picks the protocol deterministically from the EDID vendor and MCCS `0xF3` capabilities.
- Displays are re-probed automatically after hot-plug and wake.

## v1.5.0 - 2026-11-24

### 更新内容
- 自动读取外接显示器的 MCCS 能力（`0xF3`），隐藏显示器不支持的控件。
- 外接显示器卡片新增硬件亮度滑块（DDC `0x10`）。
- macOS 14.2+ 上为不支持 DDC 音量的显示器提供免驱动软件音量。

### What's new
- Reads each external display's MCCS capabilities (`0xF3`) and hides controls it does not support.
- Hardware brightness slider (DDC `0x10`) on each external display card.
- Driverless software volume on macOS 14.2+ for displays without DDC volume.

## v1.4.2 - 2026-11-22

### 更新内容
- 修复多台显示器时，显示器、DDC 通道与音频输出之间的对应关系错乱。

### What's new
- Fixed mismatches between displays, DDC endpoints and audio outputs on multi-display setups.

## v1.4.1 - 2026-11-22

### 更新内容
- 显示器与 DDC 通道一一对应，不再受自定义名称影响；自定义名称同步到音频输出。

### What's new
- Displays map to DDC endpoints one-to-one regardless of custom names, and custom names now also show on audio outputs.

## v1.4.0 - 2026-11-22

### 更新内容
- 每块屏幕可切换为主屏幕、拓展显示器或镜像屏幕。
- 双界面：菜单栏 3 个标签页的控制中心，加上完整的侧边栏主窗口。

### What's new
- Switch each display between main, extended and mirrored.
- Two UIs: a 3-tab menu bar control center and a full sidebar main window.

## v1.3.1 - 2026-11-22

### 更新内容
- 输入源控件嵌入每台显示器卡片，支持 USB-C、输入源回读与端口校准。

### What's new
- Input source controls on each display card, with USB-C support, input readback and port calibration.

## v1.3.0 - 2026-11-22

### 更新内容
- 外接显示器输入源切换（HDMI 1/2、DP 1/2、USB-C），支持标准 MCCS `0x60` 与 LG 专有协议，可在自动 / 标准 / LG 之间切换。

### What's new
- External display input switching (HDMI 1/2, DP 1/2, USB-C) over standard MCCS `0x60` or LG's protocol, with an Auto / Standard / LG mode switch.

## v1.2.2 - 2026-11-21

### 更新内容
- 两台同型号显示器时，音频输出与 DDC 通道的匹配更准确，并会记住匹配结果。

### What's new
- More accurate, persistent matching of audio outputs and DDC endpoints for two identical displays.

## v1.2.1 - 2026-11-21

### 更新内容
- 统一内置与外接显示器的音量控制，DDC 静音可恢复原音量。

### What's new
- Unified volume controls for built-in and external displays, and DDC mute now restores the previous volume.

## v1.2.0 - 2026-11-21

### 更新内容
- 菜单栏改为控制中心式弹出面板，支持切换音频输出和调节外接显示器 DDC/CI 音量。

### What's new
- Control Center style menu bar panel with audio output switching and external DDC/CI volume.

## v1.1.1 - 2026-11-21

### 更新内容
- 新增应用图标。

### What's new
- Added the app icon.

## v1.1.0 - 2026-11-21

### 更新内容
- 自定义显示器名称、屏幕识别浮层，支持停用内置屏并在外接屏拔出时自动恢复。

### What's new
- Custom display names, an on-screen identify overlay, and disabling the built-in display with automatic recovery.

## v1.0.0 - 2026-11-21

### 更新内容
- 首个版本：启用/停用显示器、布局编辑与预设、关闭屏幕后的布局规则、开机自启动。

### What's new
- First release: enable and disable displays, layout editor and presets, layout rules for when a display is turned off, and launch at login.
