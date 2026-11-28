# Xon mobile

Android 优先的 Flutter 客户端。使用 Flutter 3.47.7 / Dart 3.13.5，经 fvm 管理（项目 `mobile/.fvmrc` 固定版本，命令统一用 `fvm flutter`）。手机 APK 在开发机构建，不在电脑端服务所在的 Debian 构建。

服务端安装和手机配对见项目首页的[快速开始](../README.md#快速开始)。iOS 工程已生成，尚未完成 iOS 构建及真机验证。

支持局域网与 Xon 中继两种手动连接方式，同一电脑共用原配对、缓存和草稿。中继支持普通听写与手动播报；连续语音和接听待命暂仅局域网可用。节点配置和电脑启用方式见 [中继说明](../relay/README.md)。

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
