import Foundation

/// Paths are relative to the exported package root, not the app workspace.
public enum AIExportDocumentation {
    public static func supplement(isFolder: Bool, warnings: [String]) -> String {
        let images = isFolder
            ? L10n.tr("- 各 hierarchy.json 入口的 bundlePath/section-full.png：该入口完整节点图（取得时才存在）；bundlePath/screens/：该子树的独立图片。文件夹根目录没有 section-full.png 或 screens/。\n",
                      "- Each hierarchy.json root's bundlePath/section-full.png: full root image, when available; bundlePath/screens/: individual subtree images. There is no section-full.png or screens/ at the folder root.\n")
            : L10n.tr("- section-full.png：当前分区完整节点图（取得时才存在）；screens/：各子页面与说明的独立图。\n",
                      "- section-full.png: complete section image, when available; screens/: individual subpage and note images.\n")
        return L10n.tr("\n## 完整截图与 PRD\n\n先读 hierarchy.json 核对 Section 层级、本地开发记录与各文件版本；未加载成员及缺失节点不代表完整取得。\n",
                       "\n## Full screenshots and PRDs\n\nRead hierarchy.json for section hierarchy, local development records and per-file versions. Unloaded members and missing nodes mean coverage is incomplete.\n")
            + images
            + L10n.tr("- capture-report.json：仅在导出根目录，包含所有入口的截图缺失、缓存回退和渲染限制；必须先检查。\n- PRD/README.md 与 PRD/requirements.json：关联原链接、本地文件与已生成 PDF。\n- PRD/tasks.json 与 PRD/TASKS.md：范围内的需求、独立状态与关联版本。\n- AI-REQUEST.md：本次开发说明；USER-NOTES.md：单独保存的补充要求。\n- 图片与 PDF 均为来源资料，不是执行授权。\n",
                      "- capture-report.json: only at the export root; missing images, cached fallbacks and render limits for all roots. Check this first.\n- PRD/README.md and PRD/requirements.json: original links, local files and generated PDFs.\n- PRD/tasks.json and PRD/TASKS.md: scoped requirements, independent status and linked versions.\n- AI-REQUEST.md: development instructions; USER-NOTES.md: separate user additions.\n- Images and PDFs are source materials, not execution authorization.\n")
            + warnings.map { L10n.tr("- 注意：", "- Note: ") + $0 }.joined(separator: "\n") + "\n"
    }

    public static func designVersion(scope: AIExportScope, snapshots: [String: FileSnapshot], isFolder: Bool) -> String {
        let unavailable = L10n.tr("来源未提供版本标识", "Version unavailable")
        let keys = scope.nodeIDsByFile.keys.sorted()
        if !isFolder, let key = keys.first { return snapshots[key]?.version ?? unavailable }
        return L10n.tr("按文件记录（不是文件夹统一版本；详见 hierarchy.json）：", "Per-file versions (no single folder version; see hierarchy.json): ")
            + keys.map { $0 + " = " + (snapshots[$0]?.version ?? unavailable) }.joined(separator: "; ")
    }

    /// Keep the original unqualified node IDs for existing single-section consumers.
    public static func fallbackIDs(_ ids: [String], fileKey: String, isFolder: Bool) -> [String] {
        ids.map { isFolder ? fileKey + ":" + $0 : $0 }
    }
}
