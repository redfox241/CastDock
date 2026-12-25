# 开发状态

## M0 — 工程骨架（已完成）

- [x] 新项目目录与 SwiftPM 工程（CastDockCore / UI / App）
- [x] GPLv3 LICENSE（UxPlay 上游许可文本）
- [x] UxPlay 上游源码快照：`third_party/UxPlay/`
- [x] AirPlay 槽位配置（名称/端口/MAC，最多 6 个）
- [x] AirPlaySlotManager 进程管理骨架（helper 缺失时安全报错）
- [x] Bridge 二进制协议 + 增量解码器 + 单元测试
- [x] SwiftUI 主窗口骨架
- [x] build-app / build-uxplay 脚本

## M1 — UxPlay Bridge（已完成软件侧，实机待验证）

- [x] UxPlay bridge patch：`third_party/patches/0001-castdock-bridge-output.patch`
- [x] `-bridge-socket <path>` + Unix domain socket server（`renderers/bridge_output.{c,h}`）
- [x] `hello` / `state` / `clientIdentity` / `videoConfig` / `videoFrame` /
      `audioConfig` / `audioPCM` / `log` 消息
- [x] H.264/HEVC Annex-B 关键帧识别与 VPS/SPS/PPS extradata 提取
- [x] 音频 GStreamer `tee` + `appsink` 获取 S16LE 44.1kHz 双声道 PCM
- [x] 客户端重连时重放缓存的身份、配置与状态
- [x] 客户端断线自动重连：单飞连接尝试、退避重试（150/300/600 ms），停止槽位/helper 退出时取消
- [x] 实际构建 UxPlay 1.74 helper（GStreamer 1.28.10 本地官方 framework +
      本地编译 libplist 2.6.0；依赖位于 `build/`，不提交）
- [x] 单 helper 集成测试：启动、bridge hello/state、广告端口、MAC、日志、SIGTERM 干净退出、socket 清理
- [x] 两 helper 并行集成测试：端口 8200/8201/8202 与 8230/8231/8232、MAC 01/02、独立 socket
- [x] `scripts/build-app.sh` 打包 helper 并发布 `/Applications/CastDock.app`
- [x] `scripts/test-bridge.sh` 独立 C 协议测试（`MDUX` 帧、缓存重放、关键帧）
- [ ] 实体 iPhone/iPad 连接、真实 H.264/HEVC/PCM 流验证（当前环境无设备）
- [x] GStreamer 最小运行时已随 app 打包（M5；开发时仍可用
      `CASTDOCK_GSTREAMER_ROOT` 指向 `build/gstreamer/runtime`）

## M2 — 原生视频/音频（软件侧已完成，实机待验证）

- [x] Annex-B 解析/转换：3/4 字节起始码、AVCC/HVCC 互转、SPS/PPS/VPS 与关键帧识别
- [x] 自研 VideoToolbox 解码器（H.264 / H.265 / HEVC）：
  - videoConfig/extradata 配置，空 extradata 时从首个关键帧提取参数集初始化
  - 配置变化/新流自动重建解码 session；已配置后每个 P 帧均送入解码
  - 合成 H.264 与 HEVC 码流回环测试（真实 VideoToolbox 编解码）
- [x] 自研 Metal 渲染器 `MetalVideoRenderer`：
  - NV12（420v/420f）与 BGRA 像素缓冲，`CVMetalTextureCache` 零拷贝
  - BT.709 YCbCr→RGB、aspect-fit 黑边、离屏渲染测试
  - `CVMetalTexture` 保留到 GPU command buffer 完成
- [x] 自研 AVAudioEngine PCM 播放器 `AudioPCMPlayer`：
  - S16LE 44.1kHz 立体声 PCM 转换与 `AVAudioPlayerNode` 调度
  - 每槽位音量滑条，默认 50%，范围 0…1
- [x] 每槽位 `AirPlaySlotSession` + `AirPlaySessionCoordinator`：
  - 消费 Bridge 消息，驱动解码/音频，独立 `NSWindow` + `MTKView` 每会话一窗口
  - 断开/停止时释放会话媒体与窗口
- [ ] 实体 iPhone/iPad 实机验证（真实 AirPlay 音画同步、硬件解码/HEVC、4K、长时运行）

## M3 — 窗口工具条与同机提醒（软件侧已完成，实机待验证）

- [x] 多槽位管理完善：
  - 每槽位独立音量、解码帧计数、告警展示
  - 停止/移除槽位时清理会话、窗口与告警
- [x] `MirrorWindow` 独立窗口（参考 MirDock 投屏屏幕设计）：
  - 40pt 常驻头部工具条：左侧状态圆点＋标题胶囊；右侧音量胶囊（静音、−、0…1 滑条、＋、百分比）与 5 个圆形远程按钮（主屏幕、应用切换器、锁定、控制中心、通知中心）＋最大化/还原
  - 头部空白区域单击拖动、双击最大化/还原由 AppKit `performDrag` / `MirrorWindow.handleHeaderMouseDown` 处理，并带拖动跟踪循环后的近距离/时间窗双击兜底判定
  - 告警与瞬时状态显示为头部下方居中的浮动胶囊，不改变视频区高度
  - 最大化在屏幕可见区（10pt 边距）内按视频原始宽高比计算最大居中矩形（`VideoWindowLayout.aspectFitContentSize`），第二次双击恢复最大化前 frame；还原状态同步与最大化按钮图标/tooltip/强调色切换
  - 视频等比 aspect-fit
- [x] 投屏屏幕状态与反馈（`MirrorOverlayView`）：
  - 首帧前居中显示等待进度、`正在等待 … 投屏/画面…` 标题与平台提示（AirPlay：控制中心“屏幕镜像”选择接收端；USB：解锁并信任）；首帧 `present` 后隐藏并将标题状态点切换为强调色
  - 左下角来源胶囊徽标 `AIRPLAY MIRROR` / `USB CAPTURE`（等宽技术字体、图标、半透明黑底描边）
  - `MirrorVideoView.onPointerDownAtViewPoint`：已接受的指针按下绘制白色扩散涟漪（半径 8→38，0.45s ease-out 淡出）；透明覆盖层 `hitTest` 返回 nil 不拦截事件
  - `MirrorVideoView` 监听窗口 `didBecomeKey` 保持第一响应者，键盘输入持续进入 HID
- [x] 主界面投屏卡片预览：`PhoneScreenPreview` 迷你手机屏幕 mock（刘海、连接图标、`AIRPLAY`/`USB` 标签）、状态胶囊、分辨率胶囊、左下 `LIVE` / `WAITING` / `IDLE` 状态点
- [x] 同一手机 USB + AirPlay 提醒：
  - `DeviceIdentityMatcher` 规范化名称/ID 匹配（AirPlay 名称/设备 ID vs USB 名称/UDID）
  - `USBDeviceMonitor` 通过 AVFoundation muxed 设备发现监听 USB 连接/断开（可注入测试）
  - 仅在 AirPlay 处于 streaming 且 USB 设备匹配时在槽位列表与视频窗口头部显示橙色告警；断开自动清除
  - 不同手机不告警的测试覆盖
- [x] 头部远程按钮已接入 `RemoteControlAction` 回调；未接入蓝牙 HID 时显示 M4 提示，M4 注入真实发送器即可
- [x] 窗口方向自适应（`VideoWindowLayout` + `MirrorVideoWindowController`）：
  - 首帧视频到达时按 `CVPixelBuffer` 像素宽高判定竖屏（高 > 宽）或横屏（宽 ≥ 高），自动调整窗口 frame：横屏优先 960pt 宽视频区，竖屏优先 720pt 高视频区，按屏幕 `visibleFrame` 扣除 40pt 边距与 52pt 头部高度缩放，并以 `constrainedOrigin` 将窗口保持当前顶部/水平中心位置并约束在屏幕可见区内
  - 视频仅在同一方向内改变分辨率或用户手动缩放后，不再改动窗口 frame；竖屏 ↔ 横屏翻转时重新适配
  - 最大化期间方向变化不移动窗口，记录 `pendingFitAfterRestore`，还原最大化时按新方向重新适配
  - 投屏窗口置于 `.floating` 层级并加入 `.canJoinAllSpaces` / `.fullScreenAuxiliary`，始终悬浮在其他普通窗口、全屏 App 与所有桌面之上（新增测试校验）
  - 窗口最小尺寸 320×240（40pt 头部 + 200pt 视频区）；`MirrorHeaderView` 在宽度 < 560pt 时进入紧凑布局：隐藏音量胶囊（滑条/数值/±/静音），保留标题胶囊与 5 个远程按钮 + 最大化按钮且互不重叠，宽窗口恢复显示
- [x] 同机提醒在 M4 进一步收紧为“仅已建立 USB 采集会话（capturing）的 USB 设备”参与匹配

## M4 — USB 与蓝牙 HID（软件侧已完成，实机待验证）

- [x] AVFoundation USB muxed 采集控制器 `AVFoundationUSBCaptureController`：
  - 通过 `AVCaptureDevice.DiscoverySession(.external, .muxed)` 查找设备
  - `AVCaptureVideoDataOutput` 输出 BGRA 像素缓冲
  - `AVCaptureAudioDataOutput` 请求 LPCM S16LE 44.1kHz 双声道
  - 视频/音频采集队列独立回调，停止/错误/状态事件上报
- [x] `USBPCMSampleExtractor`：校验 LPCM 16-bit interleaved，大端规范化小端，提取 PCM 格式与时间戳；含单测
- [x] `AirPlaySessionCoordinator` USB 会话管理：
  - USB 设备出现自动创建独立 `MirrorVideoWindowController` + `AudioPCMPlayer` + 采集控制器
  - USB 视频帧进入 Metal 渲染器，音频进入 AVAudioEngine；显示帧数/音频缓冲计数/错误
  - USB 拔出、窗口关闭或点击停止时释放采集、音频与窗口
  - 同机 USB+AirPlay 告警仅在 USB 采集实际 capturing 且身份匹配时触发；采集失败不告警
- [x] 工具栏与主界面 USB 状态列表；`MainView` 显示蓝牙 HID 状态
- [x] 自研 HID 报告：
  - Absolute Pointer Report Map（Report ID 1，6 字节：按钮 + X/Y 16-bit 小端 0…32767 + wheel int8）
  - Keyboard Report Map（Report ID 2，8 字节输入报告：修饰键 + 保留 + 6 键码，Usage/Logical Maximum 0xDD）+ LED Output Report（Report ID 3，1 字节 5 LED 位 + 3 padding）
  - Consumer Control Report Map（Report ID 4，2 字节 16-bit usage 小端，如音量/静音/播放暂停）
  - `HIDReportMap.descriptor` 合并绝对指针 + 键盘（含 LED 输出）+ Consumer 三个 Application Collection；Report Reference 分别为 `[0x01,0x01]`、`[0x02,0x01]`、`[0x03,0x02]`、`[0x04,0x01]`
  - 头部 5 个远程动作映射为 HID 键盘组合（home/appSwitcher/lock/controlCenter/notificationCenter）
- [x] 自研 CoreBluetooth HOGP 外设 `BLEHIDPeripheral`：
  - 广播 16-bit 服务 UUID `1812` + 本机名称按 UTF-8 边界截断至 22 字节（31 字节 legacy 广播包限制）；GATT 内仍使用完整 128 位 UUID
  - 服务按 Battery `0x180F` → Device Information `0x180A`（Manufacturer / Model / PnP ID）→ HID `0x1812` 顺序安装（每次在前一个服务的 `didAdd` 回调中 add 下一个）
  - HID 服务特征顺序：Protocol Mode `0x2A4E`、HID Information `0x2A4A`（`[11 01 00 03]`）、Control Point `0x2A4C`、Boot Mouse Input `0x2A33`、Boot Keyboard Input `0x2A22`、Boot Keyboard Output `0x2A32`、Report Map `0x2A4B`、Report ID 1/2/4 Input `0x2A4D`（带 Report Reference `0x2908`）、Report ID 3 LED Output `0x2A4D`（`[03 02]`）
  - macOS 适配：`CBPeripheralManager.addService` 会以 `CBErrorUUIDNotAllowed` 拒绝 16 位保留服务 UUID，因此全部使用完整 128 位 Bluetooth Base UUID；写入型特征/Input Report 使用动态 nil value，Battery Level / Protocol Mode / Input Report 由读请求回调返回
  - 含 `0x2908` descriptor 的服务在 macOS 15.4 本机发布与广播正常；诊断日志可观察 central 订阅 `0x2A4D` 报告特征
  - 订阅按目标特征跟踪（`subscribedTargets: [ReportKind: [CBMutableCharacteristic]]`），只有实际被订阅的特征会收到 updateValue；全部退订后重新广播
  - Report 队列与 `peripheralManagerIsReady` 续传、指针队列限长防积压；键盘按键串行 press/release（holdDuration 夹取 0.005–1s）
  - 服务发布/广播/断连失败退避重试
- [x] HID 报告与输入映射（`HIDReports.swift`、`HIDInputMapping.swift`）：
  - `HIDPointerReport`：按钮 3 bit + 5 bit padding + 绝对 X/Y 16-bit 小端（0…32767，原点左上）+ wheel int8，共 6 字节；Report ID 1
  - `HIDKeyboardReport`：修饰键 1 + 保留 1 + 6 键码，共 8 字节；Report ID 2；`HIDConsumerReport`：16-bit usage，共 2 字节；Report ID 4；LED 输出 1 字节；Report ID 3
  - `HIDPointerInputEncoder`：按下/移动/抬起/重置、按钮状态、精确滚动累积（触控板 24px/步，行滚动 1 单位/步）并输出带 wheel 的 `HIDPointerReport`
  - `PointerInputGeometry`：与 `MetalVideoMath.aspectFitVertices` 一致的 aspect-fit 内容矩形；视图坐标（左下原点）→ 归一化左上原点；黑边命中返回 nil，拖动/滚动使用边缘钳制
  - `HIDKeyboardUsage`：US ANSI 字符表（含 Shift 符号）+ macOS 物理键码表（含方向键、Home/End/PageUp/PageDown、Forward Delete、F1–F12 与数字键盘）
- [x] 镜像窗口输入捕获 `MirrorVideoView`（MTKView 子类）：
  - `mouseDown/mouseDragged/mouseUp`：仅视频内容区内点击生效；点击按 **定位移动报告（无按键）→ 等待 `pointerSettleDelay`（默认 60ms）→ 按下报告（同一坐标）→ 抬起报告** 发送，避免 iOS 忽略按键报告内 X/Y 或丢弃紧邻移动的按下；`pointerSettleDelay` 内松开会由按下任务补发 press + 短 hold + release；按住拖动发送带左键的绝对移动报告，抬起发送按钮清零报告；黑边点击忽略
  - `scrollWheel`：视图坐标钳制到视频区域后经编码器累积发送带 wheel 步进的 `HIDPointerReport`（Report ID 1）
  - `keyDown`：`MacKeyboardInput` 将字符/物理键码 + Shift/Option/Control 转为 HID 键盘 stroke；Command 组合键与未映射字符交还 AppKit（保留 ⌘W/⌘Q 等系统快捷键）
  - 未收到订阅或蓝牙未连接时 `onInput` 返回 false，窗口头部限频提示“蓝牙 HID 尚未接入”
  - 显示窗口时设为 first responder；`present(pixelBuffer:)` 同步记录视频像素尺寸用于坐标换算
- [x] `AirPlaySessionCoordinator`：
  - `performInput(_:)` 将 `.pointer` / `.keyboard` 转发给共享 BLE HID；AirPlay 与 USB 镜像窗口均接入同一输入回调
  - `restartBluetooth()` 支持主界面“重新广播”
  - `windowController(forSlotID:)` 供测试/检查读取窗口
- [x] 工具栏远程按钮通过 Coordinator 接入 BLE HID 发送器；主界面新增“蓝牙 HID 控制”区（状态、广播名称、配对步骤、重新广播）
- [x] 测试覆盖：HID 报告字节/合并 Report Map（指针含 wheel、键盘含 LED、Consumer）、指针编码器（点击/拖动/滚动累积）、aspect-fit 坐标几何、键盘用法映射、`MirrorVideoView` 合成 NSEvent 悬停→按下→拖动→抬起时序、快速点击补发、滚动步进、键盘、黑边忽略、拒绝提示、NSWindow 命中/事件分发、Coordinator 输入转发与重新广播；投屏窗口头部 320pt 最小宽度布局 / 960pt 宽屏音量胶囊 / 静音恢复、等待层与来源徽标、首帧隐藏等待层、涟漪（接受时出现、拒绝时不出现）、视频比例最大化矩形、双击兜底判定
- [ ] 实体 iPhone USB 实机验证（`.external` muxed 采集、视频 BGRA 帧、LPCM 音频设置是否被设备接受）
- [ ] 实体 iPhone BLE 配对、辅助触控指针点击/拖动/滚动、键盘输入与真实 HOGP Report 接收的目视验证
- [ ] 头部 5 个远程按钮的实机键位映射确认（当前为 provisional mapping）
- [ ] 多 HID 应用共存排查：同一 Mac 上若同时运行其他 BLE HID 外设应用（共用蓝牙地址与电脑名），iPhone 会把它们当成同一设备并沿用缓存的 Report Map；实机验证时需只运行 CastDock 并在 iPhone 忽略旧设备后重新配对（已写入 README 与主界面提示）；同时 CastDock 的 GATT 已按常见 BLE 鼠标/键盘布局对齐（Report ID 1 绝对鼠标 6 字节含 wheel / 2 键盘 / 3 LED 输出 / 4 Consumer，服务顺序 Battery→DeviceInfo→HID），以兼容既有绑定
- [ ] 诊断日志：`BLE read:` / `BLE write:` / `BLE pointer input active` / `BLE pointer rejected` 可用于判断 iPhone 是否重新读取 Report Map 及窗口输入是否到达 BLE

## M5 — 打包分发（软件侧已完成，实机/公证待验证）

- [x] 自包含 GStreamer 1.28.10 最小运行时打包脚本 `scripts/package-gstreamer.py`
  - 递归解析 helper / scanner / 12 个最小插件依赖闭包（26 个 dylib + 12 插件，约 73 MiB）
  - 保留 GStreamer 内部相对 rpath，helper rpath 改为 `@loader_path/../Resources/gstreamer/lib`
  - 校验无残留绝对 rpath/框架绝对路径依赖
- [x] `scripts/build-app.sh` 打包 helper + GStreamer runtime 到 `Contents/Resources/gstreamer`
- [x] 复制 GStreamer 完整第三方许可文本与版本清单（`Contents/Resources/Licenses/GStreamer`）
- [x] 生成完整项目 + 应用 + UxPlay 对应源码归档：
  `Contents/Resources/OpenSource/CastDock-<version>-source.tar.gz`
- [x] `Contents/Resources/OpenSource/GStreamer-SOURCES.md` 记录 GStreamer 对应源码版本与上游来源
- [x] `scripts/build-third-party-source-archive.sh` 生成伴随分发的第三方源码归档
      `dist/CastDock-<version>-third-party-sources.tar.gz`
      （GStreamer 1.28.10 全模块 + FFmpeg 7.1 + GLib 2.82.4 + PCRE2 10.42 +
      ORC 0.4.42 + zlib 1.3.1 + bzip2 1.0.8 + libffi-meson-3.2.9999.5 +
      proxy-libintl 0.5 + Cerbero 补丁；含 SHA-256 清单，并复制清单到 App
      `Contents/Resources/OpenSource/ThirdParty-Sources-Manifest.md`）
- [x] 自包含 helper 从独立打包目录启动验证：无 dev 环境变量、无 build rpath，Bridge `hello`/`state`/端口/MAC/干净退出均通过
- [x] `scripts/build-dmg.sh` 生成并 ad-hoc 签名 `dist/CastDock-<version>.dmg`，`hdiutil verify` + `codesign --verify`
- [x] 应用图标：`design/icon/AppIcon-source.webp` 源图、`scripts/render-app-icon.swift` + `scripts/build-app-icon.sh` 生成 10 档 iconset 与 `Sources/CastDock/Resources/AppIcon.icns`，`Info.plist` 写入 `CFBundleIconFile=AppIcon`，打包进 `Contents/Resources/AppIcon.icns`（`swift run` 开发运行时经 SwiftPM resource bundle 加载）；已纳入 `verify-release.sh` 与 `M5PackagingTests` 校验
- [x] 安装 App / helper 签名校验、启动冒烟；`/Applications/CastDock.app` 保持不动
- [x] `scripts/verify-release.sh` 一键发布验证（签名、自包含 helper Bridge 冒烟、rpath 审计、DMG 挂载、许可与源码归档清单）
- [x] `build-app.sh` / `build-dmg.sh` / `scripts/notarize.sh` 支持可选 `SIGN_IDENTITY` + `NOTARY_PROFILE`（Developer ID hardened runtime 签名、notarytool 提交/装订；当前默认 ad-hoc，`NOTARY_DRY_RUN=1` 已验证脚本路径）
- [ ] Apple Developer ID 实际签名与公证（当前环境无证书/凭据，仅有 ad-hoc 签名）
- [ ] 实体 iPhone/iPad 实机 AirPlay/USB/BLE HID 全链路验证（当前环境无设备）

## M6 — 红果短剧广告自动上滑（软件侧已完成，默认关闭，实机待验证）

- [x] 设置页新增“短剧广告自动上滑”开关（红果短剧 · AirPlay），持久化 `com.castdock.adAutoAdvance.enabled`，默认关闭；附“测试上滑”按钮
- [x] AirPlay 解码帧旁路抽帧（0.5s 节流，不阻塞 Metal 渲染），仅在开关开启、单路 AirPlay streaming、蓝牙 HID 已连接时运行
- [x] `VisionAdTextRecognizer`：本机 `VNRecognizeTextRequest`（`zh-Hans` + `en-US`，不纠正语言，最小文本高度 0.008）
- [x] `AdAutoAdvanceDetector` 状态机：
  - 广告标识（广告/赞助/推广/品牌广告）、CTA 关键词、跳过关键词、倒计时 token（`5s`/`5秒`/`跳过 5s`/`广告 5s`/裸数字需广告上下文）
  - 至少 2 次广告证据确认 + 倒计时确认（显式单位或 ≥2 次样本）；倒计时消失超过 1.2s 且广告页仍在 → 进入结束判定 0.45s → 触发一次上滑
  - App 自行切走（广告标识消失）、用户手动操作、超时、蓝牙未连接均不滑；触发后 3s 冷却，同一广告不重复滑
- [x] `HIDAutoSwipeGesture` 分步上滑计划（定位 → 80ms → 按下 → 220ms/8 步上移 → 20ms → 抬起），Coordinator 按步间延迟逐条发送；中断/失败补发抬起防按键卡住
- [x] 安全护栏：多路 AirPlay 时暂停并提示；手动输入取消进行中的自动上滑并释放指针；关闭开关立即取消并失效在途 OCR 结果
- [x] 自动化测试：解析、状态机、上滑计划、开关持久化、Coordinator 集成（17 个新测试）
- [ ] 实体 iPhone 红果短剧真实广告样本验证、关键词/阈值调参
- [ ] 实机确认辅助触控拖动在红果短剧中可稳定翻到下一个视频、AirPlay 帧下 OCR 读秒命中率

## M7 — USB 投屏独立场景修复（软件侧已完成，实机待验证）

- [x] 根因修复：新增 `CoreMediaIOScreenCapture.enable()` 设置 `kCMIOHardwarePropertyAllowScreenCaptureDevices`，此前未 opt-in 导致 AVFoundation 永远发现不到 USB iPhone
- [x] `AVFoundationUSBDiscovery.prepare()` 在主线程执行 CoreMediaIO opt-in → 请求相机权限 → 主线程暖机，返回授权结果；`USBDeviceMonitor` 仅在相机已授权时枚举设备并发布 `cameraAuthorized`，每次枚举前在主线程重新设置 CoreMediaIO 属性（与 MirDock 的 `ScreenCaptureGate` 一致）
- [x] `USBDeviceMonitor` 准备后 6 秒内每 250ms 扫描 + 常驻 2 秒轮询 + 连接/断开通知，覆盖解锁/首次信任/设置中授权后的延迟出现
- [x] `AVFoundationUSBCaptureController`：过滤 Apple/空厂家的 external muxed 设备；启动前请求相机权限（首次授权自动开始）；音频输出改为可选（无法添加时仅视频）；视频连接请求 60fps；session 配置/启动移至串行队列；start token 防止停止后被旧回调重新启动；`sessionPreset` 增加 `canSetSessionPreset` 保护
- [x] `AirPlaySessionCoordinator`：USB 会话失败/未就绪时每 2 秒自动重试；用户停止/关窗取消重试；`rescanUSBMirroring()` 立即重试；USB 帧/音频状态刷新限频到约 4Hz 避免每帧触发 SwiftUI 重绘
- [x] UI：相机未授权时显示权限卡片 + “打开系统设置”；无设备时提示解锁/首次信任；USB 区域常驻标注“独立场景，与 AirPlay 互不影响”
- [x] 运行时失败处理：监听 `AVCaptureSession.runtimeErrorNotification` + 5 秒首帧 watchdog；失败时停止并替换新 `AVCaptureSession`，上报可操作错误；Coordinator 保留窗口原地每 2 秒重试同一采集器（不再永久卡在等待画面）
- [x] 自动化测试：授权前不枚举、授权后刷新即发现、准备后设备扫描、失败会话自动重试恢复（复用同一窗口/采集器）、用户停止后不自动重启、USB 独立于 AirPlay、权限/设备/无画面错误文案
- [ ] 实体 iPhone 实机验证：首次相机授权弹窗、解锁 + 信任后 USB 采集画面/音频、锁定后解锁自动恢复、关闭重开后的稳定性（当前环境未检测到已连接 iPhone 或设备处于锁定状态时 `iOSScreenCaptureAssistant` 报 `valeria connection not seen`）

## M8 — CPU 性能排查与优化（软件侧已完成）

- [x] 进程采样定位：开启广告自动上滑时 Vision OCR（`VNRecognizeTextRequestRevision3` / `CoreMLBatchProcessingQueue` / Espresso / vImage）是主要热点；关闭后 OCR 线程消失，主进程仍约 45% CPU，采样显示主线程持续在 `NSDisplayCycleFlush → updateConstraints → SwiftUI 布局`，根因是 `decodedFrames` 每帧触发 `@Published` 导致 60fps 整棵 SwiftUI 重算
- [x] Coordinator 将 `decodedFrames` 的发布节流为最多 2Hz（0.5s 窗口 + 尾部合并更新，统计值仍会收敛；会话停止/移除/关闭时取消挂起任务并清零）
- [x] 文档记录：`uxplay` helper 的 GStreamer 本地 `fakesink` 视频管线仍占约 6%～15% CPU，后续可评估 `-vs 0` 或在解复用后跳过本地解码（需实机验证音画与帧率协商）
- [ ] 实机复测：在真实 AirPlay 投屏下对比优化前后 `top`/`sample`（待用户重新连接 AirPlay 后确认；广告自动上滑若开启需再做 ROI/降频/快速 OCR 优化）
