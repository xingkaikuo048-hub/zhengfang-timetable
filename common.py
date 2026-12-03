#!/usr/bin/env python3
"""共用工具：路径约定、配置加载、周次与节次解析。"""
import json
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
DATA_DIR = HERE / "data"
RAW_KB = DATA_DIR / "kb_raw.json"
SITE_OUT = DATA_DIR / "site.html"
TEMPLATE = HERE / "web" / "index.html"


def _config_path():
    return Path(os.environ.get("JW_CONFIG", HERE / "config.json"))


# 默认作息：45 分钟一节，请按自己学校改
DEFAULT_PERIODS = [
    ["8:00", "8:45"], ["8:50", "9:35"],
    ["10:00", "10:45"], ["10:50", "11:35"],
    ["13:30", "14:15"], ["14:20", "15:05"],
    ["15:30", "16:15"], ["16:20", "17:05"],
    ["18:00", "18:45"], ["18:50", "19:35"],
    ["20:00", "20:45"], ["20:50", "21:35"],
]

DEFAULTS = {
    "base_url": "",
    "username": "",
    "password": "",
    "domain": "",
    "term": {"start": "", "weeks": 20},
    "periods": DEFAULT_PERIODS,
    # bind = 监听地址。默认只监听本机（安全）；要让内网设备直接访问改成 0.0.0.0；
    #        要 IPv6 双栈直连改成 "::"
    # auth = 访问口令，留空不校验。一旦 bind 不是回环地址就强烈建议设置
    "server": {
        "port": 8080,
        "min_refresh_interval": 300,
        "bind": "127.0.0.1",
        "auth": {"user": "", "password": ""},
    },
}


def load_config(require_credentials=False):
    path = _config_path()
    if not path.exists():
        sys.exit(
            f"找不到配置文件：{path}\n"
            "请先复制 config.example.json 为 config.json，并填入学校地址与账号。"
        )
    cfg = json.loads(path.read_text(encoding="utf-8"))

    merged = dict(DEFAULTS)
    merged.update(cfg)
    merged["term"] = {**DEFAULTS["term"], **cfg.get("term", {})}
    merged["server"] = {**DEFAULTS["server"], **cfg.get("server", {})}
    # auth 是嵌套字典，单独合并，避免只填 user 时把 password 默认值冲掉
    merged["server"]["auth"] = {
        **DEFAULTS["server"]["auth"],
        **(cfg.get("server", {}).get("auth") or {}),
    }

    if not merged.get("base_url"):
        sys.exit("config.json 里缺少 base_url（教务系统首页地址）")

    if require_credentials:
        for key in ("username", "password"):
            if not merged.get(key):
                sys.exit(f"config.json 里缺少 {key}")

    # 配置里有明文密码，权限不该放开
    try:
        mode = path.stat().st_mode & 0o777
        if mode & 0o077:
            print(
                f"[warn] {path} 权限是 {oct(mode)}，建议 chmod 600 保护密码",
                file=sys.stderr,
            )
    except OSError:
        pass

    return merged


def parse_weeks(s):
    """'7-10周,12-14周' / '1-16周(单)' / '3周' -> [7,8,9,10,12,13,14]"""
    weeks = []
    s = (s or "").replace("，", ",")
    for part in s.split(","):
        part = part.strip().replace("周", "")
        if not part:
            continue
        parity = None
        m = re.search(r"[（(]([单双])[）)]", part)
        if m:
            parity = m.group(1)
            part = re.sub(r"[（(][单双][）)]", "", part).strip()
        m = re.match(r"^(\d+)\s*-\s*(\d+)$", part)
        if m:
            rng = range(int(m.group(1)), int(m.group(2)) + 1)
        elif part.isdigit():
            rng = [int(part)]
        else:
            continue
        for w in rng:
            if parity == "单" and w % 2 == 0:
                continue
            if parity == "双" and w % 2 == 1:
                continue
            weeks.append(w)
    return sorted(set(weeks))


def parse_jc(s):
    """'1-2节' -> (1, 2)，返回起始节与跨度"""
    m = re.search(r"(\d+)\s*-\s*(\d+)", s or "")
    if m:
        a, b = int(m.group(1)), int(m.group(2))
        return a, max(1, b - a + 1)
    m = re.search(r"(\d+)", s or "")
    if m:
        return int(m.group(1)), 1
    return None, None


def ensure_dirs():
    DATA_DIR.mkdir(parents=True, exist_ok=True)


def selected_option(html, select_id):
    """取出 <select id="xxx"> 中被 selected 的 option，返回 (value, 文本)。"""
    m = re.search(
        r'<select[^>]*id="%s"[^>]*>(.*?)</select>' % re.escape(select_id), html, re.S
    )
    if not m:
        return None
    for opt in re.finditer(r"<option([^>]*)>(.*?)</option>", m.group(1), re.S):
        attrs, label = opt.group(1), opt.group(2)
        if "selected" in attrs:
            v = re.search(r'value="([^"]*)"', attrs)
            if v:
                return v.group(1), label.strip()
    return None
