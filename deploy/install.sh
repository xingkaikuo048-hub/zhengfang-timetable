#!/usr/bin/env bash
# 一键把课表服务装成 systemd 服务（Linux，需要 sudo）。
#
#   ./deploy/install.sh          # 装 jw-site + jw-refresh.timer（不开隧道，纯内网）
#   ./deploy/install.sh --frp    # 额外装 frp 境内中转隧道（需先跑 setup-frp.sh）
#
# 已停用的境外隧道方案（中转节点在境外，不再支持）：
#   --tunnel  cloudflared 临时隧道（Cloudflare 边缘）
#   --named   cloudflared 命名隧道（Cloudflare 边缘）
#   --ngrok   ngrok 固定域名（ngrok 边缘 / AWS）
#   传入这些参数会直接报错退出。改用 --frp，或不开隧道只在内网访问。
#
# 无论用哪个参数，脚本都会顺带停用已存在的境外隧道单元。
#
# 脚本会把 .service 模板里的 @USER@ @GROUP@ @DIR@ @PY@ @PORT@ @FRPC@ 替换成本机实际值。
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FRP=0
case "${1:-}" in
  --frp) FRP=1 ;;
  --tunnel|--named|--ngrok)
    echo "已停用：$1 依赖境外中转节点（Cloudflare / ngrok），本方案不再支持。" >&2
    echo "改用：./deploy/install.sh --frp    （境内 VPS 中转，见 deploy/frp/README-frp.md）" >&2
    echo "或：  ./deploy/install.sh          （不开隧道，仅内网访问）" >&2
    exit 1
    ;;
  "") ;;
  *)
    echo "未知参数：$1" >&2
    echo "用法：$0 [--frp]" >&2
    exit 1
    ;;
esac

if [[ ! -f "$DIR/config.json" ]]; then
  echo "缺少 $DIR/config.json，先执行：cp config.example.json config.json 并填写" >&2
  exit 1
fi

PY="$(command -v python3)"
PORT="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('server',{}).get('port',8080))" "$DIR/config.json")"
USER_NAME="$(id -un)"
GROUP_NAME="$(id -gn)"
UNIT_DIR=/etc/systemd/system
FRPC="$(command -v frpc || echo /usr/local/bin/frpc)"

render() {  # render <模板> <目标>
  sed -e "s|@USER@|$USER_NAME|g" \
      -e "s|@GROUP@|$GROUP_NAME|g" \
      -e "s|@DIR@|$DIR|g" \
      -e "s|@PY@|$PY|g" \
      -e "s|@PORT@|$PORT|g" \
      -e "s|@FRPC@|$FRPC|g" \
      "$1" | sudo tee "$2" >/dev/null
}

render "$DIR/deploy/jw-site.service"    "$UNIT_DIR/jw-site.service"
render "$DIR/deploy/jw-refresh.service" "$UNIT_DIR/jw-refresh.service"
render "$DIR/deploy/jw-refresh.timer"   "$UNIT_DIR/jw-refresh.timer"

TUNNEL_UNIT=""
if (( FRP )); then
  if [[ ! -x "$FRPC" ]]; then
    echo "没装 frpc（找不到 $FRPC）。获取方式见 deploy/frp/README-frp.md" >&2
    exit 1
  fi
  if [[ ! -s "$DIR/frpc.toml" ]]; then
    echo "缺少 $DIR/frpc.toml，先执行：./deploy/setup-frp.sh <VPS_IP> <TOKEN> [域名]" >&2
    exit 1
  fi
  # 防呆：确保配置里没有残留占位符，否则 frpc 会带着假地址启动
  if grep -qE '^\s*(serverAddr|auth\.token).*REPLACE_WITH' "$DIR/frpc.toml"; then
    echo "$DIR/frpc.toml 里还有 REPLACE_WITH 占位符，先跑 ./deploy/setup-frp.sh 渲染" >&2
    exit 1
  fi
  chmod 600 "$DIR/frpc.toml" || true
  TUNNEL_UNIT=jw-tunnel-frp.service
  render "$DIR/deploy/jw-tunnel-frp.service" "$UNIT_DIR/$TUNNEL_UNIT"
fi

chmod 600 "$DIR/config.json" || true
sudo systemctl daemon-reload
sudo systemctl enable --now jw-site.service jw-refresh.timer

# 境外中转节点一律停用（Cloudflare / ngrok）。这是无条件的：
# 即使本次没装隧道，也不允许系统里留着正在跑的境外隧道。
for u in jw-tunnel.service jw-tunnel-named.service jw-tunnel-ngrok.service; do
  if [[ -f "$UNIT_DIR/$u" ]]; then
    if systemctl is-enabled --quiet "$u" 2>/dev/null || systemctl is-active --quiet "$u" 2>/dev/null; then
      echo "停用境外隧道：$u"
      sudo systemctl disable --now "$u" || true
    fi
  fi
done

if [[ -n "$TUNNEL_UNIT" ]]; then
  for u in jw-tunnel.service jw-tunnel-named.service jw-tunnel-ngrok.service jw-tunnel-frp.service; do
    if [[ "$u" != "$TUNNEL_UNIT" && -f "$UNIT_DIR/$u" ]]; then
      echo "停用旧隧道：$u"
      sudo systemctl disable --now "$u" || true
    fi
  done
  sudo systemctl enable --now "$TUNNEL_UNIT"
fi

echo
echo "本地地址 : http://127.0.0.1:$PORT"
if [[ "$TUNNEL_UNIT" == "jw-tunnel-frp.service" ]]; then
  VPS="$(sed -n 's/^serverAddr[[:space:]]*=[[:space:]]*"\(.*\)"/\1/p' "$DIR/frpc.toml" | head -1)"
  DOM="$(sed -n 's/^customDomains[[:space:]]*=[[:space:]]*\["\(.*\)"\]/\1/p' "$DIR/frpc.toml" | head -1)"
  RPORT="$(sed -n 's/^remotePort[[:space:]]*=[[:space:]]*\([0-9]*\)/\1/p' "$DIR/frpc.toml" | head -1)"
  echo "中转节点 : $VPS（应为境内，需自行核对归属地）"
  if [[ -n "$DOM" ]]; then
    echo "公网地址 : https://$DOM/  （HTTPS 需在 VPS 上配 Caddy/Nginx）"
  else
    echo "公网地址 : http://$VPS:${RPORT:-18080}/  （无 HTTPS，PWA 装不了）"
  fi
elif [[ -z "$TUNNEL_UNIT" ]]; then
  echo "公网访问 : 未开隧道，仅内网可用"
fi
echo "手动刷新 : curl -s http://127.0.0.1:$PORT/refresh"
echo "服务状态 : systemctl status jw-site"
