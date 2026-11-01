# Xon

Xon 是 Android 优先的 Flutter App，通过同一局域网 HTTPS/WSS 连接电脑上的 coding agent CLI，支持 Claude Code、Codex、OpenCode 和 Pi。模型认证留在电脑端；当前为个人自用原型，iOS 仅预留工程。

## 功能

- 按 Agent 独立管理项目、对话、模型和草稿，精确续聊原生会话。
- 流式 Markdown、代码与表格、执行过程、任务状态和文件变化。
- 权限审批、结构化问答、会话内记住具体授权，以及手动/AI 标题。
- 图片和文件附件、麦克风听写、手动播报、基于本地 LiveKit 的连续语音。
- 一次性配对、TLS 指纹固定、SQLite 缓存、发送去重和事件重放。

## 目录

| 路径 | 用途 |
| --- | --- |
| server/ | Node/TypeScript 服务端、SQLite、CLI 适配器和测试 |
| mobile/ | Flutter App、Android/iOS 工程和测试 |
| test/shared/ | 手机端与服务端契约测试共用的匿名样例 |
| scripts/ | 编译、服务管理、环境配置、诊断及开发验证脚本 |
| local/ | 个人文档、示例、预留部署流程和调试 probe；Git 忽略，公开构建不依赖它 |

手机自身测试保留在 `mobile/test/` 和 `mobile/integration_test/`，服务端测试保留在 `server/test/`；共享样例的用途和两端引用见 [test/shared/README.md](test/shared/README.md)。

## 环境与检查

服务端需要 Node.js >=22.16，使用原生 `node:sqlite`。手机使用 Flutter 3.47.7 / Dart 3.13.5，Android 最低 API 24。

```sh
ONNXRUNTIME_NODE_INSTALL=skip npm ci
npm run check:server
```

`ONNXRUNTIME_NODE_INSTALL=skip` 避免下载额外 CUDA 运行时；语音 VAD 使用依赖提供的 CPU 运行时。手机检查按现有锁文件使用同一依赖源：

```sh
export PUB_HOSTED_URL=https://pub.flutter-io.cn
npm run check:mobile
```

普通检查使用临时数据和假适配器，不调用真实模型或云语音。已安装 Claude CLI 时，还可先构建，再运行它对本机假 API 的验证：

```sh
./scripts/build.sh
npm run verify:claude-local
```

已安装 Pi 1.4.0 时，可运行真实 CLI 对本机假模型接口的隔离验证，覆盖模型目录、流式输出、工具允许/拒绝、精确续聊、讲解和取消，不调用真实模型：

```sh
npm run verify:pi-local -- /absolute/path/to/pi
```

## 电脑端服务

先在电脑登录所用的 Agent CLI，然后从仓库根目录构建并初始化一次配置：

```sh
./scripts/build.sh
node server/dist/src/main.js init
```

配置默认位于 `~/.config/xon/config.json`，可用 `XON_CONFIG` 指定其他路径。将 `host` 调整为电脑的局域网地址，并按需要设置 `claudeBinary`、`codexBinary`、`opencodeBinary`、`piBinary` 的绝对路径。Pi 默认使用 `~/.local/bin/pi`，可用 `XON_PI_BIN` 覆盖。默认端口为 8765。已有配置、证书和数据库沿用，不重复初始化。

Pi 使用原生 RPC，复用电脑上的登录和模型配置，支持精确续聊、模型选择、流式回复、工具过程、停止及独立语音讲解。当前每次工具调用均需手机确认，不提供三档审批切换、规则记忆或 AI 标题；可手动改名。为使工具确认可靠，Xon 在自己的 Pi 子进程中关闭自动扩展发现和 MCP，仅加载 Xon 权限扩展及明确的内置工具，不修改原 Pi 配置；依赖自定义扩展的 provider 暂不支持。Pi 不提供系统沙箱，项目登记也不构成系统隔离。协议依据 [Pi RPC 文档](https://pi.dev/docs/latest/rpc)，当前验证版本为 1.4.0。

需要保存当前登录 shell 的代理或模型认证环境时，显式执行 `node scripts/export-runtime-env.mjs`。它写入配置旁的私有 `runtime.env`，不输出变量值。

```sh
./scripts/status.sh
./scripts/start.sh             # 未运行则启动，运行中则重启
./scripts/stop.sh
./scripts/start.sh --foreground
```

日常管理脚本加载配置旁的 `runtime.env`、`speech.env` 和 `livekit.env`。数据默认保存在 `~/.local/state/xon/`，日志与 PID 路径由状态脚本显示。当前使用源码目录手动运行，不自动启用 systemd 或开机启动。

源码更新后先编译，确认没有前台或后台任务，再运行 `start.sh`；已有编译产物时它不会自动重建。Git 推送不会自动启用服务，手机断线也不会停止电脑任务。

在电脑交互终端生成一次性配对二维码，手机选择“连接电脑”后扫码或粘贴 JSON；将下面的 `LAN_IP` 换成电脑地址：

```sh
node server/dist/src/main.js pair https://LAN_IP:8765
```

配对信息五分钟过期、仅能使用一次，不分享输出。连接后选择 Agent，再登记项目和开始对话。

## 手机构建与语音

```sh
cd mobile
flutter build apk --debug --target-platform android-arm64
```

跨电脑覆盖调试包需使用同一签名，可通过 `XON_DEBUG_KEYSTORE` 指定已有开发密钥。不要卸载或清数据来规避签名问题。手机工程及真机测试说明见 [mobile/README.md](mobile/README.md)。

语音为可选功能。电脑配置旁的私有 `speech.env` 使用 `VOLCENGINE_SPEECH_API_KEY`、`VOLCENGINE_ASR_RESOURCE_ID`、`VOLCENGINE_TTS_RESOURCE_ID` 和 `VOLCENGINE_TTS_SPEAKER`；密钥不发送到手机。连续语音还需在 Debian x64 运行：

```sh
node scripts/setup-livekit.mjs LAN_IP
```

此命令下载并核验固定版本的 LiveKit，生成私有配置，不启动或重启电脑端服务。启用前仍需核对活动任务。信令/API 仅监听 loopback，手机通过原 HTTPS/WSS 入口连接。

## 脚本说明

| 类别 | 脚本 |
| --- | --- |
| 编译与运行 | build.sh、start.sh、stop.sh、status.sh；server-process.mjs 为共享管理实现 |
| 初始化与维护 | export-runtime-env.mjs、setup-livekit.mjs、generate-app-icons.py |
| 诊断 | trace-run.mjs：只读导出单轮 trace，输出应保存为私有文件 |
| 开发验证 | server-process.test.mjs、verify-execution-process.mjs、verify-conversation-title.mjs、verify-pi-local.mjs、verify-narration.mjs、verify-livekit.mjs |

验证脚本使用临时数据和假提供方；部分需要已安装的 CLI、本地 LiveKit 或测试音频，不加入默认检查。会调用真实模型的个人 probe 和预留 systemd 安装流程留在 `local/`，不作为公开部署入口。

只由电脑端服务的任务终态确认完成；停止任务不会撤销文件修改。CLI 会话、请求 ID 和事件序号保持稳定，未知发送结果使用原请求 ID 对账。完全访问仅由用户明确选择，项目登记不构成系统沙箱。

不提交认证信息、私钥、配对秘密、环境文件、数据库、私人 trace 或原始音频。协作约定见 [AGENTS.md](AGENTS.md)。
