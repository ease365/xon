# Xon Server

Xon Server 运行在云服务器或开发机上，在当前用户下调用 Claude Code、Codex、OpenCode 或 Pi，管理项目、任务、配对和语音。模型登录与认证保留在开发主机上。

[返回项目首页](../README.md) · [首次使用](../README.md#快速开始) · [公网中继部署](../relay/README.md) · [手机构建](../mobile/README.md)

源码版命令从**仓库根目录**执行，使用 `./bin/xon`；发布包安装后使用 `xon`，可从任意目录执行。已有身份、证书和数据库沿用，不为升级重复初始化。

- [源码开发与运行](#源码开发与运行)
- [Xon 公网中继](#xon-公网中继)
- [同步项目历史](#同步项目历史)
- [Xon 小助手](#xon-小助手)
- [可选语音](#可选语音)
- [发布包安装](#发布包安装)
- [环境与检查](#环境与检查)
- [脚本说明](#脚本说明)
- [构建与发布服务端安装包](#构建与发布服务端安装包)
- [统一发布 Android 与服务端](#统一发布-android-与服务端)

## 源码开发与运行

在开发主机上准备 Git、Node.js >=22.16（含 npm）、OpenSSL，以及至少一种已安装并登录的 Agent CLI。在终端获取源码并配置：

```sh
git clone https://github.com/ease365/xon.git
cd xon
ONNXRUNTIME_NODE_INSTALL=skip npm ci
npm run build
./bin/xon setup
```

`setup` 会检测 CLI，并询问主机 IPv4 地址和端口，默认端口为 `8765`。填写主机网卡上的具体 IPv4 地址；局域网直连时该地址需能被手机访问，通过公网中继时手机无需直连这个地址。随后在向导中选择是否配置语音，默认跳过；已有配置、证书和项目会保留。

云服务器或异地开发机先按[公网中继](#xon-公网中继)配置中继，再启动服务。同一局域网内直连可直接启动：

```sh
./bin/xon start
./bin/xon status
```

所用 CLI 显示“已找到”、`status` 显示服务运行中后，执行 `./bin/xon pair --transport relay` 生成公网配对码，或执行 `./bin/xon pair` 生成局域网配对码，再按[使用步骤](../README.md#3-使用)在手机扫码。已有服务修改中继配置后，需先完成在途任务，再运行 `./bin/xon restart` 生效；`start` 重复执行不会重启现有服务。

配置默认位于 `~/.config/xon/config.json`，可用 `XON_CONFIG` 指定其他路径。按需要设置 `claudeBinary`、`codexBinary`、`opencodeBinary`、`piBinary` 的绝对路径。Pi 默认使用 `~/.local/bin/pi`，可用 `XON_PI_BIN` 覆盖。若需手动初始化，可在依赖安装和构建后执行 `node server/dist/src/main.js init`，再将 `host` 设为主机网卡上的具体地址。已有配置、证书和数据库沿用，不重复初始化。

### 文件变化

要在 Android 的「本轮文件变化」中查看行级差异，可在 Debian 配置中为对应 Agent 的项目条目添加 `"fileDiff": true`，在电脑端服务下次启动后对新任务生效。清单按本轮前后核对，可能包含同时运行的其他程序的改动。符合条件的文本补丁在电脑上保留 30 天，由发起任务的配对设备联网按需读取。Git 项目的正文采集使用本机 Git 的忽略规则，非 Git 项目也支持。旧任务和未开启的项目显示文件清单。

### Pi 的能力与权限

Pi 使用原生 RPC，复用电脑上的登录和模型配置，支持精确续聊、模型选择、流式回复、工具过程、停止及独立语音讲解。当前每次工具调用均需手机确认，不提供三档审批切换、规则记忆或 AI 标题；可手动改名。为使工具确认可靠，Xon 在自己的 Pi 子进程中关闭自动扩展发现和 MCP，仅加载 Xon 权限扩展及明确的内置工具，不修改原 Pi 配置；依赖自定义扩展的 provider 暂不支持。Pi 不提供系统沙箱，项目登记也不构成系统隔离。协议依据 [Pi RPC 文档](https://pi.dev/docs/latest/rpc)，当前验证版本为 1.4.0。

### 环境与进程管理

需要保存当前登录 shell 的代理或模型认证环境时，显式执行 `node scripts/export-runtime-env.mjs`。它写入配置旁的私有 `runtime.env`，不输出变量值。

电脑端配置 `ANTHROPIC_BASE_URL` 后，Xon 查询模型目录时默认开启 Claude Code 网关发现。支持发现的 Claude Code 会从兼容网关的 `/v1/models` 获取模型，按 Claude Code 的规则收录 ID 中含 `claude` 或 `anthropic` 的条目。可在 `runtime.env` 设置 `CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY="0"` 关闭。详见 [Claude Code 网关发现规则](https://code.claude.com/docs/en/llm-gateway-protocol#model-discovery)。

```sh
./scripts/status.sh
./scripts/start.sh             # 未运行则启动，运行中则重启
./scripts/stop.sh
./scripts/start.sh --foreground
```

日常管理脚本加载配置旁的 `runtime.env`、`speech.env` 和 `livekit.env`。数据默认保存在 `~/.local/state/xon/`，日志与 PID 路径由状态脚本显示。当前使用源码目录手动运行，不自动启用 systemd 或开机启动。

源码更新后先编译，确认没有前台或后台任务，再运行 `start.sh`；已有编译产物时它不会自动重建。Git 推送不会自动启用服务，手机断线也不会停止电脑任务。

源码目录也可用 `./bin/xon setup|start|status|stop|restart|pair|doctor`；需要本机 Node 和已编译服务。`scripts/start.sh` 保持“运行中则重启”，新 `xon start` 则只确保启动；两种入口共用进程所有权核对和活动任务保护。

在电脑交互终端生成一次性配对二维码，手机选择“连接电脑”后扫码或粘贴 JSON；将下面的 `LAN_IP` 换成电脑地址：

```sh
node server/dist/src/main.js pair https://LAN_IP:8765
```

配对信息五分钟过期、仅能使用一次，不分享输出。连接后选择 Agent，再登记项目和开始对话。

## Xon 公网中继

手机也可通过公网中继连接电脑，无需账号或开通邀请码。公网节点只验证设备并转发端到端 TLS 密文；项目、会话、Agent 和语音认证继续留在电脑。先按 [中继部署说明](../relay/README.md) 部署独立节点并配置可信 HTTPS/WSS，然后在电脑配置：

以下使用发布包命令；源码运行时将 `xon` 替换为 `./bin/xon`。

```sh
xon relay enable https://relay.example.com
xon relay status
```

配置不启动或重启服务。确认没有活动任务后，按原管理方式启用新版服务，再生成中继配对二维码：

```sh
xon pair --transport relay
```

手机“连接电脑”选择“Xon 中继”，再扫码或粘贴；电脑不需要公网 IP 或端口映射。已有局域网配对可在电脑连接面板手动切换，不重配、不复制聊天缓存；发送结果未知时先对账。同一电脑记住上次连接方式，不自动换通道。

中继支持聊天、审批、附件、普通听写和手动播报，连续语音和语音接听暂仅局域网可用。`./bin/xon relay disable` 保存关闭配置，下次启动生效，保留身份与配对。节点独立验证使用 `npm run check:relay`；首期单节点运行，不直接使用多副本轮询负载均衡。

手机的「电脑连接」面板可添加多台电脑。点击已保存的电脑即可切换，并恢复这台电脑上次使用的 Agent 和会话。切换时原电脑上的任务会继续。通过单台电脑的菜单移除时，只清理这台电脑的本机配对和缓存。

## 同步项目历史

连接支持此能力的电脑端服务，选择 Agent，在侧边栏长按项目并选择“同步历史对话”。同步只读取该项目目录；进度显示新增、更新、跳过与失败数量。关闭进度面板后任务仍可继续，重新打开会查询尚未确认的原任务；取消保留已完成的导入。旧版服务端不显示入口。

导入正文沿用普通聊天和离线缓存，保留能取得的时间，不生成历史任务状态、耗时或文件变化。再次同步按原生消息标识去重；手动改名优先，删除 Xon 对话不会删除原生历史，也不会在下次同步自动恢复。正在执行、来源变化或无法可靠关联的已有会话会跳过并提示，原生记录消失时保留已导入内容；缺失的原生会话不能继续发送，也不会自动创建替代。

历史读取不调用模型、不改写原生文件。首次续聊仍使用 Xon 的模型及权限设置，不继承终端完全访问授权。当前验证版本为 Claude Code 2.1.302（官方历史 SDK 0.3.316）、Codex 0.164.0、OpenCode 2.0.32、Pi 1.4.0。Claude 使用 SDK 会话读取接口，Codex 使用 app-server 分页读取，OpenCode 使用本地 v2 API，Pi 只读解析当前分支并保留仍存在的压缩前正文；旧格式无法安全读取时明确失败，不迁移原文件。第一版不包含自动扫描、跨电脑搬迁、工具历史或分支选择器。

## Xon 小助手

在已配置 LiveKit 的对话开启连续语音即可与小助手交流。明确交代的事项由当前项目和 Agent 办理，电脑确认接单后可挂断。当前执行中也可用“和小助手说话”交代后续事项。审批在手机屏幕处理，小助手的低风险代答可在助手记录核对。

Android 可在设置中开启“接听待命”。手机保持到电脑的连接时，可以接收待回答的问题和重要结果来电。可在系统设置检查 Xon 通知、锁屏通知和后台运行条件。错过的来电保存在助手记录。

## 可选语音

语音为可选功能，在电脑配置旁的私有 `speech.env`（权限 `0600`）中选择服务商，密钥不发送到手机。`xon setup` 首次配置语音时可选择 `volcengine` 或 `mimo`；已有配置不会被覆盖。

- 火山：`XON_SPEECH_PROVIDER="volcengine"`，配合 `VOLCENGINE_SPEECH_API_KEY`、`VOLCENGINE_ASR_RESOURCE_ID`、`VOLCENGINE_TTS_RESOURCE_ID` 和 `VOLCENGINE_TTS_SPEAKER`。未指定服务商时沿用火山，兼容旧配置。
- 小米 MiMo：`XON_SPEECH_PROVIDER="mimo"`、`MIMO_API_KEY`，可选 `MIMO_TTS_VOICE`（默认 `mimo_default`，也可使用官方预置音色，如 `茉莉`）。ASR/TTS 分别使用 `mimo-v2.5-asr` / `mimo-v2.5-tts`，同时覆盖普通听写、手动播报与 LiveKit 连续语音。示例（占位 Key 需在电脑私有文件内替换）：

```dotenv
XON_SPEECH_PROVIDER="mimo"
MIMO_API_KEY="replace-with-your-private-key"
MIMO_TTS_VOICE="mimo_default"
```

MiMo ASR 在手动结束录音或 LiveKit VAD 收句后，将内存中的 16 kHz 单声道 PCM 封装成 WAV，再一次上传并取得最终转写；录音期间不提供实时临时文字。每句仍最多 60 秒。MiMo TTS 的手动播报返回 MP3，Xon 讲解按句请求 SSE 音频，将 24 kHz 单声道 PCM 流直接送入 LiveKit；这是分句请求加流式音频输出。取消会关闭上游，原始音频不落盘。模型和格式依据 [MiMo ASR](https://mimo.mi.com/docs/zh-CN/api/audio/Speech-Recognition) 与 [MiMo TTS](https://mimo.mi.com/docs/zh-CN/api/audio/tts-post) 官方文档。

配置只在下次启动时加载。源码变化需先构建；启用前核对活动任务，不能中断在途任务。连续语音还需在 Debian x64 运行：

```sh
node scripts/setup-livekit.mjs LAN_IP
```

此命令下载并核验固定版本的 LiveKit，生成私有配置，不启动或重启电脑端服务。启用前仍需核对活动任务。信令/API 仅监听 loopback，手机通过原 HTTPS/WSS 入口连接。

连续语音通常在检测到约 1.2 秒停顿后收句。火山提供临时转写时，已有转写连续 3 秒没有实质文字变化也会收句。MiMo 依靠 VAD 停顿或单句时长上限收句；两者都等待 ASR 最终文本后才提交。

语音开通话的分段耗时记录在手机「连接诊断」中。服务端建房和手机信令、媒体就绪、启麦使用毫秒计时。

若同一局域网连接的媒体建立偏慢，可给本工具生成的配置启用 ICE Lite。对经过 NAT 或使用 VPN 的连接，先在隔离环境验证连接性。以下命令只更新配置，待服务下次启动时生效。

```sh
node scripts/setup-livekit.mjs LAN_IP --enable-ice-lite
```

需要恢复完整 ICE 时，执行同一命令并将选项换为 `--disable-ice-lite`。

## 发布包安装

从 [GitHub Releases](https://github.com/ease365/xon/releases) 获取已发布版本；一行安装入口已提供。安装发布包无需下载源码；需要参与开发时，按[源码方式](#源码开发与运行)运行。

目标为 Debian 12 / Ubuntu 22.04 及以上的 Linux x64（glibc）。核心包包含编译后的服务和基础/共享小依赖，大依赖分别发布独立组件，安装机器无需 Git 或 npm；需要 curl、tar/gzip、coreutils 和 openssl。新版安装器优先使用支持 `node:sqlite` 的 Node.js >=22.16，其次复用 Xon 已有运行时；缺少时从同一 Release 下载并校验固定 Node.js 22.22.3，不修改全局环境。所用 Agent CLI 仍需自行安装并登录；Claude Agent SDK 只保留历史读取所需的 JavaScript，不附带另一份 Claude 可执行文件。

Alpha/Beta/RC 测试版需明确指定版本，以下以已发布的 `0.0.1-alpha.2` 为例；安装其他测试版时替换 `XON_VERSION`：

```sh
curl -fsSL https://raw.githubusercontent.com/ease365/xon/main/install.sh | XON_REPO=ease365/xon XON_VERSION=0.0.1-alpha.2 sh
```

不指定版本时仅选择最新正式版，不自动选择测试版；仓库已有正式版时可使用：

```sh
curl -fsSL https://raw.githubusercontent.com/ease365/xon/main/install.sh | XON_REPO=ease365/xon sh
```

安装入口直接使用 `main` 分支的 `install.sh`，通过管道右侧的 `XON_REPO` 指定下载仓库；使用 Fork 时需同时替换 URL 和 `XON_REPO`。脚本从已发布 Release 下载服务端和组件，默认只选正式版；仓库只有测试版时，必须显式设置 `XON_VERSION`。也可从对应 Release 下载已填入仓库地址的 `install.sh`，执行 `XON_VERSION=0.0.1-alpha.2 sh install.sh`。修改 `main` 上的安装器时，需保持对已发布安装包的兼容。

安装依次执行「检查安装环境 → 依赖下载 → Xon Server 下载 → 校验并安装」，以 `[1/4]` 等编号紧凑分组。标题为 `XON Server Installer`，副标题为「手机访问云服务器上的Agent」；终端使用冰蓝色文字强调步骤、绿色 `✓` 表示完成、`→` 表示进行中、`!` 表示失败，不修改终端背景。`NO_COLOR` 可关闭颜色，`TERM=dumb` 或非交互日志使用纯文本；安装成功后显示底部横线，再进入首次配置或给出后续命令。

依赖优先复用，缺少时先下载 Node.js 和 Claude SDK，再下载 Xon Server。新版 format 3 发布清单 `xon-release.json` 提供下载计划，核心包内清单再次核验组件与版本；旧 format 1/2 发布包仍可安装。每项在终端同一行更新状态，例如 `→ Xon Server · 下载中 · 42.6 MB · 39%`，随后更新为校验中、解压中和完成；下载源未提供总大小时显示 `--%`，完成后显示 `100%`。校验文件静默下载，非交互日志仅保留每项的最终结果；失败会明确标记并退出。

早于 format 3 的已安装版本内置旧安装器，首次升级至 format 3 请重新执行上面的一行安装命令；完成后可继续使用 `xon upgrade`。

安装器分步显示系统工具、Node.js 的检测/复用/下载和包校验状态，校验 SHA-256 和实际运行能力后才切换版本；缺少校验文件、校验失败或运行时不兼容均保留原安装。默认命令为 `~/.local/bin/xon`，版本放在 `~/.local/share/xon/releases/`，`current` 指向已安装版本。安装器会为 bash/zsh/fish 保存命令路径；当前终端尚未包含命令目录时，按输出执行 `export PATH=…`，或直接调用命令的绝对路径。配置、证书、配对和聊天数据保存在原用户目录，不因安装或升级而重置。

新版发布包首次交互安装后会通过 `/dev/tty` 自动打开配置向导，支持 `curl | sh`；↑↓ 或数字选择，Enter 确认，Esc / Ctrl+C 退出，密钥输入遮挡。向导按 Agent 检测、主机连接、可选语音、完成摘要四步进行；末尾可明确选择启动并显示配对码，默认稍后启动。升级不重复打开向导，也不重启服务。旧版完整发布包、无终端或退出向导后，可手动执行：

```sh
xon setup               # 检测 CLI，配置主机地址、证书和可选语音
xon start               # 后台启动；重复执行保持现有进程
xon pair                # 手机扫码配对，再选择 Agent 和项目
```

首次设置保留所有已找到的 CLI，Agent 和项目由手机管理。连接方式可选择局域网 / VPN 直连，或填写已部署的 Xon 中继 HTTPS 地址。语音可选择稍后配置、普通听写与手动播报、连续语音；选择后可继续选择火山云或 MiMo。普通听写/播报无需连续语音组件；连续语音才分别下载同一 Release 中的 LiveKit、ONNX（Linux x64 CPU）、OpenTelemetry、Sharp、OpenAI SDK、FFmpeg 封装六个组件，并准备 LiveKit 服务，逐项显示下载、校验或复用状态。组件缓存位于 `~/.local/share/xon/components/`，复用前核验清单及文件哈希，再将依赖复制到版本目录，确保 Node 模块解析正确。已配置连续语音的升级会在切换版本前准备组件。源码与旧版完整包复用已有 ONNX 依赖。

`--no-voice` 仅用于明确跳过语音的场景，非交互初始化示例为 `xon setup --host 192.168.1.10 --port 8765 --no-voice`。已有配置再次 setup 会保留地址、证书、项目和现有环境文件。后台所需的终端环境首次保存到私有 `runtime.env`，之后可显式运行 `xon env` 更新；不输出变量值。语音配置不启动或重启服务，也不改动 Agent 登录配置。

```sh
xon status
xon doctor
xon upgrade             # 安装最新版本，保留正在运行的进程
xon upgrade 0.0.1-alpha.2 # 显式升级到测试版；也接受带 v 的版本号
xon restart             # 确认任务结束后切到已安装版本
xon stop

xon autostart enable    # 显式启用 systemd 用户服务及用户开机运行
xon autostart status
xon autostart disable   # 取消 Xon 自启动，当前进程继续运行
```

停止、重启和安装升级会只读检查任务；仍有执行、后台任务、待确认操作或历史同步时拒绝操作，需先在手机完成或停止。自启动只在明确执行 `enable` 时配置，不在安装、setup 或 upgrade 时开启，也不接管已有的非 Xon 管理服务。默认仍可手动运行；自启动依赖可用的 systemd 用户会话与设置 linger 的权限。

升级程序后，首次显式重启才加载新版并升级数据库；生成配对码不会提前迁移旧数据库。数据库版本比安装包更新时，拒绝安装此旧版本。

从旧版完整包首次升级到新版分包时，请重新执行新版安装器（或从目标 Release 下载 `install.sh` 后运行）；旧版内置的 `xon upgrade` 尚不能识别新的分包格式。新版安装器仍保留原配置和运行中的进程。

下载时可用 `XON_VERSION=0.0.1-alpha.2` 固定版本，对应标签为 `v0.0.1-alpha.2`；`XON_INSTALL_DIR` 和 `XON_BIN_DIR` 调整程序及命令目录，`XON_NO_MODIFY_PATH=1` 禁止修改 shell 路径配置，`XON_NO_SETUP=1` 跳过首次自动向导，`NO_COLOR=1` 关闭颜色。直接运行源码版 `install.sh` 时需提供 `XON_REPO=ease365/xon`；Release 中的安装器自动包含实际仓库地址。新版流程需发布包含这些改动的新版本，已有 Release 附件保持不变。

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

四种 Agent 的历史读取和续聊可分别用隔离原生会话、本机假模型验证，先运行构建；同步步骤必须不产生模型请求：

```sh
npm run verify:history-local -- claude /absolute/path/to/claude
npm run verify:history-local -- codex /absolute/path/to/codex
npm run verify:history-local -- opencode /absolute/path/to/opencode
npm run verify:history-local -- pi /absolute/path/to/pi
```

## 脚本说明

| 类别 | 脚本 |
| --- | --- |
| 编译与运行 | build.sh、start.sh、stop.sh、status.sh；server-process.mjs 为共享管理实现 |
| 初始化与维护 | export-runtime-env.mjs、setup-livekit.mjs、generate-app-icons.py |
| 诊断 | trace-run.mjs：只读导出单轮 trace，输出应保存为私有文件 |
| 开发验证 | server-process.test.mjs、verify-execution-process.mjs、verify-conversation-title.mjs、verify-pi-local.mjs、verify-history-local.mjs、verify-narration.mjs、verify-livekit.mjs |
| 发布安装 | 根 install.sh、bin/xon；scripts/xon.mjs、xon/、install-release.mjs、build-release.mjs、verify-install-local.mjs |

验证脚本使用临时数据和假提供方；部分需要已安装的 CLI、本地 LiveKit 或测试音频，不加入默认检查。会调用真实模型的个人 probe 和预留 systemd 安装流程留在 `local/`，不作为公开部署入口。

只由电脑端服务的任务终态确认完成；停止任务不会撤销文件修改。CLI 会话、请求 ID 和事件序号保持稳定，未知发送结果使用原请求 ID 对账。完全访问仅由用户明确选择，项目登记不构成系统沙箱。

不提交认证信息、私钥、配对秘密、环境文件、数据库、私人 trace 或原始音频。协作约定见 [AGENTS.md](../AGENTS.md)。

## 构建与发布服务端安装包

在 Linux x64、已完成 `npm ci` 的源码目录运行：

```sh
npm run build:release -- --version 0.0.1-alpha.1 --repository ease365/xon
node scripts/verify-install-local.mjs artifacts/releases/0.0.1-alpha.1
```

构建器下载并校验固定 Node 官方运行时，用锁文件安装生产依赖，移除 TypeScript 编译器、测试与 coverage 文件，执行基础包、必需组件和完整语音组件的运行能力检查。输出以下九个压缩包、各自 SHA-256 文件、下载计划 `xon-release.json` 及其 SHA-256，以及填入仓库地址的 `install.sh`：

| 包 | 内容与准备时机 |
| --- | --- |
| `xon-server-linux-x64.tar.gz` | 核心服务、基础与共享小依赖 |
| `xon-node-linux-x64.tar.gz` | 固定 Node 运行时，无兼容版本时下载 |
| `xon-claude-linux-x64.tar.gz` | Claude SDK JavaScript，安装必需 |
| `xon-livekit-linux-x64.tar.gz` | LiveKit Node 框架及原生音频/RTC 支持，连续语音启用时下载 |
| `xon-onnx-linux-x64.tar.gz` | ONNX CPU 推理运行时，用于语音活动检测 |
| `xon-opentelemetry-linux-x64.tar.gz` | LiveKit 的指标、追踪和日志设施；共享 API 小包留在核心 |
| `xon-sharp-linux-x64.tar.gz` | LiveKit 引入的图像处理及原生库 |
| `xon-openai-linux-x64.tar.gz` | LiveKit 引入的模型接口 SDK |
| `xon-ffmpeg-linux-x64.tar.gz` | LiveKit 引入的 FFmpeg 调用封装，不含 FFmpeg 可执行程序 |

后五项随连续语音准备；组件包含其专属传递依赖，共享小依赖留在核心。核心发布声明绑定所有组件的校验值和文件清单。产物只含运行所需文件，不打包 `local/`、配置、数据库、环境文件或手机工程。隔离安装验证使用临时配置/端口、仅支持版本与登录状态的假 CLI 和本机下载镜像，不发模型请求，不修改真实用户服务或自启动。

## 统一发布 Android 与服务端

[release.yml](../.github/workflows/release.yml) 使用同一个 `v*` 标签和提交构建 Android APK 与 Linux x64 服务端，二者全部验证通过后生成或补齐 **Release 草稿**。源码的开发版本保持不变，发布时向两端注入统一的版本号。

首次使用前，在 GitHub 仓库的 **Settings → Secrets and variables → Actions** 配置以下 Secrets；签名材料的选择和上传需要用户明确授权：

| Secret | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 发布签名文件的 Base64 内容 |
| `ANDROID_STORE_PASSWORD` | 签名文件密码 |
| `ANDROID_KEY_ALIAS` | 签名密钥别名 |
| `ANDROID_KEY_PASSWORD` | 该密钥密码 |

签名需固定；已有手机覆盖更新要保持签名兼容。工作流仅在构建时临时还原文件，完成后删除，不把签名文件加入产物。Android 版本名取 Release 版本，内部构建号为 `pubspec.yaml` 中的基数加当前工作流运行编号，因此公开版本从 `v0.0.1-alpha.1` 起步也不会把现有构建号重置为 1。今后调整开发构建号时保持递增；删除、重建发布工作流前也需保留这个递增关系。

在 GitHub 上发布：

1. 先将需要发布的改动合入并推送至 GitHub `main`。
2. 进入 **Actions → Xon release → Run workflow**，分支选择 `main`，填写如 `v0.0.1-alpha.1` 的版本号。
3. 流程先检查签名配置与版本，再将本次 `main` 提交固定为标签；已有同名标签必须指向同一提交。两端构建使用这个提交，已公开的版本不能重建覆盖。
4. 等待服务端构建、假 CLI 隔离安装验证，以及 Flutter 检查、Release APK 构建和签名核对全部通过。
5. 在 Releases 检查生成的草稿和 24 个附件：核心包、八个独立组件及九个校验文件，下载计划及其校验文件，`install.sh`、APK、APK 校验文件和 Android 版本/签名证书声明。Alpha/Beta/RC 会自动标记为 Pre-release。
6. 检查后点击 Publish release，即可使用安装命令；无需额外同步安装入口。首个测试版安装时使用上面的 `XON_VERSION` 命令。

也支持直接推送已合入 `main` 的 `v*` 标签来构建；流程不会移动同名标签。重试可恢复已有草稿，保留用户填写的标题和说明，匹配校验值的附件会跳过；已公开的版本拒绝修改。

自动化 API 回归使用假 GitHub 响应，不创建真实标签或发布；实际安装验证只使用临时配置、端口和假 CLI，不修改运行中的服务。安装器下载的是已发布资产，仅推送源码或生成草稿不会启用安装下载。

Release 草稿中的安装命令使用 `main/install.sh`，仓库地址由发布流程传入 `XON_REPO`；Release 附件中的安装脚本仍由构建时的 `GITHUB_REPOSITORY` 填入仓库地址，可独立下载使用。
