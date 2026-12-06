# Xon mobile

Android 优先的 Flutter 客户端。使用 Flutter 3.47.7 / Dart 3.13.5，经 fvm 管理（项目 `mobile/.fvmrc` 固定版本，命令统一用 `fvm flutter`）。手机 APK 在开发机构建，不在电脑端服务所在的 Debian 构建。

服务端安装和手机配对见项目首页的[快速开始](../README.md#快速开始)。iOS 工程已生成，尚未完成 iOS 构建及真机验证。

支持局域网与 Xon 中继两种手动连接方式，同一电脑共用原配对、缓存和草稿。中继支持普通听写与手动播报；连续语音和接听待命暂仅局域网可用。节点配置和电脑启用方式见 [中继说明](../relay/README.md)。

## 连接开发主机

开发主机可以是持续运行的云服务器或开发机。打开「连接开发主机」或「添加开发主机」，点「扫描配对二维码」，手机按二维码指定的方式连接。连接面板持续显示等待时间和自动重试状态，直到明确成功或失败，失败说明保留在面板中。配对已保存但连接失败时，点击「重试连接」沿用现有配对。

二维码中的内网地址需要手机能访问同一内网（例如同一局域网或 VPN）。内网地址超时或网络不可达时，会提示检查内网连接、Xon 服务、防火墙，或启用并手动选择 Xon 中继跨网络连接；公网地址和中继显示各自的排查建议。超时不能单独证明手机与主机不在同一内网，证书与配对失效也有独立提示。

## 新建项目

在「新建项目」中浏览电脑上的目录，选择已有文件夹，或点击「新建文件夹」在当前目录下创建一级子目录。弹窗确认后即在电脑上创建，目录列表留在父目录，「项目文件夹」显示已选中的新目录。点击「确认并开始聊天」登记项目。退出页面时，已创建的目录会保留。旧版电脑端仍可登记已有文件夹，创建文件夹需要更新电脑端服务。

## 从源码构建 Android APK

在装有 Android SDK 和 fvm 的构建环境中获取源码，从仓库根目录执行。App 构建环境与运行 Agent 的开发主机可以不同：

```sh
cd mobile
fvm install 3.47.7
export PUB_HOSTED_URL=https://pub.flutter-io.cn
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
fvm flutter pub get --enforce-lockfile
fvm flutter build apk --debug --target-platform android-arm64 --target lib/main.dart
```

将 `build/app/outputs/flutter-apk/app-debug.apk` 传到 Android 手机上安装，最低要求为 Android 7.0（API 24）。已有安装更新时沿用原签名，覆盖安装以保留配对和数据；签名配置见下文。

## Release APK 与统一发布

GitHub 的 **Release** 工作流会将 Android APK 与服务端安装包上传到同一个 Release 草稿，版本使用 `v0.0.1-alpha.1` 等统一标签，操作步骤和签名 Secrets 见[统一发布指南](../server/README.md#统一发布-android-与服务端)。

本地验证 Release APK 时，通过私有环境配置提供 `XON_RELEASE_KEYSTORE`、`XON_RELEASE_STORE_PASSWORD`、`XON_RELEASE_KEY_ALIAS` 和 `XON_RELEASE_KEY_PASSWORD`，准备 Android SDK、JDK 17，并先按上面的锁文件命令安装 Flutter 依赖。从仓库根目录运行：

```sh
node scripts/build-android-release.mjs --version 0.0.1-alpha.1 --build-number 77
```

`flutter` 需在 PATH 中；fvm 环境可将 `XON_FLUTTER_BIN` 指向固定 SDK 内的 `bin/flutter`。脚本构建 ARM64 Release APK，核对实际包名、版本名、构建号、架构与签名证书，再输出 APK、SHA-256 校验文件和公开的版本/证书指纹声明。发布构建不使用随机调试签名；本地调试签名与默认 SDK 配置保持原样。构建号须大于已分发安装包，覆盖更新仍需使用兼容的原签名。

## 开发与验证

中继传输测试使用 Node/OpenSSL 和独立 loopback 夹具。单独运行 `fvm flutter test` 前先在仓库根目录执行 `npm run build`；根目录 `npm run check:mobile` 会自动构建夹具依赖。Android 的 `integration_test/relay_network_test.dart` 使用 `XON_RELAY_IDENTITY` 测试定义和独立假服务，通过临时 `adb reverse` 端口连接；不能传入生产配对。原生集成使用 `--no-uninstall`，测试结束后同签名覆盖普通 main.dart 包。

```sh
export PUB_HOSTED_URL=https://pub.flutter-io.cn
fvm flutter pub get --enforce-lockfile
fvm flutter analyze --no-pub
fvm flutter test --no-pub
```

历史同步的独立假服务 UI 验证：`flutter test --no-uninstall integration_test/history_sync_test.dart -d DEVICE_ID`。也可用 `flutter drive --keep-app-running --driver=test_driver/integration.dart --target=integration_test/history_sync_test.dart -d DEVICE_ID`；drive 必须加 `--keep-app-running`，否则默认会在结束时卸载测试包。结束后覆盖安装同签名的普通 `lib/main.dart` 包。

真实电脑端服务联调使用 `integration_test/server_test.dart`，通过仓库外的私密 JSON 文件传入一次性配对数据；不要将配对秘密或设备凭据写入源码。

Android 11+ 支持同 Wi-Fi 下无线调试：开发者选项打开「无线调试」，在配对码页面执行 `adb pair IP:配对端口`，配对后必要时再执行 `adb connect IP:调试端口`。端口可能不同。参见 [Android 官方说明](https://developer.android.com/tools/adb#wireless-android11-commandline)。

跨 Mac / Debian 更新同一台手机时需沿用原调试证书，否则 Android 会拒绝覆盖安装。可通过 `XON_DEBUG_KEYSTORE=/absolute/path/debug.keystore` 指定已有开发密钥，不覆盖 SDK 默认密钥，不提交密钥到 Git。只适用于调试包；正式发布签名另行配置。

语音端到端测试 `integration_test/voice_test.dart` 需要仓库外的私密 JSON 文件，包含 `XON_TEST_PAIRING`（一次性配对 JSON 字符串）和 `XON_TEST_PCM`（16kHz/16bit/单声道 PCM 的 Base64）。固定音频建议为「不要使用工具，请只回复语音对话测试成功」。测试会使用真实云端服务、播放器和麦克风，完成后重新构建普通 `main.dart` APK 再交付，不能分发内嵌测试输入的集成测试 APK。

```sh
flutter test integration_test/voice_test.dart -d DEVICE_ID --dart-define-from-file=/private/path/voice-test.json
```
