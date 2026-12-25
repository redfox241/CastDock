# CastDock

CastDock 是面向 macOS 14+ 的原生多设备投屏应用：基于 [UxPlay](https://github.com/FDH2/UxPlay) 接收 AirPlay 镜像，同时支持 USB 有线投屏，并内置 BLE HID 外设，可在镜像窗口中用鼠标、触控板和键盘直接操作 iPhone。

## 功能

- **AirPlay 投屏**：1–6 个独立槽位，各自拥有名称、端口与设备标识；原生 VideoToolbox H.264/HEVC 解码 + Metal 渲染，每路一个独立窗口。
- **USB 投屏**：通过 AVFoundation 采集画面与音频，独立窗口显示。
- **音频**：AVAudioEngine 原生播放，每窗口独立音量（默认 50%）。
- **镜像窗口**：随视频方向自动适配竖屏/横屏；双击最大化/还原并保持原始宽高比；头部提供音量与主屏幕、应用切换器、锁定、控制中心、通知中心 5 个远程按钮。
- **蓝牙 HID 控制**：自研 BLE HOGP 外设，发送绝对指针（点击、拖动、滚轮）与 US ANSI 键盘输入；需在 iPhone 开启辅助触控。
- **同机提醒**：同一部手机同时建立 USB 与 AirPlay 会话时给出告警。
- **分发**：自包含 GStreamer runtime（约 73 MiB），提供 `.app`、DMG、对应源码归档与应用图标。

## 环境要求

- macOS 14+、Swift 6 工具链
- `cmake`、`pkg-config` 与 GStreamer 开发包（仅构建 UxPlay helper 需要，也支持本地 `build/gstreamer` 布局）

## 构建

```bash
swift build && swift test        # 原生应用与测试
./scripts/test-bridge.sh         # C Bridge 协议测试（无需 GStreamer）
./scripts/build-uxplay.sh        # 构建带 Bridge 补丁的 UxPlay helper
./scripts/build-app.sh           # 打包、签名并安装到 /Applications/CastDock.app
./scripts/verify-release.sh      # 校验签名、runtime、DMG 与源码归档
```

`build-app.sh` 的产物位于 `dist/`：`CastDock.app`、`CastDock-<version>.dmg`、`CastDock-<version>-source.tar.gz`、`CastDock-<version>-third-party-sources.tar.gz`。

可选：

- 单独重新生成 DMG：`./scripts/build-dmg.sh`
- 从源图重新生成应用图标：`./scripts/build-app-icon.sh`
- 使用 Developer ID 签名并公证（默认使用 ad-hoc 签名）：

  ```bash
  xcrun notarytool store-credentials castdock-notary --apple-id ... --team-id ... --password ...
  SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
  NOTARY_PROFILE="castdock-notary" \
  ./scripts/build-app.sh
  ```

## 使用

### AirPlay 投屏

1. 启动 CastDock，在“镜像 → AirPlay 接收端”中启动槽位（可添加 1–6 个）。
2. iPhone 打开控制中心 → 屏幕镜像，选择对应的接收端名称。

### USB 投屏

用数据线连接 Mac，在 iPhone 上解锁并选择“信任”，画面会显示在独立的 USB 镜像窗口中。

### 蓝牙控制 iPhone（辅助触控）

1. iPhone 打开 **设置 → 辅助功能 → 触控 → 辅助触控**。
2. 进入 **辅助触控 → 设备 → 蓝牙设备**，选择 CastDock 显示的广播名称配对（不要从“设置 → 蓝牙”连接）。
3. 主窗口“控制 → 蓝牙 HID 控制”显示已连接后，在镜像窗口中点击、拖动、滚动或直接键入；窗口头部的 5 个按钮发送主屏幕/应用切换器/锁定/控制中心/通知中心。

限制与注意：

- 同一时刻只能控制已配对的一台 iPhone；多台手机可同时显示画面。
- 指针基于辅助触控模拟，不是多点触控注入；键盘按 US ANSI 布局映射；头部远程按钮为临时键位映射，尚待实机确认。
- 若配对过旧版后无法控制：在 **辅助触控 → 设备 → 蓝牙设备** 中忽略旧设备，回到 CastDock 点“重新广播”，再重新配对。
- 不要同时运行其他 BLE HID 外设应用：它们共用同一 Mac 的蓝牙地址与电脑名，iOS 会误认为是同一设备并沿用缓存的 HID 报告描述，导致输入失效。

## 当前状态

- 软件实现与打包构建已完成，自动化测试覆盖协议、解码、渲染、音频、USB、HID 报告与打包校验。
- 尚未完成：Apple Developer ID 正式签名与公证；实体 iPhone/iPad 上的 AirPlay、USB 采集与 BLE HID 端到端实机验证。
- 详细进度见 [docs/STATUS.md](docs/STATUS.md)。

## 许可

CastDock 整体采用 **GNU General Public License v3.0（GPLv3）**，见 [LICENSE](LICENSE)。由于集成了 GPLv3 的 UxPlay，分发版本整体按 GPLv3 开源，并随 App 附带完整对应源码。

| 组件 | 许可 | 说明 |
| --- | --- | --- |
| CastDock 自研代码 | GPLv3 | 原生 Swift/AppKit/Metal/AVFoundation 代码与构建脚本 |
| UxPlay 1.74 | GPLv3（`lib/` 部分 LGPL-2.1+） | AirPlay 协议与 GStreamer 管线；修改以补丁形式公开在 `third_party/patches/` |
| GStreamer 1.28.10 runtime | LGPL（FFmpeg 为 LGPL-2.1+） | 自包含最小 runtime（26 个库、12 个插件） |
| GLib、proxy-libintl | LGPL-2.0+ | GStreamer 依赖 |
| ORC、PCRE2、bzip2 | BSD | GStreamer 依赖 |
| zlib | zlib | GStreamer 依赖 |
| **libffi** | **MIT** | GStreamer 依赖，随 runtime 分发 `libffi.7.dylib` |
| Apple 系统框架 | Apple SDK 条款 | 仅链接系统框架，不包含 Apple 二进制 |

**MIT 组件说明**：随 GStreamer runtime 分发的 `libffi`（3.2.9999.5，Copyright © 1996–2014 Anthony Green、Red Hat, Inc. 等）采用 MIT 许可：允许在保留版权与许可声明的前提下自由使用、复制、修改、合并、发布、分发、再许可及销售。MIT 与 GPLv3 兼容，不影响 CastDock 整体按 GPLv3 发布。许可全文见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，以及 App 内 `Contents/Resources/Licenses/GStreamer/libffi/LICENSE`。

其余第三方组件与许可全文见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)；App 内 `Contents/Resources/Licenses/GStreamer/` 包含各组件许可文本与版本清单，[docs/GStreamer-SOURCES.md](docs/GStreamer-SOURCES.md) 记录了 GStreamer 及其依赖的源码获取方式。

## 文档

- [docs/DESIGN.md](docs/DESIGN.md)：总体技术方案
- [docs/STATUS.md](docs/STATUS.md)：里程碑、测试与验证状态
- [docs/GStreamer-SOURCES.md](docs/GStreamer-SOURCES.md)：GStreamer 运行时与依赖源码获取
- [third_party/patches/README.md](third_party/patches/README.md)：UxPlay Bridge 补丁说明
- [agent.md](agent.md)：开发与完整回归规范
