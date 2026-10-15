# 多 PRD 与 Codex 执行 / Multi-PRD and Codex execution

## 使用流程 / Workflow

1. 在 **PRD 文档 → 添加链接** 粘贴一批完整链接，使用英文逗号、中文逗号、空格或换行分隔。提交前显示有效文档数和重复数。一个无效链接会阻止整批保存，避免只导入一半。
2. 选择所属分区或项目通用。相同范围的重复链接沿用原记录，保留 PDF 和原先关联；不同范围独立管理。
3. 保存后可将这一批文档和设计包装为**一条需求**。以后在添加链接时选择已有需求，即可追加 PRD，原状态、版本和资料关联保留。
4. 每份 PRD 单独显示 PDF 状态：待生成、生成中、待授权、已就绪、失败。失败或中断可点 **重试 PDF**；首次连接飞书或 Lark 会弹出相应授权页。PDF 缺失不隐藏原链接，不伪称已读文档。
5. 导出 AI 资料后选择 **交给 Codex**。选择本地项目目录，输入本次补充要求，再点 **新建聊天并执行**。项目关联以后可修改；上次要求会显示在输入框下方，空输入时按 Tab 仅填入文字，不启动执行。
6. 继续保留原来的“复制到 AI”。Codex 执行会使用全部 PRD 清单、已有 PDF、设计截图、用户工作流说明，以及本次补充要求。

1. Open **PRD documents → Add links**. Paste full URLs separated by commas, spaces or new lines. Validation and duplicate counts appear before saving; an invalid URL rejects the entire batch.
2. Choose a section or project-wide scope. Repeated links in the same scope reuse existing records and PDFs.
3. Wrap the documents and design into **one requirement**, or choose an existing requirement when adding more links. Existing status, version and associations are preserved.
4. Each PDF has an independent state and retry action. Feishu and Lark require their own authorization. Missing PDFs never hide source links or imply that their content was read.
5. After exporting the AI bundle, choose **Run with Codex**, link a local project folder, and enter additional instructions. **Create conversation and run** is explicit; Tab only completes the previous prompt.
6. Copy-to-AI remains available. Codex receives all PRD references, available PDFs, screenshots, workflow notes and the extra prompt.

## 接入与权限 / Integration and access

Layrune invokes the installed official `codex exec --json` interface directly using `Process` and a stdin prompt. It uses the existing Codex login and model configuration. No credentials are read or copied by Layrune; no shell interpolation, bypass flag or model override is added. The selected project uses `workspace-write`. The export bundle is referenced as local source material.

A persistent CLI conversation and an executing turn are separate states. `thread.started` alone is insufficient; Layrune only shows completed when it receives `turn.started`, `turn.completed`, and a successful process exit. Failed/interrupted runs preserve the conversation and any project changes. Desktop visibility of CLI-created conversations depends on the installed Codex version; Layrune does not promise a desktop sidebar entry or use undocumented deep links as proof of execution.

Official reference: [Codex non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode). The app uses the user's configured model and does not switch models to bypass quota.

## 验收范围 / Validation boundaries

- Focused tests cover batch validation, canonical URL de-duplication, append-without-reset, one-requirement export, non-primary PRD filtering, per-PDF state persistence, safe stdin invocation and execution-state classification.
- A real isolated synthetic run through `CodexExecutionRunner` created persistent conversation `01a139bc-76da-7431-b500-93492706acb1` and started its turn. Codex returned **HTTP 429 Too Many Requests**, so the proof file was not created and the real completion check is **not passed**. Evidence: `work/codex-handoff-live-audit.json` in the task directory. No repeated automatic retry was attempted.
- Feishu/Lark real PDF generation remains dependent on working provider authorization and document permissions. Local fixture tests verify storage/export and status behavior; they are not evidence of a real remote PDF download.
- Native acceptance of the final combined build, Tab handling and the billing gate must use the final installed build. Earlier Build 12 acceptance does not cover these additions.
