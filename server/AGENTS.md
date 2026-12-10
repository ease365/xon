# 服务端约定

先遵循根 AGENTS.md；当前服务端使用 Node.js >=22.16 / 原生 node:sqlite，保留现有包锁，不为重构引入 ORM 或依赖升级。

## 状态和事务

- Coordinator 仅装配及处理跨模块策略，services/ 内 TitleService、RunExecutor、InteractionService、RunEventWriter 各自拥有状态，不反向导入 Coordinator。业务/HTTP 层不直接 SQL，查询放 storage；详见 local/docs/server-service-boundaries.md。
- 请求去重+全局执行槽+用户消息/queued 事件、状态+事件、消息/思考投影+事件、交互/授权+状态+事件、删除核对仍保留原子事务，不能按单表拆散。先提交后发布、再通知 CLI。
- 80ms 合并相邻正文/可见思考，消息/块不能混合，完成块替换待写增量，其余事件/文件核对/终态前 flush。不能逐 token 同步 fsync 堵住 stdout。文件核对失败不能掩盖原任务错误。
- migrations.ts 维护 schema 13，列检查兼容旧库，DDL/版本标记同事务；重启恢复过期交互/未完任务/标题及未完成讲解，不重跑模型、不伪造结束时间或文件基线。Store.trace 保留原只读导出兼容。

- 助手交流、事项、回电和代答独立于 LiveKit 房间。助手使用同 Agent 受限无工具辅助会话，通过现有执行槽派发。关联执行与提交同事务，用户回复与代答通过同一交互校验。助手跟进期间最多等待 10 分钟，重启记录中断并等待用户明确续办。

## Agent 适配器

- AgentRegistry 按对话固定 provider 路由 Claude/Codex/OpenCode/Pi/TRAE；不在业务层解析原生输出，不跨 Agent 续聊。目录和能力按 Agent 隔离，默认/支持范围见 README.md 及可选 local/docs/multi-agent.md。新适配器未知交互拒绝；片段结束和子进程退出均不能冒充成功。
- Pi 以 1.4.0 RPC 为基准，必须验证权限扩展握手、精确 sessionId 和实际模型后才 prompt；逐次人工确认工具，不把 assist/full 映射为放行。只在 agent_settled 且最后助手消息 stopReason=stop 时成功，不以 message_end/turn_end/agent_end 代替最终结果，不保存 native thinking。模型目录及讲解用无持久化、无工具的独立子进程；真实 CLI 普通验证用 npm run verify:pi-local -- /absolute/path/to/pi，不调用真实模型。

- TRAE CLI 2.0 与 OpenCode 复用 ACP 执行。TRAE 显式使用默认权限模式，沿用 CLI 模型，仅向手机映射本次批准/拒绝。精确 session/load 时忽略回放，prompt 只有 end_turn 才算成功。ACP 取消先通知 CLI 并结束等待中的审批，然后按进程退出确认。TRAE 首版不声明历史导入、模型切换、AI 标题或讲解能力。

### Claude 适配器

- 适配器拥有 CLI 差异，App 不读取原生输出。normalizer/telemetry/models/title 继续独立；permission-bridge、control-channel、run-process 边界见 local/docs/claude-adapter-boundaries.md。
- 用户要求普通 Claude 任务不传 --max-turns 或 --max-budget-usd，不额外限定轮次或添加默认 5 美元上限；标题生成保留 --max-turns 1 和独立 0.10 美元预算。不要重新给普通任务加入这些默认限制。
- 保留明确工具集、--setting-sources ''、独立 hooks/MCP 和精确 --resume；不修改 user/project/local Claude 配置。CLAUDE.md、托管规则和原生 deny/ask 由 CLI 决定。
- PreToolUse 只绑定调用并处理 AskUserQuestion；PermissionRequest 只提供建议；MCP 为实际权限决定的唯一入口。失去调用上下文、鉴权或桥失败必须拒绝，不能重复审批或通过 hook 抢先放行。
- 权限模式 default/auto/bypassPermissions 对应请求/帮我/完全访问。旧客户端缺失模式仍 ask；运行中等待 request_id 对应确认才提交偏好，未知结果停止任务。会话/设备规则只写 CLI session，不写全局文件。
- loopback 桥只监听 127.0.0.1，短期随机 token 每个存活 CLI 会话独立，轮次切换清理工具审批上下文；无当前轮拒绝新工具调用，带后台的原生会话不跨配对设备复用；原生 API 正文只到本机认证 OTel，保持正文截断/预算/配对重试。不记录认证头、原始错误/stderr、账户属性、完整内部推理/redacted_thinking/签名或原始音频。
- Claude 本轮由匹配发送 UUID 的原生 result 确认结果；后台仍存活时复用同一原生 CLI 顺序接收下一轮，不等进程退出才释放前台执行槽。片段、无关/重复 result、后台通知不能结束另一轮。进程使用独立进程组，取消先 SIGINT，4 秒 SIGTERM，8 秒 SIGKILL；退出清理控制请求、计时器和桥。标题和模型目录有各自轻量生命周期，不为统一而改变其工具禁用/不保存原生会话语义。

## 项目与持久化

- 项目历史同步由 HistorySyncService/HistoryRepository 拥有任务、原生绑定、正文与删除标记；原生差异留在各适配器的 history.ts。只读当前账户/精确项目的 user/assistant 正文，不调用模型或修改原生记录。按原生 ID/版本对齐，已有 Xon 消息 ID 不变；无法关联、分支回退、读取变化或活动会话保留现状并提示，不按文字相似度猜测。导入不制造 run/耗时/文件结果，不继承终端授权；源会话不存在时续聊失败，禁止新建替代。删除 Xon 内容不删原生文件，移除标记阻止再次自动导入。

- 新版手机通过 `POST /v1/directories` 在已存在的父目录下立即新建一级文件夹，同名冲突保留原文件。项目提交只登记已有目录，用户改显示名不改路径。旧版手机的路径预检和合并创建/登记接口保持兼容。项目登记丢回应继续原请求，同一 Agent 内实际目录不可重复登记，不同 Agent 可分别登记同一目录，项目 ID、改名和删除各自独立。旧共享项目按 local/docs/multi-agent.md 的恢复日志拆分，不改会话/原生会话/请求 ID。
- 配置更新跨进程串行，读取最新配置后再原子写回。WorkspaceRegistry 的删除日志与数据库事务恢复保留，项目 ID 删除后不复用。删除仅去登记及 Xon 对话/管理附件副本；会话/项目有活动任务或待确认操作时拒绝，不自动取消，不删源码/Git/原生 CLI 历史。
- 文件变化清单按元数据核对，最多 2 万项/约 2 秒/50 层，最多保存 200 条变化及完整计数。不完整仅比较双方均成功扫描路径，不推断新增/删除；旧基线缺失不补造。Linux 项目通过电脑配置显式开启 `fileDiff` 后，才额外采集合格的 UTF-8 普通文件正文。逐段使用目录句柄，不跟随链接，应用 Git 忽略规则及敏感文件排除规则，限制时间、内存与补丁大小。基线仅在内存，补丁在电脑 SQLite 独立表保留 30 天，按对话、任务与发起设备读取；事件、快照及 trace 只含差异状态和行数。
- 自动标题 System Prompt 与 question/answer JSON 分离，中文目标 6–10 字/提示最多 12 字，防御校验单行 32 字；首轮成功只生成一次，失败不重试旧对话。手工名优先，AI 候选明确保存才改；并发、版本、10 分钟进程内去重和取消保护保持。标题不读工具/思考/项目/附件正文，不 resume，不占执行槽。
- 模型目录来自 CLI 初始化 models，缓存约 5 分钟，不发模型提问；实际模型名不猜测，default 保留跟随电脑，选择只影响下一次提问。computer 元数据只读 OS 账户/系统名称，无机器标识采集。
- 上传最多 5 个/单个 10MB，私有副本放数据库旁 attachments，删除仅管理副本。语音 Key（火山或 MiMo）仅在配置旁 speech.env 0600，和 runtime.env 分离，不读取/输出，不发手机。LiveKit 使用独立 0600 的 livekit.env/livekit.yaml，信令管理接口仅 loopback，手机房间绑定配对设备和对话；Xon 讲解使用同 provider/实际模型的独立受限辅助会话，不 resume 执行会话、不占执行槽。SDK 记录/原生事件日志禁用。边界见 local/docs/voice-conversation-v1.md。

## 验证与启用

- 公网连接器留在 src/relay/ 模块，只将 TLS 字节接到当前服务固定入口，不接收手机指定的目标地址。P2P 信令经过设备认证并留在原 TLS 隧道内，数据通道只接电脑固定 TLS 入口，逐设备限制会话并定时核对设备撤销。中继身份与现有 TLS 私钥独立，缺失已配置身份时失败，不自动重建。relay enable/disable 只保存配置，不重启服务；公网节点独立部署。设备业务与中继授权仍由本机存储决定，节点不保存聊天或 Agent 凭据。

- npm run check:server；普通回归使用临时数据库和假适配器。真实 CLI 本机假 API 用 npm run verify:claude-local，不调用真实模型。不能运行 paid probe 代替普通测试。
- 发布包只含服务代码、管理与安装脚本和按源码锁文件生成的依赖清单。Node.js 从官网下载或复用，生产依赖按锁定地址和完整性值从 npm 官方仓库获取，Claude SDK 跳过平台可执行包。启用连续语音或升级已有语音配置时才准备 LiveKit 的 npm 依赖树（含 ONNX、OpenTelemetry、Sharp、OpenAI SDK 和 FFmpeg 封装）。LiveKit 服务二进制来自其官方 Release，FFmpeg 命令来自系统。隔离验证覆盖新安装、缓存复用、已配置语音的升级及旧 format 1/2/3 安装兼容。
- 配置和启动入口见根 README；本机路径等补充说明仅在可选 local/docs/development.md。已授权启用前检查没有活动任务，先构建与验证；仍在运行则不得自行重启。scripts/start.sh 会重启现有服务。
- trace 导出含私人数据，不提交 Git；普通验证不读取生产聊天正文或凭据。端到端真实模型/语音另行按任务需要验证，不能把假服务测试说成真实服务成功。

local/docs 仅为本地补充资料，存在时查阅；缺少该目录不阻碍公开仓库的构建和测试。
