#!/usr/bin/env bash
# 配置 frp 境内中转隧道（课表机 → 境内 VPS）。
#
# 背景：原来的 cloudflared / ngrok 隧道，中转节点都在境外，已全部停用。
# 本脚本改用境内 VPS + frp 自建中转，链路不经过任何境外服务器。
#
# 前置：
#   1. 一台位于**境内**的 VPS，已装 frps、放行 7000/tcp；
#      VPS 侧配置参考 deploy/frp/frps.toml.example；
#   2. 课表机已装 frpc（获取方式见 deploy/frp/README-frp.md）；
#   3. token 与 VPS 上 frps.toml 的 auth.token 完全一致。
#
# 用法：
#   ./deploy/setup-frp.sh <VPS_IP> <TOKEN>                  # TCP 模式 → http://VPS_IP:18080
#   ./deploy/setup-frp.sh <VPS_IP> <TOKEN> <域名>            # HTTP 模式（推荐，可配 HTTPS）
#   ./deploy/setup-frp.sh <VPS_IP> <TOKEN> <域名> <remotePort>
#
# 之后执行：./deploy/install.sh --frp
set -euo pipefail

VPS="${1:-}"
TOKEN="${2:-}"
DOMAIN="${3:-}"
REMOTE_PORT="${4:-18080}"

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }

if [[ -z "$VPS" || -z "$TOKEN" ]]; then
  usage
  exit 1
fi

if (( ${#TOKEN} < 16 )); then
  echo "token 太短（${#TOKEN} 位），至少 16 位；生成方法：openssl rand -hex 32" >&2
  exit 1
fi

# 容错：域名被粘贴成 URL 时去掉协议头与末尾斜杠
DOMAIN="${DOMAIN#https://}"; DOMAIN="${DOMAIN#http://}"; DOMAIN="${DOMAIN%/}"
# 第 3 个参数是纯数字时理解为 remotePort
if [[ "$DOMAIN" =~ ^[0-9]+$ ]]; then
  REMOTE_PORT="$DOMAIN"; DOMAIN=""
fi

# 护栏：拒绝已知的境外中转服务
case "$VPS" in
  *ngrok*|*cloudflare*|*trycloudflare*)
    echo "拒绝：$VPS 是境外中转服务。本方案要求中转节点位于境内。" >&2
    exit 1 ;;
esac

# 本地端口：优先 config.json，否则默认 8080
LOCAL_PORT=8080
if [[ -f "$DIR/config.json" ]]; then
  LOCAL_PORT="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('server',{}).get('port',8080))" "$DIR/config.json")"
else
  echo "[warn] 没找到 $DIR/config.json，本地端口按默认 8080 处理" >&2
fi
if command -v ss >/dev/null 2>&1; then
  ss -tln 2>/dev/null | grep -qE "127\.0\.0\.1:${LOCAL_PORT}\b|0\.0\.0\.0:${LOCAL_PORT}\b" \
    || echo "[warn] 本地 ${LOCAL_PORT} 端口当前没有监听，隧道会起来但页面打不开，先确认 serve.py 已启动" >&2
fi

# 选模板
if [[ -n "$DOMAIN" ]]; then
  TPL="$DIR/deploy/frp/frpc-http.toml.example"
  MODE=http
else
  TPL="$DIR/deploy/frp/frpc-tcp.toml.example"
  MODE=tcp
fi

python3 - "$TPL" "$DIR/frpc.toml" "$VPS" "$TOKEN" "$LOCAL_PORT" "$DOMAIN" "$REMOTE_PORT" "$MODE" <<'PY'
import re, sys

tpl, dst, vps, token, local_port, domain, remote_port, mode = sys.argv[1:9]
text = open(tpl, encoding="utf-8").read()

def sub1(pat, repl, s, what):
    new, n = re.subn(pat, repl, s, count=1)
    if n == 0:
        sys.exit(f"渲染失败：模板缺少 {what}")
    return new

text = sub1(r'(?m)^serverAddr\s*=\s*".*"$', f'serverAddr = "{vps}"', text, "serverAddr 行")
text = sub1(r'(?m)^auth\.token\s*=\s*".*"$', f'auth.token = "{token}"', text, "auth.token 行")
text = sub1(r'(?m)^localPort\s*=\s*\d+$', f'localPort = {local_port}', text, "localPort 行")

if mode == "http":
    text = sub1(r'(?m)^customDomains\s*=\s*\[.*\]$',
                f'customDomains = ["{domain}"]', text, "customDomains 行")
else:
    text = sub1(r'(?m)^remotePort\s*=\s*\d+$',
                f'remotePort = {remote_port}', text, "remotePort 行")

# 硬校验：有效配置行里不允许残留占位符
body = "\n".join(ln for ln in text.splitlines() if not ln.lstrip().startswith("#"))
if "REPLACE_WITH" in body or "${" in body:
    bad = [ln for ln in body.splitlines() if "REPLACE_WITH" in ln or "${" in ln]
    sys.exit("渲染失败，仍有占位符：\n  " + "\n  ".join(bad))
if vps not in text or token not in text:
    sys.exit("渲染失败：VPS 地址或 token 未写入")

open(dst, "w", encoding="utf-8", newline="\n").write(text)
print(f"[render] mode={mode} serverAddr={vps} token长度={len(token)} localPort={local_port}")
PY

chmod 600 "$DIR/frpc.toml"

if ! command -v frpc >/dev/null 2>&1 && [[ ! -x /usr/local/bin/frpc ]]; then
  echo "[warn] 未检测到 frpc，install.sh --frp 会失败；获取方式见 deploy/frp/README-frp.md" >&2
fi

echo "[ok] 已生成 $DIR/frpc.toml（600）"
if [[ "$MODE" == "http" ]]; then
  echo "[ok] HTTP 模式：VPS 按域名 $DOMAIN 分发到 127.0.0.1:${LOCAL_PORT}"
  echo "     公网地址 https://${DOMAIN}/ （HTTPS 需在 VPS 上配 Caddy/Nginx）"
else
  echo "[ok] TCP 模式：VPS 的 ${REMOTE_PORT} 端口转到 127.0.0.1:${LOCAL_PORT}"
  echo "     公网地址 http://${VPS}:${REMOTE_PORT}/ （无 HTTPS，PWA 装不了）"
fi

echo
echo "下一步："
echo "  ./deploy/install.sh --frp"
echo "  sudo journalctl -u jw-tunnel-frp -n 30 --no-pager"
