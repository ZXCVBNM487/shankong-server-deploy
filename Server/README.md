# 闪控服务端

服务端提供邮箱账号、设备在线状态和 WebRTC 信令。屏幕和输入经设备之间的 WebRTC 连接传输。服务端公布 STUN 地址帮助设备发现公网地址；可选开启 TURN 中继，在设备无法直连时转发流量。中继默认关闭（`RELAY_POLICY=off`），此时对端未能直连会提示"无法建立 P2P 连接"。

## 本机运行

需要 Node.js 22.13 或更高版本。在 `Server` 目录执行 `npm ci`、`npm test` 和 `npm start`。默认监听 `127.0.0.1:8787`，Windows 客户端和 Android 调试版可使用 `ws://127.0.0.1:8787/ws`。

账号数据库默认保存在 `accounts.sqlite`。设置 `SMTP_USER` 和 `SMTP_PASSWORD_FILE` 后可发送验证码。后者指向存有发件授权码的本机文件。发件服务器默认是 `smtp.qq.com:465`，可用 `SMTP_HOST` 和 `SMTP_PORT` 更改。

## Linux 部署

1. 为自己的信令服务配置公网域名。下文以 `signal.example.com` 为示例，请在部署时替换成实际域名。
2. 复制 `.env.example` 为 `.env`，填写 `STUN_LISTEN_IP` 和 `SMTP_USER`。创建 `data/` 和 `smtp.secret`，将账号数据目录的写权限和 SMTP 机密文件的读权限授予 `SERVICE_UID:SERVICE_GID`。
3. 将 `Caddyfile.example` 中的站点导入 Caddy。运行 `docker compose up -d --build --remove-orphans`。Caddy 监听 TCP 80、443，STUN 监听 UDP 3478。客户端使用 `wss://signal.example.com/ws`。
4. 确认 `docker compose ps`、`https://signal.example.com/healthz` 和公网 UDP STUN Binding 响应。部署时保留现有 `data/` 和 `smtp.secret`。

## 开启 TURN 中继（可选）

中继让无法建立 P2P 直连的设备通过 coturn 转发画面和操作。默认关闭，需显式开启：

1. 在 `.env` 设置 `RELAY_POLICY=auto`（直连优先、失败回退中继）或 `force`（全程中继）。
2. 生成一次共享密钥并同时作为 `TURN_SECRET` 使用，例如 `openssl rand -base64 24`。**至少 16 字符**。信令服务和 coturn 读取同一个 `TURN_SECRET`，不要只改一边。
3. 设置 `TURN_URLS` 为 coturn 的中继地址，须与 `STUN_DOMAIN` 指向同一主机。**默认使用加密通道**：`turns:<域名>:5349?transport=tcp`。证书准备见下文「加密通道」。
4. 在防火墙放行 coturn 的监听端口：加密中继需 TCP 5349；如需保留明文 UDP/TCP 中继则另放行 3478。
5. `docker compose up -d --force-recreate --remove-orphans`，然后用两台位于不同网络、无法直连的设备实测一次。

**安全模型**。信令服务为每个会话签发 RFC 7635 短期凭据：用户名含过期时间，密码是 `HMAC-SHA1(TURN_SECRET, 用户名)` 的 base64。共享密钥只留在服务端，不下发给客户端；凭据过期时间比会话时长多 300 秒，避免通话中途失效。coturn 用 `use-auth-secret` 校验，凭据在 tmpfs 配置文件里生成，不进入命令行或磁盘。中继只转发 WebRTC 已加密的音视频，看不到明文。

**策略说明**。`off` 只公布 STUN，即使 `.env` 里残留 TURN 配置也不会启用；`auto` 同时公布 STUN 与 TURN，由 WebRTC ICE 选择，直连优先；`force` 令客户端只接受中继候选（`iceTransportPolicy=relay`）。三档都要求 TURN 配置完整，配置不全时服务端拒绝启动而不是静默降级。

### 凭据正确却连不上：排查清单

这是 TURN 部署最常见的问题，按顺序核对：

1. **时钟不同步**。短期凭据含时间戳，服务器与 coturn 必须在同一台主机或时钟差在数秒内。跨主机部署时先配好 NTP。
2. **密钥不一致**。确认信令容器和 coturn 容器拿到的是同一个 `TURN_SECRET`；改动后需 `--force-recreate` 重建容器（仅 `restart` 不会更新环境变量）。
3. **地址可达**。客户端要能直达 `TURN_URLS` 里的 IP/域名和端口；NAT 环境需把 coturn 端口映射到公网，且 `TURN_URLS` 用的是公网地址而不是内网地址。
4. **协议匹配**。`turn:...?transport=udp` 需要 UDP 放行，`?transport=tcp` 需要 TCP 放行；`turns:` 需要 TCP 5349 放行且证书可读，否则 coturn 会在启动时直接退出并说明原因。
5. **查看 coturn 日志**。`docker compose logs turn`，成功的分配会出现 `Allocation ... created`；鉴权失败会明确写出 `405`/`401`，可据此区分是网络不通还是凭据问题。
6. **客户端提示**。开启中继后连不上会提示"无法建立连接，请检查网络或中继服务配置"，不再是"无法建立 P2P 连接"——据此确认客户端已收到中继配置。

**关于加密通道（`turns:`）**。中继**默认要求加密通道**：coturn 没有可读的 PEM 证书与私钥时会直接拒绝启动，而不是悄悄退回明文中继。配置方式：

1. 准备证书（PEM）。用 Caddy 或 certbot 为 `STUN_DOMAIN` 签发的证书都可以，把 `fullchain.pem` 与 `privkey.pem` 放到 `Server/turn-certs/`，目录权限收紧到仅运行用户可读。
2. `.env` 中设置 `TURN_CERT_FILE=/etc/turn/certs/fullchain.pem`、`TURN_KEY_FILE=/etc/turn/certs/privkey.pem`（容器内路径，宿主机目录已在 `compose.yaml` 挂载）。
3. `TURN_URLS` 使用 `turns:<域名>:5349?transport=tcp`，防火墙放行 TCP 5349。

说明：WebRTC 音视频本身已由 DTLS-SRTP 端到端加密，中继看不到明文；加密通道额外保护的是**客户端到中继这一段**的连接元数据，并让中继流量看起来与普通 TLS 无异、更难被拦截。若确实没有证书，可设 `TURN_REQUIRE_TLS=0` 显式接受明文中继，coturn 会打印警告——不推荐。

## WebSocket 协议

客户端将 JSON 文本发送到 `/ws`。错误为 `{type:"error",code,message}`。以下路由共享同一公网入口。

- **注册或登录**。用 `{type:"account",action:"send-code",purpose:"register"|"login",email,password}` 请求发信。响应含 `challengeId` 和 `expiresIn`。提交 `{type:"account",action:"verify",challengeId,code}` 后获得 `email`、`token` 和毫秒时间戳 `expires`。验证码 10 分钟内有效，成功验证后立即失效。
- **设备列表与登记**。用 `type:"account"`、`token` 以及 `action:"devices"` 获取设备及 `online`、`busy` 状态。加上 `includeControllers: true` 可一并获取 Android 手机。`action:"register-device"` 接收 `id`、`name`、`platform` 和 `publicKey`。Android 登记沿用 `controllerOnly: true` 字段，支持手机共享的服务端会在登记结果返回 `androidHost: true`。设备 ID 为 16 个随机字节，公钥为未压缩的 P-256 公钥，两者均使用无填充 base64url。客户端本地保管设备私钥。
- **账号设备连接**。设备使用持久 Socket 发送 `{type:"listen-device",token,deviceId}` 登记在线，支持被控的 Android 客户端加上 `androidHost: true`。主控发送 `{type:"connect-device",token,deviceId,id,proof,publicKey,iv,data}`。服务端向同账号设备转发 `{type:"device-request",requestId,inviteId,publicKey,iv,data}`，其中 `data` 是仅目标设备可以解密的会话凭据。设备在新的 Socket 送出 `{type:"accept-device",token,requestId,proof}` 后开始配对，或在在线 Socket 送出 `{type:"decline-device",requestId}`。
- **邀请码连接**。使用原有 `create` 和 `join` 消息，各带 12 位十六进制 `id` 和 43 位 base64url `proof`。
- **配对后**。被控端收到 `created`、`peer`，主控收到 `joined`，双方收到 `iceServers` 和 `relayPolicy`。ICE 列表默认只含 STUN；开启中继后附带 TURN 地址及本次会话的短期 `username`/`credential`。服务器在双方之间转发 `{type:"signal",seq,iv,data}` 密文。结束后对端收到 `left`。Android 共享画面需要系统授权，邀请码协助需要被控端选择共享方式。
- **退出**。用 `{type:"account",action:"logout",token}` 撤销当前会话。所有账号请求使用一次性 Socket，成功时返回 `type:"account-result"` 后关闭。

账号、登录会话和设备保存在 SQLite。当前在线状态和等待中的连接保存在进程内存中。
