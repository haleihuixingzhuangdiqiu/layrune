<p align="center">
  <img src="outputs/FigmaWorkbench/Branding/layrune-mark.svg" width="84" height="84" alt="Layrune Logo" />
</p>

<h1 align="center">Layrune</h1>

<p align="center">
  <strong>Native macOS Figma workspace for design organization, change review, and AI development handoff.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%2014%2B%20(Apple%20Silicon)-black.svg" alt="macOS 14+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%7C%20Zero%20External%20Deps-F05138.svg" alt="Swift 6 Zero Dependencies" />
  <img src="https://img.shields.io/badge/Status-v0.1.0%20(Build%2037)-6558E8.svg" alt="Version 0.1.0 Build 37" />
</p>

<p align="center">
  <strong>English</strong> | <a href="README_zh.md">简体中文</a>
</p>

---

## Why Layrune?

Engineering teams working from large Figma files constantly hit the same friction:
- **Context overload**: Opening massive Figma files just to locate 2–3 relevant Sections burns time, memory, and Figma API rate limits.
- **Silent design drift**: Designers update frames mid-sprint without a clear engineering review queue showing *what* changed and *which* implementation is affected.
- **Fragmented AI handoff**: Feeding design context to coding agents (Codex, Claude Code, Cursor, etc.) means manually exporting screenshots, copying specs, gathering PRDs, and stripping secrets every time.

**Layrune** bridges Figma design files and AI-assisted software engineering in a **local-first, native SwiftUI macOS app**—with **zero third-party Swift package dependencies** and **strict read-only safety** toward your Figma source files.

---

## Key Features

### 1. Scoped Figma Ingestion & Rate-Limit Protection
- **Selective Loading Groups**: Discover file/page/section trees first and load only the 1–3 Sections you need per sprint or feature—never forced to download an entire Figma file.
- **Tiered Request Scheduling & 429 Guard**: Separates heavy content/image fetches (Tier 1), directory scans (Tier 2), and lightweight metadata/version checks (Tier 3) with persistent HTTP 429 cooldown protection.
- **Preview Memory Budget**: Local two-lane image decoding and bounded memory cache keep browsing responsive without hammering Figma APIs.

### 2. Visual Organization & Engineering Kanban
- **Canvas-Faithful & Manual Layouts**: Browse Sections in actual Figma visual order (left-to-right, top-to-bottom), layer order, or custom drag-and-drop manual order.
- **Folders, Batch Selection & Multi-Platform Tags**: Group Sections into local folders with independent status, use marquee/Cmd/Shift multi-select for batch updates, tag by platform (`Android` / `iOS` / `Web` / `macOS`), and undo recent batch operations cleanly.
- **Non-Destructive Local State**: All statuses, folders, developer notes, and release links live locally—Layrune never modifies your Figma source files.

### 3. Design Change Tracking & Review Queue
- **Diff-Backed Review Workflow**: Separates lightweight remote version checks from full content syncs. Detected additions, edits, and removals flag affected Sections as **Needs Review** without clobbering existing dev progress.
- **Explicit Sign-Off**: Mark each changed Section as *Needs Modification* or *No Impact* to keep a clean audit trail.

### 4. PRD, Requirement & Release Management
- **Unified Spec Context**: Attach local files or HTTPS PRD links (including Feishu/Lark document workflows) at the project or Section level.
- **Requirements & Release Boards**: Group linked designs and PRDs into tracked Requirements and Releases with completion progress.

### 5. AI Context Export & Coding Agent Handoff
- **Structured AI Handoff Bundles**: Export a Section or an entire nested folder hierarchy into a self-contained context pack (screenshots, design text annotations, developer notes, linked PRDs, and customizable AI instruction templates).
- **Automatic Secret Redaction**: Strips Figma tokens (`figd_`/`figu_`), bearer headers, OAuth secrets, and temporary signed asset URLs before export.
- **Direct Codex Handoff & BYOK AI Organization**: Send prepared context directly into a local Codex execution workflow, or connect your own AI API key for human-in-the-loop Section organization suggestions and scoped Q&A.

---

## Architecture

Layrune keeps business logic cleanly separated in a pure Swift library (`FigmaWorkbenchCore`) tested independently from the SwiftUI shell (`FigmaWorkbench`):

```mermaid
flowchart LR
    Figma["Figma REST API / OAuth"] --> Core["FigmaWorkbenchCore\n(Sync, Rate Limiter, Diff, Export, Stores)"]
    PRD["Local PRDs / Feishu & Lark Docs"] --> Core
    Keychain["macOS Keychain\n(PAT / OAuth / BYOK Keys)"] --> Core
    Core --> App["FigmaWorkbench\n(Native SwiftUI macOS App)"]
    Core --> Export["Redacted AI Handoff Bundle\n(Markdown + Screenshots + PRDs)"]
    Export --> Agents["Coding Agents\n(Codex / Claude Code / Cursor)"]
```

### Repository Structure

| Path | Description |
| :--- | :--- |
| `outputs/FigmaWorkbench/` | Native macOS SwiftPM package (`FigmaWorkbenchCore` library + `FigmaWorkbench` app + unit/app test suites) |
| `outputs/FigmaWorkbench/broker/` | Optional self-hosted Node.js Figma OAuth broker (strict secret isolation) |
| `outputs/FigmaWorkbench/platform/` | Optional local account/trial companion service & tests |
| `outputs/SigmanWebsite/` | Static landing page source, generator, and link/asset verification scripts |
| `outputs/LayruneDeployment/` | Self-hosting reference templates (Caddyfile, systemd, env examples, validation script) |
| `outputs/Layrune-详细使用教程.html` | Offline interactive usage guide (Chinese) |

---

## Quick Start

### Requirements
- **macOS 14.0+** (Apple Silicon `arm64`)
- **Xcode 16+ / Swift 6.0+** toolchain
- A **Figma Personal Access Token (PAT)** (or configured OAuth broker)

### Run Tests

```bash
swift test --package-path outputs/FigmaWorkbench
```

### Build & Package `.app`

```bash
zsh outputs/FigmaWorkbench/build-app.sh
```

This builds a release `arm64` binary, signs `Layrune.app` ad-hoc for local use, and outputs `outputs/Layrune-0.1.0-arm64.zip`.

To install or update `/Applications/Layrune.app`:

```bash
zsh outputs/FigmaWorkbench/install-app.sh
```

### Optional: Website Build & Checks

```bash
python3 outputs/SigmanWebsite/scripts/build.py
python3 outputs/SigmanWebsite/scripts/check.py
```

---

## Security & Local-First Design

- **Keychain-Only Credentials**: Figma PATs, OAuth tokens, and BYOK AI keys are stored in macOS Keychain—never written to workspace JSON files or Git.
- **No Proprietary Design Data Included**: This repository contains zero real client designs, screenshots, or production credentials; configuration files in Git are sanitized `.example` templates.
- **Zero Telemetry**: Your design cache, notes, PRDs, and exports stay on your Mac.

---

## Documentation

- [Detailed App Guide & Build Changelog (ZH)](outputs/FigmaWorkbench/README.md)
- [Version Validation & Test Boundaries (ZH)](outputs/FigmaWorkbench/VALIDATION.md)
- [OAuth Integration Notes](outputs/FigmaWorkbench/docs/OAUTH-INTEGRATION.md)
- [Codex & Multi-PRD Handoff Notes](outputs/FigmaWorkbench/docs/CODEX-MULTIPRD.md)
- [Deployment Templates](outputs/LayruneDeployment/README.md)

---

## Roadmap & Current Status

- Current build: **v0.1.0 (Build 37)** targeting Apple Silicon (`arm64`) with **684+ automated tests**.
- Ongoing work: Apple Developer ID signing & notarization, Intel/Universal build support, and polished public release binaries.

---

## License

Released under the [MIT License](LICENSE).
