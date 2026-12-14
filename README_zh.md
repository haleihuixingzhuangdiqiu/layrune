<p align="center">
  <img src="outputs/FigmaWorkbench/Branding/layrune-mark.svg" width="84" height="84" alt="Layrune Logo" />
</p>

<h1 align="center">Layrune</h1>

<p align="center">
  <strong>面向 AI 开发的原生 macOS Figma 工作台：设计归位、变更复核、PRD 关联与上下文一键交接。</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%2014%2B%20(Apple%20Silicon)-black.svg" alt="macOS 14+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%7C%20零第三方依赖-F05138.svg" alt="Swift 6 零第三方依赖" />
  <img src="https://img.shields.io/badge/Version-v0.1.0%20(Build%2037)-6558E8.svg" alt="Version 0.1.0 Build 37" />
</p>

<p align="center">
  <a href="README.md">English</a> | <strong>简体中文</strong>
</p>

---

## 为什么做 Layrune？

在实际研发协作中，面对体量庞大的 Figma 文件通常有三个高频痛点：
- **加载过重与限流**：只想看当前迭代的 2–3 个分区（Section），却要拉取整份超大设计稿，既占内存又容易触发 Figma API 429 限流。
- **静默改稿难追踪**：设计师中途改了图，开发端缺少清晰的「待复核」队列来确认哪些改动影响现有实现。
- **AI 交接割裂**：把设计稿交给 Codex / Claude Code / Cursor 等编码 Agent 时，需要反复手动截图、复制标注、整理 PRD 并人工剔除敏感凭据。

**Layrune** 是一款**本地优先（Local-First）、零第三方 SwiftPM 依赖**的原生 macOS SwiftUI 工作台，在不修改任何 Figma 原稿的前提下，打通「设计组织 → 变更复核 → PRD/需求管理 → AI 开发交接」闭环。

---

## 核心能力

### 1. 按需加载与分层限流保护
- **工作分组与加载范围**：先发现文件与页面浅目录，按需只加载当前迭代需要的 1–3 个分区，不必整文件下载。
- **三层请求排队与 429 冷却保护**：将重型内容/图片渲染（Tier 1）、目录读取（Tier 2）与轻量版本检查（Tier 3）分离调度，遇到 429 自动持久化服务端冷却时间。
- **预览内存预算**：本地双路解码队列与受控预览缓存，兼顾流畅度与低资源占用。

### 2. 视觉化分区管理与开发看板
- **画布视觉顺序与自定义排序**：支持按 Figma 真实画布坐标（左→右、上→下）、图层顺序或手动拖拽排序浏览。
- **文件夹归档、批量框选与多端标签**：支持文件夹独立状态管理、空白处框选 / ⌘ / Shift 多选批量操作、`Android` / `iOS` / `Web` / `macOS` 多端标签以及会话级撤销。
- **只读不改原稿**：所有进度、开发备注、文件夹与版本归属均保存在本地，绝不写回或破坏 Figma 源文件。

### 3. 设计变更检测与待复核工作流
- **版本检查与完整同步分离**：基于完整快照对比新增、修改与移除，自动将受影响分区标为「设计已更新 · 待复核」，同时保留既有开发状态与备注。
- **明确人工签收**：逐项标记「需要修改」或「不影响当前实现」，避免遗漏改稿。

### 4. PRD、需求与版本联动
- **资料统一收纳**：支持在项目级或分区级绑定本地文件与飞书/Lark HTTPS 文档链接。
- **需求与版本看板**：把关联的设计分区与 PRD 封装为需求记录，按版本维度跟踪推进与完成率。

### 5. AI 上下文导出与 Codex 交接
- **结构化 AI 资料包**：一键导出单个分区或整个嵌套文件夹层级（含截图、设计说明正文、开发备注、关联 PRD 与自定义指令模板）。
- **自动凭据脱敏**：导出前自动清洗 Figma Token（`figd_`/`figu_`）、Bearer 认证头、OAuth Secret 与临时签名资源链接。
- **直连 Codex 执行与 BYOK AI 整理**：可将整理好的资料包直接交给本机 Codex 执行，或填入自有 AI API Key 进行人工复核制（Human-in-the-Loop）的 AI 分区整理与问答。

---

## 项目架构

核心业务逻辑沉淀在纯 Swift 库 `FigmaWorkbenchCore` 中，与 SwiftUI 界面层 `FigmaWorkbench` 解耦并独立单测：

```mermaid
flowchart LR
    Figma["Figma REST API / OAuth"] --> Core["FigmaWorkbenchCore\n(同步 / 限流 / Diff / 导出 / 存储)"]
    PRD["本地 PRD / 飞书与 Lark 文档"] --> Core
    Keychain["macOS 钥匙串\n(PAT / OAuth / 自有 AI Key)"] --> Core
    Core --> App["FigmaWorkbench\n(原生 SwiftUI macOS 应用)"]
    Core --> Export["脱敏 AI 交接资料包\n(Markdown + 截图 + PRD)"]
    Export --> Agents["AI Coding Agents\n(Codex / Claude Code / Cursor)"]
```

### 目录结构

| 路径 | 说明 |
| :--- | :--- |
| `outputs/FigmaWorkbench/` | 原生 macOS SwiftPM 工程（`FigmaWorkbenchCore` 核心库 + `FigmaWorkbench` 应用 + 完整测试套件） |
| `outputs/FigmaWorkbench/broker/` | 可选的自部署 Node.js Figma OAuth 代理服务 |
| `outputs/FigmaWorkbench/platform/` | 可选的本机账户/试用伴随服务与测试 |
| `outputs/SigmanWebsite/` | 官网静态站点源码、构建脚本与校验脚本 |
| `outputs/LayruneDeployment/` | 自部署参考模板（Caddyfile、systemd、环境变量示例与静态校验脚本） |
| `outputs/Layrune-详细使用教程.html` | 可离线打开的完整中文使用教程 |

---

## 快速开始

### 环境要求
- **macOS 14.0+**（Apple Silicon `arm64`）
- **Xcode 16+ / Swift 6.0+** 工具链
- **Figma 个人访问令牌（PAT）**（或自部署 OAuth Broker）

### 运行测试

```bash
swift test --package-path outputs/FigmaWorkbench
```

### 本地构建与安装

```bash
# 构建 release 版 arm64 应用并打包为 outputs/Layrune-0.1.0-arm64.zip
zsh outputs/FigmaWorkbench/build-app.sh

# 安装或更新至 /Applications/Layrune.app
zsh outputs/FigmaWorkbench/install-app.sh
```

### 可选：构建与校验官网

```bash
python3 outputs/SigmanWebsite/scripts/build.py
python3 outputs/SigmanWebsite/scripts/check.py
```

---

## 安全与本地优先原则

- **凭据仅存钥匙串**：Figma PAT、OAuth 令牌与自有 AI API Key 全部保存在 macOS Keychain，不写入项目数据目录，也不提交到 Git。
- **零私密设计资料**：仓库不包含任何真实业务设计稿、客户截图或生产凭据，所有配置示例均已脱敏。
- **无强制云端上传**：本地缓存、备注、PRD 关联与导出包全部留在你的 Mac 上。

---

## 进阶文档

- [Mac 应用详细说明与各 Build 变更记录](outputs/FigmaWorkbench/README.md)
- [分版本验收记录与测试边界](outputs/FigmaWorkbench/VALIDATION.md)
- [OAuth 集成说明](outputs/FigmaWorkbench/docs/OAUTH-INTEGRATION.md)
- [Codex 与多 PRD 交接说明](outputs/FigmaWorkbench/docs/CODEX-MULTIPRD.md)
- [自部署准备模板](outputs/LayruneDeployment/README.md)

---

## 开源协议

基于 [MIT License](LICENSE) 开源。
