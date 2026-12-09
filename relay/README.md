# Xon 中继

独立公网节点，提供自动电脑身份认证、连接配对和 TLS 字节转发。无需账号或开通邀请码。电脑与手机主动建立 WSS，电脑无需公网 IP 或路由器端口映射。

中继不运行 Agent、不保存聊天或附件、不解析业务 API。手机仍验证电脑原有 TLS 证书指纹，电脑仍验证 Xon 设备 token。外层 WSS 在节点终止，内层 TLS 仅在手机和电脑终止。

## 构建与运行

需要 Node.js >=22.16。在仓库根目录安装锁定依赖并构建：

```sh
ONNXRUNTIME_NODE_INSTALL=skip npm ci
npm run build --workspace @xon/relay
XON_RELAY_PUBLIC_URL=https://relay.example.com npm start --workspace @xon/relay
```

`relay/dist/src`、`relay/package.json` 和生产依赖 `ws` 可以独立打包。节点不需要电脑端配置、数据库、私钥、Agent CLI 或语音依赖。也可从仓库根目录执行 `docker build -f relay/Dockerfile -t xon-relay .`。

| 环境变量 | 默认值 | 含义 |
| --- | --- | --- |
| `XON_RELAY_PUBLIC_URL` | 必填 | 手机与电脑使用的 HTTPS origin，无路径、查询或用户信息 |
| `XON_RELAY_BIND` | `127.0.0.1` | 内部监听地址 |
| `XON_RELAY_PORT` | `8787` | 内部 HTTP/WS 端口 |
| `XON_RELAY_P2P_ENABLED` | `true` | 设为 `false` 后，配对手机使用中继并跳过自动直连与打洞。重启节点应用，手机下次重连采用新设置 |
| `XON_RELAY_P2P_STUN` | 空 | 运营方提供的单个 STUN 地址，格式为 `stun:stun.example.com:3478` |
| `XON_RELAY_TRUST_PROXY` | 空 | 可信反向代理的精确 IP 列表，以逗号分隔；默认不信任转发头 |

公网由可信 CA 证书提供 HTTPS/WSS。同机 Nginx 的 location 示例，放在已配置证书的 HTTPS server 内：

```nginx
location / {
    proxy_pass http://127.0.0.1:8787;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_read_timeout 90s;
    proxy_send_timeout 90s;
    access_log off;
}
```

同机代理可设置 `XON_RELAY_TRUST_PROXY=127.0.0.1,::1`。代理必须覆盖 X-Forwarded-For，不能透传用户提供的值。未配置可信代理时，代理后的连接共用代理 IP 的限额。Docker 部署需按实际网络配置监听地址、端口映射和可信代理 IP，不直接暴露内部明文端口。

`GET /health` 只报告节点存活，不表示某台电脑在线。节点不输出连接帧、凭据、主机标识或异常正文；反向代理也不记录请求头或正文。

第一版是**单节点、单进程**，所有 host/connect/data 连接须到达同一进程，不支持直接开启多个副本轮询负载均衡。重启丢弃在线连接，不保存业务请求；电脑自动重连，手机沿用现有有限重试预算，耗尽后手动重试。

## 电脑与手机使用

```sh
xon relay enable https://relay.example.com
xon relay status
# 配置下次启动生效；先完成任务，再按原管理方式重启。
xon pair https://LAN_IP:8765 --transport relay
```

在手机的「连接开发主机」或「添加开发主机」面板点击「扫描配对二维码」。App 读取中继码后通过 Xon 中继连接。首次二维码仍为五分钟一次性 Xon 配对，其中的中继接入凭据只允许建立隧道。配对成功后使用独立设备中继凭据。

已有局域网配对无需重配：电脑启用中继后，在“电脑连接”选择“Xon 中继”，经原认证连接获取中继信息；局域网已不可达时，也可扫描同一电脑的中继二维码，使用原设备 token 取得中继凭据。同一电脑沿用证书指纹、缓存、草稿和设备身份。未知发送结果未对账时禁止切换。

启用 P2P 时，Android 首先使用中继，然后尝试通过配对地址或主机监听地址直连。直连不可达时，双方通过原 TLS 隧道协商 WebRTC DataChannel 和 ICE。成功后原 TLS 改走直连。直连中断时手机通过中继恢复会话。STUN 仅发现 UDP 地址，不转发应用数据。需要跨 NAT 打洞的节点可单独部署 STUN 服务并允许客户端访问其 UDP 端口。旧节点或未配置 STUN 的节点仍可尝试已有地址与本地候选，UDP 不通时继续使用 Xon 中继。

`xon relay disable` 保存关闭配置，服务下次启动生效；不删除原身份或重启服务。`xon revoke DEVICE_ID` 撤销手机业务与中继权限，电脑每秒检查已有隧道的授权。公网不支持连续语音及语音接听，普通听写与手动播报仍由电脑调用原语音服务。

## 协议与资源边界

- `/v1/host`：电脑发送 Ed25519 公钥，节点发出随机挑战；签名绑定协议域、中继 origin、完整公钥摘要、随机数和有效期。节点只在证明成功后登记或替换同一电脑。
- `/v1/connect`：手机发送路由 hostId 和独立接入凭据。节点只将凭据摘要交给对应在线电脑，电脑按本地有效配对或未撤销设备核对。
- `/v1/data`：电脑凭一次性票据附着对应手机连接。双方收到 ready 后仅允许二进制 TLS 数据帧，不接受客户端提供的转发目标。空二进制帧表示该方向 EOF；每方向严格 FIFO，双方 EOF 转发完成后才关闭，避免限速或 TCP 半关闭截断大附件。
- 设备中继凭据使用独立电脑密钥、协议域、中继 origin 和设备 ID 派生，与 Xon 业务 token 无推导关系。配对凭据绑定当前配对秘密摘要及五分钟有效期。节点无凭据数据库，电脑重连后仍可验证原设备。
- 每帧最多 64 KiB，待发送缓冲最多 1 MiB；鉴权最多 5 秒、数据附着最多 10 秒，心跳清理失活连接。
- 节点最多 512 条连接、每 IP 最多 64 条连接及每分钟 60 次升级尝试，每电脑最多 16 条待接入/活动隧道。
- 转发采用背压；每电脑合计 4 MiB/s、每 IP 8 MiB/s、节点合计 32 MiB/s，允许两秒突发，超额暂停读取等待预算，超过缓冲上限才关闭隧道，大附件可持续传输。匿名注册仍可能被分布式滥用，公网容量与外围抗攻击措施由运营方管理。
- 手机 loopback 桥只接受当前电脑的 CONNECT authority，限制 8 KiB 请求头、5 秒读取等待和 16 条连接；不安装系统代理、不绑定 Wi-Fi、不影响其他 App。

## 验证

```sh
npm run check:relay
```

测试使用 loopback 明文外层、临时电脑 TLS 证书和假客户端；明文 origin 只接受 loopback。覆盖冒充电脑、票据重用、非法帧、设备撤销、内层 TLS 指纹、业务鉴权及大包 HTTP/WSS。

Flutter 的 `mobile/test/relay_transport_test.dart` 会启动 `scripts/relay-fixture.mjs`，因此先执行根目录 `npm run build`，确保 Node/OpenSSL 可运行。测试覆盖事件订阅游标、中文大包、二进制通道、普通听写/播报，不调用真实模型或云语音。
