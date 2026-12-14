#!/usr/bin/env bash
# 闪控服务端一键安装脚本
# 用法:  bash install.sh            交互式安装
#        bash install.sh --help     查看说明
#
# 目标系统: Linux (x86_64 / arm64)。需要 root 或 sudo。
set -Eeuo pipefail

REPO_URL="${SHANKONG_REPO:-https://github.com/ZXCVBNM487/shankong-server-deploy.git}"
TARBALL_URL="${SHANKONG_TARBALL:-https://codeload.github.com/ZXCVBNM487/shankong-server-deploy/tar.gz/refs/heads/main}"
INSTALL_DIR="${SHANKONG_DIR:-/opt/shankong-server}"
NODE_MAJOR_MIN=22
NODE_MINOR_MIN=13
ASSUME_YES=0

c_red()   { printf '\033[31m%s\033[0m\n' "$*"; }
c_green() { printf '\033[32m%s\033[0m\n' "$*"; }
c_yellow(){ printf '\033[33m%s\033[0m\n' "$*"; }
info()    { printf '  %s\n' "$*"; }
step()    { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die()     { c_red "错误: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
闪控服务端一键安装脚本

用法:
  bash install.sh [选项]

选项:
  -h, --help        显示本说明
  --dir <路径>      安装目录 (默认 /opt/shankong-server)
  -y, --yes         自动确认所有提问 (配合环境变量可无人值守安装)

环境变量 (设置后跳过对应交互提问):
  SHANKONG_DOMAIN         信令域名，例如 signal.example.com
  SHANKONG_RELAY_POLICY   off | auto | force (默认 off)
  SHANKONG_SMTP_HOST      发件服务器 (默认 smtp.qq.com)
  SHANKONG_SMTP_PORT      发件端口 (默认 465)
  SHANKONG_SMTP_USER      发件账号
  SHANKONG_SMTP_PASSWORD  发件授权码
  SHANKONG_CERT_FILE      TLS 证书 (PEM) 路径, 开启加密中继时需要
  SHANKONG_KEY_FILE       TLS 私钥 (PEM) 路径
  SHANKONG_REPO           代码仓库地址

安装内容:
  1. 检查系统与依赖
  2. 拉取服务端代码
  3. 生成 .env (含随机 TURN_SECRET, 权限 600)
  4. 用 Docker Compose 启动信令与 coturn

脚本不会自动开放防火墙端口, 结束时会列出需要放行的端口。
EOF
}

need_root() {
  [ "$(id -u)" -eq 0 ] || die "请用 root 或 sudo 运行: sudo bash install.sh"
}

check_linux() {
  [ "$(uname -s)" = "Linux" ] || die "本脚本只支持 Linux。"
}

have() { command -v "$1" >/dev/null 2>&1; }

check_tools() {
  # Only curl is strictly required: code is fetched as a tarball, so git is optional.
  local missing=()
  for t in curl tar openssl; do have "$t" || missing+=("$t"); done
  [ ${#missing[@]} -eq 0 ] || die "缺少依赖: ${missing[*]}。请先安装后重试。"
}

detect_docker() {
  if have docker && docker compose version >/dev/null 2>&1; then
    echo docker
  elif have node && node -p "process.versions.node" 2>/dev/null | awk -F. -v a="$NODE_MAJOR_MIN" -v b="$NODE_MINOR_MIN" '{exit !($1>a || ($1==a && $2>=b))}'; then
    echo node
  else
    echo none
  fi
}

# 域名必须是裸主机名: 不含协议、端口、路径
valid_domain() {
  [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 1
  [[ "$1" == *.* ]] || return 1
  return 0
}

ask() {
  local prompt="$1" default="${2:-}" answer
  if [ -n "$default" ]; then
    read -r -p "$prompt [$default]: " answer || true
    printf '%s' "${answer:-$default}"
  else
    read -r -p "$prompt: " answer || true
    printf '%s' "$answer"
  fi
}

ask_secret() {
  local prompt="$1" answer
  read -r -s -p "$prompt: " answer || true
  echo
  printf '%s' "$answer"
}

confirm() {
  local prompt="$1" answer
  [ "$ASSUME_YES" = 1 ] && { info "$prompt -> 已自动确认 (--yes)"; return 0; }
  read -r -p "$prompt [y/N]: " answer || true
  [[ "$answer" =~ ^[Yy]$ ]]
}

gen_secret() {
  openssl rand -base64 24 | tr -d '\n'
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      -y|--yes) ASSUME_YES=1; shift ;;
      --dir) [ $# -ge 2 ] || die "--dir 需要一个路径"; INSTALL_DIR="$2"; shift 2 ;;
      *) die "未知选项: $1 (用 --help 查看说明)" ;;
    esac
  done

  step "1/6 检查系统"
  check_linux
  need_root
  check_tools
  local mode
  mode="$(detect_docker)"
  case "$mode" in
    docker) c_green "  运行方式: Docker Compose (推荐)" ;;
    node)   c_yellow "  运行方式: Node.js 直接运行 (未检测到 Docker)"; info "建议安装 Docker 以获得完整的中继与 TLS 支持。" ;;
    none)   die "既没有 Docker 也没有 Node.js ${NODE_MAJOR_MIN}.${NODE_MINOR_MIN}+。请先安装其一。" ;;
  esac

  step "2/6 收集配置"
  local domain relay smtp_host smtp_port smtp_user smtp_pass cert_file key_file
  domain="${SHANKONG_DOMAIN:-}"
  while [ -z "$domain" ] || ! valid_domain "$domain"; do
    [ -n "$domain" ] && c_red "  域名格式不对, 请填写裸主机名, 例如 signal.example.com"
    domain="$(ask '信令域名 (不含 https:// 和端口)')"
    [ -n "$domain" ] || c_red "  域名不能为空"
  done

  relay="${SHANKONG_RELAY_POLICY:-}"
  while [[ ! "$relay" =~ ^(off|auto|force)$ ]]; do
    relay="$(ask '中继策略 off/auto/force' 'off')"
  done

  smtp_host="${SHANKONG_SMTP_HOST:-$(ask 'SMTP 服务器' 'smtp.qq.com')}"
  smtp_port="${SHANKONG_SMTP_PORT:-$(ask 'SMTP 端口' '465')}"
  smtp_user="${SHANKONG_SMTP_USER:-$(ask 'SMTP 发件账号 (回车跳过, 之后可手工填写)')}"
  smtp_pass=""
  if [ -n "$smtp_user" ]; then
    # The server refuses to start when only one of user/password is set.
    smtp_pass="${SHANKONG_SMTP_PASSWORD:-}"
    while [ -z "$smtp_pass" ]; do
      smtp_pass="$(ask_secret "SMTP 授权码 (账号 $smtp_user 对应)")"
      [ -z "$smtp_pass" ] && c_red "  填了账号就必须填授权码; 若暂不配置请直接回车跳过账号"
    done
  fi

  cert_file="${SHANKONG_CERT_FILE:-}"
  key_file="${SHANKONG_KEY_FILE:-}"
  if [ "$relay" != "off" ]; then
    c_yellow "  中继默认要求加密通道 (turns:)，需要 PEM 证书与私钥。"
    while [ -z "$cert_file" ] || [ ! -r "$cert_file" ]; do
      cert_file="$(ask 'TLS 证书 (PEM) 路径')"
      [ -n "$cert_file" ] && [ ! -r "$cert_file" ] && c_red "  读不到该文件"
    done
    while [ -z "$key_file" ] || [ ! -r "$key_file" ]; do
      key_file="$(ask 'TLS 私钥 (PEM) 路径')"
      [ -n "$key_file" ] && [ ! -r "$key_file" ] && c_red "  读不到该文件"
    done
  fi

  step "3/6 拉取代码"
  local server_dir="$INSTALL_DIR/Server"
  if [ -f "$server_dir/index.mjs" ]; then
    info "已存在安装目录, 保留现有代码 (删除 $INSTALL_DIR 可重新下载)"
  else
    mkdir -p "$INSTALL_DIR"
    local tmp
    tmp="$(mktemp -d)"
    # Tarball keeps git optional: a fresh server only needs curl and tar.
    if curl -fsSL "$TARBALL_URL" -o "$tmp/src.tar.gz" && tar -xzf "$tmp/src.tar.gz" -C "$tmp"; then
      local extracted
      extracted="$(find "$tmp" -maxdepth 1 -type d -name 'shankong-server-deploy-*' | head -1)"
      [ -n "$extracted" ] || die "压缩包结构不对, 未找到源码目录"
      cp -a "$extracted/." "$INSTALL_DIR/"
      c_green "  已下载并解压到 $INSTALL_DIR"
    elif have git; then
      info "压缩包下载失败, 改用 git 克隆..."
      rm -rf "$INSTALL_DIR"
      git clone --depth 1 "$REPO_URL" "$INSTALL_DIR" || die "克隆失败: $REPO_URL"
    else
      rm -rf "$tmp"
      die "下载失败, 且本机没有 git。请检查网络后重试。"
    fi
    rm -rf "$tmp"
  fi
  [ -f "$server_dir/index.mjs" ] || die "仓库结构不对, 找不到 $server_dir/index.mjs"

  step "4/6 生成配置"
  local env_file="$server_dir/.env"
  local regenerate=1
  if [ -f "$env_file" ]; then
    if confirm "  已存在 .env，要重新生成吗？原文件会备份为 .env.bak"; then
      regenerate=1
    else
      regenerate=0
      info "保留现有 .env"
    fi
  fi
  if [ "$regenerate" = 1 ]; then
    [ -f "$env_file" ] && cp "$env_file" "$env_file.bak"
    local turn_secret turn_urls listen_ip external_ip
    turn_secret="$(gen_secret)"
    if [ "$relay" = "off" ]; then
      turn_urls=""
    else
      turn_urls="turns:${domain}:5349?transport=tcp"
    fi
    # coturn must listen on a real interface; an empty value breaks compose.
    listen_ip="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.*src \([0-9.]*\).*/\1/p' | head -1)"
    [ -n "$listen_ip" ] || listen_ip="0.0.0.0"
    # Behind NAT the relay has to advertise the public address.
    external_ip="${SHANKONG_EXTERNAL_IP:-}"
    if [ -z "$external_ip" ] && [ "$relay" != "off" ]; then
      external_ip="$(curl -fsS --max-time 6 https://ipinfo.io/ip 2>/dev/null || true)"
      [ -n "$external_ip" ] && info "检测到公网 IP: $external_ip (已写入 TURN_EXTERNAL_IP)"
    fi
    umask 077
    {
      echo "SERVICE_UID=$(id -u)"
      echo "SERVICE_GID=$(id -g)"
      echo "SIGNAL_PORT=8787"
      echo "STUN_DOMAIN=${domain}"
      echo "STUN_LISTEN_IP=${listen_ip}"
      echo "STUN_PORT=3478"
      echo "RELAY_POLICY=${relay}"
      echo "TURN_URLS=${turn_urls}"
      echo "TURN_SECRET=${turn_secret}"
      echo "TURN_TLS_PORT=5349"
      echo "TURN_EXTERNAL_IP=${external_ip}"
      echo "TURN_CERT_FILE=/etc/turn/certs/fullchain.pem"
      echo "TURN_KEY_FILE=/etc/turn/certs/privkey.pem"
      echo "TURN_REQUIRE_TLS=1"
      echo "SMTP_HOST=${smtp_host}"
      echo "SMTP_PORT=${smtp_port}"
      echo "SMTP_USER=${smtp_user}"
    } > "$env_file"
    chmod 600 "$env_file"
    c_green "  已生成 $env_file (权限 600)"
    info "TURN_SECRET 已随机生成, 只保存在本机。"
  fi

  # compose 用 create_host_path: false 挂载这些路径, 目录和文件必须先存在。
  mkdir -p "$server_dir/turn-certs" "$server_dir/data"
  if [ "$relay" != "off" ]; then
    cp "$cert_file" "$server_dir/turn-certs/fullchain.pem"
    cp "$key_file" "$server_dir/turn-certs/privkey.pem"
    chmod 600 "$server_dir/turn-certs/privkey.pem"
    c_green "  证书已放入 $server_dir/turn-certs/"
  fi

  umask 077
  if [ -n "$smtp_user" ] && [ -n "$smtp_pass" ]; then
    printf '%s' "$smtp_pass" > "$server_dir/smtp.secret"
    c_green "  SMTP 授权码已写入 smtp.secret (权限 600)"
  else
    : > "$server_dir/smtp.secret"
    info "未配置 SMTP, 已创建空的 smtp.secret 占位 (compose 需要该文件存在)"
  fi
  chmod 600 "$server_dir/smtp.secret"

  step "5/6 启动服务"
  if [ "$mode" = "docker" ]; then
    ( cd "$server_dir" && docker compose up -d --build --remove-orphans ) || die "启动失败, 用 docker compose logs 查看原因"
  else
    info "未使用 Docker, 请自行在 $server_dir 执行 npm ci && npm start, 或配置 systemd。"
  fi

  step "6/6 完成"
  c_green "  安装完成"
  echo

  # Read back from .env so the summary reflects what is actually in effect,
  # even when an existing .env was kept instead of regenerated.
  local final_domain final_relay final_secret
  final_domain="$(sed -n 's/^STUN_DOMAIN=//p' "$env_file" | head -1)"
  final_relay="$(sed -n 's/^RELAY_POLICY=//p' "$env_file" | head -1)"
  final_secret="$(sed -n 's/^TURN_SECRET=//p' "$env_file" | head -1)"
  [ -n "$final_domain" ] || final_domain="$domain"
  [ -n "$final_relay" ] || final_relay="$relay"

  info "客户端连接信息 (填到闪控客户端的设置里):"
  c_green "    wss://${final_domain}/ws"
  echo
  if [ "$final_relay" != "off" ]; then
    info "中继已开启 (${final_relay})。共享密钥仅服务端使用, 不要发给任何人:"
    if [ -n "$final_secret" ]; then
      c_yellow "    TURN_SECRET=${final_secret}"
    else
      c_yellow "    未在 .env 中找到 TURN_SECRET, 请检查 $env_file"
    fi
  else
    info "中继未开启 (off), 客户端只走 STUN, 无需中继密钥。"
  fi
  echo
  info "配置文件: $env_file (权限 600, 含密钥, 请勿外发或提交到仓库)"
  [ -n "$smtp_user" ] && info "发件账号: $smtp_user"
  echo
  info "请确认防火墙放行:"
  info "  TCP 80 / 443   —— Caddy (WSS 信令)"
  info "  UDP 3478       —— STUN"
  [ "$final_relay" != "off" ] && info "  TCP 5349       —— 加密中继 (turns:)"
  echo
  info "健康检查:  curl http://127.0.0.1:8787/healthz"
  info "查看日志:  cd $server_dir && docker compose logs -f"
  [ -n "$smtp_user" ] || c_yellow "  未配置 SMTP, 账号验证码将无法发送, 请稍后填写 $env_file"
  [ "$mode" = "docker" ] || c_yellow "  未使用 Docker, 中继与 TLS 需要手工配置, 详见 Server/README.md"
}

main "$@"
