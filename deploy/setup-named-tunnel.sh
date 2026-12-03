#!/usr/bin/env bash
# ⚠ 已弃用（DEPRECATED）：本方案的中转节点位于境外（Cloudflare / ngrok），
# 项目已改用境内 VPS + frp（见 deploy/frp/README-frp.md）。
# 本文件仅作历史参考，任何流程都不会启用它；install.sh 也不会安装。

# 配置固定域名（Cloudflare 命名隧道）。
#
# 前置：在 Cloudflare Zero Trust 控制台建好隧道并配好 Public Hostname（指向 http://localhost:8080），
#       拿到隧道令牌。控制台会给这条隧道分配一个固定域名，重启不变。
#
# 用法：
#   ./deploy/setup-named-tunnel.sh <TUNNEL_TOKEN> <域名>
#   ./deploy/setup-named-tunnel.sh eyJhIjoi... kb.example.com
#
# 之后执行：./deploy/install.sh --named
set -euo pipefail

TOKEN="${1:-}"
DOMAIN="${2:-}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -z "$TOKEN" || -z "$DOMAIN" ]]; then
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
fi

if [[ ! -f "$DIR/config.json" ]]; then
  echo "缺少 $DIR/config.json，先 cp config.example.json config.json 并填写" >&2
  exit 1
fi

umask 077
printf 'TUNNEL_TOKEN=%s\n' "$TOKEN" > "$DIR/tunnel.env"
chmod 600 "$DIR/tunnel.env"

python3 - "$DIR/config.json" "$DOMAIN" <<'PY'
import json, sys
path, domain = sys.argv[1], sys.argv[2]
cfg = json.load(open(path, encoding="utf-8"))
cfg["domain"] = domain
with open(path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
print(f"[ok] config.json domain = {domain}")
PY

echo "[ok] 令牌已写入 $DIR/tunnel.env（600）"
echo
echo "下一步："
echo "  ./deploy/install.sh --named"
echo "  curl -I https://$DOMAIN/"
