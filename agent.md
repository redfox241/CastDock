# Agent 开发规范

## 强制要求一：每次开发完成后必须完整测试所有功能

适用于本项目的每次代码修改、Bug 修复和功能开发：

1. `swift build`（debug）与 `swift build -c release` 通过。
2. `swift test` 全部通过，不得跳过既有测试；另外运行 `./scripts/test-bridge.sh` 验证 C Bridge 协议。
3. 运行 `./scripts/build-app.sh` 生成 `dist/CastDock.app`、DMG 与源码归档，并覆盖发布到 `/Applications/CastDock.app`。
4. 运行 `./scripts/verify-release.sh` 验证签名、自包含 runtime、安装 helper Bridge 冒烟、DMG 挂载与源码归档清单。
5. 使用 `/Applications/CastDock.app` 启动冒烟。
6. 涉及 UxPlay 时额外验证：
   - `third_party/UxPlay` 源码与补丁可复现构建；
   - 每次修改 UxPlay 必须保存 patch 到 `third_party/patches/`；
   - 保留 GPLv3 LICENSE 与 THIRD_PARTY_NOTICES。
7. 无实体 iPhone 时不得声称实机 AirPlay/USB/蓝牙已验证，最终回复必须列出已验证与仍需实机验证项。

## 强制要求二：本项目整体保持 GPLv3

- 不引入 MacPhoneMirror 代码。
- 不删除 UxPlay 版权/许可声明。
- 分发时提供对应源码与第三方许可文本。
