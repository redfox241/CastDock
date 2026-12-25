# CastDock 技术方案

## 1. 定位与边界

- CastDock 是全新的独立项目，不基于 MacPhoneMirror 开发。
- AirPlay 协议实现使用 UxPlay（GPLv3，上游 `https://github.com/FDH2/UxPlay`）。
- Swift/AppKit 原生层负责窗口、渲染、音频输出、USB、BLE HID、交互；这些代码自研。
- 因为集成 UxPlay，分发版本整体按 GPLv3 开源。

## 2. 架构

```text
CastDock.app (SwiftUI/AppKit, GPLv3)
├─ AirPlaySlotManager
│   ├─ Slot 1 ── UxPlay helper #1 ── Bridge socket ── Window 1
│   ├─ Slot 2 ── UxPlay helper #2 ── Bridge socket ── Window 2
│   └─ Slot N (1..6)
├─ Video path: UxPlay decrypted H264/HEVC → Bridge → own VideoToolbox decoder → own Metal renderer
├─ Audio path: UxPlay decoded PCM → Bridge → own AVAudioEngine (volume slider, default 50%)
├─ USB path: CoreMediaIO/AVFoundation capture + muxed audio (own implementation)
├─ Control path: own CoreBluetooth BLE HID (HOGP) implementation
└─ Windows/UI: per-session NSWindow, header toolbar, aspect-fit video, same-phone warning
```

## 3. UxPlay 集成

每个 AirPlay 槽位启动一个独立 UxPlay 进程：

- 独立 Bonjour 名称 `-n "CastDock N"` + `-nh`
- 独立端口段 `-p <n>`（UxPlay 使用 n, n+1, n+2）
- 独立 MAC/Device ID `-m xx:xx:xx:xx:xx:xx`
- 新增 `-bridge-socket <path>`（`third_party/patches/0001-castdock-bridge-output.patch`）
- helper 以 `-vs fakesink -as fakesink` 启动，本地不显示窗口、不输出声音；GStreamer 仍负责解码与 PCM tap

UxPlay 负责：Bonjour、RTSP、FairPlay、配对、NTP 时序、H264/HEVC 视频接收解密、AAC/ALAC 音频接收与解码。

## 4. Bridge 协议

- 本地 Unix domain socket（应用私有目录，权限受控）。
- 帧格式：`MDUX` 魔数 + 版本 + 类型 + flags + sequence + payloadLength + payload（大端）。
- 消息类型：hello、state、videoConfig、videoFrame（H264/HEVC 码流 + 关键帧标志 + PTS）、audioConfig、audioPCM、clientIdentity、heartbeat、log。
- 视频传压缩码流（Annex-B，附关键帧标志与 VPS/SPS/PPS extradata），避免跨进程传原始高分帧；音频在 GStreamer 解码后经 `tee` + `appsink` 传 S16LE 44.1kHz 双声道 PCM。
- 客户端 `BridgeClient` 断线或 helper 启动较慢时自动重连（同一时刻仅一个连接尝试，按 150/300/600 ms 退避，槽位停止或 helper 退出时取消），重连后由 helper 重放缓存的 clientIdentity/videoConfig/audioConfig/state。
- `clientIdentity` 来自 UxPlay 解析的 AirPlay 客户端名称/设备 ID，用于窗口命名与 USB 同手机判断。

## 5. 原生层计划

### 视频（M2 已接入）
- 自研 VideoToolbox 解码器（`VideoToolboxDecoder`）：Annex-B→AVCC，处理 SPS/PPS(/VPS) 与 IDR，空 extradata 时从首个关键帧提取参数集；新流重置 session；已配置后不丢 P 帧。
- 自研 Metal 渲染器（`MetalVideoRenderer`）：NV12/BGRA `CVMetalTextureCache` 零拷贝，aspect-fit，CVMetalTexture 保留到 GPU command buffer 完成。
- 每个 AirPlay 槽位一个 `NSWindow` + `MTKView`，标题使用槽位名称与客户端名称。

### 音频（M2 已接入）
- 自研 `AudioPCMPlayer`：S16LE PCM→Float32，AVAudioEngine + AVAudioPlayerNode 播放；每槽位音量默认 50%（0…1 滑条）。

### 窗口/UI（M3 已接入；投屏屏幕按 MirDock 参考设计重做）
- 每会话独立 `MirrorWindow`；40pt 固定头部工具条：左侧状态圆点＋标题胶囊（`Streaming` 时圆点强调色，告警时琥珀色），右侧音量胶囊（静音 / − / 滑条 / ＋ / 百分比）与 5 个圆形远程按钮（主屏幕、应用切换器、锁定、控制中心、通知中心）＋最大化/还原；宽度 < 560pt 时隐藏音量胶囊，保留标题与全部远程/最大化按钮。告警与瞬时状态显示为头部下方居中的浮动胶囊，不占用视频高度。
- 标题/头部空白区域单击拖动、双击最大化/还原由 AppKit `MirrorWindow` 处理（包含拖动跟踪循环后的双击兜底判定）；最大化按视频原始宽高比在屏幕可见区（10pt 边距、扣头部高度）内计算最大矩形并居中，第二次双击恢复最大化前 frame。视频等比 aspect-fit。
- 投屏屏幕反馈层 `MirrorOverlayView`：首帧前居中显示进度指示、等待标题与平台提示（AirPlay：控制中心“屏幕镜像”选择接收端名；USB：解锁并“信任”），首帧到达后隐藏；左下角胶囊来源徽标 `AIRPLAY MIRROR` / `USB CAPTURE`；已接受的指针按下在对应位置绘制白色扩散涟漪（半径 8→38，0.45s 淡出）；透明覆盖层不拦截鼠标事件。
- 主界面投屏卡片预览采用手机屏幕 mock：迷你手机框（刘海、连接图标、`AIRPLAY`/`USB` 标签）、左上状态胶囊、右上分辨率胶囊、左下 `LIVE` / `WAITING` / `IDLE` 状态点。
- 窗口方向自适应：`VideoWindowLayout` 按视频像素宽高判定竖屏/横屏并计算目标内容尺寸（横屏优先 960pt 宽、竖屏优先 720pt 高，按屏幕可见区扣除边距与头部高度缩放）；首帧与方向翻转时调整窗口并约束可见区，同方向分辨率变化/手动缩放不重设窗口，最大化期间挂起至还原时适配。窗口最小 320×240（头部 40pt + 200pt 视频区）；宽度 < 560pt 时头部进入紧凑布局隐藏音量控件、保留标题和全部远程/最大化按钮。
- 远程按钮通过 `RemoteControlAction` 回调分发；M4 接入 BLE HID 发送器。

### USB 与蓝牙（M4 已接入）
- USB：`AVFoundationUSBCaptureController` 使用 `AVCaptureSession` + muxed 设备，`AVCaptureVideoDataOutput` BGRA + `AVCaptureAudioDataOutput` S16LE LPCM 44.1kHz/2ch → 独立 Metal 窗口与 `AudioPCMPlayer`；设备拔出/关窗/停止时释放。
- 蓝牙：自研 `BLEHIDPeripheral`（CoreBluetooth `CBPeripheralManager`）HOGP 外设，以本机电脑名称（截断至 22 字节）和 16-bit HID 服务 UUID 广播；GATT 使用完整 128 位 UUID，按 Battery 0x180F → Device Information 0x180A → HID Service 0x1812 顺序安装：HID Information / Report Map / Control Point / Protocol Mode / Boot Mouse 0x2A33 / Boot Keyboard Input 0x2A22 / Boot Keyboard Output 0x2A32 / Report ID 1 绝对指针输入（6 字节含 wheel）/ Report ID 2 键盘输入（8 字节）/ Report ID 4 Consumer 输入（2 字节）/ Report ID 3 键盘 LED 输出（1 字节），四个 Report Reference 0x2908 分别为 `[01 01]`、`[02 01]`、`[04 01]`、`[03 02]`；加密读写/通知、按被订阅特征跟踪发送、报告队列续传与失败退避重试。macOS 15.4 本机已验证服务发布、广播及 central 订阅（实机目视输入仍待验证）。
- 输入链路：`MirrorVideoView`（MTKView 子类，窗口成为 key 时恢复第一响应者）捕获画面内点击/拖动/滚轮/键盘 → `PointerInputGeometry` 按 Metal aspect-fit 几何换算归一化坐标（黑边忽略、拖动钳制边缘）→ `HIDPointerInputEncoder` 生成绝对指针报告（按钮 + X/Y 16-bit LE 0…32767 + wheel）→ 点击先发定位悬停报告（无按键）、等待 60ms 再发按下报告，拖动发带左键的绝对移动，滚轮在绝对报告中携带 wheel（iOS 忽略按键报告内 X/Y，并可能丢弃紧邻移动的按下）→ `HIDKeyboardUsage` / `MacKeyboardInput` 将 US ANSI 字符或物理键码 + 修饰键转换为 HID 键盘 stroke（⌘ 组合保留给 AppKit）→ `AirPlaySessionCoordinator.performInput` → `BLEHIDPeripheral` 队列发送。已接受的指针按下在 `MirrorOverlayView` 上触发白色扩散涟漪；未订阅/未连接时窗口头部浮动胶囊提示等待蓝牙连接。USB 镜像窗口共用同一输入回调。
- 主界面“蓝牙 HID 控制”区展示广播名称、辅助触控配对步骤、旧版配对缓存失效后的“忽略设备并重新配对”提示与“重新广播”；头部 5 个远程按钮经 `RemoteControlAction` 发送键盘快捷键（键位映射 provisional，待实机确认）。
- 限制：单个共享 BLE HID 外设同一时刻只能控制与之配对的一台 iPhone，无法按窗口独立控制多台；AssistiveTouch 为指针模拟而非多点触控注入；键盘按 US ANSI 布局；iOS 会缓存配对时的 HID 报告描述，更新报告描述后需在 iPhone 忽略设备并重新配对。同一 Mac 上同时运行其他 BLE HID 外设应用会共用蓝牙控制器地址与电脑名，iPhone 无法区分并会沿用其中一个应用的缓存 Report Map，导致另一应用的报告被忽略，因此使用 CastDock 时不要同时运行其他 BLE HID 外设应用；CastDock 的 Report ID/服务顺序已按常见 BLE 鼠标键盘布局对齐以尽量兼容既有绑定。
- 同一部手机同时建立 USB + AirPlay 会话提醒：`DeviceIdentityMatcher` 规范化名称/ID 匹配；`USBDeviceMonitor` 监听 USB muxed 设备；仅当 USB 采集实际运行时匹配才告警，显示在槽位列表与窗口头部，不同手机不告警。

## 6. 里程碑

- M0：独立项目骨架、GPLv3、UxPlay 源码快照、Bridge 协议、UI 骨架、脚本、测试。（已完成）
- M1：UxPlay bridge patch + helper 构建；本机单实例/双实例广告验证。（已完成软件侧；实机 AirPlay 待验证）
- M2：原生视频解码/Metal 窗口 + PCM 音频。（软件侧已完成；实机音画待验证）
- M3：多槽位管理 UI、窗口头部工具条/双击最大化还原、同手机 USB+AirPlay 提醒。（软件侧已完成；实机待验证）
- M4：USB 采集、自研 BLE HID（绝对指针含滚轮 + 键盘 + LED 输出 + Consumer + 远程按钮）、镜像窗口指针/键盘控制、主界面配对引导。（软件侧已完成；实机待验证）
- M5：GStreamer 自包含最小运行时打包、GPL 源码归档、应用图标、DMG/签名。（软件侧已完成；Developer ID 公证与实机验证待做）

## 7. 许可与合规

- 项目整体 GPLv3；UxPlay 上游源码随仓库保存。
- UxPlay 修改以 patch 形式公开。
- 分发时必须提供完整对应源码、LICENSE、THIRD_PARTY_NOTICES，以及 GStreamer 依赖许可文本。
