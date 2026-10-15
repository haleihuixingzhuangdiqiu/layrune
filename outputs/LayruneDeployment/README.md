# Layrune 单机部署准备包

状态：**可审阅模板，尚未购买、部署或公开上线**。`layrune.com` / `auth.layrune.com` 是拟用域名占位；本包不证明已注册、已控制 DNS、已取得 Figma OAuth Client ID/Secret 或已获应用审核。

## 方案与边界

腾讯云新加坡 Linux 入门型：2 核 4GB、60GB SSD、30Mbps 峰值、1536GB 月流量，当前刊例 **¥42/月**。先买一个月。普通非溢价 `.com` 在 Porkbun 当前注册与续费均 **USD11.08/年**；付款页必须再次核对具体域名价格、库存和续费金额。[购买清单](purchase-checklist.html)

Ubuntu 24.04 LTS + Node.js 24 + Caddy。两个 Node 服务各运行**一个进程**，Caddy 在同一台主机代理 loopback。当前平台用 SQLite，broker 票据及刷新互斥在进程内存，不能使用多 worker 或复制实例。客户端只支持 Apple Silicon，不要求服务器也使用 Mac/ARM。

不提供 Docker Compose：现有服务绑定 `127.0.0.1`，普通跨容器桥接无法访问；为一台低价服务器引入共享网络命名空间会增加维护复杂度。systemd 直接满足当前实现。

## 目录必须保留

```text
/opt/layrune/releases/<release-id>/
├── FigmaWorkbench/
│   ├── platform/          # 发布代码与 public/；不带 .data
│   └── broker/            # 发布 src/；不带真实配置
├── SigmanWebsite/dist/    # 现有代码按这个相邻路径寻找静态站
└── LayruneDeployment/     # 此包
/opt/layrune/current -> /opt/layrune/releases/<release-id>
/etc/layrune/platform.env  # root:root 0600
/etc/layrune/broker.env    # root:root 0600；没有真实 OAuth 配置就不启用 broker
/var/lib/layrune-platform/production/figman.sqlite
```

`FIGMAN_*`、`figman.sqlite` 和相邻目录名是当前代码合同，为避免损坏已有数据保留。品牌显示与这些内部兼容标识是不同事项。不要复制开发者本机数据库、iCC 项目缓存、Keychain、`.env` 或合成测试账户到服务器。

## 安装顺序（仅说明，未执行）

1. 在账户确认购买前检查目标网络到新加坡的实际连接；不能承诺跨境线路或并发人数。购机后核对系统、磁盘、流量、到期日。云防火墙只对公众开放 TCP 80/443；SSH 22 仅允许管理员固定 IP，保留控制台恢复渠道。不要公开 4319、8787、2019。HTTP/3 可暂不开放 UDP443。
2. 通过 [Node.js 官方下载](https://nodejs.org/en/download) 安装并校验 Node 24 发布包，按服务器架构选 Linux x64/arm64。systemd 模板要求 `/usr/local/bin/node` 指向实际安装的 Node 24。Ubuntu 默认 `apt install nodejs` 的版本不能直接假定满足要求。安装后检查 `node --version` 与 `node -e "console.log(typeof require('node:sqlite').backup)"`。
3. 按 [Caddy 官方 Ubuntu 安装说明](https://caddyserver.com/docs/install#debian-ubuntu-raspbian) 使用稳定包。官方包会自动创建并启动 Caddy 服务，先在云防火墙尚未放行站点、DNS 尚未指向新机时安装和配置。使用包自带的 `caddy` 用户和 unit，不把代理进程改成 root。
4. 创建系统账户 `layrune-platform`、`layrune-oauth`，均无登录 shell、无 sudo；发布目录 root 所有且应用用户只读。`/etc/layrune` root:root 0700；复制两个 example 后将文件设为 root:root 0600。systemd 由服务管理器读取 EnvironmentFile，不需要把 secret 文件开放给服务用户。
5. 安装两个 unit 到 `/etc/systemd/system/`。平台 unit 通过 StateDirectory 创建0700持久目录；broker 用户不能访问平台数据库。内存阈值是资源保护的初始配置，需结合真实监测调整，不是压测容量承诺。
6. 准备一个独立的新 production 数据目录，或从已审核生产备份恢复。**不能切换到 test 环境来绕过注册限制**。复制代码与静态站时保留上面相邻结构，建立 current 符号链接；真实数据始终不在 releases 内。
7. 在未公开放行时运行 `node LayruneDeployment/scripts/validate.mjs`；服务器补跑 `systemd-analyze verify /etc/systemd/system/layrune-platform.service /etc/systemd/system/layrune-broker.service`。确认 Node 路径、服务用户、文件权限和发布目录真实存在。`systemctl daemon-reload` 后先只启用平台；检查本机 `/api/health` 返回 production 且 simulationEnabled 为 false。
8. 域名实际注册并控制后配置根域/www/auth 的 DNS。Caddyfile 的站点和环境 origin 必须相同。官网与 `/account`/API 同在 `https://layrune.com`，保留现有浏览器同源合同，不额外使用 api 子域。
9. 将审核后的 Caddyfile 安装到 `/etc/caddy/Caddyfile`，先 `caddy validate --config /etc/caddy/Caddyfile`，再由 systemd reload。域名指向和80/443可达后，Caddy才可自动申请真实证书。这个过程会联系证书颁发机构，必须在实际拥有域名后执行。
10. 配置真正登记的 Figma OAuth 应用，确认 public/private 类型与客户端合同一致。固定回调为 `https://auth.layrune.com/oauth/figma/callback`。用受保护编辑器/秘密管理器填写 broker.env，不在命令行前缀、聊天、截图、日志中粘贴 Secret。重新校验，才启用 broker。没有 Secret 时空模板会拒绝启动，这是预期行为。

## Caddy 与日志

- 官网转发至4319，broker仅允许三个固定路由转发至8787。外部访问 `/healthz` 返回404；健康检查走 loopback。
- 代理覆盖 Host 与 `X-Forwarded-Proto`，不信任来访者提供的这些值。HTTP/2小型OAuth请求经最多16KiB缓冲后传递 Content-Length，满足当前broker的严格正文合同。默认不重试OAuth兑换。
- 平台代理必须用 `header_up X-Forwarded-For {http.request.remote.host}` 覆盖来访者的转发头，应用环境才显式设置 `LAYRUNE_TRUST_LOOPBACK_PROXY=1`。应用默认不信任转发头；启用后仅接受来自精确 `127.0.0.1`、`::1` 及等价 IPv4-mapped loopback 的单个有效客户端 IP。无效值、多值、带端口、zone 或控制字符会退回 socket IP；不信任公网、普通内网、容器地址或 `127.0.0.2`。Node 继续仅监听 `127.0.0.1`。
- 此信任边界仅用于同机 Caddy，本机用户和进程也必须可信；应用不能区分同机恶意进程与 Caddy。不能在前面直接加入 Cloudflare/CDN/远程代理，否则会按代理 IP 计限额，必须先另行审核可信代理链。不要改为无条件信任客户端提供的头。
- 不开启访问日志；全局排除HTTP错误/反向代理日志命名空间，避免上游失败时附带完整 OAuth query、headers 或 Location。保留非HTTP运行日志；不要启用 Caddy debug、全请求APM、抓包或 systemd 环境转储。排障用固定路由、状态码、耗时和无凭据合成请求。
- `auth.layrune.com` 未配置时可以先移除整个 auth 站点，不要用虚假 Secret 启动看似可用的授权服务。

## SQLite 一致性备份与恢复

备份程序使用 Node 内置 `sqlite.backup()`，读取正在运行数据库的已提交一致性快照，包含 WAL 中已提交的数据；随后检查 integrity。源数据库只读打开，找不到就失败，不创建空库。目标目录0700、快照0600，文件名唯一，不覆盖旧备份。每次退出只输出成功/失败，不打印数据行、账户或凭据。

```sh
sudo -u layrune-platform /usr/local/bin/node \
  /opt/layrune/current/LayruneDeployment/scripts/backup-sqlite.mjs \
  /var/lib/layrune-platform/production/figman.sqlite \
  /var/lib/layrune-platform/backups
```

建议每日一次，7份日备份+4份周备份；先完成恢复演练，再配置systemd timer。备份含账户和会话等敏感资料，离机副本应加密并限制访问；加密密钥不放在同一个公开包。该脚本**不提供自动上传、清理或无限保留**；运维需设磁盘告警并审核留存规则。腾讯免费快照随实例删除，不能替代独立备份。机器快照前先完成数据库一致性备份。

恢复只由操作人员在明确维护窗口执行：

1. 准备隔离临时目录，以只读方式校验候选备份的 `PRAGMA integrity_check` 和 `settings.environment=production`；不要把真实查询结果打印到共享日志。
2. 开维护页并停止平台，确认4319不再监听。保存当前数据库的一致性备份；将整个 production 目录（包含旧WAL/SHM）改名为唯一 rollback 目录，保留而不删除。
3. 新建0700 production 目录，将验证过的完整备份复制为 `figman.sqlite`、设置 layrune-platform 所有和0600权限。不要把旧WAL/SHM复制到新数据库旁边，不使用正在运行的数据库直接替换。
4. 启动单个平台进程，核验生产环境、模拟支付关闭、账户/权限/数据数量与预期一致，然后再恢复入口。异常时停止服务，将新目录另存，恢复完整 rollback 目录。schema升级前必须单独评估回滚兼容性。
5. broker票据不持久化；其重启会使未兑换票据失效，用户需重新发起登录，不能从备份复活短时票据。

## 尚未通过的上线门槛

当前公开注册在 production 关闭、支付仅有模拟实现且模板关闭模拟。服务器上线不会自动获得真实支付/身份能力。不要对外承诺已支持付费注册。

平台已增加默认关闭的可信 loopback 代理 IP helper；本包已按同机代理合同配置开启和覆盖转发头。本机完整平台回归 **49/49** 通过（既有35项、helper10项、真实本机HTTP隔离4项）；现有4319服务同库更新后，保留检查记录 `complete:true`、`data_identical:true`，新品牌媒体与旧别名均返回200，Range请求206。本机开发服务没有启用代理信任。以上不代表真实 Linux、Caddy 或公网限流验证完成；部署前仍需确认通过 Caddy 的两个不同客户端不会共用认证 IP 桶、伪造转发头不能绕过限额。本包不依赖任何额外 Caddy 限流插件。

还需在真实Linux上验证服务权限、OOM/重启恢复、外部端口、TLS续期、代理错误日志脱敏；真实Figma浏览器回调、20秒票据窗口、一次性兑换和刷新；签名/公证、真实身份和收款链路由产品发布流程完成。本包只完成离线模板与合成备份回归。

## 验证与参考

```sh
node outputs/LayruneDeployment/scripts/validate.mjs
```

输出 `validation.json`，明确 passed/failed/not_run。若提供校验过的 Caddy 工具，仅放在 `.validation-tools` 或用 `LAYRUNE_CADDY_BINARY` 指向它，不安装到系统或启动公网服务。本轮从官方发行地址取得的归档未通过其 SHA256 一致性校验，因此未解压或执行，Caddy配置验证标为 not_run；不能跳过校验后当成通过。部署时不上传该目录、`.validation-cache`、synthetic测试目录或本机 validation 工具。

脚本退出0仅表示已执行的本地检查没有失败，不表示 `not_run` 项通过，也不表示可以上线。转发头合同检查是模板静态核对；Caddy 实际语法、Linux unit 及公网行为仍需各自验证。

- [Node SQLite backup API](https://nodejs.org/api/sqlite.html#sqlitebackupsource-db-path-options)：Node24实测导出backup函数；官方当前文档用于核验接口。
- [Caddy reverse_proxy](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy)：代理header、受限正文缓冲与默认重试行为。
- [Caddy validate](https://caddyserver.com/docs/command-line#caddy-validate)：只验证并provision配置，不启动服务。
- [Caddy日志选项](https://caddyserver.com/docs/caddyfile/options#log)：按namespace排除请求日志。
- [腾讯云价格](https://cloud.tencent.com/document/product/1207/73452/)；[域名价格](https://porkbun.com/products/domains)。查询时间：2026-10-15，中国时间。
