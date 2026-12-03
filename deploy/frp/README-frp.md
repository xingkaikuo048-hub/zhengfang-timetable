# frp 境内中转方案（替代境外隧道）

## 为什么换

原来的两种公网访问方式，**中转节点都在境外**：

| 原方案 | 中转节点 | 问题 |
|---|---|---|
| `jw-tunnel.service`（cloudflared quick tunnel） | Cloudflare 边缘，境外 | 全程境外中转；每次启动还要访问 `api.trycloudflare.com` |
| `jw-tunnel-ngrok.service` | ngrok 边缘（AWS），境外 | 全程境外中转；警告页还会拉 `assets.ngrok.com` 字体 |

已全部停用。下面这套 frp 方案，**唯一的中转节点是你自己的境内 VPS**，链路不经过任何境外服务器。

```
手机/电脑 ──HTTPS──▶ 境内 VPS（frps + Caddy/Nginx） ──frp 隧道──▶ 校内课表机（frpc → 127.0.0.1:8080）
```

---

## 三种可选方案

| 方案 | 是否需要 VPS | 是否需要域名 | 境外依赖 | 适用场景 |
|---|---|---|---|---|
| **A. 纯内网** | 否 | 否 | **无** | 只在校内看课表（最简单，零成本） |
| **B. 境内 VPS + frp** | 是 | TCP 模式不需要；HTTP 模式需要 | **无**（见下方证书说明） | 需要校外访问 |
| **C. 国内商业穿透** | 否 | 80/443 需备案域名 | **无** | 不想自己维护 VPS |

### 方案 A：纯内网（推荐先用这个）

什么都不用配。把 `config.json` 的 `server.bind` 改成 `0.0.0.0`，校内设备直接访问 `http://校内IP:8080`：

```json
"server": { "bind": "0.0.0.0", "port": 8080 }
```

再在 `deploy/install.sh` 不带任何参数安装即可。**不装任何隧道单元 = 零境外访问。**

> 注意：`bind=0.0.0.0` 会让同网段所有人看到你的课表（含姓名、班级），建议配合防火墙只放行自己的设备，或保持 `127.0.0.1` 用 SSH 端口转发查看。

### 方案 B：境内 VPS + frp（本目录的实现）

### 方案 C：国内商业穿透

花生壳、natapp、cpolar 等均为境内服务。缺点是免费版限速、80/443 需备案域名、部分要装它们的客户端（闭源）。本项目没有内置适配，需要按厂商文档自行接。

---

## 方案 B 部署步骤

### 1. VPS 侧（境内，只需做一次）

```bash
# 装 frps（包名 frp，或用发行版自带）
# 配置：把 deploy/frp/frps.toml.example 拷到 /etc/frp/frps.toml 并改 token
sudo mkdir -p /etc/frp /var/log/frp
sudo cp deploy/frp/frps.toml.example /etc/frp/frps.toml
sudo vi /etc/frp/frps.toml     # 改 auth.token（openssl rand -hex 32 生成）

# 安全组/防火墙放行：7000/tcp（frp 控制）、8080/tcp 或 443（对外）
```

### 2. 课表机侧：装 frpc

**这一步要注意**：frp 官方发布在 GitHub（境外）。在严格禁境外的校园网里，必须走境内途径获取：

| 途径 | 说明 |
|---|---|
| 境内镜像站 | 部分国内开源镜像站同步 GitHub Release，可在校内可达的镜像下载 |
| 离线拷贝 | 在可联网的机器下载 `frp_x.xx.x_linux_amd64.tar.gz`，U 盘/内网传到课表机 |
| 发行版仓库 | 部分发行版有 `frp` 包（版本可能较旧，够用即可） |

装好后确认：

```bash
frpc -v          # 能打印版本即可
```

> 曾经 `ngrok`、`cloudflared` 的安装源分别在新加坡 AWS S3 和 Cloudflare CDN，
> 都是境外。这也是必须换掉的原因之一。旧客户端可以卸载：
> `sudo apt remove ngrok cloudflared`（或 `sudo rm /usr/bin/ngrok /usr/local/bin/cloudflared`）

### 3. 生成客户端配置

```bash
# TCP 模式（无域名，访问 http://VPS_IP:18080）
./deploy/setup-frp.sh <VPS_IP> <TOKEN>

# HTTP 模式（推荐，有域名时用，可配 HTTPS）
./deploy/setup-frp.sh <VPS_IP> <TOKEN> kb.example.com
```

脚本会渲染 `frpc.toml`（600 权限），并做占位符残留硬校验。

### 4. 装单元并启动

```bash
./deploy/install.sh --frp
sudo journalctl -u jw-tunnel-frp -n 30 --no-pager
```

看到 `start proxy success` 或 `login to server success` 即为连接成功。

### 5. HTTPS（HTTP 模式）

PWA 安装要求 HTTPS。在 VPS 上用 Caddy 或 Nginx 反代到 frps 的 `vhostHTTPPort`：

```caddyfile
kb.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

> **证书的境外依赖**：Caddy 默认向 Let's Encrypt（美国 ISRG）申请证书，这属于境外服务。
> 若要彻底零境外依赖，改用在**国内云厂商申请的免费 DV 证书**，或向国内 CA 申请后
> 把证书文件离线部署到 VPS，并把 Caddy/Nginx 配成只读本地证书、不启用 ACME。

---

## 需要调整的配置项清单

| 位置 | 配置项 | 从 | 改为 |
|---|---|---|---|
| `config.json` | `domain` | 原来的 ngrok 域名 | 你的境内域名，或留空（TCP 模式） |
| `config.json` | `server.bind` | `127.0.0.1` | 保持 `127.0.0.1`（隧道在后端连本地，不要改成 0.0.0.0） |
| `frpc.toml` | `serverAddr` | — | 境内 VPS 公网 IP |
| `frpc.toml` | `serverPort` | — | VPS 上 frps 的 `bindPort`（默认 7000） |
| `frpc.toml` | `auth.token` | — | 与 frps 一致的长随机串 |
| `frpc.toml` | `customDomains` / `remotePort` | — | HTTP 模式填域名；TCP 模式填 VPS 对外端口 |
| VPS `frps.toml` | `bindPort` | — | 7000（默认） |
| VPS `frps.toml` | `vhostHTTPPort` | — | 8080（HTTP 模式） |
| VPS `frps.toml` | `auth.token` | — | 与客户端一致 |
| VPS `frps.toml` | `allowPorts` | — | 限定范围，如 18080–18100 |
| VPS 安全组 | 入方向 | — | 放行 7000/tcp、80/443（或 8080） |
| 主机 systemd | `jw-tunnel-ngrok.service` | 启用 | **停用并 mask** |
| 主机 systemd | `jw-tunnel.service` | 启用 | **停用并 mask** |
| 主机 systemd | `jw-tunnel-named.service` | 未装 | 不要安装 |
| 主机 systemd | `jw-tunnel-frp.service` | — | 启用（方案 B） |

---

## 校验是否真的没有境外依赖

在课表机上执行，观察是否有发往境外地址的连接：

```bash
# 活跃连接里，只有 frpc → VPS_IP:7000、serve.py 本地监听才对
ss -tnp | grep -E 'frpc|python3'
```

用之前那份《校园网境外访问管控-需求说明》的判定标准核对：只要 VPS 的 IP 属于中国大陆前缀，
整条链路就落在境内。
