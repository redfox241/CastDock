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
- 每会话独立 `MirrorWindow`；40pt 固定头部工具条：左侧状态圆点＋标题胶囊（`Streaming` 时圆点强调色，告警时琥珀色），右侧音量胶囊（静音 / − / 滑条 / ＋ / 百分比）与 5 个圆形远程按钮（主屏幕、应用切换器、锁定、控制中心、通知中心）＋最大化/还原；宽度 < 560pt 时隐藏音量胶囊，保留标题与全部远程/最大化按钮。告警与瞬时状态显示为头部下方居中的浮动胶囊，不占用视频高度。所有投屏窗口设置为 `.floating` 层级并加入 `.canJoinAllSpaces` / `.fullScreenAuxiliary`，始终显示在其他普通窗口、全屏 App 与各桌面之上。
- 标题/头部空白区域单击拖动、双击最大化/还原由 AppKit `MirrorWindow` 处理（包含拖动跟踪循环后的双击兜底判定）；最大化按视频原始宽高比在屏幕可见区（10pt 边距、扣头部高度）内计算最大矩形并居中，第二次双击恢复最大化前 frame。视频等比 aspect-fit。
- 投屏屏幕反馈层 `MirrorOverlayView`：首帧前居中显示进度指示、等待标题与平台提示（AirPlay：控制中心“屏幕镜像”选择接收端名；USB：解锁并“信任”），首帧到达后隐藏；左下角胶囊来源徽标 `AIRPLAY MIRROR` / `USB CAPTURE`；已接受的指针按下在对应位置绘制白色扩散涟漪（半径 8→38，0.45s 淡出）；透明覆盖层不拦截鼠标事件。
- 主界面投屏卡片预览采用手机屏幕 mock：迷你手机框（刘海、连接图标、`AIRPLAY`/`USB` 标签）、左上状态胶囊、右上分辨率胶囊、左下 `LIVE` / `WAITING` / `IDLE` 状态点。
- 窗口方向自适应：`VideoWindowLayout` 按视频像素宽高判定竖屏/横屏并计算目标内容尺寸（横屏优先 960pt 宽、竖屏优先 720pt 高，按屏幕可见区扣除边距与头部高度缩放）；首帧与方向翻转时调整窗口并约束可见区，同方向分辨率变化/手动缩放不重设窗口，最大化期间挂起至还原时适配。窗口最小 320×240（头部 40pt + 200pt 视频区）；宽度 < 560pt 时头部进入紧凑布局隐藏音量控件、保留标题和全部远程/最大化按钮。
- 远程按钮通过 `RemoteControlAction` 回调分发；M4 接入 BLE HID 发送器。

### USB 与蓝牙（M4 已接入；USB 采集链路于 M7 修复为真正可用，实机待验证）
- USB：`CoreMediaIOScreenCapture.enable()` 在主线程设置 CoreMediaIO `kCMIOHardwarePropertyAllowScreenCaptureDevices`（CoreMediaIO 在主 RunLoop 发布屏幕采集设备，必须在主线程设置，且像 MirDock 一样在每次枚举前重新设置；macOS 要求显式开启后 USB iPhone 才会作为 external muxed `AVCaptureDevice` 出现在 AVFoundation 中）。
- 相机权限闸门与 MirDock 对齐：`AVFoundationUSBDiscovery.prepare()` 在主线程开启 CoreMediaIO → 请求相机权限（首次启动弹窗）→ 主线程暖机；`USBDeviceMonitor` 仅在相机已授权时枚举设备，未授权时不枚举并在 UI 显示权限提示/“打开系统设置”。授权后常驻 2 秒 Timer 轮询 + 6 秒内 250ms 快速扫描 + 连接/断开通知，可覆盖解锁、首次点“信任”或从系统设置授权后的延迟出现。信任记录由 iOS 按电脑保存：已信任过本机则不会再次询问。
- UI/文案：“解锁；若出现‘要信任此电脑吗？’请点信任”。`Info.plist` 含 `NSCameraUsageDescription`（同时保留 `NSMicrophoneUsageDescription` 备用）。
- `AVFoundationUSBCaptureController` 使用 `AVCaptureSession` + muxed 输入（过滤 external muxed 且厂商为 Apple/空的屏幕设备），`AVCaptureVideoDataOutput` BGRA + 可选的 `AVCaptureAudioDataOutput` S16LE LPCM 44.1kHz/2ch（音频输出无法添加时视频继续，不再因音频失败而放弃整个会话；视频连接请求 60fps 帧时长）→ 独立 Metal 窗口与 `AudioPCMPlayer`；启动前请求相机权限（首次授权后自动开始，不再额外请求麦克风），权限被拒/设备未信任时给出可操作中文错误；全部 session 配置与启动在专用串行队列执行，并用 start token 防抖，停止后旧的权限回调不会重新启动采集；`sessionPreset` 仅在 `canSetSessionPreset(.high)` 时设置。设备拔出/关窗/停止时释放。
- USB 场景与 AirPlay 独立：`AirPlaySessionCoordinator` 自动为发现的 USB 设备创建独立窗口与采集会话，不依赖 AirPlay 槽位；启动失败/错误会话每 2 秒在同一窗口内自动重试（用户手动停止/关窗后不再自动重启）；提供 `rescanUSBMirroring()` 供“重新扫描”立即重试。
- 性能：AirPlay 每解码一帧不再直接更新 `@Published decodedFrames`（旧实现 60fps 触发整棵 SwiftUI 视图树重算与约束布局，是关闭广告 OCR 后主进程仍占约 45% CPU 的主因）；Coordinator 将帧计数合并为最多 2Hz 发布（0.5s 节流 + 尾部合并更新），窗口渲染仍逐帧进行。实测关闭广告自动上滑后 OCR 线程完全消失；`uxplay` helper 仍在 GStreamer 内解码到 `fakesink`，约占 6%～15% CPU，列为后续可选优化。
- 运行时失败处理：`startRunning()` 本身不抛错——当 CoreMediaIO 图启动失败（如 iPhone 锁定/未就绪时 `iOSScreenCaptureAssistant` 报 `valeria connection not seen` / `invalid state`，`AVCaptureSession` 发 `-11800` 运行时错误）时，旧实现会保持 `_isCapturing=true` 且收不到任何帧，窗口永久停在“正在等待…画面”。现在监听 `AVCaptureSession.runtimeErrorNotification`，并在启动后 5 秒内无首帧时由 watchdog 判定失败；失败时停止并替换干净的 `AVCaptureSession`、上报“未收到 USB 画面：请解锁 iPhone 并保持屏幕点亮…”错误，Coordinator 保留原窗口并每 2 秒重试同一采集器，iPhone 解锁/就绪后自动恢复。
- 蓝牙：自研 `BLEHIDPeripheral`（CoreBluetooth `CBPeripheralManager`）HOGP 外设，以本机电脑名称（截断至 22 字节）和 16-bit HID 服务 UUID 广播；GATT 使用完整 128 位 UUID，按 Battery 0x180F → Device Information 0x180A → HID Service 0x1812 顺序安装：HID Information / Report Map / Control Point / Protocol Mode / Boot Mouse 0x2A33 / Boot Keyboard Input 0x2A22 / Boot Keyboard Output 0x2A32 / Report ID 1 绝对指针输入（6 字节含 wheel）/ Report ID 2 键盘输入（8 字节）/ Report ID 4 Consumer 输入（2 字节）/ Report ID 3 键盘 LED 输出（1 字节），四个 Report Reference 0x2908 分别为 `[01 01]`、`[02 01]`、`[04 01]`、`[03 02]`；加密读写/通知、按被订阅特征跟踪发送、报告队列续传与失败退避重试。macOS 15.4 本机已验证服务发布、广播及 central 订阅（实机目视输入仍待验证）。
- 输入链路：`MirrorVideoView`（MTKView 子类，窗口成为 key 时恢复第一响应者）捕获画面内点击/拖动/滚轮/键盘 → `PointerInputGeometry` 按 Metal aspect-fit 几何换算归一化坐标（黑边忽略、拖动钳制边缘）→ `HIDPointerInputEncoder` 生成绝对指针报告（按钮 + X/Y 16-bit LE 0…32767 + wheel）→ 点击先发定位悬停报告（无按键）、等待 60ms 再发按下报告，拖动发带左键的绝对移动，滚轮在绝对报告中携带 wheel（iOS 忽略按键报告内 X/Y，并可能丢弃紧邻移动的按下）→ `HIDKeyboardUsage` / `MacKeyboardInput` 将 US ANSI 字符或物理键码 + 修饰键转换为 HID 键盘 stroke（⌘ 组合保留给 AppKit）→ `AirPlaySessionCoordinator.performInput` → `BLEHIDPeripheral` 队列发送。已接受的指针按下在 `MirrorOverlayView` 上触发白色扩散涟漪；未订阅/未连接时窗口头部浮动胶囊提示等待蓝牙连接。USB 镜像窗口共用同一输入回调。
- 主界面“蓝牙 HID 控制”区展示广播名称、辅助触控配对步骤、旧版配对缓存失效后的“忽略设备并重新配对”提示与“重新广播”；头部 5 个远程按钮经 `RemoteControlAction` 发送键盘快捷键（键位映射 provisional，待实机确认）。
- 限制：单个共享 BLE HID 外设同一时刻只能控制与之配对的一台 iPhone，无法按窗口独立控制多台；AssistiveTouch 为指针模拟而非多点触控注入；键盘按 US ANSI 布局；iOS 会缓存配对时的 HID 报告描述，更新报告描述后需在 iPhone 忽略设备并重新配对。同一 Mac 上同时运行其他 BLE HID 外设应用会共用蓝牙控制器地址与电脑名，iPhone 无法区分并会沿用其中一个应用的缓存 Report Map，导致另一应用的报告被忽略，因此使用 CastDock 时不要同时运行其他 BLE HID 外设应用；CastDock 的 Report ID/服务顺序已按常见 BLE 鼠标键盘布局对齐以尽量兼容既有绑定。
- 同一部手机同时建立 USB + AirPlay 会话提醒：`DeviceIdentityMatcher` 规范化名称/ID 匹配；`USBDeviceMonitor` 监听 USB muxed 设备；仅当 USB 采集实际运行时匹配才告警，显示在槽位列表与窗口头部，不同手机不告警。

### 短剧广告自动上滑（M6 已接入，默认关闭，实机待验证）
- 设置页新增“短剧广告自动上滑”开关（红果短剧 / AirPlay），持久化到 `UserDefaults`，默认关闭；并提供“测试上滑”按钮。
- `AirPlaySessionCoordinator` 仅在开关开启、单路 AirPlay 处于 streaming、蓝牙 HID 已连接时，按 0.5s 间隔旁路抽帧（不阻塞渲染）交给 `VisionAdTextRecognizer` 做本机 OCR（`zh-Hans` + `en-US`，`VNRecognizeTextRequest`）；多路 AirPlay 或开关关闭时不分析。
- `AdAutoAdvanceDetector` 纯逻辑状态机：通过“广告/赞助/推广”标识、CTA 关键词、倒计时 token（`5s`/`5秒`/`跳过 5s` 等）与连续帧时序确认广告；倒计时消失并在广告页仍停留时触发一次上滑，之后进入冷却；若 App 自行切走、用户手动操作、蓝牙断开或超时则不动作。用户手动输入会取消进行中的自动上滑并释放指针。
- `HIDAutoSwipeGesture` 生成分步绝对指针报告：定位 → 80ms 停顿 → 按下 → 220ms 内 8 步上移 → 抬起；由 Coordinator 按步间延迟逐条经 `BLEHIDControlling.sendPointer` 发送，避免 BLE 指针队列（最多 6 条）丢步；失败或中断时补发抬起报告。
- 单测覆盖：倒计时/关键词解析、状态机（完整读秒、自动切走不滑、OCR 丢帧不提前、用户取消、冷却与下一次广告）、上滑计划、开关持久化、Coordinator 集成（默认关闭、开关持久化、多路暂停、手动测试、抽帧节流、手动输入取消并释放指针）。
- [ ] 实体 iPhone 红果短剧真实广告样本验证与关键词/阈值调参（当前环境无设备）
- [ ] 实机确认辅助触控拖动可翻页、AirPlay 帧分辨率下 OCR 可稳定识别读秒

## 6. 里程碑

- M0：独立项目骨架、GPLv3、UxPlay 源码快照、Bridge 协议、UI 骨架、脚本、测试。（已完成）
- M1：UxPlay bridge patch + helper 构建；本机单实例/双实例广告验证。（已完成软件侧；实机 AirPlay 待验证）
- M2：原生视频解码/Metal 窗口 + PCM 音频。（软件侧已完成；实机音画待验证）
- M3：多槽位管理 UI、窗口头部工具条/双击最大化还原、同手机 USB+AirPlay 提醒。（软件侧已完成；实机待验证）
- M4：USB 采集、自研 BLE HID（绝对指针含滚轮 + 键盘 + LED 输出 + Consumer + 远程按钮）、镜像窗口指针/键盘控制、主界面配对引导。（软件侧已完成；实机待验证）
- M5：GStreamer 自包含最小运行时打包、GPL 源码归档、应用图标、DMG/签名。（软件侧已完成；Developer ID 公证与实机验证待做）
- M6：红果短剧广告读秒结束自动上滑（AirPlay、默认关闭、设置开关、Vision OCR + 时序状态机 + BLE HID 分步上滑、测试上滑与安全护栏）。（软件侧已完成；实机验证与参数调优待做）
- M7：USB 投屏修复为独立可用场景（CoreMediaIO 屏幕采集 opt-in、异步发现扫描、相机/麦克风权限与中文错误、重新扫描、与 AirPlay 解耦测试）。（软件侧已完成；实体 iPhone 实机采集待验证）

## 7. 许可与合规

- 项目整体 GPLv3；UxPlay 上游源码随仓库保存。
- UxPlay 修改以 patch 形式公开。
- 分发时必须提供完整对应源码、LICENSE、THIRD_PARTY_NOTICES，以及 GStreamer 依赖许可文本。
