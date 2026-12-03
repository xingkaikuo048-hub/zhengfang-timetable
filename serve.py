#!/usr/bin/env python3
"""课表 Web 服务：提供页面 + 按需刷新。

    GET /          课表页面（data/site.html）
    GET /refresh   重新从教务抓取并重建页面（默认 5 分钟内不重复抓）
    GET /healthz   健康检查

只监听 127.0.0.1（可用 config.json 的 server.bind 改），对外由 cloudflared / nginx / frp 之类的隧道转发。
"""
import json
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from common import DATA_DIR, SITE_OUT, load_config

HERE = Path(__file__).resolve().parent

# 静态资源：URL 路径 → (data/ 下的文件名, MIME)
STATIC = {
    "/manifest.json": ("manifest.json", "application/manifest+json; charset=utf-8"),
    "/sw.js": ("sw.js", "application/javascript; charset=utf-8"),
    "/icon-180.png": ("icon-180.png", "image/png"),
    "/icon-192.png": ("icon-192.png", "image/png"),
    "/icon-512.png": ("icon-512.png", "image/png"),
    "/icon-512-maskable.png": ("icon-512-maskable.png", "image/png"),
}

CFG = load_config()
PORT = int(CFG["server"].get("port") or 8080)
MIN_INTERVAL = int(CFG["server"].get("min_refresh_interval") or 300)
BIND = str(CFG["server"].get("bind") or "127.0.0.1")

_lock = threading.Lock()
_state = {"ts": 0.0, "ok": None, "msg": ""}


def build(force=False):
    """跑一次 dump + build_site，返回 (是否刷新, 说明, 时间戳)。"""
    with _lock:
        now = time.time()
        if not force and now - _state["ts"] < MIN_INTERVAL:
            left = int(MIN_INTERVAL - (now - _state["ts"]))
            return False, f"距上次刷新不足 {MIN_INTERVAL // 60} 分钟，还需等 {left} 秒", _state["ts"]

        for script, timeout, label in (
            ("jw_client.py", 300, "抓取"),
            ("build_site.py", 180, "生成"),
        ):
            r = subprocess.run(
                [sys.executable, script],
                cwd=HERE, capture_output=True, text=True, timeout=timeout,
            )
            if r.returncode != 0:
                msg = ((r.stdout or "")[-400:] + (r.stderr or "")[-400:]).strip()
                _state.update(ts=now, ok=False, msg=msg)
                return False, f"{label}失败: {msg}", now

        out = (r.stdout or "").strip().splitlines()
        _state.update(ts=now, ok=True, msg="; ".join(out[:2]))
        return True, _state["msg"], now


class Handler(BaseHTTPRequestHandler):
    server_version = "jw-site/1.0"
    protocol_version = "HTTP/1.1"

    def _send(self, code, body, ctype="text/html; charset=utf-8"):
        raw = body.encode("utf-8") if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store, must-revalidate")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)

    def _json(self, obj, code=200):
        self._send(code, json.dumps(obj, ensure_ascii=False), "application/json; charset=utf-8")

    def _site(self):
        """返回课表页面，没有就先构建一次。"""
        if not SITE_OUT.exists():
            ok, msg, _ = build(force=True)
            if not ok:
                self._send(503, f"<h3>还没有课表</h3><pre>{msg}</pre>")
                return
        self._send(200, SITE_OUT.read_text(encoding="utf-8"))

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = self.path.split("?")[0]
        if path in ("/", "/index.html"):
            self._site()
        elif path in STATIC:
            name, ctype = STATIC[path]
            try:
                raw = (DATA_DIR / name).read_bytes()
            except FileNotFoundError:
                self._send(404, "missing", "text/plain; charset=utf-8")
                return
            self._send(200, raw, ctype)
        elif path == "/refresh":
            ok, msg, ts = build(force=False)
            self._json({
                "ok": ok, "msg": msg, "ts": int(ts),
                "built_at": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(ts)) if ts else None,
            })
        elif path == "/healthz":
            self._json({"ok": True, "site": SITE_OUT.exists(),
                        "size": SITE_OUT.stat().st_size if SITE_OUT.exists() else 0})
        else:
            self._send(404, "not found", "text/plain; charset=utf-8")

    def log_message(self, fmt, *args):
        sys.stderr.write("[%s] %s\n" % (time.strftime("%H:%M:%S"), fmt % args))


def main():
    if not SITE_OUT.exists():
        print("data/site.html 不存在，先构建一次 ...")
        print(build(force=True)[1])
    if BIND not in ("127.0.0.1", "::1", "localhost"):
        print(
            f"[warn] 监听 {BIND}:{PORT}，同一网络内的其他设备可直接访问（课表含个人信息）",
            file=sys.stderr,
        )
    srv = ThreadingHTTPServer((BIND, PORT), Handler)
    domain = CFG.get("domain") or ""
    print(f"listening on {BIND}:{PORT}" + (f"  (域名: {domain})" if domain else ""))
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
