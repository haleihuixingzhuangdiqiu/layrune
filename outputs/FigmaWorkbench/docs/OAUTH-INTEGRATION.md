# Layrune Figma OAuth 接入准备

核对日期：2026-10-14。本文区分 Figma 官方约束、已提供的 Layrune 客户端与本地 Broker 实现，以及仍需完成的外部配置；不代表 OAuth 服务已经部署或真实授权通过。

当前只读检查了仓库与 `/Applications/Layrune.app/Contents/Info.plist` 的公开配置，未读取钥匙串。未发现可用的 Client ID、Broker Base URL、外部 Redirect URL 或 App Kind。客户端与 `broker/` 中的 Node.js 24 服务代码已提供；仍缺真实应用配置与外部 HTTPS 部署，不能完成真实网页登录。原 PAT 与本地浏览仍是可继续使用的入口。Broker 的配置、合成测试和部署约束见 [Broker README](../broker/README.md)。

## 1. 已核对的官方约束

Figma OAuth 需要注册应用、配置外部服务器回调，并在交换与刷新 token 时使用 Client Secret。PKCE 只支持 S256，不能取代 Secret。授权必须走浏览器；授权码签发后 30 秒内兑换。刷新响应可以不含新的 refresh token，应保留原值。私有应用限关联团队 / 组织内用户；公开应用需审核。上述事实来自 [OAuth apps 官方文档](https://developers.figma.com/docs/rest-api/oauth-apps/)。

`folders:read` 不对 public OAuth 开放；`folder_metadata:read` 只取文件夹摘要，不列出文件。指定团队的目录可递归读取，但 team ID 需从用户提供的团队 URL 获得，不能自动枚举账号全部团队。[Folders endpoints](https://developers.figma.com/docs/rest-api/folders-endpoints/)

旧 Projects API 已弃用，且不能用来绕开公开 OAuth 的目录限制；应使用 v2 Folders。[Projects endpoints](https://developers.figma.com/docs/rest-api/projects-endpoints/)

Scope 不会扩大账号本来没有的访问权。读取身份、文件内容、文件元信息分别使用 `current_user:read`、`file_content:read`、`file_metadata:read`；私有 OAuth 或 PAT 目录导入另需 `folders:read`。[Scopes](https://developers.figma.com/docs/rest-api/scopes/)

## 2. 用户能够获得的体验

| 入口 | 完成外部配置后的行为 | 明确边界 |
| --- | --- | --- |
| 公开 OAuth 登录 + 一个文件链接 | 系统浏览器授权后导入文件，选择 Page / Section 加载范围 | Layrune 的 public 模式仅接收文件来源；不能承诺目录递归 |
| 私有 OAuth 登录 + 团队 / 文件夹链接 | 满足应用用户范围、文件权限和 scope 后发现目录，再选择文件与设计范围 | 一个用户给定的团队或目录，不是全账号自动扫描 |
| PAT + 文件 / 目录链接 | 沿用已有导入流程与加载范围 | PAT 也受 scope、访问权、额度和网络约束 |
| 仅有“已登录 Figma” | 独立授权入口可以借助系统浏览器完成授权 | 浏览器、Codex MCP 和 Layrune 各自授权，不转移彼此登录凭据 |

“给一个目录，收取我能访问的设计”与“登录后自动列出账号所有团队 / 文件”是两种需求。前者可以在已知目录与允许的认证模式下实现，后者不能根据当前官方接口承诺。用户无需逐个提供 Section 链接，但第一次仍需提供一个文件、团队或目录入口。

## 3. 外部配置清单

这些是上线前提，本轮没有代为注册 OAuth 应用、发布外部服务或购买签名 / 域名 / 托管。

1. 在 Figma Developer Apps 创建归属于实际团队或组织的 OAuth 应用，选择 private 或 public；按该模式完成发布或审核。Draft 可测试范围不能当作已面向全部用户可用。
2. 配置与当前客户端请求匹配的 scopes：`current_user:read`、`file_content:read`、`file_metadata:read`。public 不声明目录导入；private 另请求 `folders:read`。不要把 `folder_metadata:read` 当作文件枚举许可。
3. 准备固定 HTTPS Broker 域名，以及固定外部回调，例如 `https://oauth.your-domain.example/v1/oauth/figma/callback`。该 URL 是示意，不是现有服务。
4. 将外部回调逐字登记到 Figma OAuth 应用。发起授权、Broker 兑换和客户端公开配置使用同一个值，不临时接受网页或 URL 参数指定其他目的地址。
5. 在 Broker 的运行环境或秘密管理器保存 Client Secret。桌面应用、Info.plist、源码、AI 导出、日志和教程中只允许公开配置，不允许 Secret。
6. 部署仓库已提供的回调、兑换和刷新服务，配置禁用敏感请求记录、短期票据存储、TLS、错误脱敏和限流。当前服务只监听 `127.0.0.1`，由受信任的同机 TLS 代理对外提供 HTTPS。完成异常与真实授权验收后，才能发布启用 OAuth 的桌面包；本地实现和合成测试不代替部署。
7. 通过受信任的构建配置填写下列四个键。`AppKind` 必须对应真实注册应用，不由用户随意切换以声称取得目录能力。

| Info.plist 公开键 | 含义 | 示例占位值 |
| --- | --- | --- |
| `FigmanOAuthClientID` | Figma 应用公开 Client ID | `YOUR_PUBLIC_CLIENT_ID` |
| `FigmanOAuthBrokerBaseURL` | 自有 Broker HTTPS 根地址 | `https://oauth.your-domain.example` |
| `FigmanOAuthRedirectURL` | 已向 Figma 登记的外部回调 | `https://oauth.your-domain.example/v1/oauth/figma/callback` |
| `FigmanOAuthAppKind` | 受信任发布模式 | `public` 或 `private` |

当前客户端只接受 HTTPS 且端口为默认或 443 的公开 URL，禁止 userinfo、query、fragment 和异常路径；Client ID 使用 1–256 字节的字母、数字、下划线或连字符。请使用真实值，不把表内占位值装进发行包。

本地 Broker 配置另外要求基地址与外部回调同源，使用公网域名，拒绝 IP、localhost 和本地域名；回调路径不能与其余服务路由冲突。部署环境键名、仅本机监听和 TLS 代理要求见 [Broker README](../broker/README.md)。

`FigmanOAuthRedirectURL` 是服务器 HTTPS 地址；`figman://oauth/callback` 是服务器交回桌面应用的本机地址，二者不可互换。修改已签名 app 内的 plist 会破坏签名；应从发布配置重新构建、签名并用既有安装脚本更新唯一正式应用。没有配置时入口应说明缺项并保留 PAT，不能展示“登录成功”占位状态。

## 4. 客户端和 Broker 协议

以下是 Layrune 约定，不是 Figma 提供的托管 Broker API。

### 发起与交回

客户端用 `ASWebAuthenticationSession` 打开官方授权页，每次会话生成独立随机 `state` 与 PKCE verifier，只保留在当前会话内存；向 Figma 传入对应 S256 challenge。用户完成授权后，Figma 调用已登记的外部回调。

Broker 收到 code 与 state 后创建不可猜测、短时且一次性的 ticket，将 ticket 与这次 code、state、固定 redirect URI 和服务端应用配置绑定，随后尽快跳转：

```text
figman://oauth/callback?ticket=<ONE_TIME_TICKET>&state=<ORIGINAL_STATE>
```

ticket 使用 16–2048 字节的 base64url 字符（`A–Z a–z 0–9 _ -`），不含 `=`、空白或其他符号。桌面回调不得携带 access token、refresh token 或 Client Secret，也不得将原授权码直接放入本机 URL。客户端只接受预期 scheme、host、path、当前会话 state 和非空票据；重复、取消后、错误 state 或不匹配目的地址均失败。

**当前契约没有 Broker 会话预登记接口。** 因此 Broker 不能仅凭收到 state 就宣称已验证它是客户端原先生成的值。完整校验由客户端比对原 state、Broker 比对 ticket 内绑定的 state，以及 Figma 在最终兑换时验证 code_verifier 共同完成。在 Figma 校验成功前不得给 ticket 挂上“PKCE 已验证”状态。若部署方需要在服务器回调阶段验证已登记的 state/challenge，需要另行扩展明确的发起协议并同步修改客户端，不能只改服务端假设。

### 兑换票据

```http
POST <FigmanOAuthBrokerBaseURL>/v1/oauth/figma/exchange
Content-Type: application/json
```

```json
{
  "ticket": "<ONE_TIME_TICKET>",
  "state": "<ORIGINAL_STATE>",
  "code_verifier": "<SESSION_VERIFIER>",
  "redirect_uri": "<REGISTERED_HTTPS_CALLBACK>"
}
```

Broker 在受控兑换事务中校验 ticket 的存在、期限、未使用状态、绑定 state 和固定 redirect URI；不能接收由请求指定的 Client ID、Secret 或任意上游地址。当前实现匹配后在发起上游请求前就消费票据，包括随后出现网络失败或容量拒绝时也不恢复，以避免重复兑换。用环境中的 Figma 应用凭据向固定 `https://api.figma.com/v1/oauth/token` 兑换，携带该 code、verifier 与登记的 redirect URI；失败后重新网页登录，不自动重试旧票据。服务端错误采用稳定错误码与安全提示，不原样透传上游正文。

Broker 成功响应必须为 HTTP 200、`Content-Type: application/json`，总响应不超过 64 KiB，不能重定向。返回与 Figma OAuth token 结果兼容的 JSON，示例只含占位符：

```json
{
  "access_token": "<ACCESS_TOKEN>",
  "token_type": "bearer",
  "expires_in": 7776000,
  "refresh_token": "<REFRESH_TOKEN>"
}
```

`expires_in` 必须为有限正数且不超过 366 天，`token_type` 必须表示 Bearer；access token 和初次兑换的 refresh token 均不能为空，单个 token 最多 4096 字节且不含空白或控制字符。客户端以实际 `expires_in` 计算期限，不依赖示例中的数字。本地 Broker 只转发上述所需 token 字段，不透传其他上游字段。验证成功的凭据保存至 macOS Keychain，使用中的值只留在进程内存；失败或取消不清空原来有效的 PAT / 授权与本地项目。

### 30 秒窗口与失效恢复

客户端登录尝试最多保留 10 分钟并且仅允许一次兑换，但这不是 code 或 ticket 的有效期。本地 Broker 的票据默认有效 20 秒，上限也是 20 秒。授权码的 30 秒窗口从 Figma 签发时起算，不从创建 ticket、点击“打开 Layrune”或收到本机回调时重新起算；20 秒 TTL 也不能延长这个期限。Broker 在外部回调立即交回客户端，客户端立即发起兑换。服务器时钟偏差、浏览器确认和网络延迟都要计入余量。

如果用户停留过久、关闭了应用、切换设备或网络超时，返回明确的会话已过期提示并重新发起登录；不得用旧 code 或 ticket 无限重试。不要在收到回调后再要求用户填写项目名称等与授权无关的表单。本轮方案没有预先把 verifier 交给 Broker，因此服务器无法脱离客户端提前完成 PKCE 兑换；其可用性必须用真实浏览器交回速度验证。

### 刷新

```http
POST <FigmanOAuthBrokerBaseURL>/v1/oauth/figma/refresh
Content-Type: application/json
```

```json
{"refresh_token":"<REFRESH_TOKEN>"}
```

Broker 用固定应用配置调用 `https://api.figma.com/v1/oauth/refresh`，Secret 仍只在服务端。返回 `access_token`、`token_type`、`expires_in`；可以没有 `refresh_token`。客户端在缺少新 refresh token 时沿用原值；若服务端确实返回有效的新值则整体更新 Keychain，不能先删除旧凭据再写新凭据。

客户端应合并同时到来的刷新请求，后续 API 使用最新 access token；未确认可用前不将新凭据标为登录成功。本地 Broker 对同一个 refresh token 的并发刷新返回 409 `refresh_in_progress`，不自动重试。授权失效时提示重新登录，保留本地内容。Broker 刷新接口处理的是秘密，不能记录请求体、缓存响应或透传到分析系统。

## 5. 服务边界与安全要求

- Broker 只作为 Layrune 已配置 Figma 应用的凭据交换服务，不提供任意 URL 代理，也不根据客户端填写的 public/private 值放宽权限。
- 所有敏感 POST 固定发往受信任 HTTPS 地址，不跟随到其他 host 的重定向。配置不从设计节点、PRD、剪贴板链接或外部回调临时覆盖。
- OAuth 外部回调、深链、反向代理访问日志、崩溃报告与指标不记录完整 query、ticket、code、verifier、token 或 Secret。只保留不含凭据的阶段、错误码、耗时和必要计数。
- 当前 Broker 默认最多保存 1024 张活跃票据，并发执行 8 个上游请求；票据、code 去重哈希与刷新在途状态只在单进程内存中，重启会使未兑换票据失效。不能直接扩为多个 worker 或副本；需先实现并验收共享的原子票据与刷新互斥。成功 token 响应禁止缓存。
- 服务敏感路由校验公开 Host 与 `X-Forwarded-Proto: https`。受信任的同机 TLS 代理须覆盖转发头、阻止外部直连 Node 端口，并关闭查询串、请求体、响应体和回跳 `Location` 的敏感记录。POST 不配置 CORS，拒绝带 Origin 的请求。
- 多客户端或进程共享同一用户授权时需考虑刷新竞争，不能把另一处 token 失效误报为文件权限变化。
- 系统钥匙串确认由用户在 macOS 安全窗口完成。无需把 Mac 密码、PAT 或 OAuth token 发送到聊天，也不把其嵌入问题截图。
- 正式服务部署、公开应用审核、Developer ID 签名 / 公证、支付和商用发布不是本轮自动执行项。该清单是可继续实施的边界，并不表示对应服务已经存在。

## 6. 接下来可以继续的位置

可先从项目根目录运行 `node --test broker/tests/*.test.mjs`，验证本地合成场景；这不需要真实 Secret，也不访问真实 Figma 授权。可选 Swift 合同专项需要另行提供已编译的合成 helper 路径，跳过项不能记作通过。具体运行要求与环境变量见 [Broker README](../broker/README.md)。

有外部准备条件后，由项目维护者提供四个公开配置值；Secret 直接配置到 Broker 运行环境，不经聊天、源码或桌面设置转交。部署真实 HTTPS 服务并验证一次性票据和实际授权后，再构建配置完整的桌面包，按当前 `build-app.sh` / `install-app.sh` 路径更新 `/Applications/Layrune.app`。本轮没有启动带真实配置的 Broker。

构建时可把上述四项公开值写入 JSON / plist，通过环境变量传入：

```sh
FIGMAN_OAUTH_PUBLIC_CONFIG=/absolute/path/public-oauth.json zsh build-app.sh
```

示例结构位于 `Configuration/OAuth-Public.example.json`，其中占位域名不可用于真实登录。打包脚本只接受这四个公开键，拒绝额外字段；配置在签名前写入，不把源配置文件打进包。未传入时继续生成明确标注网页登录服务未就绪、PAT 可用的安装包。

在外部配置尚未就绪时，用户仍可：

1. 查看和管理已加载项目、状态、PRD 与缓存预览。
2. 用现有 PAT 继续有权限的文件 / 目录导入；必要时先在连接窗口确认已有钥匙串授权。
3. 提供一个文件或目录 URL，并在权限允许的认证模式下选择加载范围。不能把“读取目录失败”解释为来源不存在，也不要求逐个拆分 Section 链接。

## 7. 验证记录需要分别填写

| 路径 | 本轮文档核对时状态 | 完成时需记录的证据 |
| --- | --- | --- |
| 公开配置发现 | 四项均缺失；仅检查公开文件，未扫钥匙串 | 实际包中公开配置存在且与注册应用一致 |
| 本地 Broker 与合成 HTTP | 服务源码与测试入口已提供；具体运行结果另见验收记录 | 配置校验、票据期限/重放、HTTP 边界、上游错误、并发刷新与实际执行的 Swift 合同专项 |
| OAuth 浏览器登录 / ticket / 刷新 | 本地客户端和 Broker 已实现；外部 HTTPS 服务未部署，真实链路未验证 | 正常登录、取消、错 state、过期、重放、无新 refresh token 与 Keychain 保存 |
| public OAuth 文件导入 | 未真实验证 | 文件权限、文件内容 / 元信息 scope、过期恢复 |
| private OAuth 团队 / 目录导入 | 未真实验证 | 已知目录、递归、scope、团队用户范围及失败恢复 |
| 真实项目历史导入 | 保留既有 Build 7 的 14 页 / 152 分区载入记录 | 这是历史已取得证据，不复制为本轮 OAuth 成功 |
| 本轮线上目录 / 扩大范围下载 | 仍单列未验证 | 当前版本实际来源、覆盖范围、增量与失败行为 |
| 飞书授权后的 PDF | 与 Figma OAuth 无关，继续单列未验证 | 飞书账号授权、文档权限、实际 PDF 下载 |
| Lark profile + PDF | 与飞书配置分开，继续单列未验证 | Lark 配置、授权、实际 PDF 下载 |

最终测试与原生界面结果以 [VALIDATION.md](../VALIDATION.md) 为准。本文的公开配置检查与官方文档核对不能替代真实账号验收。
