# 正方教务课表 · 随时随地看

把学校**内网才能访问的正方教务系统**里的课表，变成一张**任何地方都能打开、还能装成 App** 的页面。

思路很简单：找一台能上内网的机器（宿舍的树莓派、实验室的 Linux、常年开机的旧笔记本都行），让它定时登录教务把课表抓下来、生成静态页面，再用隧道把页面暴露到公网。整个过程不需要学校开放任何端口，也不需要 Root 教务系统，只用你自己的账号。

<img src="docs/preview.png" width="380" alt="课表页面预览：周次切换、节次时间、按课程取色的课程块">

```
                     ┌──────────────────────────── 校园内网 ────────────────────────────┐
                     │                                                                  │
  手机 / 电脑  ──HTTPS──▶  Cloudflare 边缘  ──隧道──▶  内网 Linux                       │
  (任意网络)              (trycloudflare 或          ├─ serve.py   127.0.0.1:8080      │
                          自己的域名)                ├─ jw_client.py  ──HTTP──▶ 正方教务 │
                                                    │   (RSA 加密登录 + 抓 JSON)  10.x.x.x│
                                                    └─ build_site.py  生成 site.html    │
                                                     └──────────────────────────────────┘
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
    ├── install.sh              # 一键装 systemd 服务
    ├── jw-site.service         # 常驻 Web 服务
    ├── jw-refresh.service/.timer  # 每天凌晨抓一次
    └── jw-tunnel.service       # Cloudflare 隧道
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

`serve.py` 默认只监听 `127.0.0.1`（可用 `config.json` 的 `server.bind` 改），**不要**为了图省事改成 `0.0.0.0` 直接裸奔到公网。挑一种隧道：

### Cloudflare Tunnel（免费、自带 HTTPS，PWA 需要 HTTPS）

```bash
# 装 cloudflared（Debian/Ubuntu）
curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg | sudo tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null
echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
  | sudo tee /etc/apt/sources.list.d/cloudflared.list
sudo apt update && sudo apt install -y cloudflared

./deploy/install.sh --tunnel
sudo journalctl -u jw-tunnel -n 40 | grep -o 'https://[a-z0-9-]*\.trycloudflare\.com'
```

**快速隧道（`--url`）的地址每次重启都会变**，而且域名不固定。想长期用就去 Cloudflare 绑个自己的域名，改成命名隧道（named tunnel），地址就固定了——见下一节。

国内网络下 `api.trycloudflare.com` 常连不上，先按 README 末尾的「隧道排障」试。

### 固定域名（Cloudflare 命名隧道）

需要两样东西：**一个托管在 Cloudflare 的域名**、**一个 Cloudflare 账号**（免费版够用）。

**1. 在控制台建隧道（不用在机器上登录浏览器）**

Zero Trust → Networks → Tunnels → Create a tunnel → 选 `Cloudflared` → 起个名字（如 `kebiao`）
→ 复制那串 `TUNNEL_TOKEN`。
再进这条隧道的 **Public Hostname** → Add：`Subdomain=kebiao`、`Domain=你的域名`、
`Service=HTTP`、`URL=localhost:8080`。保存后 DNS 的 CNAME 会自动建好。

**2. 把令牌写到主机上**

```bash
./deploy/setup-named-tunnel.sh <TUNNEL_TOKEN> kebiao.你的域名
# 会写入 tunnel.env（600）并把域名记进 config.json 的 domain 字段
```

**3. 换成命名隧道**

```bash
./deploy/install.sh --named
sudo systemctl status jw-tunnel-named --no-pager
curl -I https://kebiao.你的域名/
```

命名隧道的地址**重启不变**，也不需要 `api.trycloudflare.com` 那套登录接口，比快速隧道稳。
`install.sh` 会自动停用旧的 `jw-tunnel.service` 吗？不会——切换前先 `sudo systemctl disable --now jw-tunnel.service`。

> 只想让**校园内网**里的设备访问、不要公网入口？把 `server.bind` 改成 `0.0.0.0`，
> 再在路由器上给这台机器做 DHCP 静态绑定（按 MAC 固定 IP），内网直接访问 `http://固定IP:8080`。
> 想要"名字"而不是 IP，则需要一条指向内网地址的 DNS 记录（公网 DNS 解析到私有 IP 只在同一内网生效）。

### 固定域名（ngrok，免费、不用买域名）

Cloudflare 命名隧道必须有域名；ngrok 免费账号**自带 1 个固定开发域名**，注册即可用。

```bash
# 1) 装 ngrok
curl -sSL https://ngrok-agent.s3.amazonaws.com/ngrok.asc | sudo tee /etc/apt/trusted.gpg.d/ngrok.asc >/dev/null
echo "deb https://ngrok-agent.s3.amazonaws.com buster main" | sudo tee /etc/apt/sources.list.d/ngrok.list
sudo apt update && sudo apt install -y ngrok

# 2) 写令牌和域名（控制台 Get Started 取 authtoken；Domains 页取固定域名）
./deploy/setup-ngrok.sh <AUTHTOKEN> <你的固定域名>

# 3) 装成服务
./deploy/install.sh --ngrok
sudo journalctl -u jw-tunnel-ngrok -n 30 --no-pager
```

配置文件是 `deploy/ngrok.yml`（`setup-ngrok.sh` 会拷到项目根目录并按 `config.json` 的端口修正），关键项：

| 配置 | 值 | 说明 |
|---|---|---|
| `tunnels.kebiao.proto` | `http` | ngrok 侧自动提供 HTTPS 证书 |
| `tunnels.kebiao.addr` | `127.0.0.1:8080` | 必须与 `config.json` 的 `server.port` 一致；`serve.py` 只监听回环 |
| `tunnels.kebiao.domain` | `${NGROK_DOMAIN}` | 占位符，来自 `ngrok.env`，不写进版本库 |
| `agent.authtoken` | `${NGROK_AUTHTOKEN}` | 同上 |
| `schemes` | `https` | PWA 需要 HTTPS |

启动成功后日志里是这样一行（这就是公网地址的格式）：

```
Forwarding   https://<你的固定域名>/ -> http://127.0.0.1:8080
```

**免费版的三个限制**：出口流量 1 GB/月、请求 2 万次/月、访客首次访问会看到一个中间警告页（要点一下）。
课表页每次约 20 KB，正常刷完全够用；但警告页会挡在 PWA 首次安装前面。

### 其他方案

- **frp / nps**：自己的 VPS 做服务端，稳定、可控，需要一点配置。
- **Tailscale / ZeroTier**：组虚拟局域网，不暴露公网，但每台设备都得装客户端，拿不到 HTTPS 域名，PWA 装不了。
- **nginx 反代 + 自己的域名 + 证书**：如果机器本来就有公网 IP，这是最干净的。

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

## 隧道排障（国内网络）

```bash
# 1. 看域名解析到哪些 IP，逐个试连通性
getent hosts api.trycloudflare.com
curl -sv --max-time 5 https://api.trycloudflare.com 2>&1 | tail -5

# 2. 部分 Anycast IP 被挡，换一个能通的固定下来
sudo cp /etc/hosts /etc/hosts.bak
echo "104.16.231.132 api.trycloudflare.com" | sudo tee -a /etc/hosts

# 3. 边缘节点注册走 QUIC 常被拦，强制 HTTP/2 + IPv4
cloudflared tunnel --url http://127.0.0.1:8080 --protocol http2 --edge-ip-version 4

# 4. 成功标志：日志出现
#    Registered tunnel connection ... location=lax01 protocol=http2
```

`deploy/jw-tunnel.service` 里已经带了 `--protocol http2 --edge-ip-version 4`。

## 安全提醒

- `config.json` 里是**明文密码**。`chmod 600`，别提交到 Git（`.gitignore` 已排除）。
- 公网地址等于把课表公开给任何拿到链接的人。建议用命名隧道 + Cloudflare Access，或在 `serve.py` 前加一层 Basic Auth。
- 别用学校账号的密码去注册别处；如果学校支持，考虑单独申请一个只读账号。

## 兼容性

针对**正方新版教务（`zftal-ui-v5`，路径含 `/xtgl/login_slogin.html`、`/kbcx/xskbcx_cxXsKb.html`）**开发并验证。老版正方（`/jwglxt/`、参数名 `yh_id`/`mm` 那套）接口不同，需要改 `jw_client.py` 里的 URL 与字段名；`build_site.py`、`serve.py`、前端可以原样复用。

## License

[MIT](LICENSE)

仅供个人学习与自用。请遵守所在学校的网络与信息系统管理规定，因使用本工具产生的一切后果由使用者自行承担。
