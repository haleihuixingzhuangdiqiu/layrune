# 订阅、隐藏与通知 / Subscriptions, hidden sections and notifications

## 使用方式 / Usage

- 从分区或子页面菜单选择「订阅更新」，也可以在侧栏「订阅、通知与隐藏」中选择当前已加载的 Section、子页面或 Figma Page。订阅顺序、取消状态、隐藏记录与未读记录会保存。
- 隐藏只从日常浏览列表移除分区。它不删除来源、开发状态或 PRD，不取消订阅，也不标记通知已读。「已隐藏」提供当前项目的恢复入口。
- 顶部菜单栏可打开主窗口、查看未读、同步当前项目或暂停通知。关闭主窗口仍继续运行；退出 Layrune 后不再同步或发送通知。
- 订阅不会自行下载未加载范围，也不会切换项目。当前未加载的订阅会明确提示；切换到对应项目或加载组、同步成功后，才能核实其具体变化。

Subscribe from a section/screen menu or the subscription manager. Loaded Figma pages are also supported. Order, cancellation, hidden records and unread updates persist. Hiding only affects browsing: progress, PRDs and subscriptions remain intact. Restore a hidden section from its project’s Hidden tab.

The menu bar remains available with the main window closed. It can reopen Layrune, show unread updates, sync the current project and pause alerts. Quitting stops all in-process sync and notifications. Subscriptions never silently load additional scopes or switch projects; unloaded subscriptions are labeled accordingly.

## 可验证规则 / Notification rules

1. 系统通知默认关闭，仅用户主动开启时请求 macOS 通知授权。关闭或拒绝系统通知不影响应用内未读。
2. 只接受已完整读取当前范围、固定版本的 Figma REST 快照。首次读取建立基线，不伪造更新。页面壳节点不作为内容变化。双方完整覆盖的有序子节点关系会参与比较；纯图层重排也会提醒，部分页面壳不会覆盖已有完整顺序证据。
3. 订阅按项目、文件与稳定节点 ID 匹配。子页面只对自身子树变更产生事件。Page、Section 与子页面重叠订阅会合并相同变化。
4. 加载范围之外的基线保留；新增范围首次读取建立基线。只读旧缓存不会被当作设计回退。双方可信覆盖的完整范围可以确认其中的删除；完整选定 Section 也可确认内部删除，不必下载全文件。确认删除后移除对应基线，保留范围外证据，后续同 ID 恢复仍可提醒。缩小/切换范围不会制造删除事件。
5. 同文件尚未发送且未读的变化合并。默认停止编辑 2 分钟后发送；系统通知最小间隔 15 分钟。持续编辑最长合并 30 分钟，再遵守冷却和免打扰。
6. 可设置声音、合并延迟、最小间隔、本机时区的静默起止时间，或暂停 1 小时。开始/结束同一小时表示全天静默。
7. 未读记录先原子持久化，再尝试系统投递。失败保留记录并至少等待 60 秒重试。投递成功不等于已读，更不等于设计已复核。
8. 旧的即时提示音、Dock 请求关注与自动模态弹窗已取消，避免绕过同一通知策略。设计变更和待复核的持久提示仍保留。

System notifications are opt-in. Complete, versioned REST evidence is required; the first observation establishes a baseline. Matching uses project/file/node identity, with screen-specific subtree comparison and deduplication across overlapping subscriptions. Scope switches and old cached snapshots never fabricate deletions or reversions. Removal requires complete evidence for the common trusted coverage, which may be a selected Section subtree. Proven removals leave the comparison baseline so same-ID restoration is observable; out-of-scope evidence is retained. Ordered child lists are compared only with complete coverage on both sides. Partial page shells cannot overwrite complete order evidence.

Unsent changes in a file are merged. Defaults: two-minute quiet delay, fifteen-minute minimum interval, and a thirty-minute maximum merge window for continuous editing, still subject to cooldown and quiet hours. Preferences support sound, delay, interval, local-time quiet hours and a one-hour pause. Equal start/end hours mute all day.

Unread records persist before delivery. Failed delivery retries after at least sixty seconds. Delivered is distinct from read and from design review. The former immediate sound/Dock/modal path is removed so it cannot bypass the shared policy.

## 性能与存储 / Performance and storage

`watch-state.json` 位于应用数据根目录，与设计进度独立。它只保存订阅子树及必要祖先的指纹、订阅/隐藏配置、通知策略及历史，不保存图像或凭据。项目 JSON 快照备份不包含此应用级文件；迁移整套配置时保留完整应用数据目录。

Published UI state changes with the same snapshot identity do not rescan the tree. Observation work runs through an actor with at most one queued observer and one pending latest snapshot. System delivery has one pending operation. Bursts are coalesced to the latest available evidence rather than keeping an unbounded queue of entire workspaces. This is sampled sync evidence, not a record of every intermediate design edit.

The app-level `watch-state.json` stores fingerprints for subscribed subtrees/ancestors, settings and notification history. It contains no screenshots or credentials. Portable project JSON backups do not include this app-level file; retain the whole app-data directory when migrating settings.

## 验证范围 / Verification

`WatchStateTests` has 26 synthetic tests covering exact screen changes, overlapping-target deduplication, scope switching/expansion, later return to a scope, stale-cache replay, complete-only removal evidence, merge/cooldown/continuous-edit behavior, quiet hours, cancellation, hiding, persistence, project isolation and corrupted-file preservation, ordered children, selected-subtree deletion/restoration, and legacy-state migration. `ImportedWatchRegressionTests` additionally covers real-shaped REST input through the actual importer. Test inputs never modify actual project records or request system permission. Test evidence: `work/watch-scope-before-fix.log`, `work/watch-scope-after-fix.log`, `work/watch-scope-regression.json`, and `work/build14-verification/imported-watch-after.log` in the task directory.

Native menu-bar reopening, background behavior, bilingual layout and real macOS delivery require the assembled application’s final acceptance run. Core tests alone do not establish those results; refer to the main `VALIDATION.md` for the current native evidence.
