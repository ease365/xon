<p align="center">
  <img src="mobile/assets/branding/xon-icon-ink-v2.png" width="88" alt="Xon 图标">
</p>

# Xon

**在手机上，随时连接 AI 编程助手。**

[![Quick Start](https://img.shields.io/badge/Quick_Start-Guide-2f81f7)](#快速开始) [![Android 7.0+](https://img.shields.io/badge/Android-7.0%2B-3DDC84?logo=android&logoColor=white)](#支持范围) [![Flutter 3.47.7](https://img.shields.io/badge/Flutter-3.47.7-02569B?logo=flutter&logoColor=white)](mobile/README.md) [![Node.js >=22.16](https://img.shields.io/badge/Node.js-%E2%89%A522.16-5FA04E?logo=nodedotjs&logoColor=white)](server/README.md) [![Agents 4](https://img.shields.io/badge/Agents-4-8A2BE2)](#支持范围)

本地电脑关机或睡眠，Agent 就难以持续工作。把 Claude Code 等 CLI 放到云服务器或公司里持续运行的电脑上，又缺少统一的手机入口，无法方便地查看进度和继续对话。

Xon 为此而生：在手机上统一使用 Claude Code、Codex、OpenCode 和 Pi，交代任务、查看结果和处理审批。

下文将运行 Agent 的云服务器或公司开发机统称为**开发主机**。Xon 服务端与 Agent 安装在同一台主机上，沿用该主机上的 CLI 登录与模型配置；也支持连接局域网内的常开电脑。

[界面预览](#界面预览) · [快速开始](#快速开始) · [连接方式](#连接方式) · [支持范围](#支持范围) · [常见问题](#常见问题) · [开发与文档](#开发与文档)

## 界面预览

<p align="center">
  <img src="assets/readme/chat.png" width="240" alt="Xon 聊天示例：执行过程、代码、表格、完成状态和文件变化入口">
  <img src="assets/readme/voice.png" width="240" alt="Xon 连续语音示例：可以说话的状态、文字切换和结束语音按钮">
</p>

聊天示例展示代码、表格与文件变化入口；语音示例展示全屏通话界面。截图来自 Android 模拟器，内容为演示数据。连续语音需要配置语音服务，暂仅局域网可用。

## 可以做什么

- **随时跟进开发主机上的项目。** 选择主机、Agent 和项目，在手机上提问、续聊和查看结果。多台主机分别保存会话选择与草稿。
- **在手机上跟进执行。** 查看流式回答、工具执行过程和任务状态，处理权限审批与结构化问答，按需查看文件变化及可用的行级差异。
- **接着已有对话工作。** 手动同步当前主机、当前 Agent 的项目历史，继续对应的原生 CLI 会话；各 Agent 的项目和对话独立管理。
- **发送图片、文件或语音输入。** 普通听写先填入草稿，由你确认发送；回答可以手动播报。
- **通过语音交代事项。** 局域网配置连续语音后，可以和 Xon 小助手交流。服务端确认接单后可挂断，之后查看助手记录、任务进度和回电事项。

一次使用的过程是：**手机交代需求 → 开发主机上的 Agent 执行 → 在手机处理审批或问题 → 查看回答和文件变化。** 任务是否完成，以服务端确认的终态为准。

## 快速开始

当前通过源码体验：仓库为私有，GitHub 尚无正式 Release 下载，需要仓库读取权限。分别准备开发主机上的服务端和 Android App：云服务器或异地开发机可通过 Xon 公网中继连接，同一局域网内可直接连接。

仓库开放下载并发布正式服务端安装包后，可在 Linux x64 开发主机上使用一行命令安装，无需自行准备 Node.js 或编译 Xon：

```sh
curl -fsSL https://raw.githubusercontent.com/ease365/xon/install/install.sh | sh
```

该入口由正式发布流程生成；安装后运行 `xon setup`、`xon start` 和 `xon pair`。当前源码体验按下面的步骤操作，更多说明见[发布包安装](server/README.md#发布包安装)。

### 1. 在开发主机上准备服务端

选择一台能持续运行的 Linux x64（glibc）云服务器或开发机，当前以 Debian 12 / Ubuntu 22.04 及以上为目标。准备 Git、Node.js >=22.16（含 npm）、OpenSSL，以及至少一种**已安装并登录**的 Agent CLI。

登录这台开发主机，在终端执行：

```sh
git clone https://github.com/ease365/xon.git
cd xon
ONNXRUNTIME_NODE_INSTALL=skip npm ci
npm run build
./bin/xon setup --no-voice
```

`setup` 会检测 CLI，并询问主机 IPv4 地址和端口，默认端口为 `8765`。填写主机网卡上的具体 IPv4 地址；局域网直连时，该地址需能被手机访问。通过公网中继时，手机无需直连这个地址。先跳过语音即可使用文字对话；已有配置、证书和项目会保留。

**通过公网连接云服务器或异地开发机：**先按[中继部署说明](relay/README.md)准备一个配置了可信 HTTPS 的中继节点，再在开发主机上执行以下命令，将示例地址替换为实际中继地址。同一局域网内直连可跳过此步。

```sh
./bin/xon relay enable https://relay.example.com
./bin/xon relay status
```

首次配置完成后，启动服务：

```sh
./bin/xon start
./bin/xon status
```

**成功标志：**所用 CLI 显示“已找到”，`status` 显示服务端运行中及其 HTTPS 地址。中继状态可通过 `relay status` 核对。`./bin/xon start` 重复执行不会重启已有服务；已有服务启用中继需按[连接方式](#连接方式)完成重启。

### 2. 准备 Android App

在装有 Android SDK 和 fvm 的构建环境中获取同一份源码，从仓库根目录执行。App 构建环境与运行 Agent 的开发主机可以不同。下面构建普通 ARM64 调试包：

```sh
cd mobile
fvm install 3.47.7
export PUB_HOSTED_URL=https://pub.flutter-io.cn
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
fvm flutter pub get --enforce-lockfile
fvm flutter build apk --debug --target-platform android-arm64 --target lib/main.dart
```

将生成的 `build/app/outputs/flutter-apk/app-debug.apk` 传到 Android 手机上安装。手机最低要求为 Android 7.0（API 24）。已有安装更新时先沿用原签名，方法见[手机构建说明](mobile/README.md)。

### 3. 配对并开始对话

根据连接方式，在开发主机的仓库根目录生成配对信息。App 中的“连接电脑”和“电脑连接”也用于添加、管理云服务器或公司开发机。

**公网中继：**完成上面的中继配置并启动服务后执行：

```sh
./bin/xon pair --transport relay
```

在手机选择“连接电脑 → Xon 中继”，扫描二维码或粘贴配对信息，无需先进行局域网配对。

**局域网直连：**让手机和开发主机处于可互相访问的同一局域网，再执行：

```sh
./bin/xon pair
```

在手机选择“连接电脑 → 局域网”，扫描二维码或粘贴配对信息。

两种方式生成的配对信息均为五分钟内有效、一次性使用，请勿分享。

连接后选择 Agent，再创建或登记项目并发起对话。**成功标志：**手机显示“已连接”，能够选择该主机可用的 Agent 和项目。模型服务及其认证由开发主机上的 CLI 提供。

需要更细的配置、CLI 路径或运行管理说明，见[服务端指南](server/README.md)。

## 连接方式

|  | 局域网 | Xon 公网中继 |
| --- | --- | --- |
| 适用场景 | 手机与开发主机在同一局域网 | 云服务器或异地开发机，手机与主机不在同一局域网 |
| 连接路径 | 手机直连开发主机 HTTPS/WSS | 手机和开发主机分别主动连接中继 WSS |
| 额外部署 | 无需中继节点 | 需要一个已配置可信 HTTPS 的中继节点 |
| 开发主机公网 IP / 端口映射 | 无需 | 无需 |
| 聊天、审批、附件、历史同步 | 支持 | 支持 |
| 普通听写与手动播报 | 配置语音服务后支持 | 配置语音服务后支持 |
| 连续语音、语音接听 | 在开发主机上配置 LiveKit 后支持 | 暂不支持 |

```mermaid
flowchart LR
    Phone[Android 手机] <-->|局域网 HTTPS/WSS| Host[开发主机上的 Xon 服务端]
    Phone <-->|公网 WSS| Relay[Xon 中继]
    Host <-->|由开发主机主动建立 WSS| Relay
    Host -->|在同一主机上调用| Agent[Claude Code / Codex / OpenCode / Pi]
```

通过公网连接时，手机与开发主机之间仍使用原有 TLS；中继转发其中的密文。Agent 在开发主机上运行，项目与会话也保存在该主机上；中继节点负责路由与密文转发。已有局域网配对可以手动切换到中继，共用设备身份、缓存和草稿，同一主机会记住你选择的连接方式。

首次启用中继的命令见[快速开始](#快速开始)。开发主机无需公网 IP 或端口映射，中继节点需可通过可信 HTTPS/WSS 访问。

中继配置在服务下次启动时生效。已有服务先完成在途任务，再按原管理方式重启；源码版可使用 `./bin/xon restart`。已有局域网配对的手机连上开发主机后，在“电脑连接”面板选择“Xon 中继”。更多配对与切换说明见[服务端中继指南](server/README.md#xon-公网中继)。

## 支持范围

| 组件 | 当前范围 |
| --- | --- |
| 手机 App | Android 优先，最低 API 24；iOS 仅预留工程，尚未验证构建和真机 |
| 开发主机 / 服务端 | Linux x64（glibc）云服务器或开发机，以 Debian 12 / Ubuntu 22.04 及以上为目标；源码需要 Node.js >=22.16 |
| Agent CLI | Claude Code、Codex、OpenCode、Pi；在开发主机上分别安装并登录 |
| 语音服务 | 火山云或小米 MiMo ASR/TTS；连续语音还需要开发主机上的 Debian 本地 LiveKit，暂仅局域网可用 |
| 公网中继 | 独立 Node 服务，可信 HTTPS/WSS，首期单节点、单进程 |

各 Agent 独立管理项目、会话、模型与草稿，对话创建后固定归属。Pi 当前逐次人工确认工具，不提供三档审批切换、规则记忆或 AI 标题；更多差异见[Pi 说明](server/README.md#pi-的能力与权限)。

## 数据与认证

- **无需注册 Xon 账号或使用开通邀请码。** 手机通过一次性配对取得设备权限；Agent CLI 和模型服务的登录留在开发主机。
- **手机固定验证开发主机的 TLS 证书指纹。** 中继只负责主机身份验证、连接路由与密文转发，不保存聊天、附件或 Agent 凭据。
- **数据随原主机和手机保留。** 开发主机保存项目、任务与会话，手机保存配对、缓存和草稿。切换连接方式不重新创建对话；手机断线不会停止主机上的任务。
- **执行权限以所用 CLI 与你的审批为准。** 完全访问需明确选择；项目登记不构成操作系统沙箱。停止任务不会撤销已发生的文件修改。

## 常见问题

### 手机连不上开发主机，先查什么？

先登录开发主机，在仓库根目录运行 `./bin/xon status`。手动运行方式在主机重启后需要重新启动服务；确认未运行时执行 `./bin/xon start`。

公网中继连接需确认主机已启用中继、主机与手机均能访问节点。节点 `/health` 正常只表示节点存活，不表示某台开发主机在线。局域网直连还需检查配对地址是否为当前主机地址、手机能否访问该网络和端口，以及防火墙或 VPN 是否阻断访问。手机的“连接诊断”可辅助核对失败阶段。

### 所用 Agent 没有出现怎么办？

在开发主机上运行 `./bin/xon doctor` 检查 CLI 是否可运行，并在该主机的终端中确认 CLI 登录状态；自定义安装位置需配置对应的 binary 路径。保存终端登录或代理环境的方法见[环境与进程管理](server/README.md#环境与进程管理)。

### 能继续终端里已有的对话吗？

连接保存原会话的开发主机并选择 Agent，长按对应项目，手动选择“同步历史对话”。支持可靠关联的原生会话可继续使用；历史读取不调用模型，不删除或迁移原生记录。同步边界和已验证的 CLI 版本见[历史同步说明](server/README.md#同步项目历史)。

### 手机断线或切换开发主机，会中断任务吗？

只要原开发主机和服务仍在运行，任务就会继续。重连后按原请求核对结果；发送结果未知时，不要另发一个新请求来代替。切换主机会保存草稿，并停止手机当前的语音与接听待命。

### 更新需要重新配对或清数据吗？

沿用原配置、证书、数据库和 Android 签名即可保留已有身份。不要用卸载、清数据或重新生成证书来处理普通更新问题。服务端更新先构建并确认任务结束，再按[管理说明](server/README.md#环境与进程管理)启用。

## 开发与文档

| 你要做什么 | 入口 |
| --- | --- |
| 在开发主机上配置服务、管理进程、启用语音、同步历史 | [服务端指南](server/README.md) |
| 构建 Android、维护签名、运行手机集成测试 | [手机端指南](mobile/README.md) |
| 部署公网节点、了解协议与资源限制 | [中继指南](relay/README.md) |
| 构建服务端发布包、运行隔离安装验证 | [构建与发布](server/README.md#构建与发布服务端安装包) |
| 修改源码前了解协作与安全边界 | [协作约定](AGENTS.md) |

服务端和中继使用 Node.js >=22.16；手机使用 Flutter 3.47.7 / Dart 3.13.5。安装依赖后，从仓库根目录选择对应检查：

```sh
ONNXRUNTIME_NODE_INSTALL=skip npm ci
npm run check:server
npm run check:relay
```

手机检查需 Flutter 在 PATH 中可用，并沿用锁文件的依赖源；fvm 环境的单独检查命令见[手机端指南](mobile/README.md)：

```sh
export PUB_HOSTED_URL=https://pub.flutter-io.cn
npm run check:mobile
```

普通检查使用临时数据与假适配器，不调用真实模型或云语音。真实 CLI 对本机假 API 的验证、依赖说明与脚本分层见[环境与检查](server/README.md#环境与检查)。

| 目录 | 用途 |
| --- | --- |
| `server/` | 开发主机上的服务端、SQLite、应用服务与 CLI 适配器 |
| `mobile/` | Flutter App、连接、缓存、发送与语音界面 |
| `relay/` | 独立公网中继 |
| `scripts/` | 构建、服务管理、诊断与验证 |
| `test/shared/` | [手机和服务端共用的匿名测试数据](test/shared/README.md) |

`local/` 保存个人文档与调试工具，`ui-gallery/` 保存设计和截图，`artifacts/` 保存构建产物，均被 Git 忽略；公开构建和测试不依赖这些目录。
