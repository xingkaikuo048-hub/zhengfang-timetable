#!/usr/bin/env python3
"""正方教务（zftal-ui-v5）登录与课表抓取。

用法：
    python3 jw_client.py probe    # 只验证登录，打印诊断信息
    python3 jw_client.py dump     # 登录并把课表原始 JSON 存到 data/kb_raw.json

登录要点（踩过的坑）：
  1. 密码需要 RSA/PKCS#1 v1.5 加密，公钥从 /xtgl/login_getPublicKey.html 取，
     返回的是 base64 的 modulus 与 exponent。
  2. 前端 js 的做法是 hex2b64(rsaKey.encrypt(pwd))，即密文再 Base64 一次。
     直接提交十六进制密文会被判定为密码错误。
  3. 表单里那一堆隐藏域要一并提交，缺字段一样过不了。
"""
import base64
import json
import os
import re
import secrets
import sys
import time

import requests

from common import RAW_KB, ensure_dirs, load_config, parse_jc, parse_weeks, selected_option

UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)


def _req(fn, tries=8, delay=1.2, what=""):
    """教务服务器可能间歇性超时，对网络错误重试。"""
    last = None
    for i in range(tries):
        try:
            return fn()
        except (requests.exceptions.Timeout, requests.exceptions.ConnectionError) as exc:
            last = exc
            if i + 1 < tries:
                time.sleep(delay)
    raise RuntimeError(f"{what} 连续 {tries} 次超时：{last}")


def rsa_encrypt(text, modulus_b64, exponent_b64):
    """RSA/PKCS#1 v1.5，输出 base64 密文（对齐前端 hex2b64(encrypt()) 的行为）。"""
    n = int.from_bytes(base64.b64decode(modulus_b64), "big")
    e = int.from_bytes(base64.b64decode(exponent_b64), "big")
    k = (n.bit_length() + 7) // 8
    msg = text.encode("utf-8")
    ps_len = k - len(msg) - 3
    if ps_len < 8:
        raise ValueError("密码太长，超出密钥长度")
    ps = bytes(secrets.randbelow(255) + 1 for _ in range(ps_len))
    em = b"\x00\x02" + ps + b"\x00" + msg
    cipher = pow(int.from_bytes(em, "big"), e, n).to_bytes(k, "big")
    return base64.b64encode(cipher).decode()


def hidden_fields(html):
    """抓出登录表单里所有隐藏域，浏览器提交时都会带上。"""
    out = {}
    for m in re.finditer(r"<input[^>]*type=\"hidden\"[^>]*>", html):
        tag = m.group(0)
        n = re.search(r'name="([^"]+)"', tag)
        if not n:
            continue
        v = re.search(r'value="([^"]*)"', tag) or re.search(r"value=\s*([^\s>]+)", tag)
        out[n.group(1)] = v.group(1) if v else ""
    return out


def login(cfg=None):
    cfg = cfg or load_config(require_credentials=True)
    base = cfg["base_url"].rstrip("/")

    s = requests.Session()
    s.headers.update({"User-Agent": UA})

    r = _req(lambda: s.get(f"{base}/xtgl/login_slogin.html", timeout=10), what="登录页")
    tag = re.search(r'<input[^>]*name="csrftoken"[^>]*>', r.text)
    if not tag:
        raise RuntimeError("页面里没找到 csrftoken，教务系统版本可能变了")
    csrf = re.search(r'value="([^"]+)"', tag.group(0)).group(1)

    pk = _req(
        lambda: s.get(
            f"{base}/xtgl/login_getPublicKey.html?time={int(time.time() * 1000)}",
            timeout=10,
        ).json(),
        what="公钥接口",
    )

    if os.environ.get("JW_PLAIN") == "1":
        enc = cfg["password"]
    else:
        enc = rsa_encrypt(cfg["password"], pk["modulus"], pk["exponent"])

    data = hidden_fields(r.text)
    data.update(
        {"csrftoken": csrf, "yhm": cfg["username"], "mm": enc, "language": "zh_CN"}
    )

    r = _req(
        lambda: s.post(
            f"{base}/xtgl/login_slogin.html",
            data=data,
            timeout=12,
            headers={"Referer": f"{base}/xtgl/login_slogin.html"},
        ),
        tries=2,
        what="登录提交",
    )
    return s, r, base


def probe():
    cfg = load_config(require_credentials=True)
    s, r, base = login(cfg)
    print("最终地址 :", r.url)
    print("状态码   :", r.status_code)
    ok = "index_initMenu" in r.url
    print("登录     :", "成功" if ok else "失败")
    if not ok:
        body = re.sub(r"<[^>]+>", " ", r.text)
        print("页面文本 :", re.sub(r"\s+", " ", body).strip()[:300])
        return 1

    page = _req(
        lambda: s.get(
            f"{base}/kbcx/xskbcx_cxXskbcxIndex.html?gnmkdm=N2151&layout=default",
            timeout=15,
        ),
        what="课表页",
    )
    xnm = selected_option(page.text, "xnm")
    xqm = selected_option(page.text, "xqm")
    print("当前学期 : xnm=%r xqm=%r" % (xnm, xqm))
    return 0


def dump():
    cfg = load_config(require_credentials=True)
    ensure_dirs()
    s, r, base = login(cfg)
    if "index_initMenu" not in r.url:
        body = re.sub(r"<[^>]+>", " ", r.text)
        print("登录失败：", re.sub(r"\s+", " ", body).strip()[:200])
        return 1

    page = _req(
        lambda: s.get(
            f"{base}/kbcx/xskbcx_cxXskbcxIndex.html?gnmkdm=N2151&layout=default",
            timeout=15,
        ),
        what="课表页",
    )
    xnm = selected_option(page.text, "xnm")
    xqm = selected_option(page.text, "xqm")
    if not xnm or not xqm:
        print("没解析出学期选项")
        return 1

    resp = _req(
        lambda: s.post(
            f"{base}/kbcx/xskbcx_cxXsKb.html?gnmkdm=N2151",
            data={"xnm": xnm[0], "xqm": xqm[0]},
            timeout=20,
            headers={"Referer": page.url},
        ),
        what="课表接口",
    )
    data = resp.json()
    with open(RAW_KB, "w", encoding="utf-8", newline="\n") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=1)

    kb = data.get("kbList") or []
    print(f"学期 {xnm[1]} 第 {xqm[1]} 学期，抓到 {len(kb)} 条课程")
    print(f"已保存 {RAW_KB}")
    return 0


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "probe"
    sys.exit(probe() if cmd == "probe" else dump())
