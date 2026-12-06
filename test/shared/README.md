# 手机端与服务端共用的测试数据

这里保存两端契约测试共同读取的人工 JSON 样例。修改字段时，应同时运行根目录的 `npm run check:server` 和 `npm run check:mobile`，核对服务端输出与手机解析仍然一致。

| 文件 | 用途 | 服务端测试 | 手机端测试 |
| --- | --- | --- | --- |
| server-v1.json | 电脑信息、Agent 与功能能力响应样例 | [protocol-contract.test.ts](../../server/test/protocol-contract.test.ts) | [protocol_models_test.dart](../../mobile/test/protocol_models_test.dart) |
| snapshot-v1.json | 会话恢复所需的消息、任务、审批状态和序号样例 | [protocol-contract.test.ts](../../server/test/protocol-contract.test.ts) | [protocol_models_test.dart](../../mobile/test/protocol_models_test.dart) |
| run-events-v1.json | 消息片段、提问与答复、文件变化和任务终态的顺序 | [protocol-contract.test.ts](../../server/test/protocol-contract.test.ts) | [task_state_controller_test.dart](../../mobile/test/task_state_controller_test.dart) |
| background-v1.json | 后台任务数量、状态、名称和类型样例 | [background-progress.test.ts](../../server/test/background-progress.test.ts) | [background_tasks_test.dart](../../mobile/test/background_tasks_test.dart) |

样例不包含真实聊天或凭据，任务名也不表示项目实际部署了这些服务。`v1` 表示样例对应的协议版本；这些样例用于字段结构与解析回归，不是完整的协议校验器或运行配置。

手机自身的测试代码仍放在 `mobile/test/`、`mobile/integration_test/`；服务端自身测试代码仍放在 `server/test/`。本目录只保存两端共用的测试数据。
