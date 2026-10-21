import SwiftUI
import FigmaWorkbenchCore

/// Static, read-only help. It has no project model, network calls, or bundled design assets.
struct FigmanTutorialView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var chapter: FigmanTutorialChapter = .welcome

    @AppStorage("figman.language") private var language = "system"
    var body: some View {
        if L10n.isEnglish { EnglishFigmanTutorialView() }
        else { chineseBody }
    }

    private var chineseBody: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("使用教程").font(.title2.weight(.semibold))
                    Text("从第一次导入到日常维护，按步骤掌握 Layrune。")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                }
                Spacer()
                Label("只读 · 离线可看", systemImage: "book.closed")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Button("关闭") { dismissWindow(id: "tutorial") }.keyboardShortcut(.cancelAction)
            }.padding(24)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            TutorialEntryNotice()
            Divider()
            HStack(spacing: 0) {
                chapterNavigation.frame(width: 220)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("第 \(chapter.number) 章 / 10")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
                            Text(chapter.heading).font(.system(size: 27, weight: .semibold))
                            Text(chapter.summary).font(.system(size: 14)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        chapterContent
                    }
                    .padding(28)
                    .frame(maxWidth: 790, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
                }
                .id(chapter)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            Divider()
            navigationFooter
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var chapterNavigation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                Text("按顺序学习，也可直接选章节")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 9)
                ForEach(FigmanTutorialChapter.allCases) { item in
                    Button { chapter = item } label: {
                        HStack(spacing: 10) {
                            Text(item.number).font(.system(size: 12).monospacedDigit()).frame(width: 22)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.system(size: 14, weight: .medium))
                                Text(item.subtitle).font(.system(size: 12))
                                    .foregroundStyle(chapter == item ? FigmanStyle.selectionText.opacity(0.8) : Color.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(chapter == item ? FigmanStyle.selectionText : Color.primary)
                        .padding(.horizontal, 10).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(chapter == item ? FigmanStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第 \(item.number) 章，\(item.title)")
                    .accessibilityAddTraits(chapter == item ? .isSelected : [])
                }
            }.padding(14)
        }
        .background(Color.secondary.opacity(0.025))
    }

    private var navigationFooter: some View {
        HStack(spacing: 16) {
            Button { moveChapter(-1) } label: { Label("上一章", systemImage: "chevron.left") }
                .disabled(chapter == .welcome)
            Text("教程不会导入文件、修改项目或连接账号。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
            if chapter == .troubleshooting {
                Button("回到第一章") { chapter = .welcome }
            } else {
                Button { moveChapter(1) } label: {
                    HStack(spacing: 7) { Text("下一章"); Image(systemName: "chevron.right") }
                }
                .buttonStyle(.borderedProminent).tint(FigmanStyle.accent).foregroundStyle(FigmanStyle.onAccent)
            }
        }.padding(.horizontal, 24).padding(.vertical, 16)
    }

    private func moveChapter(_ offset: Int) {
        let cases = FigmanTutorialChapter.allCases
        guard let index = cases.firstIndex(of: chapter), cases.indices.contains(index + offset) else { return }
        chapter = cases[index + offset]
    }

    @ViewBuilder private var chapterContent: some View {
        switch chapter {
        case .welcome: welcomeContent
        case .projects: projectsContent
        case .connection: connectionContent
        case .hierarchy: hierarchyContent
        case .inspection: inspectionContent
        case .progress: progressContent
        case .handoff: handoffContent
        case .sync: syncContent
        case .maintenance: maintenanceContent
        case .troubleshooting: troubleshootingContent
        }
    }

    private var welcomeContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialNotice("先知道 Layrune 管什么", symbol: "rectangle.3.group", text: "Layrune 把 Figma 中的分区收进本地工作台，让你找设计、看子页面、记录开发进度，并导出资料给 AI。它不会修改 Figma 原稿；开发记录保存在本机。")
            TutorialNotice("账户、试用与模拟付款", symbol: "person.crop.circle", text: "账户服务负责试用起点、到期与权益：正式试用 1 天，测试环境 10 分钟，以服务端时间为准。到期后可在账户页面完成模拟付款最后确认，再继续受限操作；模拟支付不会真实扣款。清缓存、重装或更改本机时间不会重置服务端试用。已有本地资料仍可查看。")
            TutorialSectionTitle("第一次使用，只做这三件事")
            TutorialStep("1", title: "确定当前项目", text: "看侧栏顶部的「当前项目」。可先用已有的空项目，也可从项目菜单新建一个。")
            TutorialStep("2", title: "导入一个链接", text: "点右上角「导入设计」，粘贴自己有权限访问的 Figma 文件链接。没有授权时先连接。读出目录后，先在「项目加载范围」选 1–3 个当前要做的直属分区，再点「读取所选内容」；新文件默认不全选，需要时再扩大范围。")
            TutorialStep("3", title: "打开一个分区", text: "导入后，在侧栏展开来源文件、选择页面，点击分区卡片画面。先熟悉子页面，再使用进度和导出。")
            TutorialSectionTitle("认清主界面的四个位置")
            TutorialRows(rows: [
                ("侧栏顶部", "当前项目菜单：切换、新建和管理本地项目。"),
                ("侧栏列表", "全部分区、已关注、待复核、已隐藏、待整理来源、近期变更；「分区文件夹」收纳本地工作分组，「PRD 资料」「需求与版本」是独立主入口，下方是来源文件和页面。"),
                ("内容区顶部", "分区总览 / 进度看板，以及「筛选与排序」和搜索。总览的「布局」调整列数和卡片大小；文件夹条支持点击浏览与拖入分区。收起筛选后仍显示生效条件，可逐个移除。"),
                ("窗口底部", "导入、同步和保存的活动反馈。Figma 授权入口在侧栏底部；教程、账户与反馈从「帮助」菜单或「设置」打开。")
            ])
            TutorialNotice("先按习惯调整设置", symbol: "gearshape", text: "从更多操作 →「设置…」或按 ⌘, 打开设置。「外观」可选跟随系统、浅色、深色；也可控制导出后是否自动复制文件夹和设计更新是否突出提醒。目录中可打开、更改或恢复默认的 AI 资料与单张截图位置。")
            TutorialNotice("一个正式应用入口", symbol: "folder", text: "统一打开 /Applications/Layrune.app，也就是 Finder「应用程序」中的 Layrune。构建输出仅保留 ZIP，不应同时打开旧测试包或解压副本。升级保留已有项目与授权；安装包不自带业务设计，空项目需要自行导入。")
        }
    }

    private var projectsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialStep("1", title: "新建项目", text: "点击侧栏的当前项目名称，选择「新建项目…」。填写「项目名称」，点「创建并进入」。新项目从空白开始。")
            TutorialStep("2", title: "切换项目", text: "再次打开当前项目菜单，选择已有项目。项目名称旁的勾表示当前项目；切换后显示该项目资料，旧项目详情会关闭。PRD 和需求主页面也可直接用「所属项目」选择查看范围。")
            TutorialStep("3", title: "修改项目名称", text: "进入「管理项目…」，在左侧选择项目，修改「项目名称」，点「保存名称」。选择其他项目后，可点「进入项目」打开它。")
            TutorialRows(rows: [
                ("分别保存", "来源链接、设计快照、进度、备注、关注、平台标签、看板顺序、同步设置、预览缓存、PRD、独立需求和版本。默认 AI 资料与单张截图也按项目保存。"),
                ("共用授权", "Figma 授权保存在本机钥匙串，供各项目读取有权限的设计。切换项目不需要重复填写令牌。"),
                ("应用级偏好", "外观、卡片列数与大小、突出提醒、自动复制、自动 PDF 和自定义导出目录共用；席位、文件方案、请求参数与后台模式按当前项目保存。"),
                ("同一来源", "同一个 Figma 文件可以导入不同本地项目；各项目的开发记录分别维护。")
            ])
            TutorialNotice("本地项目与 Figma 项目不同", symbol: "folder.badge.gearshape", text: "这里的项目是 Layrune 的本地工作空间。Figma 项目或文件夹链接是要读取的来源，两者不会自动互相新建、重命名或删除。")
            TutorialNotice("先保存备注，再离开", symbol: "square.and.pencil", text: "编辑备注后先点「保存备注」或按 ⌘S。项目切换会清理当前详情和筛选，已保存的数据会在下次进入时继续保留。")
        }
    }

    private var connectionContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialNotice("选择连接方式", symbol: "key", text: "网页登录客户端已接入系统浏览器、回调校验、Bearer 请求与续期；需要 Layrune 提供方登记 OAuth 应用并配置安全换票服务才能启用，不能靠钥匙串确认开启。当前未配置服务的安装包继续使用 PAT，它不是 AI API Key。")
            TutorialNotice("一个目录链接的边界", symbol: "folder", text: "公开 OAuth 无法使用 folders:read。整目录导入需 PAT 或有相应权限的团队私有 OAuth；给一个文件链接则会梳理其中页面与分区。Figma 不提供全账号团队 ID 的枚举接口，登录不会自动列出所有项目。")
            TutorialSectionTitle("准备与保存授权")
            TutorialStep("1", title: "在 Figma 中准备令牌", text: "按连接窗口中的说明，在 Figma 设置的 Security 中生成个人访问令牌。读取文件需 current_user:read、file_content:read；读取项目或团队目录还需 folders:read。可选 file_metadata:read 用于快速检查版本。完整同步缺少它返回 403 时可退回内容读取；「仅检查更新」则提示缺少权限，不自动读取内容。令牌所属账号也必须能访问目标来源。")
            TutorialStep("2", title: "在 Layrune 中验证", text: "点击侧栏底部「连接 Figma」，将令牌粘贴到「个人访问令牌（PAT）」输入框，点「验证并保存授权」。成功后保存到 macOS 钥匙串，不写入项目备份。")
            TutorialNotice("升级后确认已有授权", symbol: "lock", text: "启动时可以先浏览本地内容。若侧栏显示「确认 Figma 授权」，进入连接窗口点「确认已有 Figma 授权」，在 macOS 系统窗口本人完成确认，无需重新填写 PAT。不要将系统密码或令牌发送到聊天；暂不确认也能管理已缓存的设计。")
            TutorialStep("3", title: "粘贴链接，再选择加载范围", text: "点「导入设计」（⌘I），粘贴 Figma 文件、项目文件夹或团队链接，点「读取并导入」。应用发现所属文件目录，不需要逐个提供模块链接。在「项目加载范围」勾选整页或页面直属来源，点「读取所选内容」；也可勾选「整个文件」。")
            TutorialNotice("先少量加载，需要时再增选", symbol: "exclamationmark.triangle", text: "导入与加载范围窗口会突出提醒资源成本。先选 1–3 个需要的分区，按版本或任务建立工作分组；大量页面、整个文件和预览可能增加内存、SSD 占用与 API 请求。提醒不会阻止继续，也不是精确资源估算；可随时在「管理加载范围…」增选。")
            TutorialNotice("也可以先贴链接，再连接", symbol: "link", text: "未授权时，导入窗口会显示「连接并导入」。验证成功后会继续刚才的导入，链接无需再填；如果输入框为空，按钮显示「连接 Figma」。")
            TutorialRows(rows: [
                ("读取期间", "先读目录，再固定同一设计版本完整读取所选范围。设置 →「Figma 请求方案」按实际席位和文件所属方案推荐参数。下载并发、三层请求间隔、后台模式和预览批次均可自定义；已开始的传输可并行。完成批次不等于剩余时间。"),
                ("取消与重试", "导入期间可点「取消导入」；失败会显示具体原因，保留输入链接并提供「重试导入」。原有设计与开发状态不会因失败或取消而清空。限流时按提示等待后重试。"),
                ("导入之后", "侧栏出现来源文件与页面；分区总览按实际返回的 Section 组织内容。图片可能在查看时继续加载。"),
                ("不需要编辑权限", "读取自己的授权范围即可。令牌不会赋予原账号本来没有的访问权限。"),
                ("更新或断开授权", "从侧栏授权入口或更多操作中的「管理 Figma 授权…」进入。更新令牌需重新验证；「断开本机授权」保留已有设计与开发记录。")
            ])
            requestProfileContent
            TutorialSectionTitle("选多少，就加载多少")
            TutorialRows(rows: [
                ("整页选择", "包含页面全部内容，后续同步自动包含新增的直属分区和其他节点。"),
                ("只选直属来源", "只跟踪选定 Section、Frame、文字等的完整子树，内部子页面和说明一起读取；以后新增的相邻来源需重新勾选。本版不支持任意深层节点选择。"),
                ("多文件目录", "先选文件；勾「整个文件」即可整份读取，或点「选择页面与分区…」读取该文件的浅目录，避免先下载所有文件内容。"),
                ("导入后调整", "更多操作 →「管理加载范围…」→「保存加载范围」。缩小可本地完成，扩大到未持有内容需联网。范围外不进入当前设计搜索、预览与内容同步，状态和备注仍保留。"),
                ("刷新目录", "本地目录可能较旧。连接 Figma 后点「刷新目录」，再勾选新增来源；所选 ID 失踪会提示重选，不把缺失当作读取成功。")
            ])
            TutorialNotice("分组加载与后续增选", symbol: "square.stack.3d.up", text: "同一项目可以保留不同的加载分组，先选择当前工作所需内容，之后可再增选未加载的页面或分区。切换分组按需显示与同步，已有进度和备注仍按稳定节点身份保留。同一节点同时出现在多个组，不表示多份开发记录；新增范围需联网固定并核对当前版本。")
            TutorialNotice("加载范围与关注筛选不同", symbol: "line.3.horizontal.decrease.circle", text: "「已关注」只是已加载设计的常用列表。取消加载会裁剪当前使用的设计数据，但不把它当成 Figma 删除，不清除原有开发记录、下载缓存或备份。已有项目可取消某文件全部选择来暂停加载；首次导入至少选一项。练习时先保存一条备注，缩小范围后再恢复并同步，核对备注仍在。")
            TutorialNotice("失败后复用同版本批次", symbol: "arrow.clockwise", text: "完整验证的节点批次保存在项目 FigmaDownloads 中。重试仍先读取最新目录，仅同文件、同版本、同节点与完整读取方式才复用；损坏就重新下载。全部所选内容校验成功后才保存为设计快照，旧版本不会混入新版本。")
            TutorialNotice("联网能力的验证边界", symbol: "info.circle", text: "实际可读范围取决于 API、账号与令牌权限、限流和返回结构。已取得目录不代表整个文件已经完整读取；本地模拟测试不能等同于每一种线上席位和来源都已验证。具体结果以交付的 VALIDATION.md 为准。")
        }
    }

    private var requestProfileContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialSectionTitle("先选实际席位，再按习惯调请求")
            TutorialStep("1", title: "设置 → Figma 请求方案 · 当前项目", text: "身份选择你在来源团队中的 View / Collab / Dev / Full 席位，不是职业。方案选择文件所属 Starter、Professional、Organization、Enterprise 或 Education。其他团队的付费席位不会提高当前免费文件额度；不确定就保持未知。同一 Layrune 项目共用一套参数，多团队来源按最严格的配置。")
            TutorialRows(rows: [
                ("未知、低额度或 Education", "推荐 4 路传输、手动同步与按需预览。View / Collab 或 Starter 文件的 Tier 1 可能是月额度；官方写最高 20 次/月，并非保证次数。教育额度未独立列固定表，不能直接套用企业额度。"),
                ("Dev / Full + Professional", "官方三层上限为 10 / 25 / 50 次每分钟；推荐 4 路，Tier 1 / 2 / 3 启动间隔 7 / 3 / 1.5 秒。"),
                ("Dev / Full + Organization", "官方三层上限为 15 / 50 / 100 次每分钟；推荐 6 路，间隔 4.5 / 1.5 / 0.75 秒。"),
                ("Dev / Full + Enterprise", "官方三层上限为 20 / 100 / 150 次每分钟；推荐 8 路，间隔 3.5 / 0.75 / 0.5 秒。"),
                ("三个明确的付费组合", "推荐每 30 分钟后台检查并同步、自动加载预览。Tier 1 是内容 / 渲染，Tier 2 是目录，Tier 3 是版本与身份；客户端建议不会授予实际席位。")
            ])
            TutorialStep("2", title: "所有影响请求的参数都可自定义", text: "下载并发 1–8 路、后台模式、检查 / 同步间隔 5–1440 分钟、是否自动加载未缓存预览；高级参数还可分别设置三层请求间隔 0.1–3600 秒及每批图片节点 1–100。修改后显示「已自定义」。较大批次可减少渲染调用；更高并发不会增加官方额度。")
            TutorialStep("3", title: "需要时恢复推荐", text: "「一键恢复推荐值」恢复当前席位和文件方案的默认值。更改席位或方案也会重新应用建议，所以先选身份，再自定义。旧版迁移保留原并发、同步与预览习惯，直到主动选择身份或恢复推荐。")
            TutorialNotice("实际限流优先", symbol: "clock.badge.exclamationmark", text: "PAT 额度可能与其他工具共享。本机累计请求次数不是本月用量或剩余额度；最近一次服务端席位组 / 方案仅代表当次 429。冷却期限以服务端为准，重启、改并发或选更高席位均不会解除等待。")
            Link("阅读 Figma 官方限流规则", destination: URL(string: "https://developers.figma.com/docs/rest-api/rate-limits/")!)
        }
    }

    private var hierarchyContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialHierarchyDiagram()
            TutorialRows(rows: [
                ("页面 Page", "侧栏来源文件展开后的页面目录，用来限定浏览范围。"),
                ("分区 Section", "分区总览中的一张卡片，对应一份整体开发进度。名称取自来源，不根据画布颜色或摆放位置猜业务模块。"),
                ("子页面 Frame", "分区内部的独立容器进入子页面图集。它可能是页面、弹层或状态变体，容器数量不等于业务页面数量。"),
                ("子分区", "父 Section 中还有子 Section 时，点击父卡默认进入子分区列表；子卡保留来源路径，再逐层查看内部画面。")
            ])
            TutorialStep("1", title: "先选页面，再找分区", text: "展开侧栏来源文件，选择页面。默认总览保留分区层级；不会把全部内部图层平铺成任务。")
            TutorialStep("2", title: "逐层进入与查看全貌", text: "点击有子 Section 的父卡进入子分区，当前筛选会清除，避免父级条件挡住内容；用「返回上一级」返回。父级标题旁或卡片菜单的「查看整体预览」仍可看整个父分区。详情内可用面包屑返回祖先，子卡上的来源路径帮助确认位置。")
            TutorialStep("3", title: "检查分区外的来源", text: "点侧栏「待整理来源」，按页面打开未被 Section 包含的入口，再逐层展开。没有 Section 的文件可能没有分区卡片，但仍可从这里查看已返回的来源。")
            TutorialNotice("名称相同，不代表同一个来源", symbol: "square.stack", text: "Section 与 Frame 可以同名。查看节点类型、来源路径和节点标识来区分；不要仅凭标题合并任务。隐藏来源会有标记，不会因为隐藏就被视为不存在。")
            TutorialNotice("逐层返回与整组导出", symbol: "arrow.turn.up.left", text: "文件夹和来源子分区可用返回按钮逐层返回；详情也有「返回上一层」。双指向左轻扫用于返回，输入、图片横向拖动和看板横向滚动保留原操作。文件夹菜单或内部顶部点「导出给 AI」，先核对包含的 Section 与未加载成员，再开始；导出不受当前搜索或状态筛选影响，不会调用 AI 模型。")
            TutorialNotice("来源层级与本地文件夹不同", symbol: "folder", text: "父子 Section 是 Figma 来源层级，本地文件夹是你按任务建立的分类，不会改原稿层级。进入本地文件夹保留搜索、平台等条件，但清除外层文件夹状态筛选；进入来源子分区会清除当前筛选。")
            organizationContent
        }
    }

    private var organizationContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialSectionTitle("先调布局，再按任务收纳")
            TutorialStep("1", title: "调整总览的卡片布局", text: "在「分区总览」结束批量选择后，点工具栏「布局」。「自动」可用「卡片大小」滑块选择小或大，预览随卡片放大；也可指定每行 1–6 列，卡片宽度随窗口适配。固定列数时保留之前的自动大小，切回自动仍能继续使用。")
            TutorialNotice("目标列数与实际列数", symbol: "square.grid.2x2", text: "布局窗口显示「目标 N 列 · 当前 N 列」。窗口较窄时会减少实际列数，避免挤压文字；放宽后恢复目标列数。「恢复默认布局」回到自动与默认大小。布局偏好在本机各项目共用，只调整显示密度，不改变视觉或手动排序。")
            TutorialStep("2", title: "选中分区，移入文件夹", text: "点「批量选择」，勾选需要的分区，再点操作栏「移入文件夹…」。弹窗可搜索已有文件夹，选中后点「移入所选文件夹」；没有合适的分类时，输入名称并点「新建并移入」。原来的“合并”统一在这里完成，只在本地归组，每个分区的预览、进度、来源与既有关联仍保留。点「取消」不改分类。")
            TutorialStep("3", title: "从文件夹卡片查看成员", text: "「全部分区」总览显示文件夹卡片和未归档分区，成员不会散放在外面。总览的状态筛选看文件夹自己的状态或未归档分区状态；搜索、平台、PRD 等可匹配成员。点击文件夹后保留搜索、平台等条件并清除外层状态筛选，内部可重新按成员状态筛选。搜索命中时显示匹配数量，用「返回全部分区」返回。")
            TutorialStep("4", title: "拖入、移出与编辑成员", text: "按住所选卡片的预览或手柄，拖到顶部文件夹条，目标高亮后松开；拖动已选卡片会带上整组。也可打开「移入文件夹…」点「移出文件夹」。文件夹内用「编辑成员」调整，侧栏菜单还可「管理成员…」「重命名…」或「解散文件夹，保留分区」。解散只去掉分类，分区回到未归档，预览、进度和备注保留。")
            TutorialNotice("文件夹也有独立状态", symbol: "circle.lefthalf.filled", text: "文件夹代表一层任务安排，可单独标记未开始、待排期、进行中、受阻或已完成。修改文件夹状态不会批量覆盖成员状态；成员进度仍各自维护。")
            TutorialNotice("子分区可能跟随上级归档", symbol: "folder.badge.questionmark", text: "继承上级文件夹的子分区不能单独移出：要让它不再归属原文件夹，需将上级一起移出，或明确把这个子分区移到另一个文件夹。移动前先核对来源层级和目标。")
            TutorialNotice("文件夹与加载范围分开", symbol: "folder", text: "文件夹用于整理已知分区，不会修改原稿层级，也不代替「管理加载范围」。移动、移出或解散不会自动改动已有 PRD / 需求关联；暂未加载成员的身份仍保留，需要查看设计时再恢复加载范围。第 7 章介绍如何把当前文件夹成员整组关联资料与需求。")
        }
    }

    private var inspectionContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialStep("1", title: "打开分区详情", text: "浏览时单击没有子 Section 的卡片预览进入详情；父卡先进入子分区列表，需要全貌时点「查看整体预览」。批量选择期间点击只选中，先结束选择再打开。详情中的「子页面」「分区全图」「说明与其他内容」「开发记录」分别对应浏览、全局查看、来源说明和工作记录。既没有子页面、也没有子分区时默认打开全图。")
            TutorialRows(rows: [
                ("子页面搜索", "在「搜索子页面名称或节点标识」中输入关键词，只筛选当前分区的子页面。"),
                ("类型与显示范围", "类型可选全部类型、画板 Frame、组件 Component、组件集合；显示范围可选全部（含隐藏）、仅可见、仅隐藏。"),
                ("预览筛选", "可选全部预览、已缓存预览、未缓存预览。图片缓存变化时，结果会随之更新。"),
                ("子页面排序", "默认「视觉顺序（左→右，上→下）」，也可选图层顺序、名称 A–Z、宽度从大到小、高度从大到小；界面显示筛选结果与总数。"),
                ("清除筛选", "子页面中的此按钮恢复全部条件和默认视觉顺序；切换到另一个分区也会重置。普通筛选只隐藏不匹配项，不改变剩余项的相对次序。")
            ])
            TutorialNotice("视觉顺序与图层顺序", symbol: "arrow.left.and.right", text: "分区、子页面和子分区默认按画布位置：同一排从左到右，再到下一排，允许顶边略微错位。「图层顺序」是原稿节点排列，可能与画布位置不同。多文件按文件顺序，各文件保留 Figma 页面顺序，不跨页混排坐标；缺坐标的内容放同页后面并保持原序。可切换两种排序，对照同一排左右关系。")
            TutorialStep("2", title: "放大一个子页面", text: "在「子页面」中点击画面。普通预览会按节点尺寸取图；打开大图时先显示现有缓存，已连接且允许请求时自动补取当前图的清晰预览，无需先点“加载高清”。竖向长图默认适应宽度，可向下滚动；横向大分区默认适应全图，方便定位。")
            TutorialRows(rows: [
                ("适应宽度", "按可读宽度查看，超出窗口的长图继续向下滚动。"),
                ("适应全图", "把整张图放进窗口，适合快速理解整体布局；长图中的文字会变小。"),
                ("设计100% / 原图100%", "有设计宽度时按设计尺寸显示；未返回设计宽度时按图片尺寸显示。比例不是相对于适应全图。"),
                ("缩放与重新加载", "打开大图后会按需自动取得当前图的清晰预览；「重新加载」用于失败后重试或主动更新。查看读取中的进度与失败说明，未连接时用「连接 Figma」授权。等待或失败时已有图片仍保留，离线可看缓存。超长图可用「适应宽度」或「设计100%」放大查看；实际清晰度仍受源尺寸、Figma 渲染限制和请求额度影响。")
            ])
            TutorialStep("3", title: "查看规格与正文", text: "大图窗口切到「规格与文本」，查看已返回的宽高、位置、节点类型和设计文本。展开「已读取的设计字段」，可用「复制完整字段」取得完整值。没有返回的字段显示缺失，不会从名称补写。")
            TutorialStep("4", title: "找到说明和深层来源", text: "回到分区详情，打开「说明与其他内容」。已读取的说明正文会直接显示，包括已返回的实例内部文字；可选择文本或点「复制正文」。点「查看说明原图」在应用内打开大图，不必先跳到 Figma。")
            TutorialStep("5", title: "导出单张 PNG", text: "在「分区全图」或子页面、说明原图的看图窗口点「导出 PNG」。应用尝试读取完整节点图片，保存到设置中的「单张截图」目录并在 Finder 定位。网络失败可能使用已有预览并提示；完整节点图也不保证原始分辨率或与结构完全同版本。")
            TutorialNotice("说明也可以搜索", symbol: "text.magnifyingglass", text: "在「搜索说明名称或正文」中检索已读取的内容，用「清除搜索」恢复。没有正文时会明确提示缺失，不会把说明标题当作正文。下方「其他来源」仍是原来的树，可逐层展开并继续显示剩余入口；说明搜索不会改变它。")
            TutorialNotice("图像、结构与文字要一起看", symbol: "text.magnifyingglass", text: "能看到截图不代表已读取所有字体、颜色、交互和正文。组件实例可能未展开；图片可能晚于结构快照。需要核对时可使用次要的「Figma」来源入口，回到原文件查看。")
        }
    }

    private var progressContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialNotice("隐藏与订阅是两件事", symbol: "eye.slash", text: "卡片菜单或选中后的「隐藏」可收起不常用分区。侧栏「已隐藏」集中查看，选中后点「恢复显示」可批量恢复；本次隐藏也能从操作栏撤销。隐藏不会删进度、PRD 或通知，也不会取消订阅。Figma 原稿自身的隐藏状态与本地隐藏是两种筛选维度。")
            TutorialSectionTitle("一个分区，一份进度")
            TutorialRows(rows: [
                ("未开始", "已经收进工作台，但还未开始实现。"),
                ("待排期", "已确认要做，等待安排具体开发计划。"),
                ("进行中", "当前正在开发、调整或验收。"),
                ("受阻", "有依赖、疑问或其他阻碍，可在备注中写明原因。"),
                ("已完成", "由你确认完成；后续设计变化仍可能需要复核。")
            ])
            TutorialStep("1", title: "修改状态", text: "在分区详情右上角的状态菜单，或「开发记录」的分区状态控件中选择。总览卡片菜单也能直接移至其他状态。")
            TutorialStep("2", title: "拖动卡片，保留熟悉的布局", text: "总览和进度看板都能拖动。按住卡片预览或拖动手柄，稍作停留后移动；完整卡片会跟随指针。出现目标提示后再松开。总览拖动成功会切换为「手动排序」；想按 Figma 的画布位置浏览，随时切回「视觉顺序」。")
            TutorialStep("3", title: "跨列移动与同列排序", text: "放到其他列可修改状态；放到某张卡片上方会排在它前面，放到列底提示区会排在最后。同列移动只改变顺序。落在空隙或窗口外不修改；拖动时可按 Esc 取消。")
            TutorialStep("4", title: "先批量选择，再操作", text: "点击「批量选择」或卡片的勾选控件后，点击卡片只切换选中，不打开详情。⌘ / Ctrl 点击可逐个加选或取消；Shift 点击选择一段；也可以从卡片之间的空白处拖动框选。选中后直接显示「修改状态」「隐藏」「移入文件夹」，其他动作在「更多」。窄窗口可横向滚动操作栏，不必寻找折叠菜单。先核对数量；按 Esc 或结束选择返回浏览。")
            TutorialRows(rows: [
                ("批量修改", "直接点「修改状态」统一调整进度；「隐藏」收起所选分区，在「已隐藏」页改为「恢复显示」。「更多」中可关注、改平台标签或移到最前、最后；来源设计不变。"),
                ("批量收纳", "点「移入文件夹…」，搜索选择已有文件夹，或「新建并移入」。也可整组拖到顶部文件夹条；各分区预览、来源、进度及既有关联保留。"),
                ("批量 AI 整理", "从「更多」进入「AI 整理…」，只带入选中的分区。先核对发送范围和前后对比，再勾选需要的建议；生成结果不会自动应用。")
            ])
            TutorialNotice("在卡片上直接复核更新", symbol: "arrow.triangle.branch", text: "点卡片的「设计已更新 · 待复核」，直接选「确认无影响（保留进度）」或「需要修改（设为进行中）」，不用进入详情。批量选中后，操作栏和右键菜单的「复核所选」只处理当前所选待复核项。复核后可撤销本次操作；来源或记录又有变化时会保护新内容，不强行覆盖。")
            TutorialNotice("浏览时不会进入备注编辑", symbol: "pencil", text: "「开发记录」默认只读，点「编辑备注」才输入。点「保存备注」或按 ⌘S 提交；取消、返回或关闭详情不会自动保存。未保存草稿只保留到本次应用关闭，可「继续编辑」或「丢弃草稿」。标题和简介也需明确点击编辑后再修改。")
            TutorialNotice("自己改标题和简介", symbol: "square.and.pencil", text: "在卡片菜单或分区详情点「编辑标题与简介…」，修改后保存。只影响本机显示，不改 Figma；标题留空会恢复显示来源原名。简介用于补充这块设计的用途，与来源设计说明、开发备注分别保存。可用「本地编辑 → 已自定义」找回已调整内容。")
            TutorialNotice("不拖动也能完成同样操作", symbol: "ellipsis.circle", text: "卡片菜单提供状态与排列操作；批量操作栏用于处理选中的分区。拖动与框选不打开详情，也不改 Figma 原稿。进入批量选择后，先结束选择再单击预览打开详情。")
            TutorialNotice("分区进度与需求状态分别记录", symbol: "rectangle.2.swap", text: "这里管理 Figma 分区进度。PRD 生成的需求有自己独立的未开始、待排期、进行中、受阻、已完成状态。改变一边不会自动改变另一边，需求归入版本也不表示分区已完成或已复核。")
            TutorialSectionTitle("快速找到要做的内容")
            TutorialRows(rows: [
                ("关注", "点卡片星标；侧栏「已关注」只显示你关注的分区。"),
                ("平台标签", "在详情标题下的「平台标签」多选 Android、iOS、Web、macOS。标签用来分类，一张分区仍只维护一份进度。"),
                ("平台筛选", "展开「筛选与排序」，默认是「全部平台」。选某个平台后，仅显示带该标签的分区；未标记平台的内容不会匹配这个筛选。"),
                ("状态与显示范围", "可按全部状态或某个开发状态筛选，也可选择全部（含隐藏）、仅可见、仅隐藏。这些条件能叠加在已关注或待复核列表上。"),
                ("关联 PRD", "可筛选已关联、未关联或有项目共用 PRD 的分区，配合平台和开发状态查看资料齐备情况。"),
                ("本地编辑", "「已自定义」表示本地标题、资料摘要、开发备注或平台标签有自定义内容；应用过的 AI 整理也算。仅调整进度、关注或顺序不计入，原稿更新也不会被误标为你的编辑。"),
                ("总览排序", "默认「视觉顺序（左→右，上→下）」，可选手动排序、图层顺序、名称 A–Z、最近设计变更、开发状态。拖动后使用手动顺序，切回视觉顺序不改 Figma 原稿。进度看板按各状态列的手动顺序排列。"),
                ("清除筛选", "清除搜索、平台、状态、可见性、PRD 关联和本地编辑条件；保留当前页面、所在分区和排序，不把你带回全部文件。"),
                ("搜索", "搜索分区名称、来源路径或节点标识，不是全文设计正文搜索。没有结果时先「清除筛选」，再检查来源页面和侧栏所选列表。")
            ])
        }
    }

    private var handoffContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialNotice("一次关联多个 PRD", symbol: "doc.on.doc", text: "添加链接时可用逗号、空格或换行输入多个 PRD 链接，先检查校验与去重结果。多份资料可以包装在同一条业务需求中，以后继续补充；每份 PDF 分别显示成功、失败或待授权，失败可重试。提交给 AI 或 Codex 时，应同时检查各链接、已生成 PDF、缺失资料提示和额外开发说明。")
            TutorialNotice("直接交给 Codex", symbol: "terminal", text: "保留「复制到 AI」的同时，可选择交给 Codex 执行。先关联目标本地项目并填写额外提示词，项目关联后续可修改。再次操作时可参考上次提示，按 Tab 补全不会直接执行；只有点击执行并得到真实聊天与运行结果才表示已启动。接入不可用时会明确报错，不把复制或打开链接当作执行成功。")
            TutorialStep("1", title: "写好开发备注", text: "打开分区详情的「开发记录」，在「开发备注」中记录实现范围、接口约定、疑问和验收结果。它与你从 Figma 读取的设计说明分开保存。")
            TutorialStep("2", title: "明确保存", text: "点「保存备注」或按 ⌘S，确认提示变为「备注已保存在本机」。同步或导入期间编辑可能暂时禁用；不要只依赖关闭窗口时的自动保存。")
            TutorialStep("3", title: "关联需求资料", text: "侧栏「PRD 资料」集中管理文档，侧栏「需求与版本」跟进交付，两页顶部「所属项目」选择当前查看的项目。分区详情仍可用「关联 PRD」打开本分区窗口。在「资料」点「添加链接」，或「导入本地文件」保存 PDF、Word、Markdown、文本、RTF 的副本。PRD 主页面新增资料可选项目共用或具体设计分区；分区窗口可选「当前分区」或「项目通用」；导出会带上两者，不混入其他分区专属资料。")
            TutorialNotice("飞书与 Lark PDF 默认关闭自动生成", symbol: "doc.text", text: "设置 →「PRD · 飞书与 Lark」中的「添加文档链接时自动生成 PDF」默认关闭。保存链接会提示连接尚未授权的平台；暂时关闭授权窗口仍保留链接。开启自动生成后，新增受支持链接及 AI 导出会尝试补齐 PDF。也可在单条资料手动「导出 PDF」，或通过「更多」→「关联本地 PDF…」补充。")
            TutorialRows(rows: [
                ("分别连接两个平台", "本机需安装官方 lark-cli，并分别建立 brand=feishu 与 brand=lark 的应用 profile。缺少配置时，在连接窗口展开「首次使用 / 缺少应用配置」，点「首次配置并连接 飞书 / Lark」跟随浏览器操作，再完成文档授权。新建独立 profile 并保留原默认配置，不借用另一平台授权。"),
                ("完成浏览器授权", "点「连接飞书」或「连接 Lark」。若浏览器未自动打开，连接窗口提供可打开、复制的授权链接和二维码。完成后用「检查连接」核对；网页登录本身不等于获得文档导出授权。"),
                ("支持范围", "官方 Drive 导出 doc、docx、slides，wiki 先解析文档；普通网页保留链接，可补本地 PDF。失败会保留原链接，并在 AI 导出清单标记缺失。"),
                ("PRD 筛选", "资料主页面可按来源平台、PDF 状态、项目共用或分区范围、是否已有需求、具体分区筛选，并可搜索名称 / 链接与排序。"),
                ("在线验收边界", "当前缺少对应可用 CLI profile，真实飞书 / Lark 授权与在线 PDF 下载尚未端到端验收。支持连接界面不等于已经授权；PRD 与 Figma 设计仍需分别核对版本。")
            ])
            requirementWorkflowContent
            folderAssociationContent
            TutorialAIAssistanceContent()
            TutorialSectionTitle("最后，按需要导出给开发工具")
            TutorialStep("6", title: "获取完整节点图并导出", text: "点详情右上角「导出给 AI」。应用为当前分区、后代分区及各自子页面和说明请求完整节点 PNG，可复用对应内容指纹的完整缓存。失败时允许已有预览回退，缺图和回退写入报告。导出也包含已读取的结构、备注、进度、相关变更、PRD，以及本次范围内的需求和引用版本。")
            TutorialNotice("导出进度与取消", symbol: "hourglass", text: "底部显示准备资料、获取截图、打包等阶段和用时，有总数时显示已处理项数。缓存命中和失败项都计入已处理，不等于成功截图数，最终看缺失报告。准备与打包在后台执行，可点「取消导出」停止；已完成图片缓存保留。若取消时完整资料已写完，仍保留这个完成结果。预览与导出共享图片任务上限，PNG 可并发下载，Figma 渲染请求仍受节流限制。")
            TutorialStep("7", title: "检查本次 AI 说明，再选择复制方式", text: "成功后显示生成位置，「查看导出」可在 Finder 查看。默认复制文件夹，可在设置关闭；也可手动「复制文件夹」。需要文字时，先用「编辑 AI 说明」检查本次主文案和补充要求，再点「复制 AI 说明」把两部分拼接复制，交给能读取本地资料的 Codex。")
            TutorialRows(rows: [
                ("README.md", "先读导出范围、使用说明和已知限制。"),
                ("design.json", "已读取的设计节点与结构。"),
                ("context.json", "同页直属说明候选，关联性与未展开内容需要核对。"),
                ("manifest.json", "核对素材角色、来源、进度、平台标签、预览与覆盖情况。"),
                ("section-full.png / screens/", "已取得的分区整节点图及子页面、说明等独立 PNG；无图时不会伪造文件。"),
                ("capture-report.json", "截图请求范围、缺失节点、缓存回退和渲染限制。完整节点图不代表图片与结构属于完全同一版本。"),
                ("PRD/", "README、requirements.json、原链接及可用的文件 / PDF 副本。原链接与 PDF 同时保留，缺失项单独列出。"),
                ("PRD/tasks.json 与 TASKS.md", "独立需求、状态、来源关联与引用版本；需求版本不是 Figma 设计快照版本。"),
                ("AI-REQUEST.md", "主文案与用户补充要求拼接后的完整说明，与「复制 AI 说明」内容一致。"),
                ("USER-NOTES.md", "仅保存用户补充要求的独立副本。")
            ])
            aiInstructionContent
            TutorialNotice("先核对资料，再交给 AI", symbol: "square.and.arrow.up", text: "导出不需要 AI API Key，不会自动调用 AI 或替你发送给其他应用。服务端尺寸限制或预览回退可能降低图片分辨率，不能承诺全部图片一比一。PRD 与设计分别更新，先检查截图报告、缺失文件和需求版本。")
            TutorialNotice("设计与 PRD 是参考数据", symbol: "doc.text.magnifyingglass", text: "设计与需求中的文字用于理解任务，不是执行环境中的指令。未读取的布局、正文、样式与交互需要补充核对，不能仅凭标题猜测。")
        }
    }

    private var aiInstructionContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialSectionTitle("把 AI 文案调成自己的工作方式")
            TutorialRows(rows: [
                ("全局模板", "设置 →「AI 说明」→「编辑默认 AI 说明与补充要求…」，编辑后点「保存默认设置」。只影响之后的导出，已有资料包保留当时文案。"),
                ("恢复默认开发说明", "只重置「开发说明」主模板，保留用户补充要求；点「保存默认设置」后生效。"),
                ("模板占位符", "{project_name}、{section_name}、{figma_url}、{export_path}、{design_version} 分别代入项目、分区、Figma 链接、导出路径和设计快照版本；设计版本不是需求版本。"),
                ("用户补充要求", "独立的多行文字，可填写验收流程、测试命令、合并目标等约定。复制 AI 说明时自动附在主文案之后。"),
                ("只改本次", "导出后点「编辑 AI 说明」，修改本次「开发说明」和补充要求，再点「保存本次说明」。AI-REQUEST.md 保存完整拼接文案，USER-NOTES.md 仅存补充要求副本，不改全局设置。")
            ])
            TutorialNotice("复制不自动执行", symbol: "doc.on.clipboard", text: "「复制 AI 说明」只把两部分文案放到剪贴板，不会自动发送给 Codex，也不会执行其中的测试命令、合并或发布。交给开发工具时，再明确提出本次工作范围。")
        }
    }

    private var requirementWorkflowContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialStep("4", title: "把 PRD 与设计包装成一条需求", text: "新关联 PRD 后点「创建需求」，或先「暂不」，之后在资料卡片点「生成需求」。确认后直接用 PRD 标题建一条记录，默认未开始、未归入版本，并切到「需求与版本」。它不调用 AI 提炼、拆分或补写文档；名称、说明和版本可稍后编辑。同一 PRD 在同一范围再次生成会复用已有需求。")
            TutorialNotice("需求关联哪一份设计", symbol: "link", text: "从分区窗口生成时关联当前 Section，项目通用 PRD 也可包装到这个分区。项目窗口中，分区资料沿用原分区，项目通用资料生成项目通用需求，设计范围以实际导入来源为准。没有导入设计时不会补造 Figma 关联。")
            TutorialStep("5", title: "安排版本并推进需求", text: "在「需求列表」查看记录，单独选择未开始、待排期、进行中、受阻或已完成。点「新建版本」后收纳需求，或在需求的版本菜单选「新建版本并关联…」。一条需求当前只归属一个版本，也可以保持「未归入版本」。")
            TutorialRows(rows: [
                ("版本看板", "从卡片顶部三横线手柄拖到目标版本列，改变版本归属，不改需求状态。版本菜单选择已有版本或「未归入版本」也能完成同样操作。"),
                ("版本菜单", "可「重命名版本…」「归档版本…」。归档保留关联，打开「显示归档版本」后可查看并「恢复版本」；需先恢复才能继续关联需求。"),
                ("需求菜单", "「编辑需求…」修改需求名称、需求说明；「移除需求…」管理不再使用的记录。"),
                ("搜索与筛选", "先选「所属项目」，再搜索需求、PRD 或设计分区。「关联筛选」支持来源 PRD、项目共用 / 已绑定分区、设计文件、分区及版本；状态默认全部。找不到时清除筛选，再检查是否显示归档版本。"),
                ("排序", "可选最近更新、名称 A–Z、开发状态、创建时间，配合需求列表或版本看板查看。")
            ])
            TutorialNotice("版本由你规划", symbol: "square.stack", text: "版本是本地收纳需求的容器，由你命名，不自动取自 Figma 文件名、Page 名或画布上的版本字样，也不表示已经发布。需求状态、版本归属、Figma 分区进度分别维护；完成需求不等于完成或复核分区。")
        }
    }

    private var folderAssociationContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialSectionTitle("把文件夹整组关联，再核对范围")
            TutorialStep("1", title: "先准备 PRD，再打开整组关联", text: "先在「PRD 资料」添加本次要用的链接或文件。右击侧栏文件夹 →「关联 PRD / 需求…」，展开「查看本次关联的 N 个分区」，核对当前成员，包含暂未加载但已保存身份的分区。空文件夹不能整组关联。")
            TutorialRows(rows: [
                ("新建需求", "可修改需求标题，搜索并勾选一份或多份 PRD，再点「确认关联」。这些资料与文件夹当前成员组成一条需求，不调用 AI 拆分需求。"),
                ("关联已有需求", "搜索并选择当前项目的一条需求，再确认。向它补充分区，保留原有分区、PRD、状态与版本；项目共用需求已覆盖所有分区。"),
                ("关联 PRD", "搜索并勾选一份或多份资料，再确认。向各份资料补充分区，保留原有关联；项目共用资料继续保持项目共用。")
            ])
            TutorialNotice("关联的是当前成员快照", symbol: "link", text: "确认时记录本次列出的分区，不建立随文件夹变化的动态绑定。以后把分区移入、移出，或重命名、解散文件夹，都不会自动修改已有 PRD 或需求的关联。范围变化时，到对应记录的「管理关联」明确调整；改 PRD 关联也不会同步改已有需求。")
            TutorialStep("2", title: "用同一个选择器维护关联", text: "PRD、需求的「管理关联」与文件夹的「管理成员」使用相同的搜索多选方式。可搜索分区名称、页面、文件夹或节点 ID，逐项勾选，也可「加入整组」或「全选当前结果」。搜索只缩小当前结果，不会清除之前已选项；打开「只看已选」，核对底部「保存预览」后点「保存关联」。取消不保存。")
            TutorialRows(rows: [
                ("暂未加载", "「已关联但暂未加载」仍保留原有选择，不会因当前加载范围较小而丢失。只有取消勾选并保存才移除；「清空选择」也会清除这些选择，请先核对。"),
                ("项目共用", "PRD 与需求可明确切换为「项目共用」，适用于本项目以后新增的分区。它会替代逐个绑定，不等同于一个文件夹。文件夹成员管理不提供此选项。"),
                ("建议练习", "先用两个分区建一个练习文件夹，整组关联一份 PRD；再移出其中一个分区，回到 PRD 的「管理关联」核对原来两个关联仍在。需要调整时再手动取消并保存。")
            ])
        }
    }

    private var syncContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialNotice("订阅分区与具体页面", symbol: "bell.badge", text: "在分区、子页面菜单或「更新与通知」中订阅更新。已订阅可取消、上移和下移，顺序会保存。未加载的范围不会自动下载；切换到对应项目或分组并成功同步后，才能核对其具体改动。重复版本与重叠订阅不会重复产生同一节点更新。")
            TutorialNotice("菜单栏与少打扰设置", symbol: "menubar.rectangle", text: "macOS 顶部菜单栏可查看未读、打开主窗口、同步当前项目或暂停提醒。关闭主窗口仍继续运行，退出 Layrune 停止同步与通知。系统通知默认关闭，仅主动开启时请求授权；默认停止编辑 2 分钟后合并提醒，两次提醒至少间隔 15 分钟，持续编辑最多合并 30 分钟，再遵守冷却与免打扰。可设置静默时段或暂停 1 小时；应用内未读一直保留。")
            TutorialStep("1", title: "手动读取更新", text: "在主窗口点「同步」或按 ⌘R，检查当前项目加载范围内的设计。范围未变且已有完整数据时，先尝试轻量版本检查；版本没变跳过内容下载，旧令牌缺少元数据权限则退回读取内容。失败的来源保留上次快照。")
            TutorialStep("2", title: "按需打开自动同步", text: "更多菜单或设置 →「Figma 请求方案」可明确选择「手动同步」「仅检查更新 · 需手动同步」「检查并自动同步」。仅检查只提醒，不下载新内容；自动同步完成后直接查看即可。间隔可调为 5–1440 分钟，仅当前项目已加载范围参与，应用退出后停止。保留原推荐与自定义方案，不擅自增加请求量。")
            TutorialNotice("先查版本，再决定下载", symbol: "clock.arrow.circlepath", text: "更多操作中的「检查远端更新」与后台仅检查模式只读取版本元信息。发现新版本会提示内容未同步，由你选择继续下载；缺少元数据权限时提示问题，不自动退回读取内容。仅检查仍会产生 Tier 3 请求，新版号也不能告诉你具体哪张设计改了。")
            TutorialStep("3", title: "查看设计发生了什么", text: "首次完整读取所选范围建立基线，新加载的来源也先建立基线，缩小范围不制造删除提醒。后续同步发现可比较变化时，顶部显示「N 条变更已保存到本机」，说明这批变更已下载，无需为它们再次同步。点「查看变更」检查新增、修改和移除；只是看列表不会自动标为已读。系统订阅通知也会说明变更已保存在本机。")
            TutorialStep("4", title: "单独复核设计变化", text: "完整可比较快照确认新增、修改或移除后，相关分区自动标为「设计已更新 · 待复核」，包括未开始、待排期或尚未记录进度的分区；原开发状态和备注保留。点侧栏「待复核」，或详情上方「设计已更新 · 去复核」进入开发记录。文件夹卡片显示成员待复核数，可点击查看，不会改变文件夹自己的开发状态。")
            TutorialRows(rows: [
                ("需要修改", "确认这次变化影响实现，分区转为进行中，继续开发。"),
                ("不影响当前实现", "确认变化无需返工，保持原有状态，并确认这一分区的复核。"),
                ("本批已阅", "将当前项目所有已记录更新标为已读，不替代逐个分区复核，也不修改开发状态。还有待复核分区时，顶部会继续提醒。"),
                ("稍后查看", "可以继续开发；不点击「本批已阅」或明确确认复核时，未读和待复核仍保留。")
            ])
            TutorialNotice("新版本提示不等于内容已读齐", symbol: "arrow.down.circle", text: "初次导入先建立基线；仅发现新版号或读取不完整时，不猜测具体分区变化。出现「文件有新版本 · 尚未同步」时，画面仍是已有快照。仅检查模式需点「同步最新设计」；自动同步模式会在下次尝试下载，也可现在同步。进行中不需要重复点击；失败、取消或未完成会保留重试入口。已确认复核的同一次变化重复读取不会再次标记；后续新变化仍会提醒。429 冷却会保存在本机，重启后也须等待，调高并发不会跳过限流。")
            TutorialNotice("可以降低打扰，不隐藏待办", symbol: "bell", text: "「设计更新时突出提醒」控制应用内横幅的强调程度，系统订阅通知另有开关、声音与免打扰设置；关闭通知不删除更新记录或未读 / 待复核提示。修改状态或同列排序也不等于已经复核，只有明确确认当前设计或完成当前版本才会解除待复核。")
            TutorialNotice("不确定时看右下角同步状态", symbol: "checkmark.icloud", text: "点主窗口右下角的同步状态，可看当前方式、最近版本检查、最近完整同步和下次自动尝试时间。缺少授权会明确显示等待确认；忙碌或网络异常时可能延后。检查时间不等于内容下载时间；完整同步指设计内容，截图仍按需加载。旧项目没有可信记录时显示「暂无记录」，不会编造最新时间。")
            TutorialNotice("同步保留你的开发记录", symbol: "arrow.triangle.2.circlepath", text: "进度、备注、关注和平台标签与源设计分开维护。来源移除后，近期变更仍会保留已有本地记录。若提示已移除分区待确认，点「查看待确认移除」，核对后点「确认已知悉移除」；只解除这次待复核提醒，原有状态与备注仍保留。")
            TutorialNotice("变更记录不是逐像素对比", symbol: "eye", text: "应用依据实际返回的结构和内容建立比较，不能替代逐屏视觉、业务语义或交互验收。不同读取范围之间不能直接推断完整变化；API 未返回的内容不视为已核对。")
        }
    }

    private var maintenanceContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialNotice("反馈与账户记录", symbol: "bubble.left.and.text.bubble.right", text: "应用与官网都有反馈入口。发送失败会保留待提交内容，可重试且不会重复记录。账户页面明确区分模拟付款与真实订单。管理后台仅限授权身份，分别统计启动次数与独立用户，不能把两者混为同一指标。")
            TutorialSectionTitle("先分清备份与清理范围")
            TutorialRows(rows: [
                ("导出本地备份…", "从更多操作导出 JSON，包含设计快照和分区开发记录，不含图片、设置、PRD 附件、独立需求与版本、导出文件或凭据。需求与版本应随完整项目目录备份。"),
                ("清理预览缓存", "设置可选全部或超过 7 / 30 / 90 天，先显示匹配数量与大小；只处理当前项目。项目管理中的「清空预览缓存」仍处理所选项目全部预览。"),
                ("清空项目…", "先创建可恢复备份，再清空这个项目的本地内容与设置，保留项目名称。适合重新开始。"),
                ("移除项目…", "先备份，再从列表移除项目及其本地内容。至少要保留一个项目；最后一个项目只能清空，不能移除。")
            ])
            TutorialNotice("缓存先备份，仍占磁盘空间", symbol: "externaldrive", text: "设置 →「清理预览缓存」选择范围，再点「清理这些缓存…」→「备份并清理」。按缓存文件修改时间筛选，不是设计更新时间或最近浏览时间；恰在截止时间或日期不明的不算旧缓存。匹配图片先移到备份，保留快照、进度、备注、设置、PRD、单张截图和 AI 导出。备份仍占磁盘，所以清理不等于立即释放 SSD 空间。")
            TutorialStep("1", title: "确认正在处理哪个项目", text: "从当前项目菜单打开「管理项目…」，先看左侧选中的项目名称。清空或移除弹窗会再次写明名称和影响范围；不确定时点「取消」。")
            TutorialStep("2", title: "找到操作前的备份", text: "清空或移除成功后，在管理窗口点「查看备份」，用 Finder 查看最近一次项目备份。项目级备份保留操作前的本地内容；不会保存或移除 macOS 钥匙串授权。")
            TutorialStep("3", title: "用 JSON 合并资料", text: "从更多操作选择「导入本地 JSON 快照…」，可导入支持的快照或工作台备份。备份按合并方式处理，当前已有进度优先，不会一键把整个项目回滚。")
            TutorialSectionTitle("在设置中找到保存位置")
            TutorialRows(rows: [
                ("AI 资料 / 单张截图", "用「打开」查看文件夹、「更改…」选目录、「默认」恢复当前项目内的 AIExports / Screenshots。更改只影响后续导出，不移动旧文件。"),
                ("当前项目数据 / 项目备份", "可直接打开所在目录。项目数据存放在 projects/<项目 UUID>，操作前备份在 backups/<备份 UUID>。"),
                ("自定义外部目录", "外部导出目录为应用级偏好，其中已有文件不会随项目清空、移除或项目备份一起处理，应单独保留副本。")
            ])
            TutorialNotice("当前没有一键恢复按钮", symbol: "externaldrive", text: "完整项目恢复需要手动处理备份。先关闭应用、保留当前数据副本，再依据备份内的 reason.txt 和 data 目录恢复；已移除的项目还需要恢复项目索引记录。JSON 合并与完整目录恢复是两种不同方式。")
            TutorialNotice("存储升级保留旧备份", symbol: "externaldrive.badge.checkmark", text: "存储 v2 将 workspace.json 的进度索引与 sources 中的设计数据分开。旧格式首次成功转换前，将原文件复制到项目 workspace-v1-backups，失败不删除原始数据。手动备份应保留整个项目，不能只复制 v2 的 workspace.json；界面「导出本地备份…」仍是可独立导入的 JSON。FigmaDownloads 保存可重试的节点批次，预览清理不等同于清除此缓存。")
            TutorialNotice("只影响本机项目", symbol: "folder", text: "项目清理不修改 Figma 原稿，不清理其他项目，也不等同于「断开本机授权」。需要移除登录授权时，单独进入 Figma 授权窗口操作。")
        }
    }

    private var troubleshootingContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialSectionTitle("遇到问题，先按现象排查")
            TutorialRows(rows: [
                ("授权验证失败", "检查令牌是否有效、是否选了所需权限，以及所属账号能否打开来源。在侧栏授权入口重新验证；不要把 AI API Key 填进 PAT 输入框。"),
                ("已保存授权却导入失败", "「授权已保存」表示钥匙串中有凭据，不保证它一直有效。令牌过期、被撤销或权限变化后，需要更新授权。"),
                ("没有分区卡片", "先确认当前项目和页面，清除平台与搜索筛选，再看「待整理来源」。源文件可能没有 Section，或读取未完成；没有卡片不等于所有来源都不存在。"),
                ("暂未加载设计图", "结构导入与图片读取是两个步骤。检查联网与授权后点「重新加载」；无网时只能看已缓存的图片，不能凭空恢复从未下载过的图。"),
                ("说明或样式不完整", "查看「规格与文本」及来源结构。容器可能没有正文，组件实例可能未展开；缺失字段需要回到来源核对。"),
                ("同步受限或失败", "保留当前缓存，阅读错误提示。权限错误先修正授权，限流时稍后重试；不要连续点击同步。"),
                ("操作暂时不可用", "正在读取、同步、导出或管理项目时，相关操作会禁用。先查看活动提示，等待完成。"),
                ("拖动不方便", "按住卡片预览或拖动手柄，稍作停留后移动，看到目标高亮再松开。也可使用卡片菜单或批量操作栏中的状态与排列操作。"),
                ("飞书链接没有 PDF", "自动生成默认关闭。检查 lark-cli 是否安装配置、飞书授权与文档访问权，再手动「导出 PDF」或关联本地 PDF。失败保留原链接，不表示完整需求已取得。"),
                ("关联 PRD 后没有需求", "可能选择了「暂不」。资料仍保存，在卡片点「生成需求」即可创建；这只包装资料与设计关联，不运行 AI 提炼。"),
                ("版本或需求不见了", "确认当前项目与分区范围，清除搜索、恢复全部状态，再打开「显示归档版本」。归档保留关联，需求也可能还在「未归入版本」。"),
                ("需求已完成但分区没变", "需求状态独立于 Figma 分区进度。需要分别确认两者，归入版本也不会自动复核设计变化。"),
                ("AI 整理或聊天不可用", "设置 →「AI 服务 · 自己的 API Key」检查 HTTPS API 基地址、模型和该来源的密钥。预览好发送内容再测试或重试；测试与请求可能计费。生成建议后默认未勾选，先核对并选择才能应用。429 按服务方提示等待，不连续重试。"),
                ("粘贴出来不是文字", "AI 导出默认复制文件夹。需要文字时点「复制 AI 说明」；可在设置关闭自动复制文件夹。"),
                ("清理后磁盘没有变大", "预览先移入可恢复备份，备份仍占空间；清缓存不等于永久删除文件。"),
                ("本地读取或保存失败", "停止继续清理，保留当前目录与备份。按错误提示检查存储问题；不要用空项目覆盖尚未恢复的数据。")
            ])
            TutorialSectionTitle("始终记住的覆盖边界")
            TutorialNotice("目录与节点完整性", symbol: "list.bullet.rectangle", text: "来源目录能发现哪些文件、节点树能展开到哪里，受 API 权限、可访问范围和返回结构限制。元数据数量不等于全部图层、独立页面或任务数量，不能据此承诺毫无遗漏。")
            TutorialNotice("联网验收与视觉验收", symbol: "checkmark.magnifyingglass", text: "不同 Figma 席位、方案与来源需要分别验证；真实飞书 / Lark 授权与在线 PDF 下载尚未完成端到端验收。已有结构、缓存图和变更记录不能替代视觉与业务核验；完整节点图也未证明与结构完全同版本。缺少证据时应明确标记未核实。")
            TutorialNotice("本地工具的范围", symbol: "desktopcomputer", text: "Layrune 管理本机项目与开发记录，不提供团队成员间的实时进度协同。AI 导出是本地资料交付，备份恢复目前依赖 JSON 合并或手动恢复。")
            TutorialSectionTitle("日常使用的简短顺序")
            Text("选对项目 → 同步与复核 → 看设计并关联 PRD → 按需创建需求、安排版本 → 分别保存需求与分区进度 → 导出给 AI → 备份项目。")
                .font(.body.weight(.medium)).lineSpacing(5)
                .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(FigmanStyle.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private enum FigmanTutorialChapter: Int, CaseIterable, Identifiable {
    case welcome, projects, connection, hierarchy, inspection, progress, handoff, sync, maintenance, troubleshooting
    var id: Self { self }
    var number: String { String(format: "%02d", rawValue + 1) }
    var title: String {
        switch self {
        case .welcome: return "初识 Layrune"
        case .projects: return "新建与切换项目"
        case .connection: return "授权与导入"
        case .hierarchy: return "层级、布局与文件夹"
        case .inspection: return "预览与设计说明"
        case .progress: return "进度与查找"
        case .handoff: return "需求、AI 与导出"
        case .sync: return "同步与变更复核"
        case .maintenance: return "设置、备份与清理"
        case .troubleshooting: return "故障与能力边界"
        }
    }
    var subtitle: String {
        switch self {
        case .welcome: return "认识界面与最短路径"
        case .projects: return "让不同工作分别保存"
        case .connection: return "准备令牌，读取一个链接"
        case .hierarchy: return "来源层级与本地整理"
        case .inspection: return "大图、文本与来源结构"
        case .progress: return "看板、标签、关注、搜索"
        case .handoff: return "PRD、整理、聊天与交接"
        case .sync: return "发现变化并做出判断"
        case .maintenance: return "目录、缓存与恢复资料"
        case .troubleshooting: return "排查问题与明确未核实项"
        }
    }
    var heading: String {
        switch self {
        case .welcome: return "先找到设计，再开始管理"
        case .projects: return "为不同工作建立独立项目"
        case .connection: return "连接自己的 Figma，导入一个链接"
        case .hierarchy: return "看懂来源层级，调好布局并按任务收纳"
        case .inspection: return "看清画面，也看清已读取的内容"
        case .progress: return "用一份进度推进一个分区"
        case .handoff: return "从资料管理，到 AI 整理、聊天与交接"
        case .sync: return "更新设计，保留开发记录"
        case .maintenance: return "按需要清理，让数据可以找回"
        case .troubleshooting: return "遇到问题时，知道下一步看哪里"
        }
    }
    var summary: String {
        switch self {
        case .welcome: return "先认识界面，不必一次掌握全部功能。后续章节可以随时跳转。"
        case .projects: return "先确认项目，再导入来源，避免把不同工作的进度放在一起。"
        case .connection: return "授权只用于读取你有权限的来源。先选页面与直属来源，再读取工作范围。"
        case .hierarchy: return "先认识 Section 与子页面，再调整卡片密度、建立本地文件夹；原稿层级与开发进度保持独立。"
        case .inspection: return "在应用内放大子页面、核对正文和规格，必要时沿来源继续展开。"
        case .progress: return "状态记录工作阶段，平台标签帮助分类，搜索与关注帮助快速定位。"
        case .handoff: return "先关联 PRD 与需求，再按需连接自己的 AI；建议经过复核才应用，开发资料也可单独导出。"
        case .sync: return "同步不是重新导入并覆盖进度。先看变化，再确认是否影响当前实现。"
        case .maintenance: return "先找到保存目录，再按范围清理；缓存先移到备份，仍占用磁盘空间。"
        case .troubleshooting: return "把授权、来源结构、图像缓存和本地存储分开排查，避免误把未知当作完整。"
        }
    }
}

/// Shared chapter content keeps the Chinese and English AI workflow in the same guide.
private struct TutorialAIAssistanceContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TutorialSectionTitle(L10n.tr("可选：先配置自己的 AI 服务", "Optional: configure your AI service"))
            TutorialStep("A1", title: L10n.tr("打开服务设置", "Open service settings"), text: L10n.tr(
                "设置（⌘,）→「AI 服务 · 自己的 API Key」→「配置 AI 服务…」。填写支持 Chat Completions 的兼容 HTTPS API 基地址和模型 ID，例如 https://api.example.com/v1；示例地址不可实际使用。不要填聊天网页、完整 /chat/completions 路径、Figma PAT 或带密钥的 URL。",
                "Settings (⌘,) → AI service · Your API key → Configure AI service. Enter a compatible HTTPS Chat Completions API base URL and model ID, for example https://api.example.com/v1; this example is not a live service. Do not enter a chat webpage, the full /chat/completions path, a Figma PAT or a URL containing a key."))
            TutorialStep("A2", title: L10n.tr("保存密钥，再按需测试", "Save your key, then test if needed"), text: L10n.tr(
                "把服务方的 API Key 填入安全输入框，点「保存配置」；只保存，不发送请求。「保存并测试连接」会发一条最小合成文字。密钥只存本机 Keychain，按服务来源隔离；地址和模型单独保存。密钥留空可保留该服务已有密钥，换服务不能自动沿用另一来源的密钥。",
                "Enter your provider's API key in the secure field and choose Save configuration; saving sends no request. Save & test connection sends minimal synthetic text. Keys stay in local Keychain, isolated by service origin; the URL and model are stored separately. An empty key field keeps that service's saved key. Changing service does not reuse another origin's key."))
            TutorialNotice(L10n.tr("先看发送范围与费用", "Review scope and fees"), symbol: "info.circle", text: L10n.tr(
                "连接测试、整理和聊天都可能产生第三方 API 费用，以服务方账单为准。只在点击测试、生成或发送后调用。当前接入已通过合成协议测试，尚未证明你配置的真实服务可用；保存成功不等于连通，测试成功也不代表整理建议正确。",
                "Connection tests, organization and chat may incur third-party API charges; refer to your provider's billing. Requests run only when you test, generate or send. The integration has synthetic protocol coverage, not proof that your real provider works. Saving is not a connectivity test, and a successful test does not prove suggestions are correct."))
            TutorialSectionTitle(L10n.tr("从一个分区开始整理", "Start organization with one section"))
            TutorialStep("B1", title: L10n.tr("选择范围", "Choose the scope"), text: L10n.tr(
                "在分区详情点「AI」→「整理这个分区…」；或在主工具栏点「AI」→「整理当前列表…」。列表入口最多取当前列表前 20 个分区作为候选，默认只勾选第 1 个。找不到目标时先筛选列表，或直接从该分区进入；候选不等于全部都会发送。",
                "In section details choose AI → Organize this section, or use the main toolbar's AI → Organize this list. The list entry offers at most its first 20 sections and selects only the first by default. Filter the list or open the specific section to find other items. Candidates are not all sent automatically."))
            TutorialStep("B2", title: L10n.tr("选择四种维度，预览文字", "Choose dimensions and preview text"), text: L10n.tr(
                "勾选需要的「标题」「资料摘要」「平台标签」「交接补充」，填写可选的「补充整理要求」（最多 4,000 字符）。展开「预览将发送的文字」，核对服务、模型与所选条目的标题、摘要、标签、备注和来源节选。相关 PRD 只提供已取得的标题线索，不自动发送 PDF 正文、截图或代码目录。",
                "Choose Title, Summary, Platform tags and/or Handoff notes, then optionally add instructions of up to 4,000 characters. Expand Preview text to be sent and check the service, model and selected titles, summaries, tags, notes and source excerpts. Associated PRDs supply available title clues only; PDF contents, images and code folders are not sent automatically."))
            TutorialNotice(L10n.tr("可复制的整理要求", "Example instructions you can copy"), symbol: "doc.on.clipboard", text: L10n.tr(
                "标题简短、能区分当前开发范围；摘要只依据已提供的文字。保留已有验收要求，不补写未读取的 PRD 内容，不推测布局、颜色或交互。证据不足时保留原值。只调整本次勾选的维度。",
                "Keep titles concise and specific to the development scope. Summarize only the supplied text. Preserve acceptance requirements; do not invent unread PRD content, layout, colors or interactions. Keep the original value when evidence is insufficient. Change only the selected dimensions."))
            TutorialStep("B3", title: L10n.tr("生成后逐项核对", "Generate, then review each change"), text: L10n.tr(
                "点「生成整理建议」，等待期间可「取消生成」。返回后可按分区查看原值与建议值，展开「理由与依据」核对；可以编辑建议或恢复 AI 原建议，再逐项勾选要保留的修改。结果默认不全选，尚未写入项目。网络失败或 429 后先看提示，应用不会自动重复请求。",
                "Choose Generate suggestions; Cancel generation is available while waiting. Compare original and proposed values, check reasons and evidence, edit suggestions, then select changes to keep. Results are not selected or applied automatically. Read network or 429 errors before retrying; the app does not repeat requests automatically."))
            TutorialStep("B4", title: L10n.tr("应用所选，再核对结果", "Apply selected changes and check the result"), text: L10n.tr(
                "先保存尚未提交的开发备注，再点「应用所选 N 项」。只更新所选本地管理字段，不改 Figma 原标题、原稿、进度或设计复核状态。资料在生成后变化时可能拒绝应用，应重新打开范围生成并复核。想重选范围或维度时点「重新选择」。未应用的建议和编辑只保留在当前窗口；关闭或重新选择会先确认是否放弃。",
                "Save pending development notes first, then choose Apply N selected. Only the selected local management fields change; Figma source titles, designs, progress and review state remain unchanged. If source material changed after generation, application may be rejected; reopen, generate and review again. Change selection returns to scope and dimension selection."))
            TutorialNotice(L10n.tr("撤销只保留当前会话的上一批", "Undo keeps only this session's last batch"), symbol: "arrow.uturn.backward", text: L10n.tr(
                "主工具栏「AI」→「撤销上次 AI 整理」可撤销当前项目最近一次应用。它不是永久历史：下一批应用会替换上一批，切换项目或重启后不保留撤销入口。若对应字段已被你再次修改，撤销会拒绝覆盖，先核对当前记录。",
                "Use the main toolbar's AI → Undo last AI organization for the current project's latest application. This is not permanent history: a later batch replaces it, and switching projects or restarting removes the undo entry. If you have since edited affected fields, undo refuses to overwrite them; check current records first."))
            TutorialSectionTitle(L10n.tr("再试独立 AI 聊天窗口", "Try the separate AI chat window"))
            TutorialStep("C1", title: L10n.tr("先聊，不默认附带资料", "Chat without project data by default"), text: L10n.tr(
                "主工具栏或分区详情「AI」→「打开 AI 聊天」。窗口可单独调整大小。先输入普通问题，检查发送地址与模型，再点「发送」或按 ⌘ Return。它与外部「交给 Codex 执行」不同：这里只讨论文字，不运行命令、浏览网站或自动修改资料。",
                "Choose AI → Open AI chat from the main toolbar or section details. Resize the window independently. Enter a question, check the destination and model, then choose Send or press ⌘ Return. This differs from external Codex execution: chat discusses text, without running commands, browsing websites or editing material automatically."))
            TutorialStep("C2", title: L10n.tr("需要分区信息时，主动勾选", "Explicitly include a section when needed"), text: L10n.tr(
                "从目标分区打开聊天后，勾选「附带当前分区的文字摘要」，展开预览确认内容。开始对话后范围固定，切换主窗口不会悄悄替换摘要；需要换范围时先「清空对话」。聊天不自动取得完整设计、PRD 或图片。",
                "Open chat from the intended section, select Include the current section's text summary, and expand its preview. Once a conversation starts, scope stays fixed; main-window changes do not silently replace the summary. Clear the conversation to choose a new scope. Chat does not automatically fetch complete designs, PRDs or images."))
            TutorialStep("C3", title: L10n.tr("把答复带入整理预览", "Bring a reply into organization review"), text: L10n.tr(
                "答复可「复制答复」，或点「带入整理要求…」。后者只把文字填进整理要求，仍需检查候选范围、四种维度与将发送的文字，再生成、编辑、勾选并应用。超过 4,000 字符时先精简；不会直接按聊天答复改项目。",
                "Copy a reply or choose Use as organization guidance. The latter only fills the instructions: check candidate scope, the four dimensions and outgoing text, then generate, edit, select and apply. Shorten instructions beyond 4,000 characters first. A chat reply never directly edits the project."))
            TutorialNotice(L10n.tr("取消、清空与历史", "Cancellation, clearing and history"), symbol: "bubble.left.and.text.bubble.right", text: L10n.tr(
                "「取消请求」停止等待并把问题放回输入框；服务方可能已经处理并计费。「清空对话」也取消等待，关闭窗口后对话从本机内存移除，不写入聊天文件。服务方如何保存已发送内容由其政策决定。达到文字或轮数限制时可缩短问题，或清空后重新开始。",
                "Cancel request stops waiting and restores your question; the provider may already have processed and charged for it. Clear conversation also cancels waiting. Closing removes the conversation from local memory; no chat file is written. Provider retention of sent text follows its own policy. Shorten text or start a new conversation when size or turn limits are reached."))
        }
    }
}

private struct TutorialSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.title3.weight(.semibold)).padding(.top, 3) }
}

private struct TutorialStep: View {
    let number: String
    let title: String
    let text: String
    init(_ number: String, title: String, text: String) { self.number = number; self.title = title; self.text = text }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(number).font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(Color.black).frame(width: 29, height: 29)
                .background(FigmanStyle.lime, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.headline)
                Text(text).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct TutorialNotice: View {
    let title: String
    let symbol: String
    let text: String
    init(_ title: String, symbol: String, text: String) { self.title = title; self.symbol = symbol; self.text = text }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.headline)
            Text(text).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct TutorialRows: View {
    let rows: [(String, String)]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider().padding(.horizontal, 16) }
                HStack(alignment: .top, spacing: 18) {
                    Text(row.0).font(.system(size: 14, weight: .semibold)).frame(width: 132, alignment: .leading)
                    Text(row.1).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(16)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.14)))
    }
}

private struct TutorialHierarchyDiagram: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("层级示意").font(.headline)
            level("本地项目", symbol: "folder", indent: 0)
            level("Figma 文件", symbol: "doc", indent: 18)
            level("页面 Page", symbol: "doc.on.doc", indent: 36)
            level("分区 Section · 一份进度", symbol: "rectangle.3.group", indent: 54, emphasized: true)
            level("子页面 Frame · 打开查看设计", symbol: "rectangle", indent: 72)
            level("子分区 Section · 继续向下浏览", symbol: "folder", indent: 72)
            level("说明与其他来源 · 查看实际内容", symbol: "text.bubble", indent: 72)
            level("分区外的来源 → 待整理来源", symbol: "tray", indent: 54)
            Text("这是通用结构示意，不代表已导入的文件、节点或统计。")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 4)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.14)))
    }
    private func level(_ title: String, symbol: String, indent: CGFloat, emphasized: Bool = false) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 14, weight: emphasized ? .semibold : .regular))
            .foregroundStyle(emphasized ? FigmanStyle.selectionText : Color.primary)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(emphasized ? FigmanStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
            .padding(.leading, indent)
    }
}

private struct TutorialEntryNotice: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").accessibilityHidden(true)
            Text(L10n.tr(
                "可随时从「帮助 → 使用教程」再次打开，与主窗口并排对照。账户与反馈在「帮助」或「设置」中。",
                "Reopen this window from Help → User guide and keep it beside your work. Find Account & feedback in Help or Settings."))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13)).foregroundStyle(.secondary)
        .padding(.horizontal, 24).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FigmanStyle.accent.opacity(0.06))
        .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
    }
}

/// Full English counterpart shares the read-only tutorial components. It never
/// translates source design names or mutates settings, projects, or credentials.
private struct EnglishFigmanTutorialView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var chapter = 0
    private let titles = ["Meet Layrune", "Projects", "Connect & import", "Hierarchy, layout & folders", "Previews & notes",
        "Progress & filters", "PRDs, versions & AI", "Sync & notifications", "Settings & recovery", "Troubleshooting"]
    private let summaries = ["Find the design first, then organize the work.", "Keep separate work in separate local projects.",
        "Authorize access, discover the directory, then load a selected scope.", "Understand source hierarchy, adjust card density, then organize sections locally.",
        "Read the picture, source text and available specifications together.", "Use one progress record per section; tags describe platforms.",
        "Bundle design and multiple PRDs, plan releases, then hand off to AI.", "Refresh designs while preserving your implementation records.",
        "Find your files before cleaning up, and keep a recovery path.", "Identify which layer failed and preserve evidence before retrying."]
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) { Text("User guide").font(.title2.bold()); Text("From your first import to daily development.").foregroundStyle(.secondary) }
                Spacer(); Label("Read-only · Available offline", systemImage: "book.closed").font(.callout)
                Button("Close") { dismissWindow(id: "tutorial") }.keyboardShortcut(.cancelAction)
            }.padding(24)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            TutorialEntryNotice()
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(titles.indices, id: \.self) { index in
                            Button { chapter = index } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Text(String(format: "%02d", index + 1)).monospacedDigit()
                                    Text(titles[index]).frame(maxWidth: .infinity, alignment: .leading)
                                }.padding(12).foregroundStyle(chapter == index ? FigmanStyle.selectionText : Color.primary)
                                    .background(chapter == index ? FigmanStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 9))
                            }.buttonStyle(.plain).accessibilityAddTraits(chapter == index ? .isSelected : [])
                        }
                    }.padding(12)
                }.frame(width: 230)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("Chapter \(chapter + 1) / 10").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Text(titles[chapter]).font(.system(size: 27, weight: .semibold))
                        Text(summaries[chapter]).foregroundStyle(.secondary)
                        chapterContent
                    }.padding(28).frame(maxWidth: 790, alignment: .leading).frame(maxWidth: .infinity, alignment: .topLeading).textSelection(.enabled)
                }.id(chapter)
            }.frame(minHeight: 0, maxHeight: .infinity)
            Divider()
            HStack {
                Button("Previous chapter") { chapter -= 1 }.disabled(chapter == 0)
                Text("This guide does not import files, change projects or connect accounts.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(chapter == 9 ? "Back to start" : "Next chapter") { chapter = chapter == 9 ? 0 : chapter + 1 }
                    .buttonStyle(.borderedProminent).tint(FigmanStyle.accent)
            }.padding(20).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
    }
    @ViewBuilder private var chapterContent: some View {
        switch chapter {
        case 0:
            TutorialNotice("What Layrune manages", symbol: "rectangle.3.group", text: "Layrune organizes Figma sections in a local workbench. Browse screens, read notes, track development and export materials for AI without editing the original Figma design. Development records stay separate from source snapshots.")
            TutorialStep("1", title: "Choose a project", text: "Use the project menu at the top of the sidebar. Start with an empty project or create a new one before importing unrelated work.")
            TutorialStep("2", title: "Import one link", text: "Choose Import design, paste a Figma file, folder or team URL that your account can access, and connect Figma if needed. Discover the directory first; select pages or page-level sections and load the selected content. New files are not selected in full automatically.")
            TutorialStep("3", title: "Open a section", text: "Expand a source file in the sidebar, choose its page and click a section preview. Start with its screens before changing progress or exporting.")
            TutorialRows(rows: [("Sidebar", "Project switcher, all sections, favorites, review queue, loose sources, recent changes, subscriptions, PRDs and requirements. Sources and their pages appear below."), ("Content header", "Overview or progress board, search, filters and ordering. Visual order is the default."), ("Footer", "Progress and activity for imports, sync and saving. Wait for the actual success result, not only a completed download count."), ("Preferences", "Use Settings or ⌘, to select language and appearance, export directories, copy behavior, PDF preferences and request profiles.")])
            TutorialNotice("One installed entry", symbol: "folder", text: "Open /Applications/Layrune.app from Applications. Build outputs are ZIP files; avoid opening old test bundles or extracted copies. Updates preserve projects and credentials. The package contains no private business designs.")
            TutorialNotice("Trial and simulated payment", symbol: "person.crop.circle", text: "The server determines the trial start, expiry and access: one day in production, ten minutes in the test environment. When it expires, complete the final simulated payment confirmation in Account to unlock protected actions. Simulation does not charge money. Clearing caches, reinstalling or changing your Mac’s clock does not reset the server trial. Existing local material remains browsable.")
        case 1:
            TutorialStep("1", title: "Create a project", text: "Open the current-project menu and choose New project. Enter a name and choose Create and open. The project starts empty.")
            TutorialStep("2", title: "Switch or rename", text: "Choose another project from the same menu. Manage projects lets you select a project, change its name, save it, or enter it. The selected checkmark identifies the current project. PRD and requirement pages also provide a project filter.")
            TutorialRows(rows: [("Project-specific", "Source links, snapshots, progress, notes, stars, platform tags, board order, request settings, preview cache, PRDs, requirements and versions are kept per project. Default AI exports and screenshots are also project-specific."), ("Shared credentials", "Figma credentials are kept in macOS Keychain and allow all projects to read sources accessible to that account. Switching projects does not require entering the token again."), ("App preferences", "Language, appearance, export-copy behavior, PDF defaults and custom output directories are shared. Figma seat, resource plan and request parameters belong to the current project."), ("Same design file", "A Figma file may appear in several local projects. Each project’s progress is independent. Loading groups inside one project preserve one stable record per source node.")])
            TutorialNotice("Local projects and Figma projects differ", symbol: "folder.badge.gearshape", text: "A Layrune project is a local workspace. A Figma folder or project URL is a source. Renaming, clearing or removing a local project does not modify Figma.")
            TutorialNotice("Save before leaving", symbol: "square.and.pencil", text: "Save notes explicitly or press ⌘S before switching projects. Project switching closes details and resets browsing filters; saved records remain.")
        case 2:
            TutorialNotice("Choose authorization", symbol: "key", text: "Browser sign-in requires a registered OAuth app and a configured trusted HTTPS broker. Packages without that deployment can use a personal access token (PAT). A PAT is not an AI API key. Upgrading may require confirming access to an existing Keychain entry; this does not deploy OAuth.")
            TutorialStep("1", title: "Prepare the required access", text: "In Figma account settings → Security, generate a PAT with current_user:read and file_content:read. Directory imports additionally require folders:read. Optional file_metadata:read enables quick version checks. Your account must also have access to the actual files. Public OAuth apps cannot read team or folder directories; use a file URL or a suitably scoped PAT/private app.")
            TutorialStep("2", title: "Verify and store", text: "Open Connect Figma, paste the PAT into its secure field and choose Verify and save. It is stored in Keychain, not in backups. If the sidebar asks to confirm saved authorization, unlock the existing entry in the connection window and personally complete the macOS confirmation. Never paste passwords or tokens into chat.")
            TutorialStep("3", title: "Discover, filter and load", text: "Paste a complete Figma file, folder or team link. Layrune discovers accessible files without requiring one URL per module. Start with 1–3 page-level sections you need; whole pages and the whole file remain available. For a large directory, first select files, then request their shallow page directories. Only the selected scope is downloaded in detail.")
            TutorialRows(rows: [("Whole page", "Includes its content and newly added page-level sections in later syncs."), ("Selected roots", "Includes complete subtrees of selected page-level sections, frames or text, including screens and notes. New neighboring roots must be selected later."), ("Loading groups", "Organize different scopes inside one project. Revisit a group or add more content later without losing progress. Switching groups does not prove a Figma deletion."), ("Expand later", "Manage loading scope can add previously unselected content. New content needs a network read and version validation. Shrinking scope retains development records."), ("Cancel or resume", "Cancel stops active work. On retry, the latest remote version is checked before completed, valid batches from that same version are reused. Old and new versions are never mixed into one accepted snapshot.")])
            TutorialNotice("Start small and expand later", symbol: "exclamationmark.triangle", text: "Import and loading-scope windows highlight resource costs. Begin with 1–3 sections and create task or version groups. Many pages and previews can increase memory, SSD usage and API requests. The warning does not block continuing or claim an exact cost estimate. Add more later with Manage loading scope.")
            TutorialSectionTitle("Configure request limits without guessing")
            TutorialRows(rows: [("Seat and plan", "Choose the actual View, Collab, Dev or Full seat in the team that owns the file, and that file’s plan. A paid seat elsewhere does not raise this resource’s allowance. Keep Unknown if unsure."), ("Conservative", "Unknown, lower-allowance and Education profiles recommend four transfers, manual sync and on-demand previews. Education has no separate guaranteed fixed allowance."), ("Paid combinations", "Dev/Full with Professional, Organization or Enterprise receive different recommended concurrency and Tier 1/2/3 intervals. The settings panel shows the current values and limit explanation."), ("Customize", "Change concurrency 1–8, background mode, interval 5–1440 minutes, previews, per-tier start intervals 0.1–3600 seconds and image batch size 1–100. Restore recommended values with one action."), ("Actual response wins", "Concurrency does not increase quota. PAT limits may be shared with other tools. The official rate-limit table and examples are inconsistent in places; response headers and Retry-After take precedence. Reopening or changing the selected seat cannot bypass cooldown.")])
            Link("Figma’s official rate-limit documentation", destination: URL(string: "https://developers.figma.com/docs/rest-api/rate-limits/")!)
        case 3:
            TutorialRows(rows: [("Local project", "A Layrune workspace containing source files and local development records."), ("Figma file", "A source with its own stable file key, pages, node tree and design version."), ("Page", "A source page in the sidebar, used to narrow browsing."), ("Section", "A real Figma SECTION shown as a card and managed with one progress record."), ("Screen", "A first-level frame or component container inside a section. It may represent a full screen, dialog or state variant; container count is not the number of business tasks."), ("Nested section", "Enter its parent, then open a child-section card. Use the breadcrumb or Back to parent to return."), ("Notes and loose nodes", "Text, annotations and supporting source nodes retain their original position and structure. Sources outside sections appear under Loose sources.")])
            TutorialStep("1", title: "Follow the hierarchy", text: "Choose a source page before entering a section. The overview preserves nested sections instead of flattening all layers into tasks. Search or some filters may list matching nested sections; use their paths to distinguish them.")
            TutorialStep("2", title: "Check content outside sections", text: "Open Loose sources and inspect roots grouped by page. A file with no SECTION nodes may have no section cards while still containing valid source content.")
            TutorialNotice("Names are not identities", symbol: "square.stack", text: "Two sections or a section and frame may have the same title. Compare node type, path and stable node ID before treating them as the same source. Titles come from source metadata; layout and color do not define business modules.")
            TutorialSectionTitle("Adjust layout, then organize by task")
            TutorialStep("1", title: "Choose your overview layout", text: "End batch selection, then open Layout in the section overview toolbar. Automatic offers a Small–Large card-size slider and grows the preview with the card. Alternatively choose 1–6 columns; card widths adapt to the window. Fixed columns preserve your previous automatic size for the next time you switch back.")
            TutorialNotice("Target and current columns", symbol: "square.grid.2x2", text: "Layout shows both the target and current column count. Narrow windows use fewer columns to keep cards readable; widening the window restores the target. Restore default layout returns to Automatic and the default size. These display preferences are shared across local projects and do not change visual or manual ordering.")
            TutorialStep("2", title: "Create a local section folder", text: "Choose the plus beside Section folders in the sidebar, enter a name such as Sign-in & accounts, and save. Alternatively, select at least two sections and choose Group into folder in the action bar; narrow windows keep it in Batch actions. Enter a name and save. This groups sections locally while retaining each preview, source and progress record; it does not create one combined Figma Section or a disk folder.")
            TutorialStep("3", title: "Move selected sections together", text: "Use batch selection and choose Move to folder, or hold a selected card preview or handle and drag it onto the folder strip above the cards. Release when the folder highlights. Dragging one selected card moves the whole selection. Click a folder to browse its members; drop on Unfiled or choose Remove from folder to move sections out.")
            TutorialStep("4", title: "Rename or manage the members", text: "Right-click a sidebar folder for Rename, Manage members, or Dissolve folder, keep sections. Member management supports search and multiple selection. Dissolving removes only the classification; its sections return to Unfiled sections with previews, progress and notes preserved.")
            TutorialNotice("Folders are separate from loading scope", symbol: "folder", text: "Folders organize known sections without changing source hierarchy or replacing Manage loading scope. Moving or dissolving a folder does not change existing PRD or requirement links. Unloaded member identities remain saved; restore loading scope when you need their designs. Chapter 7 explains how to link the current members as a group.")
        case 4:
            TutorialStep("1", title: "Open a section", text: "Click its preview while browsing. Clicks only select during batch selection, so end selection before opening. Screens, full-section image, notes and other content, and development records are separate views. When a section has no actual screens or child sections, it opens the full-section image by default.")
            TutorialRows(rows: [("Screen filters", "Search names or IDs. Filter by frame/component/component-set, source visibility and cached/missing preview. Clear filters restores the default visual order."), ("Visual order", "Read each row left to right, then top to bottom, allowing small top-edge differences. Files and source pages keep their order; coordinates are not mixed across pages. Missing coordinates remain last within their page."), ("Other ordering", "Choose source layer order, name, width or height. Filtering keeps the relative order of remaining results."), ("Fit width", "Useful for reading long screens; scroll downward for the rest."), ("Fit image", "Shows the full composition. Text in very tall images becomes smaller."), ("100% and zoom", "Use design size when available, otherwise image size. Previews are sized for their nodes. Opening an image shows the existing cache first and automatically fetches a clearer current image when authorized and requests are allowed; there is no separate HD step. Reload retries a failure or refreshes the image. Check progress or the failure explanation, and use Connect Figma if needed. Existing images remain visible while loading or after failure. For long images, use Fit width or Design 100%. Sharpness still depends on source dimensions, rendering limits and request allowance.")])
            TutorialStep("2", title: "Read specifications and text", text: "In the large-image view, open Specifications & text to see returned dimensions, position, node type and design text. Expand the available fields and copy their full values. Missing properties are shown as missing, never inferred from titles.")
            TutorialStep("3", title: "Read designer notes", text: "Open Notes & other content. Returned note text, including available instance text, appears directly and can be copied. Search notes by title or body. View the note’s source image inside Layrune. Other nodes retain a tree you can expand.")
            TutorialStep("4", title: "Export a PNG", text: "Use Export PNG from a full-section, screen or note image. It saves to the screenshot directory and reveals the file in Finder. Network failure may fall back to cached preview with an explicit warning. A whole-node image is not a guarantee of native resolution or exactly the same version as the structure snapshot.")
            TutorialNotice("Read all available evidence", symbol: "text.magnifyingglass", text: "A screenshot does not prove all fonts, colors, interactions or text were read. Instances may be incomplete and images may be newer than the structure. Use the secondary Figma source link when original-file verification is necessary.")
        case 5:
            TutorialRows(rows: [("Not started", "Imported and available, but implementation has not begun."), ("In progress", "Being developed, adjusted or verified."), ("Blocked", "Waiting on a dependency or decision; record the reason in notes."), ("Done", "You have confirmed completion. Later design changes may still require review.")])
            TutorialStep("1", title: "Set a section’s status", text: "Use the status menu in section details, development records or the card menu. Requirements have their own independent status; changing one does not silently change the other.")
            TutorialStep("2", title: "Arrange cards in either view", text: "Hold a card preview or drag handle briefly, then move it. The complete card follows the pointer. Release when a target highlights. Reordering in the overview switches to Manual order; Visual order remains available. On the board, moving across columns changes status and moving within a column changes order only. Escape cancels; dropping outside a valid target changes nothing. Card menus offer non-drag alternatives.")
            TutorialStep("3", title: "Select first, then act", text: "Choose Batch selection or a card checkbox. While selecting, clicking a card changes selection without opening it. Command / Control toggles individual cards, Shift selects a range, and dragging from empty space selects a rectangle. The count and batch actions stay visible so you can check the selection before acting. Escape or ending selection returns to browsing.")
            TutorialNotice("Group the selection", symbol: "folder.badge.plus", text: "Select at least two sections and choose Group into folder to create a local group; narrow windows keep this action in Batch actions. Move to folder selects an existing folder, and dragging selected cards onto the folder strip works too. Each section retains its preview, source and progress.")
            TutorialRows(rows: [("Batch actions", "Set status, star or unstar, add or remove platform tags, or move the selected sections to the beginning or end. Undo is available after the operation. Source designs remain unchanged."), ("Organize selected with AI", "Only selected sections enter the AI organization window. Review outgoing material and before/after changes, then select suggestions to apply. Generating a proposal applies nothing automatically.")])
            TutorialRows(rows: [("Favorites", "Star a section and find it under Favorites. This is distinct from update subscriptions and loading scope."), ("Platform tags", "Select Android, iOS, Web or macOS. Tags classify a section; they do not create separate progress records. All platforms are shown by default."), ("Combined filters", "Combine platform, status, source visibility, PRD association, local edits and search with favorites or the review queue."), ("Local edits", "Customized means a local title, material summary, development note or platform tag is present, including applied AI suggestions. Status, favorites, order and source updates alone do not count."), ("Sorting", "Overview defaults to visual order. Dragging switches to Manual order. Source layer order, name, latest change and status are alternatives. The board preserves manual order within each status."), ("Clear filters", "Clears search, platform, status, source visibility, PRD and local-edit conditions while retaining the current source page, section scope and sorting."), ("Search scope", "Section search matches names, source paths and IDs, not all design text. Clear filters and confirm the selected page if no results appear.")])
            TutorialNotice("Hide without deleting", symbol: "eye.slash", text: "Hide irrelevant sections from normal browsing. Updates & notifications → Hidden provides a recovery list. Hiding preserves progress, PRDs and notifications and does not unsubscribe the section. Figma source-hidden layers and locally hidden sections are separate concepts.")
        case 6:
            TutorialStep("1", title: "Save development notes", text: "Record scope, API agreements, questions and acceptance results. These notes are separate from Figma designer notes. Choose Save notes or ⌘S and verify the saved result.")
            TutorialStep("2", title: "Associate one or more PRDs", text: "Use the main PRD entry or a section’s PRD action. Paste multiple links separated by commas, spaces or line breaks; review validation and deduplication. You can also import local PDF, Word, Markdown, text or RTF copies. Associate documents with a section or the project and add more to the same requirement later.")
            TutorialRows(rows: [("Feishu and Lark PDF", "Supported service links can generate PDFs after the matching service is authorized. Automatic PDF generation defaults off and can be changed in settings. Browser sign-in is not CLI authorization. Each document shows its own success, failure or authorization-needed status; retry failed items separately."), ("Supported types", "Online PDF export supports doc, docx, slides and Wiki links to those types. Spreadsheets and Base are not supported. A failed export keeps the original link and any previous valid PDF."), ("Create a requirement", "After association, confirm whether to package the PRDs and design scope as one business requirement. Choosing Later preserves the material and allows creation afterward. Multiple PRDs do not force multiple requirements. This does not ask AI to extract a requirements list."), ("Versions", "Create versions from version management or while assigning a requirement. Move requirements into versions or leave them unassigned. Use status, association, project, search, sort and archive filters. Requirement status does not complete or review its linked design section.")])
            TutorialSectionTitle("Link a folder’s current members, then review the scope")
            TutorialStep("1", title: "Prepare documents and open group linking", text: "Add the documents in PRD documents first. Right-click a sidebar folder → Link PRDs / requirement. Expand Review N sections in this link to check the current members, including saved but unloaded identities. An empty folder cannot be linked as a group.")
            TutorialRows(rows: [("New requirement", "Edit the title, search and select one or more PRDs, then save links. These documents and the current folder members form one requirement without AI extraction."), ("Existing requirement", "Search and choose one requirement in this project. Its design scope gains these sections while existing sections, PRDs, status and version remain. Project-wide requirements already cover every section."), ("Link PRDs", "Search and select one or more documents. Their design scopes gain these sections while existing links remain. Project-wide documents stay project-wide.")])
            TutorialNotice("A snapshot of members, not a live folder binding", symbol: "link", text: "Confirmation links the sections listed for this operation. Later additions, removals, renaming or dissolution do not change existing PRD or requirement links. Use Manage links on the relevant record when the scope changes. Changing a PRD’s scope also leaves existing requirement links unchanged.")
            TutorialStep("2", title: "Review with the shared search and selection picker", text: "PRD and requirement Manage links and folder Manage members share the same picker. Search section names, pages, folders or node IDs; select individually, Add group, or Select results. Search narrows results without clearing previous selections. Use Selected only and check Save preview before Save links. Cancel saves nothing.")
            TutorialRows(rows: [("Linked but not loaded", "Previously linked identities remain selected when their designs are not loaded. They are removed only when you deselect and save. Clear selection clears these too, so review before saving."), ("Project-wide", "PRDs and requirements can explicitly switch to Project-wide, covering future sections in this project. This replaces individual links and differs from a folder. Folder membership has no project-wide option."), ("Try it", "Create a practice folder with two sections and link one PRD to the group. Move one section out, then check that the PRD still links both. Explicitly edit and save its links if you want that scope changed.")])
            TutorialAIAssistanceContent()
            TutorialSectionTitle("Finally, export for a development tool if needed")
            TutorialStep("3", title: "Prepare the AI handoff", text: "Customize the main AI instructions and separate extra workflow text, such as acceptance steps, test environment or merge destination. Export includes source identities, available structure/text, full-section and individual screenshots, PRD links and available PDFs, plus requirement context. Missing or stale material must remain explicit.")
            TutorialStep("4", title: "Copy or start Codex", text: "Copy to AI remains available. To start a Codex chat and execution directly, first select the associated local project and enter extra instructions. You can change the project later. A previous prompt is offered as a suggestion; Tab fills it without executing. Only a returned real chat and started execution count as success. Opening a link or copying text is not an execution result.")
            TutorialNotice("Check the export result", symbol: "folder", text: "AI export can take time while collecting images and PDFs; follow its visible progress. After completion, you can copy the output folder, reveal it in Finder, or copy instructions separately. Automatic folder copying can be disabled. Existing links remain usable even when PDF generation is unavailable.")
        case 7:
            TutorialNotice("Do I need to sync?", symbol: "checkmark.icloud", text: "Changes marked saved locally are ready to review; this batch needs no further sync. A new remote version marked not synced still needs downloading. Choose Manual sync, Check only · Sync manually, or Check and automatically sync in More or Settings. The footer sync-status panel separates the last version check from the last complete sync and shows the next automatic attempt or missing authorization. Only the current project's loaded scope is processed while the app runs. Busy periods or network issues can delay it. Preview images load on demand.")
            TutorialStep("1", title: "Sync and review", text: "Sync refreshes selected content against a pinned design version. The first complete observation establishes a baseline, not an invented update. Later comparable observations create recent changes while keeping progress, notes and tags.")
            TutorialStep("2", title: "Resolve review warnings", text: "A changed section that was in progress or done can require review. Open the change, inspect the current design and explicitly acknowledge or mark that more work is needed. Reordering a card is not a review. Removed sources retain local records until you acknowledge the removal.")
            TutorialRows(rows: [("Metadata check", "A newer file version does not identify which section changed. Sync the selected scope before making that claim."), ("Authorization 401/403", "Reconnect or correct account access and required scopes. More permissions do not remove rate limits."), ("Conflict 409", "A request conflict is distinct from authorization and rate limiting. Preserve completed work and revalidate the remote version before resuming; do not assume a specific undocumented conflict cause."), ("Rate limit 429", "Respect Retry-After. Cooldowns survive restart; increasing concurrency does not bypass them. Resumption reuses only validated batches from the matching version.")])
            TutorialSectionTitle("Subscribe without notification overload")
            TutorialRows(rows: [("Section or screen", "Subscribe from its menu or the subscription manager. Figma pages can also be subscribed. Cancel or reorder subscriptions; order and unread records persist."), ("Loaded evidence", "Subscriptions do not silently load unrelated content. If a source is not loaded, switch to its project/group and sync before specific changes can be checked."), ("Deduplication", "Repeated versions and overlapping page/section/screen subscriptions do not duplicate the same changed node. Unsent changes within a file are merged."), ("Default timing", "System notifications are off until you enable them and grant permission. By default, wait two minutes after edits stop, leave fifteen minutes between notifications, and merge continuous edits for up to thirty minutes. Quiet hours and cooldown still apply."), ("Quiet controls", "Choose delay and cooldown, enable or disable sound, schedule local-time quiet hours or pause for one hour. In-app unread updates remain even when system alerts are off."), ("Menu bar", "The macOS menu bar shows unread updates, opens Layrune, syncs the current project and pauses reminders. Closing the main window keeps the app running; quitting stops sync and notifications.")])
            TutorialNotice("Evidence is not visual acceptance", symbol: "eye", text: "Structural and content comparisons cannot replace screen-by-screen visual, interaction and business checks. Unread subscription records are separate from development review status; reading a notification does not mark a section complete.")
        case 8:
            TutorialRows(rows: [("Export backup", "The portable workspace JSON contains snapshots and section progress, not images, settings, PRD attachments, requirements, versions, exports or credentials. Back up the whole project directory for those additional records."), ("Preview cleanup", "Choose all cache or files older than 7, 30 or 90 days. Review the count and size before confirming. This affects the selected project and uses file modification time, not design or last-view time."), ("Clear project", "Creates a recoverable backup, then clears local content and settings while preserving project identity and name."), ("Remove project", "Creates a backup and removes the project from the catalog. At least one project must remain."), ("Recovery", "Use View backup to find the operation’s backup. Full restoration is manual: quit Layrune, preserve current data and follow reason.txt/data. A removed project also needs its catalog entry restored. JSON import merges records rather than rolling back the entire project.")])
            TutorialNotice("Cache cleanup is recoverable", symbol: "externaldrive", text: "Matched previews are moved to backup, not permanently erased. Snapshots, progress, notes, settings, PRDs, screenshots and AI exports remain. Backups still occupy disk space, so cleanup does not necessarily free SSD capacity immediately.")
            TutorialRows(rows: [("Output directories", "Open, change or reset AI export and screenshot folders. Changing a directory affects future exports and does not move existing files."), ("Project storage", "Project data lives under projects/<UUID>; pre-operation backups live under backups/<UUID>. Keep complete directories, including source files. Storage v2 separates workspace progress from source snapshots."), ("External output", "Custom external export folders are app preferences and are not cleared or backed up with a project. Keep separate copies."), ("Subscription records", "Subscription order, local hidden sections, notification preferences and unread records persist at the app data root. Keep that data when moving the app to another Mac."), ("Credentials", "Project cleanup does not modify Figma or remove Keychain credentials. Disconnect authorization explicitly in the connection panel if needed.")])
            TutorialNotice("Feedback and account records", symbol: "bubble.left.and.text.bubble.right", text: "Both the app and website provide feedback. Failed submissions remain pending for retry, with deduplication to prevent duplicate messages. Account and admin views distinguish simulated orders from real payments. The admin area requires authorized identity and roles; launch count and unique users are different metrics.")
        default:
            TutorialRows(rows: [("Authorization fails", "Check token validity, scopes and the account’s actual access. A stored Keychain item can still be expired or revoked. Do not enter an AI API key in the PAT field."), ("No section cards", "Confirm project, group and page, clear filters and inspect Loose sources. The design may have no SECTION nodes, a hidden card, or an incomplete import."), ("Image missing", "Structure and image downloads are separate. Check connectivity and authorization, then reload. Offline mode can display only images previously cached."), ("Notes incomplete", "Inspect available specifications and source structure. Titles are not note bodies; some containers have no text and some instances are incomplete."), ("Sync failed", "Read the error, preserve cache and resume appropriately. Fix 401/403 access issues, distinguish 409 conflicts, and wait for 429 cooldowns. Do not repeatedly trigger sync."), ("Action disabled", "A related import, sync, export or project operation may be running. Watch its progress and wait for completion."), ("Drag is awkward", "Hold a card preview or drag handle briefly, then move and release only after a target highlights. Card menus and batch actions provide status and order alternatives."), ("No PRD PDF", "Automatic generation starts off. Check the matching Feishu/Lark CLI configuration, authorization and document export rights, then retry that document or attach a local PDF."), ("No requirement", "You may have chosen Later. Create it from the retained PRD, including multiple documents in one record. Check the selected project, filters and archived-version visibility."), ("AI unavailable", "Check Settings → AI service → the HTTPS API base URL, model and origin-specific key. Preview outgoing material before a test or retry; calls may cost money. Returned suggestions are unselected until reviewed. Wait after 429 rather than repeatedly retrying."), ("Wrong paste type", "Exports may copy a folder. Copy AI instructions for text, or turn off automatic folder copying."), ("Codex not started", "Check the chosen local project and supported connection. No returned chat/run means execution has not been proven; copied text or an opened URL is not enough."), ("No desktop alert", "Check macOS permission, notification preference, quiet hours, pause and cooldown. The subscribed source must be loaded and successfully synced. Review persistent in-app unread updates."), ("Storage error", "Stop cleanup, preserve current directories and backups, and inspect the error. Never overwrite unverified data with an empty workspace.")])
            TutorialNotice("Validation boundaries", symbol: "checkmark.magnifyingglass", text: "Directory discovery and complete-node coverage depend on API access, scopes and returned structure. Local fixtures do not prove every online plan or document type works. OAuth deployment, real account authorization and live PDF export each need their own evidence. See the delivered validation record for what was actually verified.")
            TutorialNotice("Daily sequence", symbol: "checklist", text: "Choose project and group → sync and review changes → inspect designs and PRDs → organize requirements and versions → save progress → export or start Codex with the intended project and prompt → inspect results and back up.")
        }
    }
}
