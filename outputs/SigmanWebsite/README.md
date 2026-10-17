# Layrune 官网 · 本机预发布

**设计归位，开发就绪。** App 与网站统一使用 Layrune 名称及同一份应用标记。目录名 `SigmanWebsite` 仅为既有路径，不是对外品牌；保留此路径和浏览器存储键，避免打断服务路由或丢失已有演示草稿。

当前入口：**http://127.0.0.1:4319/**。由 `../FigmaWorkbench/platform/server.mjs` 提供 `dist/`；账户为 `/account`，管理员入口为 `/admin`。继续使用 `work/platform-local-state`，不要另起数据库或用空库替换。站点仍为本机预览，全部 HTML 保留 noindex，未注册远程站点、部署公网、收款或开放 Mac 正式下载。

## 本轮内容

Build 31 聚焦浏览性能：复用分区列表、文件夹归属、同步范围与复核统计的计算结果，本地缓存图片通过独立两路解码队列读取，选择和位置未改变时跳过重复写入。最终 684 项测试通过；Build 31 已安装并完成签名与包内容核验，网站 8 页及 267 处资源链接检查通过。新版钥匙串确认由用户完成后继续原生交互回归。官网仅记录已有实现与阶段结果，不宣传固定提速倍数、FPS 或全场景流畅。Build 30 卡片对齐、Build 29 同步状态及更早记录保留为历史验证，不算本轮重新完成。

- Section 与子页面、实际文字与可缩放预览，默认视觉顺序。
- 批量选择、⌘ / Ctrl 点选、Shift 连选、框选、状态/关注/平台、本地顺序与单次分区操作撤销。
- 直接可见的状态、隐藏、移入文件夹动作；窄窗横向滚动，其他动作在「更多」。总览和看板右键复用批量菜单，核对选中数量后操作；未选卡片只处理该卡，筛选外旧选择不参与，平台标签增减保留其他标签。
- 需求与版本、归档筛选，以及需求和设计分区独立状态。
- AI 按分区审核、理由与依据折叠、草稿已调整/恢复、离开或重新选择前确认；默认不选，明确应用后才写本地资料。
- 浏览与放大预览分别按需处理，不作倍数加速、内存实测或全场景性能承诺。

保留边界：边缘自动滚动未交付；Figma 公开 OAuth、飞书/Lark 在线 PDF 完整验收、真实收费、Developer ID、公证、商标清查、公开下载仍未完成。此前 Codex 实际执行遇到 429，不能宣传完整自动开发成功。

历史 Build 30：670 项测试通过；两种窗口宽度的四列总览检查覆盖长短中文标题、0 / 4 个平台标签、不同复核和预览状态。真实手柄拖动排序、撤销与两项右键选择正常，336 份用户基线文件逐字节恢复。未采集拖动中间帧或性能基准，未复测英文、暗黑及在线 Figma 更新。具体历史结果保留在 VALIDATION.md。

## 视频与互动演示

首页 `#native-workflow` 是 **Northstar 原创示例的原生操作步骤剪辑**，基于 Build 22 实际截图并更新 Layrune 包装，非当前版本新录屏、非连续录屏。只展示分区子页面预览、选中两项、改为进行中和撤销，不展示 AI 生成、远端同步或支付。成片长 32 秒，桌面版 1920×1080、窄屏版 1080×1350；H.264、30fps、无音轨。交互工作流作者负责剪辑，独立审片者另行审查与复审；当前审片状态见 VALIDATION.md。

约定媒体路径均在 `dist/assets/videos/`：

- `layrune-workflow.mp4` / `layrune-workflow-mobile.mp4`
- `layrune-workflow-poster.webp` / `layrune-workflow-mobile-poster.webp`
- `layrune-workflow.zh.vtt`

初始 video 无 `src` 和空媒体控件，`preload="none"`；点击才绑定视频与 VTT 并启用原生 controls，按视口选横版或窄版。保留 playsinline，无自动播放、循环或音轨；离屏或页面隐藏时暂停，错误提供重试与 HTML 文字稿。字幕轨可选，避免与成片内字幕默认叠加。静态海报适用于减弱动效用户，主动播放仍可用。

Orbit 工作台继续作为**网页流程演示**，与原生剪辑分别标明。状态和意向草稿仅保存在浏览器，原生视频不读取本机项目、凭据或真实设计。示例 ZIP 使用原创 SVG 和标记为 synthetic 的说明性 JSON，不是真实 Figma 导出协议或开发规格。

## 生成与检查

```sh
python3 scripts/build.py
node --check dist/assets/site.js
python3 scripts/check.py
```

生成器写入 8 页和合成 ZIP，不删除视频目录。媒体交付前可运行 `python3 scripts/check.py --allow-missing-video-assets` 做 staging 检查；报告的 `pending_media` 和 `complete:false` 必须保留，最终需无参数严格检查。

- `scripts/build.py`：页面文案、共用导航/页脚、视频 HTML、合成 ZIP。
- `dist/assets/site.js`：网页演示、本地草稿、按需视频播放器；无 Figma/AI 请求或第三方统计。
- `dist/assets/site.css`：既有视觉风格、深浅色、响应式和稳定媒体比例。
- `dist/assets/mark.svg`：复制自原生 `Branding/layrune-mark.svg`，与 App 一致。

浏览器/媒体验收由主控在既有 4319 入口统一进行。Build 22 历史验收确认 390/768/1280px 无横向溢出、点击前无 MP4 请求；播放、Range、键盘与最终成片的详细结果见 VALIDATION.md。静态检查不代替这些验收。媒体服务 MIME/Range 由平台工作流维护。

公开部署前另行准备具体可审结果。运营主体与联系方式仍待补齐，数据页不是已经审核通过的正式隐私政策。

Build 28 操作文案与原生结果已对齐；网站生成、8 页 / 267 处本地引用检查和 JavaScript 语法检查通过，官网 ZIP 18 个文件与 dist 逐项一致。没有新增浏览器画面或媒体解码验收，历史结果见 VALIDATION.md。
