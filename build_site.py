#!/usr/bin/env python3
"""把正方原始课表 JSON 转成前端数据，生成自包含页面 data/site.html。

用法：
    python3 build_site.py
"""
import json
import shutil
import subprocess
import sys

from common import (
    DATA_DIR,
    HERE,
    RAW_KB,
    SITE_OUT,
    TEMPLATE,
    ensure_dirs,
    load_config,
    parse_jc,
    parse_weeks,
)

ICONS = ["icon-180.png", "icon-192.png", "icon-512.png", "icon-512-maskable.png"]


def sync_assets():
    """把 PWA 清单、Service Worker 拷进 data/，图标缺了就生成。"""
    web = HERE / "web"
    for name in ("manifest.json", "sw.js"):
        shutil.copyfile(web / name, DATA_DIR / name)

    if all((DATA_DIR / i).exists() for i in ICONS):
        return
    try:
        import PIL  # noqa: F401
    except ImportError:
        print("[warn] 没有 Pillow，跳过图标生成：pip install pillow")
        return
    r = subprocess.run([sys.executable, str(web / "gen_icon.py"), str(DATA_DIR)],
                       capture_output=True, text=True)
    if r.returncode != 0:
        print("[warn] 图标生成失败：", (r.stderr or r.stdout)[-200:])


def main():
    cfg = load_config()
    if not RAW_KB.exists():
        print(f"缺少 {RAW_KB}，先运行：python3 jw_client.py dump")
        return 1

    term = cfg["term"]
    if not term.get("start"):
        print("config.json 的 term.start 没填（该学期第一周的周一，例如 2026-09-07）")
        return 1

    raw = json.loads(RAW_KB.read_text(encoding="utf-8"))
    kb = raw.get("kbList") or []
    courses = []
    max_week = 0
    skipped = 0

    for it in kb:
        name = (it.get("kcmc") or "").strip()
        try:
            day = int(it.get("xqj") or 0)
        except ValueError:
            day = 0
        start, span = parse_jc(it.get("jc"))
        weeks = parse_weeks(it.get("zcd"))
        if not name or not (1 <= day <= 7) or not start or not weeks:
            skipped += 1
            continue
        max_week = max(max_week, max(weeks))
        courses.append({
            "name": name,
            "room": (it.get("cdmc") or "").strip(),
            "teacher": (it.get("xm") or "").strip(),
            "day": day,
            "start": start,
            "span": span,
            "weeks": weeks,
            "cls": (it.get("jxbmc") or "").strip(),
        })

    courses.sort(key=lambda c: (c["day"], c["start"], c["name"]))
    xs = raw.get("xsxx") or {}
    term_name = term.get("name") or (
        f"{xs.get('XNMC', '')} 学年第 {xs.get('XQMMC', '')} 学期".strip()
    )

    data = {
        "term": {
            "start": term["start"],
            "weeks": max(int(term.get("weeks") or 20), max_week),
            "name": term_name,
        },
        "periods": cfg["periods"],
        "student": {"name": xs.get("XM"), "klass": xs.get("BJMC")},
        "courses": courses,
    }

    if not TEMPLATE.exists():
        print(f"缺少模板 {TEMPLATE}")
        return 1

    tpl = TEMPLATE.read_text(encoding="utf-8")
    payload = json.dumps(data, ensure_ascii=False, indent=1)
    import re

    new = re.sub(
        r'(<script id="app-data" type="application/json">)(.*?)(</script>)',
        lambda m: m.group(1) + "\n" + payload + "\n" + m.group(3),
        tpl,
        flags=re.S,
    )
    if new == tpl:
        print("注入失败：模板里没有 app-data 块")
        return 1

    ensure_dirs()
    # 固定用 LF，保证 Windows 上生成的产物和 Linux 完全一致
    with open(SITE_OUT, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(new)
    sync_assets()
    print(f"课程 {len(courses)} 条（跳过 {skipped} 条），周次 1-{max_week}")
    print(f"已生成 {SITE_OUT}（{SITE_OUT.stat().st_size} 字节）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
