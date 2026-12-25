# CastDock

独立的新项目：基于 **UxPlay（GPLv3）** 实现 macOS 原生多手机 AirPlay 投屏、独立窗口、音频控制，并保留 USB 投屏与蓝牙 HID 控制能力。镜像窗口内可直接用鼠标/触控板/键盘控制已配对的 iPhone（需开启辅助触控）。

本项目与现有 `/Users/tab/project/iphoneMirror`（MirrorDeck）项目完全分离，不引用 MacPhoneMirror 代码；本项目原名 MirrorDeck UxPlay，现统一更名为 **CastDock**。

## 当前状态：M5 打包分发

已建立：

- 独立的 SwiftPM macOS 应用工程（`CastDock` / `CastDockCore` / `CastDockUI`）
- UxPlay 上游源码快照：`third_party/UxPlay/`（GPLv3）
- 1–6 个 AirPlay 槽位配置（独立名称、端口段、MAC/Device ID）
- UxPlay 进程管理骨架 `AirPlaySlotManager`
- 本地 Bridge 二进制协议与流式解码器 `AirPlayBridgeProtocol`
- 原生 SwiftUI 主窗口骨架
- UxPlay Bridge 补丁（`third_party/patches/`）与真实 helper 构建；Bridge 断线自动重连并重放缓存状态
- 原生 VideoToolbox H.264/HEVC 解码器、Metal 渲染器与独立窗口（每槽位一窗口）
- 原生 AVAudioEngine PCM 播放与默认 50% 音量滑条
- 投屏窗口（参考 MirDock 投屏屏幕设计）：40pt 常驻头部工具条——左侧状态圆点＋标题胶囊，右侧音量胶囊（静音 / 减 / 滑条 / 加 / 百分比，宽度 < 560pt 自动隐藏）与 5 个圆形远程按钮（主屏幕、应用切换器、锁定、控制中心、通知中心）＋最大化/还原；头部非控件区域单击拖动、双击最大化/还原
- 投屏窗口状态与反馈：首帧前居中显示进度与连接提示（AirPlay 控制中心指引 / USB 信任提示）；左下角来源徽标 `AIRPLAY MIRROR` / `USB CAPTURE`；画面内点击/拖动产生白色扩散触控涟漪；告警/瞬时状态以头部下方浮动胶囊显示
- 头部双击/最大化按钮按视频原始宽高比在屏幕可见区内最大化（10pt 边距，保持画面无黑边拉伸）并再次双击还原
- 主界面投屏卡片预览：迷你手机屏幕框（连接图标＋来源标签）、状态胶囊、分辨率、左下角 LIVE / WAITING / IDLE 状态点
- USB + AirPlay 同一手机检测提醒（基于实际 USB 采集会话 + 设备身份匹配）
- USB 镜像：AVFoundation muxed 视频/音频采集、独立 Metal 窗口、AVAudioEngine PCM 播放
- 自研 BLE HID HOGP 外设（`BLEHIDPeripheral`）：Battery `0x180F` → Device Information `0x180A` → HID `0x1812` 顺序安装；Report ID 1 绝对指针（含滚轮）+ Report ID 2 键盘 + Report ID 4 Consumer + Report ID 3 键盘 LED 输出，四个 Report 均带 Report Reference `0x2908` descriptor；Boot Mouse/Keyboard Input、Boot Keyboard Output、加密读写与通知、按订阅特征发送报告、队列背压续传与失败退避重试；广播使用 16-bit HID 服务 UUID 并把本机名称截断到 22 字节以内以适配 31 字节广播包
- 镜像窗口输入控制（`MirrorVideoView`）：画面内点击、按住拖动、滚轮滚动、键盘输入（US ANSI 键位映射，⌘ 快捷键保留给 macOS）；点击按“定位移动报告 → 等待 60ms → 按下报告 → 抬起报告”顺序发送（iOS 会忽略按键报告中的 X/Y，且紧跟在移动后的按下可能丢失）；拖动发送带左键的绝对移动报告；滚轮在绝对指针报告中携带 wheel 步进；按 Metal 渲染同一 aspect-fit 几何换算坐标，黑边区域点击忽略；未连接蓝牙时提示等待配对
- 主窗口“蓝牙 HID 控制”区：广播名称、辅助触控配对步骤、旧版配对缓存失效后“忘记设备再重新配对”提示、重新广播按钮
- 镜像窗口方向自适应：首帧或视频在竖屏/横屏间翻转时按像素分辨率自动调整为竖屏或横屏窗口（16:9 横屏约 960×592，竖屏以 720 高为基准并受屏幕可见区约束）；同一方向内的分辨率变化与用户手动缩放保持当前窗口；最大化期间暂存方向变化并在还原时重新适配；窄竖屏窗口（宽 < 560pt）自动隐藏音量控件、保留标题与远程按钮
- 头部 5 个远程按钮经 BLE HID 发送（键位映射仍为 provisional，待实机确认）
- 单元测试、C 协议测试、合成 H.264/HEVC 解码测试、Metal 离屏测试、音频调度测试、USB PCM 提取/协调器测试、HID 报告测试、真实 helper 集成测试
- 自包含最小 GStreamer runtime 打包（`Contents/Resources/gstreamer`，约 73 MiB）
- GPLv3 完整源码归档（`Contents/Resources/OpenSource/`）与 GStreamer 许可/版本清单
- 自包含 `.app` 与签名 `.dmg` 打包发布脚本
- 应用图标（`design/icon/AppIcon-source.webp`、`Sources/CastDock/Resources/AppIcon.icns`，由 `scripts/build-app-icon.sh` 生成并内嵌到 `.app` 与 `Info.plist`）

尚未完成 / 验证（见 `docs/STATUS.md`）：

- Apple Developer ID 正式签名与公证（当前为 ad-hoc 签名）
- 实体 iPhone/iPad 实机 AirPlay/USB 采集，以及 BLE HOGP 配对后指针点击/拖动/滚动、键盘输入与远程按钮的实机验证（当前环境无设备可做端到端目视验证）

## 蓝牙控制 iPhone（辅助触控）

CastDock 作为一个共享的 BLE HID 鼠标+键盘外设广播（名称为本机电脑名称）：

1. iPhone 打开 **设置 → 辅助功能 → 触控 → 辅助触控**。
2. 进入 **辅助触控 → 设备 → 蓝牙设备**，选择 CastDock 显示的广播名称并配对（不要从“设置 → 蓝牙”连接）。
3. Mac 主窗口“蓝牙 HID 控制”显示“已连接”后，在任意镜像窗口画面内点击、按住拖动、滚动滚轮或直接键入文字；窗口头部按钮发送主屏幕/应用切换器/锁定/控制中心/通知中心。

> 如果之前配对过旧版 CastDock 仍无法控制：iOS 会缓存配对时的 HID 报告描述。请在 iPhone 的 **辅助触控 → 设备 → 蓝牙设备** 中忽略/忘记该设备，回到 CastDock 点“重新广播”，再重新配对一次。

限制：单个共享 BLE HID 外设同一时刻控制已配对的一台 iPhone，多台手机画面仍可同时显示；指针基于 AssistiveTouch，不是多点触控注入；键盘按 US ANSI 布局映射；头部 5 个按钮为临时键盘快捷键映射，待实机确认。

> **不要同时运行其他 BLE HID 外设应用（如其他蓝牙键鼠工具或投屏工具）。** 它们与 CastDock 共用同一 Mac 蓝牙控制器地址和电脑名称，iPhone 会把它们当作同一个 HID 外设并缓存某一个版本的 Report Map；同时运行时订阅事件会在两边来回跳动，Report ID/长度不匹配的指针报告会被 iOS 忽略。使用 CastDock 前请先彻底退出这些应用，并在 iPhone 的辅助触控 → 设备 → 蓝牙设备中忽略旧设备后重新配对。

## 许可

CastDock 整体采用 **GPLv3**。详见 `LICENSE` 和 `THIRD_PARTY_NOTICES.md`。

## 构建

要求：macOS 14+、Swift 6、现有 UxPlay helper 需要 `cmake`、`pkg-config` 和 GStreamer 开发包。

```bash
# 1. 构建原生应用与测试
swift build
swift test

# 2. C Bridge 协议测试（无需 GStreamer）
./scripts/test-bridge.sh

# 3. 构建 UxPlay helper（需要 GStreamer 开发包；或本地 build/gstreamer 布局）
./scripts/build-uxplay.sh

# 可选：从源图重新生成 AppIcon.icns（build-app.sh 会自动打包现有 AppIcon.icns）
./scripts/build-app-icon.sh

# 4. 打包（内嵌 GStreamer runtime + GPL 源码归档 + 签名 DMG）并发布到 /Applications/CastDock.app
./scripts/build-app.sh
# 产物：dist/CastDock.app、dist/CastDock-<version>.dmg、
#       dist/CastDock-<version>-source.tar.gz、
#       dist/CastDock-<version>-third-party-sources.tar.gz
# 也可单独重新生成 DMG：
./scripts/build-dmg.sh

# 5. 验证签名、自包含 helper、DMG 与源码归档
./scripts/verify-release.sh

# 可选：使用 Developer ID 签名并公证（需先安装完整 Xcode 并保存 notarytool 凭据）
# xcrun notarytool store-credentials castdock-notary --apple-id ... --team-id ... --password ...
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="castdock-notary" \
./scripts/build-app.sh
```

## 文档

- [docs/DESIGN.md](docs/DESIGN.md)：基于 UxPlay 的总体技术方案
- [design/icon/AppIcon-1024.png](design/icon/AppIcon-1024.png)：应用图标预览（源图 `design/icon/AppIcon-source.webp`）
- [docs/STATUS.md](docs/STATUS.md)：里程碑与当前进度（含本地 GStreamer/libplist 构建说明）
- [third_party/patches/README.md](third_party/patches/README.md)：UxPlay 补丁说明
- [third_party/UxPlay/README.md](third_party/UxPlay/README.md)：UxPlay 上游说明
- [agent.md](agent.md)：开发与完整回归规范
