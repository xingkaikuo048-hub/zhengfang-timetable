# 正方教务课表 · 随时随地看

把学校**内网才能访问的正方教务系统**里的课表，变成一张**任何地方都能打开、还能装成 App** 的页面。

思路很简单：找一台能上内网的机器（宿舍的树莓派、实验室的 Linux、常年开机的旧笔记本都行），让它定时登录教务把课表抓下来、生成静态页面。整个过程不需要学校开放任何端口，也不需要 Root 教务系统，只用你自己的账号。

要把页面给校外看，**中转节点一律用境内服务器**（或干脆只在校内访问）。项目原先用的 Cloudflare / ngrok 隧道中转节点都在境外，已全部停用，原因见「公网访问」。

<img src="docs/preview.png" width="380" alt="课表页面预览：周次切换、节次时间、按课程取色的课程块">

```
方案 A · 纯内网（零境外依赖）
  校内手机 / 电脑 ──HTTP──▶ 内网 Linux ── serve.py 127.0.0.1:8080

方案 B · 境内 VPS 中转（需要校外访问时）
                    ┌──────────────────────────── 校园内网 ────────────────────────────┐
                    │                                                                  │
  手机 / 电脑 ──HTTPS──▶ 境内 VPS ──frp──▶ 内网 Linux                                  │
  (任意网络)          (frps + Caddy)        ├─ serve.py   127.0.0.1:8080                │
                                            ├─ jw_client.py ──HTTP──▶ 正方教务 10.x.x.x │
                                            └─ build_site.py 生成 site.html            │
                                            └──────────────────────────────────────────┘
```

## 特性

- **一处部署，处处可看** —— 公网 HTTPS 地址，手机流量、异地 WiFi 都能开。
- **可装成 App** —— PWA：iOS 加到主屏幕、Android 装成独立应用、桌面 Chrome/Edge 直接安装，全屏无地址栏。
- **离线也能看** —— Service Worker 缓存最后一次课表，地铁里断网照样翻。
- **周次 / 单双周 / 分节** 都按教务原始数据渲染，颜色按课程名稳定取色，同一门课永远同色。
- **上课时间可配** —— 一节课 45 分钟还是 50 分钟、午休几点，全在 `config.json` 里改。
- **不打扰你** —— 自动抓取安排在凌晨一次，平时点页面上的 ↻ 手动刷新，避免把正在用教务的自己挤下线。

## 目录结构

```
.
├── common.py           # 配置加载、周次/节次解析等共用逻辑
├── jw_client.py        # 登录正方 + 拉课表原始 JSON（probe / dump）
├── build_site.py       # JSON → 前端数据，注入模板生成 data/site.html
├── serve.py            # 本地 HTTP 服务：页面 + /refresh + /healthz
├── config.example.json # 配置样例，复制成 config.json 后填写
├── web/
│   ├── index.html      # 页面模板（含 __app-data__ 注入点）
│   ├── manifest.json   # PWA 清单
│   ├── sw.js           # Service Worker（网络优先 + 离线回落）
│   └── gen_icon.py     # 用 Pillow 画图标
└── deploy/
    ├── install.sh              # 一键装 systemd 服务（--frp 启用境内中转）
    ├── jw-site.service         # 常驻 Web 服务
    ├── jw-refresh.service/.timer  # 每天凌晨抓一次
    ├── jw-tunnel-frp.service   # frp 境内中转隧道（推荐）
    ├── setup-frp.sh            # 生成 frpc.toml
    └── frp/                    # frps/frpc 配置模板与部署说明
```

## 快速开始

### 1. 环境

```bash
sudo apt install -y python3 python3-pip
pip3 install requests            # 抓取必需
pip3 install pillow              # 可选，只用来生成图标
```

Windows / macOS 同样能跑，只是没有 systemd 那一套，用「计划任务 / launchd / 手动跑」代替。

### 2. 配置

```bash
cp config.example.json config.json
chmod 600 config.json          # 里面有明文密码，别给别人看
```

`config.json` 关键字段：

| 字段 | 说明 |
| --- | --- |
| `base_url` | 教务系统地址。内网一般是 `http://10.x.x.x`，有域名的填域名 |
| `username` / `password` | 你的学号和密码（明文存放，务必 `chmod 600`） |
| `term.start` | **该学期第一周的周一**，格式 `YYYY-MM-DD`，用来算「第几周」 |
| `term.weeks` | 学期总周数，抓到的实际周次比它大时会自动放大 |
| `periods` | 第 1..N 节课的 `[开始, 结束]`，按本校作息表改 |
| `server.port` | 本地端口，默认 8080，只监听 `127.0.0.1` |
| `server.min_refresh_interval` | 两次抓取的最小间隔（秒），默认 300 |

> `term.start` 算错的话页面上的周次会整体偏一周，先对着学校校历确认一下。

### 3. 先跑通抓取

```bash
python3 jw_client.py probe     # 只验登录，打印诊断信息
python3 jw_client.py dump      # 登录 + 把原始课表存到 data/kb_raw.json
python3 build_site.py          # 生成 data/site.html
python3 serve.py               # 起服务，浏览器打开 http://127.0.0.1:8080
```

`dump` 成功会打印类似 `学期 2026-2027 第 1 学期，抓到 24 条课程`。

### 4. 常驻运行

```bash
./deploy/install.sh            # 只装 Web 服务 + 定时刷新
```

## 公网访问

`serve.py` 默认只监听 `127.0.0.1`，**不要**为了图省事改成 `0.0.0.0` 直接裸奔到公网。

先想清楚一件事：**你真的需要校外访问吗？**

| 方案 | 需要什么 | 境外依赖 | 适用场景 |
|---|---|---|---|
| **A. 纯内网** | 无 | **无** | 只在校内看课表 |
| **B. 境内 VPS + frp** | 一台国内 VPS | **无** | 需要在校外看 |
| **C. 公网 IPv6 直连** | 运营商给了公网 IPv6 | **无** | 校外看、零成本、零中转 |

### 方案 A：纯内网（最简单，零境外依赖）

把 `config.json` 的 `server.bind` 改成 `0.0.0.0`，校内设备直接访问 `http://校内IP:8080`：

```json
"server": { "bind": "0.0.0.0", "port": 8080 }
```

```bash
./deploy/install.sh          # 不带参数 = 不开隧道
```

不装任何隧道单元，就是**零境外访问**。如果连内网 IP 都不想暴露，保持 `127.0.0.1`，用 SSH 端口转发看：
`ssh -L 8080:127.0.0.1:8080 ubuntu@主机地址`，然后本机开 `http://127.0.0.1:8080`。

> 注意：`bind=0.0.0.0` 会让同网段所有人都能看到你的课表（含姓名、班级）。建议配合防火墙只放行自己的设备。

### 方案 B：境内 VPS + frp（需要校外访问时）

中转节点是**你自己的境内 VPS**，链路不经过任何境外服务器。完整说明见 [`deploy/frp/README-frp.md`](deploy/frp/README-frp.md)，这里是精简版：

**1) VPS 侧（境内，做一次）**

```bash
sudo mkdir -p /etc/frp
sudo cp deploy/frp/frps.toml.example /etc/frp/frps.toml
sudo vi /etc/frp/frps.toml     # 改 auth.token：openssl rand -hex 32
# 安全组放行 7000/tcp（frp 控制连接）、80/443 或 8080（对外）
```

**2) 课表机装 frpc**

frp 官方发布在 GitHub（境外），严格环境下请走境内镜像或离线拷贝，详见上方文档。

**3) 生成客户端配置**

```bash
# 有域名（推荐，可配 HTTPS）
./deploy/setup-frp.sh <VPS_IP> <TOKEN> kb.example.com

# 没域名，用 IP:端口访问（无 HTTPS，PWA 装不了）
./deploy/setup-frp.sh <VPS_IP> <TOKEN>
```

脚本会把真实值渲染进 `frpc.toml`（600 权限、已 gitignore），并硬校验没有残留占位符。

**4) 装成服务**

```bash
./deploy/install.sh --frp
sudo journalctl -u jw-tunnel-frp -n 30 --no-pager
```

看到 `login to server success` / `start proxy success` 即连接成功。

**5) HTTPS（HTTP 模式）**

PWA 安装要求 HTTPS。在 VPS 上用 Caddy / Nginx 反代到 frps 的 `vhostHTTPPort`：

```caddyfile
kb.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

> **证书也有境外依赖**：Caddy 默认向 Let's Encrypt（美国 ISRG）申请，属境外服务。
> 要彻底零境外，改用国内云厂商的免费 DV 证书，把证书文件离线部署到 VPS，
> 并配置成只读本地证书、不启用 ACME。

### 方案 C：公网 IPv6 直连（零成本、零中转）

如果运营商给这台机器分了**公网 IPv6**，就不需要任何中转了。IPv6 没有 NAT，地址本身就是公网可路由的。

**先确认有没有：**

```bash
ip -6 -o addr show scope global
```

看到 `2001:` / `2408:` / `240e:` 这类开头的地址就是公网 IPv6（`fe80:` 是链路本地，不算；`fd00:` 是内网私有，也不算）。

**配置：**

```json
"server": {
  "bind": "::",
  "port": 8080,
  "auth": { "user": "你的用户名", "password": "足够长的口令" }
}
```

`bind` 填 `::` 表示 IPv6 双栈，同一端口同时接 IPv4 和 IPv6。

> **关键点**：Python 的 `HTTPServer` 默认 `address_family = AF_INET`（只支持 IPv4），直接绑 `::` 会报错。
> `serve.py` 里已经用 `DualStackServer` 子类处理了：设成 `AF_INET6` 并在 bind 前关掉 `IPV6_V6ONLY`。

**还要检查路由器**：多数家用路由器对 IPv6 的入向防火墙默认是"全封"，需要登录路由器关掉 IPv6 防火墙，或添加放行规则（目的端口 8080，指向课表机的 IPv6 地址）。

**访问：**

```
http://[2408:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx]:8080/
```

IPv6 地址在 URL 里必须用方括号包起来，否则冒号会被当成端口分隔符。

**这套方案的三个限制：**

| 限制 | 说明 |
|---|---|
| 没有 HTTPS | 只能 http，**PWA 装不了**（Service Worker 要求 https）。口令在 http 下是明文传输 |
| 地址可能变 | 运营商重新拨号后前缀可能更换，地址会跟着变。需要的话在路由器上做 DDNS |
| 依赖手机侧有 IPv6 | 国内移动/联通/电信的 4G/5G 大多已支持；个别环境只有 IPv4 就打不开 |

### 为什么不再提供 Cloudflare / ngrok

项目早期用过两种境外隧道，**已全部移除**，`install.sh` 传入 `--tunnel` / `--named` / `--ngrok` 会直接报错退出：

| 原方案 | 中转节点 | 为什么弃用 |
|---|---|---|
| Cloudflare quick tunnel | Cloudflare 边缘（境外） | 全程境外中转；每次启动还要访问 `api.trycloudflare.com` 领取临时域名 |
| Cloudflare named tunnel | Cloudflare 边缘（境外） | 同上，且需要域名托管在 Cloudflare |
| ngrok | ngrok 边缘 / AWS（境外） | 全程境外中转；安装源在 AWS S3；免费版警告页还会加载 `assets.ngrok.com` 的字体 |

相关文件（`deploy/ngrok.yml`、`deploy/setup-ngrok.sh`、`deploy/jw-tunnel*.service` 等）保留在仓库里仅作历史参考，
**不会被任何流程启用**。`install.sh` 每次运行都会顺带停用系统里残留的境外隧道单元。

### 其他可选方案

- **国内商业穿透**（花生壳 / natapp / cpolar）：境内服务，不用自备 VPS；缺点是免费版限速、80/443 需备案域名、客户端闭源。
- **nginx 反代 + 自己的域名 + 证书**：机器本来就有公网 IP 时最干净。
- **Tailscale / ZeroTier**：组虚拟局域网不暴露公网，但每台设备都要装客户端，拿不到 HTTPS 域名，PWA 装不了；且其协调服务器在境外。

## 装成 App（PWA）

必须在 **HTTPS** 地址下才行（`http://127.0.0.1` 例外）。

- **iOS Safari**：分享 → 添加到主屏幕。图标、名称、全屏都来自 `manifest.json`。
- **Android Chrome**：菜单 → 安装应用 / 添加到主屏幕。
- **桌面 Chrome / Edge**：地址栏右侧的安装图标。

图标由 `web/gen_icon.py` 生成到 `data/`，`build_site.py` 发现缺失会自动调用；没装 Pillow 就跳过，不影响页面。

## 实现要点（也是踩过的坑）

写这套东西最花时间的不是页面，是把登录搞通。如果你的学校也是 `zftal-ui-v5` 那一代正方新版，下面几条能省你几个小时：

1. **密码必须 RSA 加密，而且还要再 Base64 一次。**
   公钥从 `/xtgl/login_getPublicKey.html` 拿（返回 base64 的 modulus / exponent）。前端 JS 的写法是 `hex2b64(rsaKey.encrypt(pwd))`——先把密文转成十六进制字符串，**再 Base64 一遍**。直接提交十六进制会一直被判定「用户名或密码不正确」，和密码对不对无关。

2. **表单里的隐藏域一个都不能少。**
   登录页所有 `<input type="hidden">` 都要原样带回去，另外还有 `csrftoken`（形如 `uuid,uuid`）、`language=zh_CN`。少一个就登不上。

3. **单点登录会互相挤。**
   正方默认一个账号一个会话：你的脚本一登录，手机 / 电脑上正开着的教务就被踢下线。所以自动刷新只放在凌晨一次，平时靠页面的 ↻ 按钮；`min_refresh_interval` 默认 5 分钟也是为了防止手抖连点。

4. **教务服务器会间歇性超时。**
   实测约一半请求会 timeout，`jw_client.py` 里所有请求都包了重试（`_req()`，默认 8 次、间隔 1.2 秒）。

5. **内网 DNS 与公网 DNS 是两个世界。**
   教务域名在内网解析到 `10.x.x.x` 才能通，公网解析出来的地址通常被 WAF 挡掉。所以抓取必须在内网机器上跑。

6. **上课时间不是「一节 45 分钟」这么简单。**
   上午两节连上中间 5 分钟、课间 25 分钟、下午第一节课 13:30……各校各院都不同。全部塞进 `config.json` 的 `periods`，别写死在代码里。

## 常见问题

**Q：登录一直失败，提示「用户名或密码不正确」，但浏览器能登进去？**
按上面第 1、2 条检查：密文是否 Base64 过、隐藏域是否齐。可用 `JW_PLAIN=1 python3 jw_client.py probe` 试明文提交（少数老版本不需要加密），确认是加密环节的问题。

**Q：抓到的课表和实际不符 / 少了课？**
先看 `data/kb_raw.json` 里 `kbList` 有多少条、`xnm`/`xqm` 是不是当前学期。`build_site.py` 会打印「跳过 N 条」，跳过的一般是没解析出节次或周次的记录（如实践课、网络课），可对照原始 JSON 补规则。

**Q：页面显示第几周不对？**
`term.start` 填错了。它必须是你学校**教学周第一周的周一**，不是开学报到日。

**Q：隧道报 `context deadline exceeded` / Cloudflare 1033？**
见下节。

**Q：会不会被学校发现 / 封号？**
它只是用你自己的账号、按正常流程登录并访问课表页面，频率比人手动点还低。但**风险自担**，别改刷新频率去刷屏，也别把服务分享给一堆人用。

## 隧道排障（frp）

```bash
# 1. 客户端有没有连上服务端
sudo journalctl -u jw-tunnel-frp -n 50 --no-pager
#    成功标志：login to server success   /   start proxy success

# 2. VPS 的 7000 端口通不通（换成你的 VPS IP）
nc -vz <VPS_IP> 7000

# 3. 三个地方最容易填错，逐个核对
#    frpc.toml 的 serverAddr / serverPort  ←→ VPS 上 frps.toml 的 bindAddr / bindPort
#    frpc.toml 的 auth.token               ←→ frps.toml 的 auth.token（必须完全一致）
#    frpc.toml 的 localPort                ←→ config.json 的 server.port（默认 8080）

# 4. 隧道通了但页面 502，说明 frp 连不上本地服务
curl -s -o /dev/null -w '%{http_code}\n' --noproxy '*' http://127.0.0.1:8080/
#    不是 200 就是 serve.py 没起或端口不一致

# 5. HTTP 模式页面打不开，检查 VPS 上是否真的反代到了 vhostHTTPPort
#    Caddy: reverse_proxy 127.0.0.1:8080     ← 8080 要和 frps.toml 的 vhostHTTPPort 一致
```

> 旧的 Cloudflare 排障经验（`api.trycloudflare.com` 部分 Anycast IP 被挡、QUIC 被拦要改 http2）
> 已随境外隧道一起废弃，保留在 git 历史里，不再适用。

## 安全提醒

- `config.json` 里是**明文密码**。`chmod 600`，别提交到 Git（`.gitignore` 已排除）。
- 公网地址等于把课表公开给任何拿到链接的人。建议用命名隧道 + Cloudflare Access，或在 `serve.py` 前加一层 Basic Auth。
- 别用学校账号的密码去注册别处；如果学校支持，考虑单独申请一个只读账号。

## 兼容性

针对**正方新版教务（`zftal-ui-v5`，路径含 `/xtgl/login_slogin.html`、`/kbcx/xskbcx_cxXsKb.html`）**开发并验证。老版正方（`/jwglxt/`、参数名 `yh_id`/`mm` 那套）接口不同，需要改 `jw_client.py` 里的 URL 与字段名；`build_site.py`、`serve.py`、前端可以原样复用。

## License

[MIT](LICENSE)

仅供个人学习与自用。请遵守所在学校的网络与信息系统管理规定，因使用本工具产生的一切后果由使用者自行承担。
