#!/usr/bin/env bash
# 一键把课表服务装成 systemd 服务（Linux，需要 sudo）。
#
#   ./deploy/install.sh            # 装 jw-site + jw-refresh.timer（不开隧道）
#   ./deploy/install.sh --tunnel   # 额外装 cloudflared 临时隧道（地址每次重启都变）
#   ./deploy/install.sh --named    # 额外装 cloudflared 命名隧道（固定域名，需先跑 setup-named-tunnel.sh）
#   ./deploy/install.sh --ngrok    # 额外装 ngrok 固定域名隧道（需先跑 setup-ngrok.sh）
#
# 脚本会把 .service 模板里的 @USER@ @GROUP@ @DIR@ @PY@ @PORT@ 替换成本机实际值。
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WITH_TUNNEL=0
NAMED=0
NGROK=0
case "${1:-}" in
  --tunnel) WITH_TUNNEL=1 ;;
  --named)  WITH_TUNNEL=1; NAMED=1 ;;
  --ngrok)  NGROK=1 ;;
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

render() {  # render <模板> <目标>
  sed -e "s|@USER@|$USER_NAME|g" \
      -e "s|@GROUP@|$GROUP_NAME|g" \
      -e "s|@DIR@|$DIR|g" \
      -e "s|@PY@|$PY|g" \
      -e "s|@PORT@|$PORT|g" \
      "$1" | sudo tee "$2" >/dev/null
}

render "$DIR/deploy/jw-site.service"    "$UNIT_DIR/jw-site.service"
render "$DIR/deploy/jw-refresh.service" "$UNIT_DIR/jw-refresh.service"
render "$DIR/deploy/jw-refresh.timer"   "$UNIT_DIR/jw-refresh.timer"

TUNNEL_UNIT=""
if (( NGROK )); then
  if ! command -v ngrok >/dev/null; then
    echo "没装 ngrok，装法见 README 的「固定域名（ngrok）」一节" >&2
    exit 1
  fi
  if [[ ! -s "$DIR/ngrok.env" ]] || ! grep -q '^NGROK_AUTHTOKEN=' "$DIR/ngrok.env"; then
    echo "缺少 $DIR/ngrok.env（应含 NGROK_AUTHTOKEN / NGROK_DOMAIN），先执行 deploy/setup-ngrok.sh" >&2
    exit 1
  fi
  [[ -f "$DIR/ngrok.yml" ]] || cp "$DIR/deploy/ngrok.yml" "$DIR/ngrok.yml"
  chmod 600 "$DIR/ngrok.env" || true
  TUNNEL_UNIT=jw-tunnel-ngrok.service
  render "$DIR/deploy/jw-tunnel-ngrok.service" "$UNIT_DIR/$TUNNEL_UNIT"
elif (( WITH_TUNNEL )); then
  if ! command -v cloudflared >/dev/null; then
    echo "没装 cloudflared，装法见 README 的「公网访问」一节" >&2
    exit 1
  fi
  if (( NAMED )); then
    if [[ ! -s "$DIR/tunnel.env" ]] || ! grep -q '^TUNNEL_TOKEN=' "$DIR/tunnel.env"; then
      echo "缺少 $DIR/tunnel.env（应含 TUNNEL_TOKEN=...），先执行 deploy/setup-named-tunnel.sh" >&2
      exit 1
    fi
    chmod 600 "$DIR/tunnel.env" || true
    TUNNEL_UNIT=jw-tunnel-named.service
    render "$DIR/deploy/jw-tunnel-named.service" "$UNIT_DIR/$TUNNEL_UNIT"
  else
    TUNNEL_UNIT=jw-tunnel.service
    render "$DIR/deploy/jw-tunnel.service" "$UNIT_DIR/$TUNNEL_UNIT"
  fi
fi

chmod 600 "$DIR/config.json" || true
sudo systemctl daemon-reload
sudo systemctl enable --now jw-site.service jw-refresh.timer
if [[ -n "$TUNNEL_UNIT" ]]; then
  # 只允许一个隧道在跑，否则免费版固定域名会互相顶掉
  for u in jw-tunnel.service jw-tunnel-named.service jw-tunnel-ngrok.service; do
    if [[ "$u" != "$TUNNEL_UNIT" && -f "$UNIT_DIR/$u" ]]; then
      echo "停用旧隧道：$u"
      sudo systemctl disable --now "$u" || true
    fi
  done
  sudo systemctl enable --now "$TUNNEL_UNIT"
fi

echo
echo "本地地址 : http://127.0.0.1:$PORT"
if [[ -n "$TUNNEL_UNIT" ]]; then
  if [[ "$TUNNEL_UNIT" == "jw-tunnel.service" ]]; then
    echo "隧道地址 : sudo journalctl -u jw-tunnel -n 40 | grep -o 'https://[a-z0-9-]*\\.trycloudflare\\.com'"
  else
    echo "固定域名 : https://$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('domain',''))" "$DIR/config.json")/"
  fi
fi
echo "手动刷新 : curl -s http://127.0.0.1:$PORT/refresh"
echo "服务状态 : systemctl status jw-site"
