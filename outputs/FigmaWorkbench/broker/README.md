# Layrune Figma OAuth Broker

供 Layrune 桌面客户端使用的 OAuth 票据服务，使用 Node.js 24 标准库，无第三方运行时依赖。它保存服务端 Client Secret，将 Figma 外部回调转换成短时一次性票据，再为客户端兑换或刷新授权。

这里交付的是**本地服务实现与合成测试**，不是已上线的登录服务。本轮没有创建 Figma OAuth 应用、申请域名、部署外部服务、购买托管或接入支付；没有启动带真实配置的服务，也没有完成真实 Figma 授权。客户端的完整合同见 [OAuth 接入准备](../docs/OAUTH-INTEGRATION.md)，最终验收记录见 [VALIDATION.md](../VALIDATION.md)。

## 先运行不需要账号的测试

需要 Node.js 24 或更新的兼容版本。从 `FigmaWorkbench` 项目根目录运行：

```sh
node --test broker/tests/*.test.mjs
```

也可在 `broker` 目录运行 `npm test`。无需 `npm install`、Figma 应用、Client Secret 或真实 token。测试使用合成凭据、模拟上游和本机 HTTP；通过这些测试不代表 HTTPS 部署、真实账号或 Figma 浏览器回调已验证。

跨语言专项测试通过 `FIGMAN_SWIFT_CONTRACT_HELPER` 指定已编译的合成 Swift helper，校验当前 Swift 客户端与 Broker 的协议一致性。该值是可执行文件路径，不是凭据。未配置时是否运行该专项，以测试输出中的跳过记录为准；不要把跳过计作通过。`tests/fixtures/` 中的合同数据只用于合成测试，不用于实际授权。

## 真正启用前需要准备什么

1. 由实际维护者在 Figma 登记 OAuth 应用及用户可用范围，选择 public 或 private；完成所需发布或审核。
2. 准备受控 HTTPS 域名、证书和本机 TLS 反向代理，将固定外部回调登记到 Figma。客户端、Broker 与 Figma 登记的 redirect URL 必须一致。
3. 在服务运行环境或秘密管理器注入下面的配置。Secret 不经桌面设置、聊天、命令参数、仓库或日志传递。本文不提供 `.env` 文件，也不要求把真实值填写到教程里。
4. 完成代理日志脱敏、路由/Host 检查、限制和真实授权验收后，再构建配置完整的 Layrune 安装包。

Figma 要求在 token 兑换与刷新时使用 Client Secret；S256 PKCE 不能替代 Secret。公开 OAuth 不提供 `folders:read`，只能在本客户端导入文件；私有 OAuth 或 PAT 的目录操作仍取决于 scope 与账号本身的访问权。Figma 也没有供此流程自动枚举账号全部团队的接口，登录后仍需一个已知文件或目录入口。[Figma OAuth](https://developers.figma.com/docs/rest-api/oauth-apps/)、[目录权限](https://developers.figma.com/docs/rest-api/folders-endpoints/)

## 运行环境配置

| 环境变量 | 是否必需 | 用途 |
| --- | --- | --- |
| `FIGMAN_FIGMA_CLIENT_ID` | 是 | 已登记的 Figma Client ID；对应桌面 `FigmanOAuthClientID`。 |
| `FIGMAN_FIGMA_CLIENT_SECRET` | 是，秘密 | 仅在服务端使用的 Client Secret；桌面包无对应字段。 |
| `FIGMAN_OAUTH_BROKER_BASE_URL` | 是 | 对外的固定 HTTPS Broker 基地址；对应 `FigmanOAuthBrokerBaseURL`。 |
| `FIGMAN_OAUTH_REDIRECT_URL` | 是 | Figma 登记的固定外部 HTTPS 回调；对应 `FigmanOAuthRedirectURL`。 |
| `FIGMAN_OAUTH_APP_KIND` | 是 | 实际注册类型 `public` 或 `private`；对应 `FigmanOAuthAppKind`，不是用户自行解锁目录的开关。 |
| `FIGMAN_BROKER_PORT` | 否 | 本机监听端口，默认 `8787`。 |

配置入口是 `loadConfig(env)`，启动入口导出为 `startBroker(env)`。Broker 基地址与外部回调必须同源，使用 HTTPS 公网域名和默认 HTTPS 端口；不能是 IP、localhost、本地域名，也不能带用户名密码、query、fragment 或异常路径。外部回调可以使用独立路径，但不能与 exchange、refresh、health 路由冲突。监听端口允许 1–65535。

不接受由 OAuth 回调、导入链接或请求体指定其他 Client ID、Secret、上游地址或应用类型。桌面包只带四项公开配置；通过项目的 `FIGMAN_OAUTH_PUBLIC_CONFIG` 打包入口写入，不能把 Broker 环境文件打进应用。

以下是**完成真实外部配置后**的运维启动入口，本轮不执行：在 `broker` 目录，由进程管理器注入环境后运行：

```sh
node src/server.mjs
```

不要把 Secret 作为此命令的参数或带值的 shell 前缀粘贴运行；不要打开 shell trace、打印环境或记录含凭据的调试响应。服务只能监听 `127.0.0.1`。`GET /healthz` 只提供无敏感内容的存活检查，不能据此判断 OAuth 配置可用或上游授权成功。

## TLS 反向代理与路由

Node 进程不直接提供公网 TLS，也不能直接暴露到公网。由受信任的同机代理终止 HTTPS，再转发到 `127.0.0.1` 的指定端口。敏感路由要求 `Host` 等于公开 Broker 基地址的 host，并要求 `X-Forwarded-Proto: https`。

代理必须覆盖这些转发头，不能信任外部请求自带值；阻止外部直连 Node 端口。应用层头检查不代替 TLS 和网络边界，同机恶意进程也不在这项隔离保证内。关闭回调完整查询串、请求体、响应体、`Location` 和授权头记录；代理访问日志、APM、错误采集与抓包同样不能记录 code、ticket、verifier、token 或 Secret。只保留固定路由名、状态码和耗时等无凭据指标。

| 路由 | 方法与输入 | 行为 |
| --- | --- | --- |
| 已登记的外部回调路径 | GET；Figma 返回的 `code`、`state`，或授权错误 | 创建票据并以 HTTP 303 交回固定 `figman://oauth/callback`；不把 code 或 token 放进桌面 URL。 |
| `<Broker Base>/v1/oauth/figma/exchange` | POST JSON；仅 `ticket`、`state`、`code_verifier`、`redirect_uri` | 校验并消费票据，再向固定 Figma token 端点兑换。 |
| `<Broker Base>/v1/oauth/figma/refresh` | POST JSON；仅 `refresh_token` | 向固定 Figma refresh 端点续期。 |
| `/healthz` | GET | 本机存活检查，无授权数据。 |

JSON POST 拒绝带 `Origin` 的请求，不配置 CORS；这是原生客户端接口，不提供浏览器跨域调用。仅回调使用固定桌面深链跳转；敏感 POST 与上游请求不跟随重定向，不提供任意 URL 代理。

POST 必须携带有效 `Content-Length` 和 `application/json`，可声明 UTF-8；正文最多 16 KiB，只接受无重复键的字符串对象。不接受压缩或 chunked 正文；代理应保留或正确计算长度，不能将这些请求改写成分块传输。HTTP 服务最多同时接受 128 个连接，每个 socket 最多 16 个请求；头部限 8 KiB、头部超时 5 秒、请求及空闲 socket 超时 15 秒。

固定上游为 `https://api.figma.com/v1/oauth/token` 和 `https://api.figma.com/v1/oauth/refresh`。Secret 只用于服务端向这些固定端点认证。上游整个调用限 10 秒；成功返回 HTTP 200、JSON，上游响应不超过 64 KiB，只向客户端转发校验后的 token 字段。token 最长 4096 字节，无空白或控制字符。初次兑换必须包含 refresh token；刷新响应可不含新 refresh token，桌面端继续保留旧值。响应禁止缓存，错误只返回安全错误码，不透传上游原文。

## 票据、并发与失败恢复

- 默认票据有效期为 **20 秒**，上限也是 20 秒；Figma 授权码须在签发后 **30 秒内**兑换。票据 TTL 从回调接收时计时，不能延长 Figma 的 30 秒窗口。浏览器确认、网络及服务处理时间都要计入余量。
- 桌面登录尝试的 10 分钟期限只是会话等待上限，不是授权码或票据期限。外部回调必须立即交回，桌面立即兑换；过期后重新发起网页登录。
- 当前协议没有 `/start` 会话预登记。Broker 在回调阶段只绑定收到的 state，不能称为已核对客户端原始 state；桌面匹配原 state，Broker 匹配票据绑定值，Figma 在最终兑换时核验 S256 verifier。三者缺一不可。
- 票据匹配后，在向上游请求前就被一次性消费。上游失败、网络结果不确定、容量拒绝后都不能复用，需重新网页登录；服务不会自动重试 code 兑换。
- 默认最多保留 **1024** 张活跃票据、同时执行 **8** 个上游请求。code 仅以哈希去重 30 秒，哈希容量最多为票据上限的两倍；不会提前删除去重记录来接纳新请求，满时返回 429。
- 同一个 refresh token 正在刷新时，重复刷新返回 **409 `refresh_in_progress`**，不自动重试或返回另一请求的凭据。客户端应合并自身刷新请求；并发状态或失败不能被当作文件访问权变更。
- 当前 TTL、票据容量和上游并发使用程序默认值；它们是进程资源保护，不是 Figma API 额度保证。不要通过增大这些值试图绕过服务方限制。

票据、去重哈希与刷新在途状态**只保存在单个进程内存中**，不落盘。重启会使全部未兑换票据失效，用户需要重新发起网页登录；已有桌面 Keychain 凭据不因此被清空。不得直接运行多 worker、多个副本或轮询负载均衡，否则请求可能命中没有该票据的进程，且重放/刷新保护无法全局生效。需要横向扩展时，必须先实现原子共享票据状态、统一重放及刷新互斥，再单独验收。

## 部署前必须单列验收

- 合成测试与可选 Swift 合同测试是否实际运行，哪些被跳过；不把模拟上游当作真实 Figma。
- 真实 HTTPS 回调、浏览器交回、30 秒窗口、取消、过期、重复回调、错 state、错误 verifier、超限和失败重登。
- 真实 token 兑换与刷新、缺少新 refresh token、Keychain 保存及旧授权保留；日志和错误中无敏感数据。
- public 文件权限与 private 目录权限分别验证；已知目录导入不冒充账号全量发现。
- TLS 代理、安全头、外部无法直连、日志脱敏、单进程发布与重启恢复。

当前仍缺真实外部配置、服务部署与上述线上证据。Developer ID 签名、公证、公开应用审核、自动升级、支付和商业发行另有门槛，见 [安全与商业化准备](../docs/SECURITY-COMMERCIAL.md)。
