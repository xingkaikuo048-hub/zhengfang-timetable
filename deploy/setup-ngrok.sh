#!/usr/bin/env bash
# ⚠ 已弃用（DEPRECATED）：本方案的中转节点位于境外（Cloudflare / ngrok），
# 项目已改用境内 VPS + frp（见 deploy/frp/README-frp.md）。
# 本文件仅作历史参考，任何流程都不会启用它；install.sh 也不会安装。

# 配置 ngrok 固定域名隧道。
#
# 前置：
#   1. 装好 ngrok（apt 源或官方二进制），`ngrok version` 能跑；
#   2. ngrok 控制台注册免费账号 → Get Started 复制 authtoken；
#   3. 控制台 Domains 页复制分配给你的那一个固定域名（免费账号仅 1 个）。
#
# 用法：
#   ./deploy/setup-ngrok.sh <AUTHTOKEN> <固定域名>
#   ./deploy/setup-ngrok.sh 2abc...xyz  kebiao-1234.ngrok-free.app
#
# 之后执行：./deploy/install.sh --ngrok
set -euo pipefail

TOKEN="${1:-}"
DOMAIN="${2:-}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; }

if [[ -z "$TOKEN" || -z "$DOMAIN" ]]; then
  usage
  exit 1
fi

# 容错：允许粘贴带协议头或末尾斜杠的地址
DOMAIN="${DOMAIN#https://}"; DOMAIN="${DOMAIN#http://}"; DOMAIN="${DOMAIN%/}"

# 端口：优先取 config.json 的 server.port。
# 没有 config.json 时退回 8080 并警告——老式平铺部署（serve.py 直接吐 site.html，
# 不带配置文件）也是跑在 8080 上的，这种情况不该把脚本卡死。
PORT=8080
BIND="127.0.0.1"
if [[ -f "$DIR/config.json" ]]; then
  PORT="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('server',{}).get('port',8080))" "$DIR/config.json")"
  BIND="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('server',{}).get('bind','127.0.0.1'))" "$DIR/config.json")"
else
  echo "[warn] 没找到 $DIR/config.json，端口按默认 8080 处理" >&2
fi

# 端口可用性提示：目标端口没在监听时隧道能起来但访问会 502
if command -v ss >/dev/null 2>&1; then
  ss -tln 2>/dev/null | grep -qE "127\.0\.0\.1:${PORT}\b|0\.0\.0\.0:${PORT}\b" \
    || echo "[warn] 本地 ${PORT} 端口当前没有监听，隧道会起来但页面打不开，先确认 serve.py 已启动" >&2
fi

# 1) 令牌与域名写进 ngrok.env（600）。这份文件只作存档/换域名时参考，
#    ngrok 自己**不会**读它——ngrok 3.x 不做 ${VAR} 替换，必须渲染进 ngrok.yml。
umask 077
printf 'NGROK_AUTHTOKEN=%s\nNGROK_DOMAIN=%s\n' "$TOKEN" "$DOMAIN" > "$DIR/ngrok.env"
chmod 600 "$DIR/ngrok.env"

# 2) 渲染：把模板里的 ${} 换成真实值，生成项目根目录的 ngrok.yml（600）
#    直接用传进来的值，不经过 shell 展开，避免 token 里的特殊字符被吃掉。
python3 - "$DIR/deploy/ngrok.yml" "$DIR/ngrok.yml" "$TOKEN" "$DOMAIN" "$PORT" <<'PY'
import re, sys

src, dst, token, domain, port = sys.argv[1:6]

text = open(src, encoding="utf-8").read()

# 按 config.json 的端口改写转发目标
text = re.sub(r"addr:\s*127\.0\.0\.1:\d+", f"addr: 127.0.0.1:{port}", text, count=1)

# 只替换配置区那两个占位符。占位符后面可能跟行尾注释（如 domain 那行有 "# ← ..."），
# 用捕获组把注释原样保留，否则渲染结果会把说明文字吃掉。
text = re.sub(r"(?m)^(\s*authtoken:\s*)\$\{NGROK_AUTHTOKEN\}(\s*(?:#.*)?)$",
              lambda m: m.group(1) + token + m.group(2), text)
text = re.sub(r"(?m)^(\s*domain:\s*)\$\{NGROK_DOMAIN\}(\s*(?:#.*)?)$",
              lambda m: m.group(1) + domain + m.group(2), text)

# 硬校验：YAML 有效部分里不允许残留 ${...}
body = "\n".join(
    ln for ln in text.splitlines() if not ln.lstrip().startswith("#")
)
if "${" in body:
    leftover = [ln for ln in body.splitlines() if "${" in ln]
    sys.exit("渲染失败，仍有未替换的占位符：\n  " + "\n  ".join(leftover))
if token not in text or domain not in text:
    sys.exit("渲染失败：令牌或域名没写进去")

open(dst, "w", encoding="utf-8", newline="\n").write(text)
print(f"[render] authtoken 长度={len(token)}  domain={domain}  addr=127.0.0.1:{port}")
PY

chmod 600 "$DIR/ngrok.yml"

# 3) 语法兜底（注意：config check 只验 YAML 语法，通过 ≠ 能连上，别当唯一标准）
if command -v ngrok >/dev/null 2>&1; then
  ngrok config check --config "$DIR/ngrok.yml" >/dev/null 2>&1 \
    && echo "[ok] ngrok config check 语法通过" \
    || echo "[warn] ngrok config check 未通过，检查 $DIR/ngrok.yml" >&2
fi

# 4) 域名也记进 config.json，页面和文档都能对上（没有配置文件就跳过）
if [[ -f "$DIR/config.json" ]]; then
  python3 - "$DIR/config.json" "$DOMAIN" <<'PY'
import json, sys
path, domain = sys.argv[1], sys.argv[2]
cfg = json.load(open(path, encoding="utf-8"))
cfg["domain"] = domain
with open(path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY
  echo "[ok] 域名已同步进 config.json 的 domain 字段"
else
  echo "[skip] 无 config.json，跳过 domain 回写"
fi

echo "[ok] 令牌与域名已存档 $DIR/ngrok.env（600，ngrok 不读它，仅备查）"
echo "[ok] 已渲染 $DIR/ngrok.yml（600），转发目标 127.0.0.1:${PORT}"
if [[ "$BIND" != "127.0.0.1" && "$BIND" != "localhost" ]]; then
  echo "[warn] config.json 的 server.bind 是 $BIND，ngrok 只需 127.0.0.1 即可" >&2
fi

echo
echo "下一步："
echo "  ./deploy/install.sh --ngrok"
echo "  sudo journalctl -u jw-tunnel-ngrok -n 30 --no-pager"
echo
echo "公网地址（重启不变）："
echo "  https://${DOMAIN}/"
