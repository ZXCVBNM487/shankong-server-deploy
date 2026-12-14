# 闪控服务端一键部署

[闪控 Shankong](https://github.com/Chiyang001/Shankong) 自建服务端的部署包，含**可选 TURN 中继**（支持加密通道）。

## 一键安装

在 Linux 服务器上执行（需要 root）：

```bash
curl -fsSL https://raw.githubusercontent.com/ZXCVBNM487/shankong-server-deploy/main/install.sh | sudo bash
```

或者先下载再运行（**推荐**，便于先看清脚本内容）：

```bash
curl -fsSLO https://raw.githubusercontent.com/ZXCVBNM487/shankong-server-deploy/main/install.sh
less install.sh
sudo bash install.sh
```

脚本会：检查系统与依赖 → 下载并解压服务端代码 → 交互收集配置 → 随机生成 `TURN_SECRET` → 用 Docker Compose 启动信令与 coturn。

**只依赖 `curl`、`tar`、`openssl`**——不需要 git，代码以压缩包下载。

### 无人值守安装

配置项都可以用环境变量提供，再加 `-y` 自动确认：

```bash
curl -fsSL https://raw.githubusercontent.com/ZXCVBNM487/shankong-server-deploy/main/install.sh \
  | sudo env SHANKONG_DOMAIN=signal.example.com \
         SHANKONG_RELAY_POLICY=off \
         SHANKONG_SMTP_USER=you@example.com \
         SHANKONG_SMTP_PASSWORD=你的授权码 \
         bash -s -- -y
```

## 脚本不会做的事

- **不会自动改防火墙**。结束时会列出需要放行的端口，由你自行确认。
- **不会覆盖已有 `.env`**。询问后才会重新生成，原文件备份为 `.env.bak`。
- **不会上传任何密钥**。`TURN_SECRET` 用 `openssl rand` 在本机生成，只写入本机 `.env`（权限 600）。

## 安装完成后会给你什么

脚本最后会打印连接信息，直接填进闪控客户端：

```
客户端连接信息 (填到闪控客户端的设置里):
    wss://signal.example.com/ws

中继已开启 (auto)。共享密钥仅服务端使用, 不要发给任何人:
    TURN_SECRET=xxxxxxxxxxxxxxxxxxxxxxxx

配置文件: /opt/shankong-server/Server/.env (权限 600, 含密钥, 请勿外发或提交到仓库)
```

- **信令地址**：客户端设置里要填的 WSS 地址。
- **TURN_SECRET**：只有开启中继时才有意义。它是服务端与 coturn 之间的共享密钥，**客户端不需要它**，也不该发给任何人。
- 中继关闭（`off`）时不会打印密钥，因为用不上。

以上信息是从 `.env` 实际读回来的，所以即使你选择保留已有配置，显示的也和真正生效的一致。

## 端口

| 端口 | 用途 | 何时需要 |
|---|---|---|
| TCP 80 / 443 | Caddy，WSS 信令 | 始终 |
| UDP 3478 | STUN | 始终 |
| TCP 5349 | 加密中继 `turns:` | 开启中继时 |

## 中继策略

| 值 | 行为 |
|---|---|
| `off`（默认） | 只发 STUN，不转发任何流量 |
| `auto` | 直连优先，失败回退中继 |
| `force` | 全程走中继 |

**中继默认要求加密通道**：coturn 没有可读的 PEM 证书与私钥时会拒绝启动，不会悄悄退回明文。准备证书后放到 `Server/turn-certs/`（`fullchain.pem` 与 `privkey.pem`）。

## 仓库内容

```
install.sh        一键安装脚本
Server/           信令服务端源码（Node.js，含 coturn 配置）
```

## 手动部署

```bash
cd Server
cp .env.example .env    # 按注释填写
npm ci && npm start     # 或 docker compose up -d --build
```

完整说明、中继安全模型与「凭据正确却连不上」排查清单见 [`Server/README.md`](Server/README.md)。

## 验证

```bash
cd Server && npm test    # 13 项测试
```

## 许可

服务端代码为 MIT，源自 [Chiyang001/Shankong](https://github.com/Chiyang001/Shankong)。本仓库的改动（可选 TURN 中继、加密通道、短期凭据签发）同样以 MIT 发布。
