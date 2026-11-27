#!/usr/bin/env bash
# 一键把课表服务装成 systemd 服务（Linux，需要 sudo）。
#
#   ./deploy/install.sh            # 装 jw-site + jw-refresh.timer（不开隧道）
#   ./deploy/install.sh --tunnel   # 额外装 cloudflared 隧道
#
# 脚本会把 .service 模板里的 @USER@ @GROUP@ @DIR@ @PY@ @PORT@ 替换成本机实际值。
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WITH_TUNNEL=0
[[ "${1:-}" == "--tunnel" ]] && WITH_TUNNEL=1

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

if (( WITH_TUNNEL )); then
  if ! command -v cloudflared >/dev/null; then
    echo "没装 cloudflared，装法见 README 的「公网访问」一节" >&2
    exit 1
  fi
  render "$DIR/deploy/jw-tunnel.service" "$UNIT_DIR/jw-tunnel.service"
fi

chmod 600 "$DIR/config.json" || true
sudo systemctl daemon-reload
sudo systemctl enable --now jw-site.service jw-refresh.timer
if (( WITH_TUNNEL )); then
  sudo systemctl enable --now jw-tunnel.service
fi

echo
echo "本地地址 : http://127.0.0.1:$PORT"
if (( WITH_TUNNEL )); then
  echo "隧道地址 : sudo journalctl -u jw-tunnel -n 40 | grep -o 'https://[a-z0-9-]*\\.trycloudflare.com'"
fi
echo "手动刷新 : curl -s http://127.0.0.1:$PORT/refresh"
echo "服务状态 : systemctl status jw-site"
