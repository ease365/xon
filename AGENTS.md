# Xon 协作约定

最后更新：2026-12-10。先读本文件，再遵循所改目录中的 AGENTS.md。本文件及 server/mobile/relay 的 AGENTS.md 是公开协作规则。local/docs 存在时可查阅专项规则和历史；公开构建、测试不依赖该目录，历史状态不能当作当前运行状态或部署授权。

## 产品与协作

- Xon 是 Flutter 手机 App，通过局域网 HTTPS/WSS 或 Xon 公网中继调用电脑当前用户的 coding agent CLI。中继无账号/开通邀请码，仅验证设备、路由和转发手机到电脑的 TLS 密文；业务与 Agent 认证留在电脑。支持 Claude Code、Codex、OpenCode、Pi、TRAE CLI 2.0，连接电脑后先选择 Agent；会话和项目固定 provider，各 Agent 独立登记项目。语音可选火山云或小米 MiMo ASR/TTS（电脑端配置，默认保留火山），连续语音统一使用 Debian 本地 LiveKit，暂仅局域网可用；普通听写与手动播报也支持中继。Android 优先；iOS 只预留工程。
- 用中文交流，完成已授权工作；用户要求先讨论时不实施。重要决策更新相应文档，和已有约定冲突时先说明。
- 仅实施用户确认的范围，按组验证、提交并在本地合入 `main`，说明结果；仅在用户明确要求推送后同步远端。补充记录保存在本地 local/docs，缺少该目录时按源码、测试和这些协作规则执行。涉及手机行为才安装；纯服务端/仓库整理不操作手机。
- 默认用 Android 模拟器验证普通 UI/交互/SQLite；厂商权限、安全键盘、真实音频/网络切换和设备性能才用真机。模拟器不是这些场景的替代证据。

## 目录与所有权

- server/：Node/TypeScript、HTTP/WSS、SQLite、应用服务和 CLI 适配器；细则见 server/AGENTS.md。
- relay/：独立部署的公网中继，细则见 relay/AGENTS.md；电脑连接器留在 server/src/relay，手机隧道留在 mobile/lib/core/network/relay。
- mobile/：Flutter、连接/缓存/发送/语音编排及 UI；细则见 mobile/AGENTS.md。
- test/shared/：手机与服务端共用的匿名测试数据，两端自身测试分别留在 mobile/test、mobile/integration_test 和 server/test。CLI 差异留在适配器，App 只依赖 Xon 协议；未接入校验的事件 schema 仅留在 local。
- scripts/：统一保存编译、start/stop/status 管理、环境配置、诊断与验证脚本；server-process.mjs 是管理实现。local/ 保存个人 probe、预留部署脚本和示例，均不作为默认入口。
- install.sh、bin/xon、scripts/xon/ 与 .github/workflows/release.yml：公开的统一发布、安装及 CLI 管理。Android 与服务端使用同一个 `vX.Y.Z[-alpha.N]` 标签和提交，构建通过后上传同一 Release 草稿；Android 发布签名通过私有配置提供，不能自动上传现有密钥。服务端发布包只含 Xon 运行文件和依赖锁定清单。Node 优先复用兼容版本，缺少时从 Node.js 官网下载并校验；npm 生产包按源码锁文件从 npm 官方仓库下载、校验并缓存，安装时不运行依赖生命周期脚本。Claude SDK 保留历史读取 JavaScript，跳过附带 Claude 可执行文件的平台包。连续语音依赖仅在启用或已配置语音的升级时准备，LiveKit 服务从上游 Release 获取，FFmpeg 使用系统版本。旧 format 1/2/3 发布包仍可安装。首次交互安装自动进入 setup；安装和配置阶段不重启服务或改已有配对，交互 setup 明确提示确认直连或中继后会启动并配对，已有服务继续运行。暂不配置则跳过连接和配对。非交互 setup 只保存配置。安装互斥由独立本地 SQLite 锁保护，并兼容已有安装锁。升级保留配置与配对，交互升级完成后只在服务已运行且空闲时询问是否重启，默认稍后，用户明确同意才调用原重启流程。自启动默认暂不开启。Debian / Ubuntu 等提供 systemd 用户会话的 Linux 主机可在发布包交互 setup 的「电脑端设置」中显式选择开启。向导只在主机配置可用时应用该选择，也可执行 xon autostart enable。容器的开机启动由宿主机管理；普通开发验证仍不操作真实 systemd/linger。官方源码安装脚本默认使用 `ease365/xon`，其他仓库可用 `XON_REPO` 覆盖。Release 只发布服务端包、安装引导、Android APK 及其校验或版本声明。依赖清单在安装引导和服务端包内，升级脚本留在服务端包内。
- local/docs/：本地专项规则、开发指南和历史；local/ 已被 Git 忽略，不依赖 Git 同步。ui-gallery/ 和 artifacts/ 也被忽略，分别保存设计/截图与构建产物。

## 数据、授权与运行任务

- 不输出或提交 Key/token/配对秘密/私钥/环境/数据库/trace 正文。现有配置、证书、配对、缓存和数据库独立于源码；不为普通故障重建身份、卸载、清数据或重配。
- conversationId、providerSessionId、run/request ID、seq 含义不变；精确 --resume。同请求 ID 对账，未知发送结果保留原 ID；电脑端服务重启标中断而不自动重放，网络断开不停止电脑任务。
- 仅电脑端服务 run 终态确认完成，message.completed 只是片段；缺失历史不补造。停止任务不回滚文件。全局最多一项前台对话执行；CLI 明确返回本轮结果后由电脑端服务确认终态，后台任务独立提示且不占发送入口。
- 授权绑定当前对话和配对设备。新对话默认帮我审批（CLI auto），仍可能需人工确认；完全访问只由用户明确选择，审批必须由用户操作。仅 Xon 小助手纳管的任务可按已确认的明确要求代答低风险结构化问题，并保存依据。项目登记不是 OS 沙箱。
- **不得为启用修改中断真实在途任务。** 先完成构建/隔离验证，启用前核对活动任务；有任务时保留运行，由用户决定。无任务后才能按已授权范围使用原管理脚本。
- 当前从 Debian 开发目录手动启动；不为了开发/同步/验证运行正式部署脚本、启用 systemd、linger 或开机启动。

## 开发与同步

- 开始修改及推送前检查工作区、fetch 并核对远端；不强推覆盖他人改动。连接信息、个人目录和设备记录保存在被忽略的 local/docs，不写入公开说明。
- 所有改动从本地 `main` 新建开发分支实施，默认使用 `codex/` 前缀；验证、提交后在本地合入 `main`。只有用户明确要求推送时才向远端推送，完成任务不视为推送授权，已有推送授权不延续到后续改动。
- 主分支改动先合入本地 `main`；更新 `origin/main` 时必须切换到本地 `main`，从本地 `main` 推送，禁止从非 `main` 分支用 `HEAD:main` 等映射直接更新 `origin/main`。同步 GitHub 主分支也使用本地 `main`。

- 提交前检查暂存内容，排除依赖、产物、日志、签名和敏感状态。Git push 不会启用服务。
- npm run check:server：构建及服务端/脚本测试；npm run check:mobile：Flutter analyze/test。依赖版本、环境路径、命令和真实/假服务测试分层见 README.md；本机路径和同步信息仅在可选 local/docs/development.md 中记录。
- scripts/start.sh **运行中也会重启**，且已有 dist 不自动重建。源码变化先构建、确认无活动任务再 start；status.sh 只读检查。不要把文档 PID 当成存活证据。
- xon start 是锁内幂等启动，xon restart 才重启；共用 server-process.mjs 的进程身份、健康和只读任务核对。活动任务/后台/待确认/历史同步期间拒绝停止、重启或安装升级。发布验证用独立目录、端口、假 CLI 和 loopback 下载，不调用真实模型、不读取生产历史；GitHub 发布先生成草稿。
