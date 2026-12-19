// ============================================================================
// GuideKnowledgeService.swift
// ============================================================================
// ETOS LLM Studio
//
// 小而稳定的内置文档索引。全文搜索在 actor 中执行，不进入 SwiftUI 渲染链路。
// ============================================================================

import Foundation

public struct GuideDocument: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let keywords: [String]
    public let content: String

    public init(id: String, title: String, keywords: [String], content: String) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.content = content
    }
}

public actor GuideKnowledgeService {
    public static let shared = GuideKnowledgeService()

    private let documents: [GuideDocument]
    private let documentsByID: [String: GuideDocument]

    public init(documents: [GuideDocument] = GuideDocumentCatalog.documents) {
        self.documents = documents
        self.documentsByID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
    }

    public func search(_ query: String, limit: Int = 6) -> [GuideDocumentReference] {
        let terms = query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }

        return documents
            .compactMap { document -> (GuideDocument, Int)? in
                let title = document.title.lowercased()
                let keywords = document.keywords.joined(separator: " ").lowercased()
                let body = document.content.lowercased()
                let score = terms.reduce(into: 0) { result, term in
                    if title.contains(term) { result += 8 }
                    // 专属词应优先于“备份”等泛化词的反向匹配，避免相关页面抢占直接命中。
                    if document.keywords.contains(where: { $0.lowercased() == term }) { result += 12 }
                    else if keywords.contains(term) { result += 4 }
                    // 中文常整句输入，不能只用空格分词后拿整句匹配文档。
                    else if document.keywords.contains(where: { keyword in
                        keyword.count >= 2 && term.contains(keyword.lowercased())
                    }) { result += 4 }
                    if body.contains(term) { result += 1 }
                }
                return score > 0 ? (document, score) : nil
            }
            .sorted {
                if $0.1 == $1.1 { return $0.0.id < $1.0.id }
                return $0.1 > $1.1
            }
            .prefix(max(1, limit))
            .map { GuideDocumentReference(id: $0.0.id, title: $0.0.title) }
    }

    public func document(id: String) -> GuideDocument? {
        documentsByID[id]
    }
}

public enum GuideDocumentCatalog {
    public static let documents: [GuideDocument] = GuideBeginnerKnowledge.documents + [
        BatchGuideSupport.document(),
        GuideMacWorkspaceKnowledge.document(),
        GuideContextCompressionKnowledge.document(),
        GuideChatQuickActionsKnowledge.document(),
        GuideAdaptiveLayoutKnowledge.document(),
        GuideChatAvatarKnowledge.document(),
        GuideDataImportKnowledge.document(),
        ProviderBalanceKnowledge.document,
        GuideRemoteAccessKnowledge.document(),
        GuideDocument(
            id: "announcement-translation", title: "公告翻译",
            keywords: ["公告", "通知", "公告翻译", "AI 翻译", "原文", "看不懂公告", "切换原文", "announcement translation"],
            content: """
            阅读系统公告时，如果公告语言与你的阅读语言不一致，可以点页面里的「AI 翻译」，直接用当前选中的聊天模型把标题和正文译成你的语言。如果你在软件里手动指定了界面语言，就会译成该语言；如果设为跟随系统，则译成系统首选语言（就算软件本身还没提供这种界面语言也能正常翻译）。简体中文与繁体中文会分开识别；没有语言标记的公告会先在设备上自动判断，判断不出时也可以手动点翻译。

            翻译完成后，可以在同一页随时切换「原文」和「译文」，不用重新请求模型。如果因为还没选聊天模型或网络中断导致翻译失败，原文依然可以照常阅读，连好模型后再试即可。使用助手在此页面只能看到是否提供翻译按钮、当前展示的是原文还是译文，不会替你发起翻译。

            Open an announcement and tap Translate with AI to translate its title and body with your selected chat model. It translates into your chosen app language, or your system's preferred language when following the system. Once translated, you can switch between the original text and the translation anytime on the same page.
            """
        ),
        GuideDocument(
            id: "mac-app-information", title: "Mac 应用信息、更新与日志",
            keywords: ["Mac", "关于", "公告", "更新", "Commit", "官方数据", "日志", "同步", "查版本号", "检查更新", "请求日志"],
            content: """
            在 Mac 上打开「设置 → 通用 → 关于」，可以查看软件版本号、Git 提交号（Commit）、开发者与社群入口、使用文档、隐私政策和开源协议。点进「检查更新」可以开关自动检查与 AI 更新摘要、手动刷新、清理本地更新缓存，也能查看每次代码提交的详细说明和链接（生成 AI 更新摘要会调用当前选中的聊天模型）。系统公告会自动筛选与 macOS 相关的内容，读完可设为不再提示；点开通知里的更新、反馈等提醒也会进入对应页面。

            「同步官方数据」用来拉取官方维护的提供商与模型预设列表。点开后会先生成一份变更预览，列出将要新增、更新或移除的模型，并清楚标明你本机已填好的 API Key、独立代理和模型启用开关是否保留。确认预览无误并在弹窗里手动点确认后，软件才会真正下载并更新配置；若预览存在异常项则无法确认。

            「应用日志」用于排查运行与接口问题，按日期和每次启动运行分组。点进某次运行后，可按用户/开发者视图、日志级别、分类、关键词或「仅看配置变更」筛选，点开单条记录可分页查看完整内容并复制。「记录 API 请求日志」和「记录请求明文消息」是两个分开的开关，建议只在排查接口报错时临时打开明文消息记录。删除某天日志、某次运行记录或清空全部日志都需要在弹窗中手动确认，删除后无法恢复。

            为了保护隐私，使用助手在这些页面只能看到开关状态、筛选条件和记录条数，读不到日志正文、接口请求内容、API Key 或反馈详情，也不能替你执行官方数据同步或删除日志。系统文件保存窗口和外部网页不属于软件配置页。

            On macOS, Settings → General → About gives you update checks, announcements, official preset synchronization, and local logs. Syncing official data shows a change preview first and only applies after your confirmation. Log entries, request payloads, API keys, and feedback contents stay private and are never readable by the guide assistant. Deleting logs cannot be undone and always requires confirmation.
            """
        ),
        GuideDocument(
            id: "mac-image-gallery", title: "Mac 会话图片相册",
            keywords: ["图片", "相册", "导出", "删除", "Mac", "保存原图", "生成的图片", "gallery"],
            content: """
            在 Mac 上打开「设置 → 拓展功能 → 图片相册」，可以集中查看当前聊天会话里 AI 生成并保存在本机的图片。点击缩略图可以放大预览；需要存到电脑其他文件夹时，点导出并在系统保存窗口里选择位置，就会直接保存未压缩的原始图片文件。切换到别的聊天会话后，相册也会跟着切换到新会话。

            删除图片需要在确认弹窗里手动同意。删除后会自动更新对应聊天消息里的图片记录；如果同一张图片还被其他聊天会话引用，底层文件会保留下来，不会误删别的对话里的图。AI 正在生成回复或软件正在恢复备份期间，暂时不能删除图片。使用助手在此页面只能看到图片数量和导出状态，看不到图片画面、提示词或本机文件路径，也不会替你导出或删除图片。

            On macOS, open Settings → Extensions → Image Gallery to browse images generated by the assistant in the current chat. Click a thumbnail to preview it, or export the original file through the system save dialog. Deleting an image requires confirmation and keeps the underlying file if another chat still uses it. The guide assistant only sees image counts and status, never your images, prompts, or file paths.
            """
        ),
        GuideDocument(
            id: "message-tool-call-editing",
            title: "消息工具调用 JSON 编辑",
            keywords: ["工具调用", "JSON", "编辑消息", "参数", "arguments", "result", "空消息", "改工具记录", "手动补工具调用"],
            content: """
            进阶调试或整理对话历史时，可以直接查看和修改助手消息、工具结果消息里的工具调用（Tool Call）JSON 数据，也可以给还没有正文的空助手消息手动补上工具调用。iPhone 与 Apple Watch 长按目标消息，点「更多 → 编辑消息 → 工具调用 JSON」进入；Mac 在消息上点右键选「编辑」即可找到。点编辑器顶部的「编辑说明 → 进一步了解…」可以打开独立说明页查看完整格式示例（Apple Watch 也可在说明页里呼出使用助手提问）。

            填写格式与联动规则：
            1. 助手消息支持从空数组 `[]` 开始点「添加工具调用」生成带唯一 `id` 的模板，也可以填 `[]` 清空所有调用；单条工具结果消息只能关联一个调用，需要多个调用时请在助手消息里添加。消息正文或思考内容为空也不会影响保存。
            2. 每条调用必须填写 `toolName`（工具名称）；`arguments` 填写 JSON 对象（或包含 JSON 对象的字符串）；`result` 为结果字符串，`resultDisposition` 可选 `completed`、`failed` 或 `rejected`，`providerSpecificFields` 用于保留服务商专有附加字段。写了不支持的字段、重复 `id`、错误类型或无效 JSON 时，页面会提示原因并阻止保存。
            3. 保持原有的调用 `id` 不变，就能维持助手消息与工具结果消息之间的配对关系：修改助手调用里的结果或删掉某条调用，同一轮对应的工具结果消息也会同步更新或移除，手动补上的新结果则会加入对话历史；反过来编辑工具结果消息的正文，也会同步回对应的助手调用。修改保存后，后续对话会按新内容发送，不再沿用编辑前的旧响应缓存。

            保存与隐私提醒：修改或新增工具调用只会改动聊天记录，**不会真正触发运行任何工具**。从 JSON 编辑子页返回上一级时还只是草稿，必须回到外层的消息编辑页点击原生「保存」按钮才会真正写入（点取消则丢弃修改；如果编辑期间这条消息或会话正好有新变动，软件会提示重新打开再改，避免覆盖新消息）。由于消息正文和工具参数里可能带有私人信息或密钥，使用助手在此页面读不到任何消息内容、思考过程或 JSON 字段，也不提供代改工具，只为你讲解写法规则和排错思路。
            """
        ),
        GuideDocument(
            id: "inline-html-actions",
            title: "内联 HTML 的复制与导出",
            keywords: ["HTML", "酒馆", "Widget", "app_show_widget", "PNG", "复制代码", "纯文本", "下载", "网页卡片", "保存小剧场图片", "导出网页"],
            content: """
            当聊天消息里显示了酒馆角色卡的 HTML 界面（如状态栏、互动小剧场）或内置网页卡片（`app_show_widget`）时，可以把它的源码、可见文字、网页文件或当前画面图片提取出来。iPhone 与 Apple Watch 长按带卡片的消息，选「更多 → 内联内容」再挑要操作的卡片；网页卡片右上角的「…」按钮、Apple Watch 全屏网页右上角，以及 Mac 网页卡片的内联菜单也都能直接打开这些操作。

            \(NSLocalizedString("widget.guide.versions", value: "Each Widget has an ID and a version. Ask the assistant to edit a specific part or rewrite the whole Widget. Earlier cards keep their own source and can still be exported. The assistant can list Widgets on the current branch or read their latest source by line range. On iPhone or Mac, open a card in a floating window to follow edits while chatting. Switching response branches updates the window to the version on that branch. Apple Watch opens the selected card full screen.", comment: "向导中的卡片版本与悬浮说明"))

            四种操作各自干什么：
            1. 查看与复制代码：拿到模型或角色卡生成的原始 HTML 代码，不会混入软件内部附加的适配脚本。
            2. 复制可见纯文本：只提取当前网页画面上看得见的文字（包含你在卡片里点按互动后的最新文字），不会把隐藏文字、CSS 样式或 JS 脚本源码一起拷出来。由于 Apple Watch 没有系统剪贴板，点复制会把文字直接填进聊天输入框。
            3. 下载 HTML：导出成带样式和脚本的独立网页文件；若网页引用了在线图片或字体，在外部浏览器打开时仍需联网，而依赖本软件内部工具接口的按钮无法在外部浏览器里运行。
            4. 导出 PNG：把当前网页渲染好的画面存成图片，不会重新执行一次工具。iPhone 截取整张内联画布；Apple Watch 保存当前可见区域（如果手表上还没点开过这张网页，操作页会先加载预览，等画面出来后再点导出或复制文字）。

            点「保存或分享文件」后会调起系统分享菜单，可存到系统相册、「文件」或发给其他应用，整个过程不会改动原聊天消息。使用助手在此页面看不到网页代码、聊天内容或保存路径，也不会替你运行网页脚本、复制或导出文件。
            """
        ),
        GuideDocument(
            id: "feedback-assistant",
            title: "反馈助手与关联提交",
            keywords: ["反馈", "工单", "开发者回复", "Markdown", "关联提交", "Commit", "通知", "设备留言", "私密回答", "提建议", "报告问题", "提交反馈", "哪里报错"],
            content: """
            遇到软件报错或有改进点子时，不用专门去 GitHub 注册账号，直接打开「设置 → 拓展功能 → 反馈助手」（iPhone、Apple Watch 和 Mac 入口相同，点顶部的介绍卡「进一步了解…」可阅读简明指南）就能提交反馈工单。

            怎么写反馈最省心：
            点「新建反馈」，选好类型，用自己的话把刚才点了哪里、看到了什么现象写下来就能提交。标题留空时会自动取描述第一行；想补充复现步骤可以展开选填栏。**请不要在反馈里贴入 API Key、密码或个人联系方式。** 如果一时不知道怎么把问题讲清楚，可以点页面上的「让助手帮我理清描述」（只有你主动点这个按钮，或直接在助手聊天框里告诉它，助手才会看到你写的内容），助手会通过 `propose_feedback_draft` 给你一份整理好的草稿预览，你确认后只会填回本机表单且支持撤销，最后仍由你亲自检查并点击「提交」。

            怎么看处理进度、关联提交与设备留言：
            1. 我的反馈与评论：提交后在「我的反馈」里查看工单状态和开发者回复，正文与评论都支持 Markdown 标题、列表、加粗、链接和代码块。在 Mac 上删除工单只会移除本机记录，不会关闭远端工单。
            2. 关联提交（Commit）：当开发者在修复代码的提交说明里引用了你的工单号（例如 `#133`），这条代码提交会自动出现在工单动态里，并在你启动软件或手动刷新工单时发本地通知提醒你（需允许系统通知权限，同一条提交只提醒一次；已关闭的工单启动时不再自动刷新，仍可手动刷新）。注意：有关联代码提交代表正在推进修复，实际是否已上线请以工单状态和后续正式发版为准。
            3. 设备留言：提交反馈时会附带当前安装随机生成的匿名编号（不含个人身份信息，也不跨设备同步；重装或清空本地数据后会换新编号）。如果开发者需要补充了解细节，可能会向这台设备发送一条私密留言，每次启动软件最多弹出一条，你可以回答单选/多选/文字问题、选「稍后处理」或「不再回答」。留言与回答只经过反馈服务器，不会公开到 GitHub，也不会发给任何聊天模型或使用助手。

            隐私边界：除你主动点击「让助手帮我理清描述」外，使用助手在反馈各页面只能看到工单数量、编号、处理状态和输入框是否已填等表面信息，读不到工单正文、评论内容、设备留言、回答或工单凭据，也无法替你提交、修改或删除工单。

            Use Feedback Assistant under Settings → Extensions on iOS, watchOS, and macOS to report bugs or share suggestions, follow developer replies, and see linked Git commits. Deleting a ticket on Mac only removes the local entry without closing the remote ticket. Ticket bodies, private device messages, and credentials remain private—the guide assistant cannot read them or submit feedback on your behalf.
            """
        ),
        GuideDocument(
            id: "settings-app-icon",
            title: "主屏幕图标与快捷指令",
            keywords: ["主屏幕图标", "自定义图标", "图标图片", "图标", "快捷指令", "裁切", "PNG", "换桌面图标", "换App图标"],
            content: """
            在 iPhone 和 iPad 上，可以配合系统「快捷指令」把喜欢的照片做成主屏幕上的自定义图标来启动 ETOS LLM Studio（Apple Watch 和 Mac 不提供此功能）。入口位于「设置 → 背景与视觉 → 界面与交互 → 全局外观 → 主屏幕图标」。

            四步设置方法：
            1. 在「主屏幕图标」页从相册选一张图，缩放拖动裁好构图后，把生成的 PNG 图标导出到系统「文件」。
            2. 点「前往快捷指令创建」打开系统「快捷指令」App 的新建页面（这里只会打开空白编辑器，动作需手动添加）。
            3. 搜索并添加「打开 App」动作，点击蓝字把目标设为 `ETOS LLM Studio`（**注意一定要用「打开 App」，不要用「打开 URL」**，否则每次点图标会先跳去浏览器中转）。
            4. 点顶部的快捷指令名称菜单（或右上角详情）选「添加到主屏幕」，点左侧小图标选「选取文件」挑刚才保存的 PNG（也可直接选相册照片），填好桌面名称后点「添加」即可。

            常见注意事项：
            这种方式添加的是快捷启动入口，不会替换系统原装图标，所以新图标上没有未读通知角标，也没有长按快捷菜单；你可以长按原装图标选「从主屏幕移除」（它会安全留在最右侧的 App 资源库里）。点开时顶部是否闪过提示横幅由当前 iOS 版本决定。如果你早先安装过旧版生成的图标「描述文件」，升级后不会自动清理，可前往系统「设置 → 通用 → VPN 与设备管理」找到对应的 ETOS 描述文件手动移除。使用助手在此页面读不到你的照片或保存路径，也不会替你导出文件或操作快捷指令。
            """
        ),
        GuideDocument(
            id: "guide-overview",
            title: "使用助手与隐私边界",
            keywords: ["向导", "浮球", "隐私", "上下文", "清空", "API Key", "使用助手", "软件向导", "跳转", "导航", "怎么问助手", "悬浮球"],
            content: """
            设置页面默认开启使用助手。你可以在设置与配置页面打开它，询问整个 App 的功能和操作路径，看不懂某个选项时让它用白话讲清楚，或者直接说你想怎么改，让它帮你列好修改方案。想找别的功能却不知道在哪一层菜单时，告诉它你想做什么，它会给你一个跳转按钮，点一下就能直接打开对应页面接着问。

            三端怎么打开与切换回答模型：
            1. iPhone / iPad：开启「在设置页面显示向导」后，设置页会出现可随意拖动的向导按钮，点一下即可提问。
            2. Apple Watch：开启后，在支持助手的设置页点右上角「…」打开操作菜单，选「询问当前页面」（该页原本的保存、添加、删除等右上角操作也收纳在同一个菜单里，关闭向导开关后原有操作依然保留；返回和取消仍在左上角）。手表对话列表最上方就是输入框与发送按钮，点「回答模型」可进入独立模型选择页切换。
            3. Mac：在设置窗口或配置页中打开助手侧栏或面板即可交流。
            4. 回答模型线路：内置免费向导始终可用，哪怕你还没配好任何 API Key 也能随时提问；如果你自己配好了支持「工具调用」能力的聊天模型，也可以切过去用自己的模型。两条线路不会悄悄自动切换——万一你选的模型请求失败，界面上会提供按钮让你选择是否改用内置免费向导重试。

            怎么安全改设置与保护隐私：
            1. 敏感凭据绝不外发：你已经保存的 API Key、密码和访问令牌永远只显示为隐藏状态，不会发给助手模型；只有你主动提供新密钥时，它才能帮你生成填入方案。
            2. 任何改动都要你确认：助手不能自己在后台偷偷改配置。它提出的修改都会先弹出原生确认预览卡片，等你点确认后才应用（部分编辑页改的是当前草稿，确认后还需点页面上的「保存」；刚应用完的修改也支持撤销）。一旦你离开或切换了页面，之前页面的待确认方案会自动作废，不会误改新页面。
            3. 记录只留本机：使用助手会在本机保留上一段问答，重开 App 可以接着聊，点「清空」则会连同本机记录一并删掉；这些问答不会混进你的主聊天列表，也不会通过 iCloud 同步到其他设备。重启 App 后，之前没点确认的修改预览或撤销记录会自动清空，不会自己接着执行。
            """
        ),
        GuideDocument(
            id: "provider-model-basics",
            title: "提供商、API 凭据与聊天模型",
            keywords: ["提供商", "模型", "API", "Key", "激活", "选择", "Base URL", "模型测试", "连通性", "并发", "connectivity", "Gemini", "Interactions", "发送提供商", "单个提供商同步", "Apple Watch", "iPhone", "中转", "多 Key 轮换", "模型列表为空", "填密钥", "测速连通", "自定义响应字段", "response field mappings", "思考内容", "缓存写入", "finishReason", "errorMessage"],
            content: """
            想要正常发消息聊天，需要按顺序配齐四件事：① 在「设置 → 模型管理」添加提供商；② 给需要凭据的远程提供商填好 API Key 并保存；③ 在该提供商下面获取或手动添加聊天模型，并勾选启用（激活）；④ 回到主聊天顶部的模型选择器（Apple Watch 也可在「设置 → 当前模型」）选中它。其中「提供商」负责接口基础地址（Base URL）、协议格式、API Key、自定义请求头与独立代理；「模型」负责模型 ID、显示名称、支持的能力（视觉、思考、工具调用等）、启用状态与请求参数覆盖。如果你想把自己的模型选作「使用助手」的回答模型，该模型必须开启「工具调用」能力。

            自定义响应字段识别
            在远程提供商的「自定义响应字段」中选择正文、思考、九项 Token 用量、结束原因或错误消息，然后添加上游实际返回的 JSON 路径。例如，思考字段可填 think，独立的缓存命中数可填 usage.cache_read_input_tokens。数组从零计数，choices[0].delta.think 与 choices.0.delta.think 等价。路径从上到下逐条尝试，每条先查当前协议的局部对象，再查响应根对象；首个有效值生效。所有路径都未命中时继续使用本页列出的内置字段。
            流式回复中的非空结束原因可用于没有 [DONE] 的接口。错误路径仅在错误响应或无法解析消息时读取。没有直接返回缓存写入总数时，可用五分钟和一小时的写入量合计。向导可提出替换指定槽位的路径，空数组清空该槽位。确认或撤销只会修改草稿，返回提供商页面点「保存」后生效。

            多 Key 轮换与自动换 Key 重试：
            在提供商认证区，你可以用英文逗号一次粘贴多把 API Key，也可以打开「多 Key 模式」进入「管理 API Key」逐条添加密钥和备注（关掉多 Key 模式时只用第一把，其余密钥和备注仍会保留）。开启后聊天请求按顺序轮换密钥。收到图片或音频后停止自动换 Key。开启智能判断时，收到新增正文也会停止换 Key。在仍可换 Key 时，遇到网络/服务端可重试错误或 `401` / `403` 密钥报错时，会先自动换下一把 Key 重试，无需读秒等待。「最大换 Key 次数」（`maximum_key_retries`）可设 `0–10`（默认 `3`，不含首次请求，设为 `0` 则不自动换 Key，仅作用于聊天请求）。它与输出设置里的全局「自动重试」（`maximum_request_retries`）分开计算：先把换 Key 次数用完，才交由全局自动重试决定是否退避等待后再试，且进入新一轮全局重试时会重新恢复换 Key 预算（例如两项都设 `1`，遇到连续 `503` 最多发 `4` 次请求；而 `401` / `403` 用完换 Key 次数后，在开启智能判断时会直接报错）。状态栏会分别提示「切换 Key」和「重试」（请求日志分别记为 `api_key_retry` 与 `automatic_retry`）。注意：在「管理 API Key」子页里让助手改备注、填新密钥或调重试次数，改的只是编辑草稿，返回提供商页后记得点「保存」才生效；已有密钥对助手始终只写不可读，删旧密钥请直接点页面上的删除按钮。

            在 iPhone 与 Apple Watch 之间单独发送一个提供商：
            配好一家服务商后，不必折腾全量同步就能单独传给配对设备——iPhone 在「提供商管理」长按该远程提供商选「发送到 Apple Watch」（会打开独立的传输进度面板，列表滚动不会挡住进度，关掉面板也不会取消已提交的传输；想拖动调整提供商顺序请去「模型顺序」分页）；Apple Watch 打开该提供商的操作页选「发送到 iPhone」。它会把已保存的 API Key、密钥备注、多 Key 设置、全部模型、自定义请求头和独立代理一并发过去（未保存的编辑草稿请先保存），不包含其他提供商、聊天记录、全局设置或本地模型文件。发送前双方仍须在「同步与备份」开启设备同步，接收端会与同一提供商合并配置，传完后建议在对端打开确认一眼。本地模型不提供此入口，macOS 不支持这条配对设备通道；向导不能发送凭据或代你发起传输。

            模型专属提示词与模型管理技巧：
            1. 模型提示词（`model_prompt`）：每个模型设置里都有独立的「模型提示词」输入框。填好后，在全局系统提示词、会话提示词、话题提示词、增强提示词或聊天输入框里写上 `{{model_prompt}}`，发送时才会插入当前实际所用模型的这段专属内容（未填写则为空，没写 `{{model_prompt}}` 不会自动追加，也不会二次展开里面的其他通用宏）。助手可通过 `model_prompt` 字段帮你生成修改方案，经确认后保存并支持撤销。
            2. 批量改模型与三端细节：在提供商的「模型配置」页，助手可按模型 ID 提交 JSON 方案来新增模型或只改指定字段（未提到的字段保留原值，确认预览后保存；删除模型须由你明确提出或手动操作）。Apple Watch 的模型列表把「添加模型」「在线获取模型列表」「搜索」和「模型测试」统一收在右上角「…」菜单里。Mac 的模型编辑页支持为单个远程模型单独覆盖 API 协议格式（留空则跟随提供商），也可打开独立的价格草稿页设置按 Token、按次、阶梯和峰谷计费，完成子页编辑后仍需回到提供商页点「保存」。
            3. 连接测试提醒：单模型测试（聊天模型会依次检查普通回复、流式输出和工具调用声明，不会真的执行工具）与提供商批量测试（Mac 批量测聊天模型时只发非流式请求）都必须由你点页面上的「开始」按钮才会发出真实请求（测生图模型可能产生上游费用）。测通不代表已保存配置，测试确认无误后记得回编辑页点「保存」。助手在测试页只能解读进度或在空闲时经确认调整批量并发数，不能代点开始/取消测试，也读不到响应正文或凭据。

            Google Gemini Interactions（`gemini-interactions`）协议说明：
            三端均可在提供商或单个模型里选用 `gemini-interactions` 协议（原有的 `gemini` 仍走 `generateContent`，不会自动迁移）。基础地址建议填 `https://generativelanguage.googleapis.com/v1`（请求自动拼接 `/interactions`，你明确填写的版本与网关路径会保留），共用同一把 Gemini API Key，支持自定义请求头、独立代理与多 Key 重试（视频请求换 Key 时会重新上传视频并更新地址；官方视频上传与状态查询仍使用 Files API 的 `v1beta`）。该协议默认无状态发送（`store=false`），每轮由本机整理聊天历史并原样回传未编辑消息的思考步骤、签名和工具调用（因此通用「思考回传」开关不会删掉这些必需步骤；想隐藏思考摘要可在自定义参数里设 `generation_config.thinking_summaries=none`，即使自定义 JSON 显式设了 `store=true`，软件也不使用服务端 `previous_interaction_id` 串联会话）。开启推理会附带 `generation_config.thinking_level`（`minimal` / `low` / `medium` / `high`，`minimal` 不代表彻底关闭思考）与 `thinking_summaries=auto`。由于官方接口目前不接受 `temperature`、`top_p`、`top_k`，软件会自动跳过这些全局采样参数；写自定义 JSON 请使用 Interactions 新字段（参考 `https://ai.google.dev/api/interactions-api-v1`），不要直接照搬旧版 `generationConfig`。生图模型支持走 Interactions，向量嵌入模型仍走原有的 Gemini embedding 接口。
            """
        ),
        GuideRequestBodyControlKnowledge.document(),
        GuideDocument(
            id: "network-proxy",
            title: "全局代理与提供商独立代理",
            keywords: ["代理", "HTTP", "SOCKS5", "网络", "密码", "端口", "代理连不上", "走代理", "中转代理"],
            content: """
            连接海外接口或特定网络环境下的模型服务时，可以在软件内配置 `HTTP` 或 `SOCKS5` 代理。软件同时提供「全局代理」和单个远程提供商的「独立代理」，填写时都需要有效的主机名（或 IP 地址）以及 `1–65535` 之间的端口号，地址与端口分开填写。

            全局代理与独立代理的优先级：
            提供商的「独立代理」优先于「全局代理」。没有开启独立代理的提供商默认跟随全局代理；如果你在某个提供商里打开了「独立代理」，但关掉了里面的「启用代理」开关，这个提供商就会不使用软件的全局代理（注意：如果你的手机或电脑系统本身开了系统级代理或 VPN，系统网络层依然可能生效，软件不会强行绕过系统代理）。平时临时关掉代理开关，已填好的地址、用户名和密码都会保留，下次打开可直接复用。

            在哪里找与怎么保存：
            iPhone 与 Apple Watch 可在代理设置页和提供商编辑页分别配置；Mac 的全局代理在「设置 → 通用 → 全局代理」，独立代理在远程提供商编辑页内。在 Mac 上两处改的都是草稿：全局代理改完需手动点页面上的「保存」，独立代理改完需返回提供商编辑页统一点击「保存」。保存后只对之后新发出的软件内模型请求生效，不会改动手机或电脑的系统网络设置，也不会自动把代理注入给本地命令行程序（如本地 `stdio` MCP 子进程或本地 Linux 里的程序）。改完后建议用对应模型的「连接测试」验证是否能连通。

            隐私与助手边界：代理用户名和密码属于敏感凭据，使用助手只能知道「是否已填写」，永远读不到明文密码。助手可以帮你填写或修改当前页面的代理草稿，确认后仍需你手动点击保存按钮，助手也不能替你点「显示密码」或启动连接测试。
            """
        ),
        GuideDocument(
            id: "network-connection-exceptions",
            title: "HTTP 与 HTTPS 证书连接例外",
            keywords: ["HTTP", "HTTPS", "ATS", "SSL", "证书", "自签名", "Ollama", "连接例外", "内网连不上", "证书报错", "局域网服务"],
            content: """
            连接自己搭建的局域网服务（如内网 Ollama、自建网关、远程 MCP、语音服务等）时，经常会用到未加密的 `HTTP` 地址或自签名 `HTTPS` 证书。系统默认会拦截这类连接，「连接例外」就是用来查看和管理你亲自确认放行的地址名单。

            在哪里找到与怎么放行：
            首次遇到未授权的 `HTTP` 连接或证书无法通过系统验证的 `HTTPS` 连接时，前台会弹出提示，你可以选「取消」、「仅本次继续」（不写入记录）或「继续并记住」。选「继续并记住」只会精确放行当前这一个来源（按协议 + 主机名或 IP + 端口匹配，不包含后面的路径参数），不会把全局安全检查统统关掉。想查看或撤回已记住的地址，iPhone 与 Apple Watch 在「设置 → 拓展功能」底部进入「连接例外」，Mac 在「设置 → 安全 → 连接例外」（或「通用 → 拓展功能」）进入，随时可以关掉对应例外类型或点进单个地址移除授权（移除后会立即断开该地址正在进行的连接）。

            安全须知与生效范围：
            1. `HTTP` 明文传输不会加密你的聊天消息、文件和 API Key；自签名 `HTTPS` 证书虽然仍走 TLS 加密通道，但无法核验对方是不是冒充的服务器，请只在你信任的自建服务上放行。一旦服务器更换了证书或出现新的验证异常，软件会重新弹窗请你确认。
            2. 官方服务域名 `els.ericterminal.com` 及其子域名始终保持系统安全策略（ATS）严格保护，不允许添加连接例外。
            3. 记住的放行记录只属于当前设备上的这一次安装，导出分享配置或换设备导入时不会自动继承信任；它也只管本软件自己发起的网络请求，不会改动操作系统全局证书信任、Safari 浏览器，或本地 Linux 与本机 `stdio` 子进程里独立程序的证书策略。

            隐私与助手边界：是否信任某个连接必须由你本人在原生弹窗或管理页点击确认；使用助手在此页面只能解释当前状态，不能批准连接、不能修改信任名单，也读不到证书原始数据或任何凭据。
            """
        ),
        GuideDocument(
            id: "mcp-tools",
            title: "MCP 工具接入与聊天工具开关",
            keywords: ["MCP", "工具", "服务器", "stdio", "HTTP", "审批", "接入MCP", "外部工具", "编辑工具描述", "工具呈递", "按需加载", "常驻", "presentation policy"],
            content: """
            在「设置 → 工具中心 → MCP 工具」中，可以给聊天模型接入外部 MCP（Model Context Protocol）服务器，或管理软件自带的 Apple 原生系统能力工具。注意**「添加并连接服务器」和「加入聊天工具」是分开的两步**：服务器保存甚至连上以后，还需要开启加入普通聊天，且确认里面的具体工具处于启用状态，聊天时模型才能调用它。

            怎么接入不同类型的服务器：
            远程服务器按服务方说明选择 `HTTP` 或 `SSE` 并填写地址、请求头或认证信息；本地 `stdio` 模式在 iPhone 与 Apple Watch 上依赖软件内置的本地 Linux 环境运行，在 Mac 上则直接启动电脑本机程序（通过标准输入输出通信，需提前在 Mac 上安装好 `node`、`uvx` 等对应运行环境）。Mac 的服务器详情页还支持手动查看和读取资源（Resources）、资源模板（需手动把模板 URI 里的变量替换成实际值）与提示词（Prompts，必填参数都填字符串）。

            怎么控制服务器与单工具的「呈递策略」（常驻 vs 按需加载）：
            你可以在 MCP 服务器详情页设置整台服务器的默认呈递策略（`presentation_policy`），也可以点进单个工具单独覆盖。优先级为：**单个工具设置 > 所属服务器设置 > 工具中心全局呈递模式**（默认选「继承」即依次沿用上级规则）。设为「按需加载」的工具平时不会把完整 JSON Schema 塞进顶层工具列表，等模型真正需要时再检索并调用；审批策略与启用检查仍在实际执行真实工具时正常生效。

            Set a server's presentation policy to apply it to its tools. A tool's own always-present or on-demand policy takes priority; Inherit uses the server policy, then the global mode. Approval and availability are checked when the tool actually runs.

            怎么精简与自定义工具描述：
            点进单个 MCP 工具后，可以开关该工具、调整审批策略（涉及隐私或敏感系统操作的原生工具固定为「每次询问」，不能放宽），还能点「编辑工具描述」缩短发给模型的说明文字来省 Token（工具名称、输入 Schema 和执行方式不可修改）。在描述编辑器里，只有关闭默认开关（`use_default=false`）并点「保存」才会启用自定义描述（留空保存也是有效值）；切回 `use_default=true` 并保存则会恢复原描述。自定义描述与工具开关都会按服务器 ID 和工具 ID 持久记住，平时断连重连、切换开关或刷新工具列表（`tools/list`）都不会冲掉它，只有删除服务器才会一并清除。

            平台能力与助手边界：
            Apple 原生工具只会显示当前设备硬件和系统版本真正支持的能力（Apple Watch 上没有的本机接口不会显示，也不会绕去配对的 iPhone 代执行；若只是没给日历/定位权限或没配智能家居配件，按提示去系统设置开启即可）。使用助手可以在工具箱首页帮你生成新建 MCP 服务器的配置方案，或在服务器/工具页帮你修改名称、连接配置、聊天开关、审批策略及工具描述草稿（已有的认证头、OAuth 密钥和环境变量在预览中自动脱敏并保留原值；在工具描述编辑页确认提案后还需你手动点页面上的「保存」）。助手自己的内部工具与你的 MCP 完全隔离，不会替你连接、断开、删除服务器，也不会调用任何 MCP 工具。
            """
        ),
        GuideDocument(
            id: "shortcut-tools",
            title: "快捷指令工具导入与运行设置",
            keywords: ["快捷指令", "Shortcuts", "工具", "导入", "桥接", "直连", "审批", "Mac", "清单", "预览", "描述生成", "ELS Export", "调用快捷指令"],
            content: """
            「快捷指令工具」可以把你系统「快捷指令」（Shortcuts）App 里的快捷指令导入进来，变成普通聊天时 AI 能申请调用的工具。在「设置 → 工具中心 → 快捷指令工具」即可管理；如果临时关掉顶部的总开关，已导入的工具和配置都会保留，只是暂时不再暴露给聊天模型。

            核心配置与运行模式：
            1. 导入名称与桥接名称：「官方导入快捷指令名称」必须和你系统「快捷指令」App 里安装的那条导出辅助指令同名；「桥接名称」则用于部分无法直接调起、需要通过桥接指令中转的工具。
            2. 直连优先 vs 桥接优先：点进单个工具可选运行方式——「直连优先」会先直接按快捷指令名字运行，失败再试桥接；「桥接优先」则反过来。自定义描述留空时，会自动用导入时生成的默认说明。
            3. Mac 上的导入与编辑：Mac 导入页支持读取剪贴板、粘贴 JSON 或选择清单文件来生成预览（清单带深度分享链接时，会调用当前聊天模型自动生成用途描述，模型不可用则回退默认模板；预览不会真正运行快捷指令），手动点「导入」后会跳过重名项并添加新工具。注意：跨设备同步工具配置不会自动在你的 Mac 系统里安装快捷指令，请确保电脑的「快捷指令」App 里已装好同名快捷指令及桥接指令。在 Mac 上点进单个工具修改开关、运行模式或重新生成/自定义描述时，改的都是详情草稿，改完记得点「保存」；右键删除只移除软件内的工具配置，不会删掉系统的快捷指令。

            助手能帮什么与安全边界：
            使用助手可以帮你调整工具箱总开关、导入名称与桥接名称，也可以在单个工具页修改启用开关、直连/桥接模式和自定义描述（所有修改先展示原生确认预览，Mac 详情草稿确认后还需手动点「保存」）。工具调用时的审批倒计时属于全局审批设置，助手不会趁调快捷指令时顺手放宽审批权限；助手也不能替你安装或运行系统快捷指令、读取剪贴板，或直接执行导入与删除。
            """
        ),
        GuideDocument(
            id: "settings-core",
            title: "会话、提示词与输出设置",
            keywords: ["会话", "提示词", "输出", "流式", "上下文", "Temperature", "正则", "宏", "音量", "电量", "nickname", "user", "char", "预设", "系统提示词", "接着聊", "回答断了", "自动重试", "续写"],
            content: """
            核心设置分为「会话」「提示词」和「输出」三大块：
            1. 会话设置：管理启动时的默认页面、发送延迟、多轮工具协作上限、带入请求的历史消息条数、长对话压缩提醒、视频解析方式，以及自动替换消息文字的正则规则。
            2. 提示词设置：管理全局系统提示词、当前话题提示词、放在上下文末尾的增强提示词，以及是否自动注入当前时间。开启「在模型选择器中显示提示词」后，点聊天顶部的模型选择器就能快捷切换、新增、编辑或复制全局系统提示词（在 iPhone 和 Apple Watch 的提示词列表左滑一行或长按点「创建副本」，会立刻生成一份独立副本并打开编辑页；改副本不影响原条目，想启用副本记得回列表点选它）。
            3. 输出设置：管理温度（Temperature）等采样参数、流式输出、是否回传上轮思考过程、生成测速、语音朗读以及报错自动重试。

            回复断在半截怎么办（预填充续写与自动重试）：
            1. 手动「预填充续写」（Prefill）：如果模型话没说完就停了，或者半路断网留下半截正文，点这条回复的「更多 → 预填充续写」（位于「重试」下方），软件会把已生成的半截文字作为助手开头再次发给接口，把新续写的内容无缝拼在末尾并存为新版本（随时可切回旧版）。这需要远端接口支持助手预填充（部分接口可能拒绝）；本地模型、独立生图、空回复及带工具调用的气泡不提供此按钮。
            2. 报错「自动重试」：在「输出」设置里可调整最大重试次数，默认 `3` 次、范围 `0–10`（不含首次发送；iPhone 和 Mac 使用步进器加减，Apple Watch 通过列表点选，设为 `0` 即关闭，改动会立即保存）。默认开启「智能判断」，在还没收到回复正文、图片或音频前（即使已有思考过程或部分工具参数），只针对断网、超时以及 `408`、`429`、`500`、`502`、`503`、`504`、`529` 等临时故障自动重试；一旦回复内容已经出现，会保留当前内容并提示中断。若你用的是报错后会自动切换上游线路的中转服务，可以关掉「智能判断」，让 `400`、`401`、`403` 或响应解析失败，以及已有半截内容的请求也参与重试（已收到的部分会保留为旧版本，残缺的工具参数不会执行，手动预填充也会保留原始前缀）。重试等待从 `1` 秒起按 `1、2、4、8、16、30` 秒依次递增，气泡内会显示实时倒计时，点「停止」可随时取消。如果提供商配了多把 API Key，请求会先用完「换 Key 次数」，再进入这里的自动重试，两边分开计数互不占用。使用助手可通过 `maximum_request_retries` 与 `request_retry_smart_detection` 字段帮你提交修改方案，经原生确认后保存。

            提示词动态宏（写 `{{宏名}}` 自动替换实时信息）：
            在全局系统提示词、会话提示词、话题提示词、增强提示词和普通聊天消息里都能使用通用宏（点提示词页顶部的「提示词宏 → 进一步了解…」可打开独立教程页查阅示例）。例如写 `{{battery_level}}` 会在每轮发送时换成实时电量，而套三层花括号写 `{{{battery_level}}}` 则会原样发送字面上的 `{{battery_level}}`。软件不认识的宏保持原文，支持但当前设备读不到的值（如 Apple Watch 不开放屏幕亮度读数 `screen_brightness`）返回 `unknown`。小贴士：经常变化的动态宏如果放在系统提示词最开头，可能会减少上游接口的前缀缓存复用，想兼顾省钱可以放到靠后的增强提示词里。
            常用称呼宏：`nickname` 与 `user` 等同，取自当前绑定或默认「用户身份」（Persona）的名字（未设置时为「用户」）；`char` 与 `assistant_name` 等同，取自当前绑定的第一个角色名（未绑角色时为当前模型名称）。例如身份叫 Eric、角色叫「小晖」时，「你是 {{char}}，请称呼我为 {{user}}」会发成「你是 小晖，请称呼我为 Eric」。`{{model_prompt}}` 则读取当前模型设置里填写的专属提示词（只有引用时才插入，不自动追加，也不套娃展开其中的其他通用宏）。

            支持的全部通用宏名称：
            - 时间与时区：cur_date、cur_time、cur_datetime、utc_datetime、weekday、timestamp、timezone、timezone_offset
            - 模型与提供商：model_id、model_name、model_prompt、provider_id、provider_name、api_format
            - 称呼与当前会话：nickname、user、char、assistant_name、chat_id、chat_name、message_count
            - 语言与软件版本：locale、language、system_locale、app_name、app_version、app_build
            - 系统、电池与运行状态：platform、system_version、device_info、device_model、device_name、battery_level、battery_state、is_charging、low_power_mode、thermal_state、system_uptime
            - 音量与音频路由：volume_level、audio_output_type、audio_output_name、audio_input_type、audio_input_name、other_audio_playing（只读取系统当前音频状态，不会打断播放或申请麦克风权限；音量为 0 不代表开了静音模式，无路由时为 none）
            - 屏幕、存储与硬件：screen_brightness、screen_width、screen_height、screen_scale、storage_free_bytes、storage_total_bytes、storage_free_gb、storage_total_gb、storage_free_percent、physical_memory_bytes、physical_memory_gb、processor_count、active_processor_count（电量、音量、亮度和剩余空间百分比是 0–100 的整数，不带百分号；GB 按十进制保留两位小数，屏幕宽高单位为点）

            助手修改与保存提示：在核心设置主页和快速提示词页，助手提案经你确认后直接保存；但在单条提示词编辑器、会话编辑页（会话首选模型与会话联系授权需你在页面中手动调整）或正则规则编辑器里，助手改完的是当前草稿，仍需点击页面上的「保存」按钮，删除规则或提示词也需由你在界面中确认。
            """
        ),
        GuideDocument(
            id: "settings-display",
            title: "显示、背景与聊天外观",
            keywords: ["显示", "背景", "裁切", "照片图库", "Markdown", "字体", "字体优先级", "字体规则", "回退范围", "行距", "颜色", "气泡", "自动切换", "功能栏", "快捷入口", "动画", "长消息", "截断", "预览字符数", "壁纸", "气泡透明", "换字体", "聊天美化", "合并思考", "工具折叠", "连续工具"],
            content: """
            想把聊天界面调得更顺眼，iPhone / iPad 打开「设置 → 背景与视觉」，Apple Watch 打开「设置 → 显示与外观」，Mac 打开「设置 → 通用 → 显示设置」。三端都能设置聊天壁纸、气泡与液态玻璃质感、Markdown 与公式/图表排版、思考过程预览、自定义字体、文字与气泡配色、消息下方功能栏、长消息折叠和界面动画。

            聊天背景（壁纸）与图片裁切：
            你可以导入图片（PNG/JPEG/WebP）或静音循环视频（MP4/MOV/M4V，Mac 可设隐藏聊天窗口时是否暂停视频），调节填充或适应模式、模糊度、不透明度，以及每次启动软件时自动轮换一张已有背景（导入新文件不会强行打开背景总开关，删掉正在用的背景会自动切到列表剩余第一项）。
            iOS 的背景预览与「手机比例」裁切使用当前页面实际可用尺寸，随 iPhone Duo 折叠、展开以及 iPad 分屏更新；手表比例保持 `0.82`。iOS 裁切页为「手机比例」和「手表比例」各自独立保存归一化缩放与位置参数并保留完整原图（来回切换比例不会丢失另一侧已调好的取景，长按已有图片背景也可随时重新打开裁切重放并微调双端取景，同步到 Apple Watch 后会自动按手表比例参数展示）；Mac 裁切页可选原始、桌面 `16:10`、手机 `9:16`、手表 `0.82` 或正方形比例，支持 `1–6` 倍缩放与水平/垂直位置微调（保存后会生成一张完整分辨率的新背景并保留原图）。裁切弹窗是独立的只读向导页面（Mac 裁切页可让助手经确认调整比例、缩放与位置草稿），只向助手提供裁切比例、各比例归一化裁切参数、预览尺寸和未保存状态，不发送图片数据或文件路径；比例和拖动只改变本页草稿，须手动点击“保存”才创建背景或更新已有背景的裁切参数。导入照片/视频与删除背景文件都需由你本人在界面中操作，助手只能从已有背景里帮你切换选用。

            自定义字体与指定内容字体规则：
            支持导入系统可识别的 `TTF`、`OTF`、`TTC`、`WOFF`、`WOFF2` 字体文件，调节 `50%–200%` 全局字号比例、正文行距及字体回退范围（临时关掉自定义字体开关不会删掉已导入字体和排序，字号比例也会继续生效）。在「字体优先级」页可以为正文、斜体、粗体、代码分别调整候选字体顺序，还能添加「指定内容规则」（按固定词、成对分隔符如引号、或正则表达式匹配文字，单独给角色台词或旁白套用指定字体，排在前面的规则优先，不会破坏代码块或复杂排版）。注意：字体优先级和规则窗口改的都是草稿，子窗口点「完成」只是回到父窗口草稿，最后一定要在父窗口点「保存」才真正生效。

            气泡样式、液态玻璃与分时段配色：
            支持关闭助手气泡底框、开关液态玻璃质感并调节输入区底色不透明度（开启系统「降低透明度」时会自动关闭玻璃与额外透明效果）。「颜色配置」可分别设定用户和助手的气泡颜色，以及浅色/深色模式下的正文、斜体、粗体、代码色和指定内容着色规则。你可以新建或复制多套配色方案（默认方案不可删除），并设置每天不同时间段自动切换（支持跨午夜，时间段不能重叠；注意单纯点开编辑某套方案不代表立刻启用它，当前生效哪套由时间段和默认方案决定）。Mac 上编辑配色方案、文字样式、规则与时间段同样先改草稿，点窗口里的「保存」才写入。

            排版渲染、长消息折叠、消息功能栏与导航动画：
            1. Markdown 与思考预览：开启 Markdown 可展示标题、列表、表格与代码语法高亮（可复制和折叠，超长代码块为保持流畅按普通文字展示）；开启「高级渲染」可联网加载排版组件来渲染数学公式与 Mermaid 图表（离线或加载超时保留原文并可点重试）。流式输出可选「即时」或「柔和」刷新节奏；开启「合并连续思考与工具过程」后，同一轮回复里中间未被可见正文隔开的多轮思考链与工具调用会统一收纳进同一个默认单行的思考框（模型若先输出过渡正文再调用工具，过渡正文保留在框外，后续连续工具与下一轮思考自动合入同一个思考框；长按或右键可按具体轮次单独编辑、创建分支或仅删除该轮）；开启「自动思考预览」后，模型正在思考或调用工具且还没出正文时会展开定高预览框（可选随内容长高最多占聊天可见高度 `30%`，或固定高度百分比），正文出来后自动收起。Mac 聊天底部提供跳到首尾和上下翻页的四键导航（滚动区获焦时也支持 `Home` / `End` / `Page Up` / `Page Down` 按键，上翻看历史时自动暂停底部跟随，回到底部恢复），独立动画页还可细调滚动波浪与新消息发送入场动画（开启系统「减少动态效果」时自动减弱）。
            2. 长用户消息折叠：你发送的长消息只按字符数折叠预览，不限行数，可设 `1–100000`（iOS 默认 `1000` 在「对话框视觉」标签页修改，watchOS 默认 `300` 与 Mac 在显示设置直接修改；点输入框前的「长用户消息 → 进一步了解…」可看说明）。折叠只影响气泡预览，发给模型的原文、复制与导出均完整保留，点气泡下方的「查看完整内容」或长按进「更多」即可展开全文。助手可通过 `user_message_preview_character_limit` 字段经确认后直接保存。
            3. 消息功能栏（含一键朗读）：可分别为助手气泡和用户气泡增删、排序底部快捷按钮及调整字号与边框（Mac 功能栏页改完草稿后需手动点「保存」；隐藏功能栏后仍可用右键或长按菜单操作消息）。想一键听回复，可在「助手气泡」功能栏里把「朗读消息」（助手 `items` 字段中的 `readAloud`，用户气泡无此项）加进去，点消息下方的小喇叭即可按当前 TTS 设置朗读或停止。

            助手边界提醒：在直接生效的开关页，助手提案经确认立即保存；在裁切、字体优先级、配色方案与 Mac 功能栏等草稿页，确认提案只更新草稿，最后仍需手动点「保存」。助手不能导入/删除媒体与字体文件，也不能直接触发朗读、复制或滚动操作。
            """
        ),
        GuideDocument(
            id: "settings-extended",
            title: "拓展功能入口",
            keywords: ["拓展", "批量任务", "Batch", "本地模型", "导入", "远程文件", "反馈", "图片相册", "更多功能"],
            content: """
            「拓展功能」汇总了软件的各类进阶工具与管理页面，包含快速指令（斜杠命令）、批量任务、后台生成、应用锁、本地模型、会话图片相册、远程文件访问、存储管理、第三方数据导入，以及底部的 HTTP / HTTPS「连接例外」（Apple Watch 上角色扮演、世界书、记忆系统与 Browser Agent 也在这一页进入）。拓展功能首页本身只是目录导航；点进具体功能后，使用助手会自动切换到对应页面的说明和设置项，不会把其他功能的配置混进当前修改预览。

            iOS、watchOS 和 macOS 均通过设置→拓展功能→批量任务进入 Batch 页面（设置首页不单独列出该入口）。打开批量任务后可以新建批处理草稿，或查看已有任务的运行进度与结果；所用提供商需要支持 Batch API，详细用法与限制可参考 batch-tasks 文档，使用助手不能代替你直接提交批量任务。

            像图片相册、反馈助手、数据导入这类涉及读写文件或发送网络请求的页面，使用助手可以帮你看懂当前状态或整理草稿，但真正的下载、导入、删除、提交等操作仍需你点击页面上的原生按钮并确认。
            """
        ),
        GuideDocument(
            id: "settings-tools",
            title: "工具中心与工具审批",
            keywords: ["工具", "审批", "智能自动审批", "AI审查", "自动审批", "无人值守", "审查模型", "内置工具", "超时", "启用", "权限", "自动批准", "倒计时", "approval", "countdown", "自动同意工具", "工具呈递", "按需加载", "延迟加载", "工具过多", "节省上下文", "网关", "inspect_tools", "call_tool", "tool_search", "Schema 压缩"],
            content: """
            「工具中心」统一管理普通聊天时 AI 可以使用的内置工具、MCP 工具服务器、快捷指令工具、Agent Skills、会话浏览器（Browser Agent），以及控制上下文体积的「工具呈递与上下文优化」和控制安全边界的「审批自动化」。注意工具「已添加」「已启用」「已加入聊天」和「当前会话可用」是不同层级：哪怕总开关和单项开关都开了，如果当前聊天会话开启了「会话工具隔离」、外部服务尚未连上，或者审批未通过，模型也不会直接执行它；平时关掉某个工具只会让聊天暂时不用它，不会删掉你配好的参数。

            工具太多占用上下文怎么办（工具呈递与超长 Schema 压缩）：
            1. 三种全局呈递模式：默认「自动按需」（`automatic`）会统计当次请求可用的 MCP 与快捷指令候选工具数量，不超过阈值（默认 `8` 个，可调 `1–64`）时直接常驻展示，超过阈值后自动将未手动锁定的工具转为按需加载；也可切为「全部常驻」（`eager`）或「全部按需」（`deferred`）。核心内置控制工具（如记忆读写、网页卡片、结构化提问、系统时间、`use_skill` 与本地 Shell）始终常驻。单个工具或整台 MCP 服务器都可单独设为「常驻」或「按需」覆盖全局规则。
            2. 两种按需传输协议（严格按你的选择执行，不做隐藏静默切换）：
               - 「通用客户端网关」（`gateway`，默认推荐）：兼容所有第三方 OpenAI Chat Completions 中转站、传统 Gemini、Anthropic 及本地 GGUF 模型。请求顶层只暴露 `inspect_tools` 与 `call_tool` 两个固定网关工具以保持前缀 KV 缓存稳定，并在系统提示词附上精简工具目录；模型先按需检索工具参数，再通过 `call_tool` 调用真实工具（软件会在审批前用完整原始 Schema 预校验必填参数并给出纠错提示）。
               - 「服务商原生延迟加载」（`provider_native`）：在原生支持该特性的协议（OpenAI `Responses`、Anthropic `Messages`、Google `Gemini Interactions`）上下发官方 `tool_search` 与 `defer_loading: true`；其余无原生字段的协议（Chat Completions、传统 Gemini `:generateContent`、本地模型）仍使用客户端网关。注意：部分老模型或第三方中转站可能不支持原生 `tool_search` 并直接报错，遇到接口拒绝时切回「通用客户端网关」即可。
            3. 超长参数 Schema 自动瘦身：默认对超过 `5000` UTF-8 字节（可调 `1024–65536`）的臃肿工具 JSON Schema 逐轮精简深层注释、本地 `$ref/$defs` 与深层嵌套对象，同时完整保留顶层参数名和 `required` 必填项。

            Automatic presentation counts eligible MCP and shortcut tools for each request (up to 8 shown directly by default; above the threshold, inherited tools load on demand). Universal gateway lists tools concisely by source and exposes inspect_tools and call_tool across all APIs and relays while keeping the tool prefix cache stable. Provider native uses official hosted tool search on OpenAI Responses, Anthropic Messages, and Gemini Interactions (other protocols use the gateway; if a relay or model rejects native tool search, switch back to Universal gateway). Schema compaction trims oversized tool schemas above 5000 bytes while preserving top-level properties and required fields.

            内置工具与各端原生能力差异：
            1. 内置工具开关：网页卡片、向用户发起选项提问、获取系统时间各自有独立开关；「记忆写入」需要同时开启记忆总开关和写入开关，「主动检索记忆」还需要开启主动检索开关并把检索条数（Top K）设为大于 `0`（会话工具隔离会影响全部内置工具，记忆隔离只影响记忆工具）。
            2. Apple 原生系统工具：只会显示当前这台设备和系统真正支持的能力。Apple Watch 不提供系统剪贴板、闹钟（AlarmKit）、NFC、音频文件转写、系统照片图库、联系人写入、日历与提醒事项写入、图像识别（Vision）等工具，也不会让配对的 iPhone 代执行这些原生操作；手表本身支持的天气、智能家居（HomeKit）、蓝牙、联系人读取等仍在手表本机运行并受系统权限控制。另外，路线规划工具支持驾车、步行和骑行（查公交可调用打开地图工具跳去系统「地图」查看）；手表上的拨号和短信工具（仅支持 `tel` 与 `sms`）只能帮你拉起系统界面，不能代你拨出或点发送；设备通知与媒体工具也只管理本软件自己创建的通知和播放器。

            工具审批自动化（全局模式与单会话覆盖）：
            1. 三种审批模式：可在工具中心的「审批自动化」页（以及 MCP / 快捷指令工具箱）切换全局模式，也可在聊天输入栏的请求控制面板、手表请求控制页或 Mac 聊天控制菜单 / 会话设置里单独覆盖当前会话的审批模式（「跟随全局」「手动审批」「AI 智能自动审批」「倒计时自动批准」）。
            2. AI 智能自动审批：无需逐个工具手写规则，统一覆盖本地 Linux / Mac 本机 Shell、普通 MCP、拓展工具、快捷指令、Browser Agent、外部挂载写入及未持久授权的 Skill 脚本。执行前先经过本地零开销快筛（纯字面量只读查看命令与沙盒只读工具直接静默放行，用户显式配置的命令确认规则与高危破坏指令直接拦截），其余动作自动提取工具原本的描述、参数 Schema 与角色隔离的会话指令交由审查模型按实际效果（低/中/高风险）判断——常规工作区内操作直接允许，不可逆修改或外部副作用须有你明确指令授权，敏感信息外泄一律拦截。审查模型默认直接复用当前会话模型，也可在设置里可选指定一个专用的轻量聊天模型。
            3. 审查未通过时的处理：默认选「转交人工审批并显示原因」，被拦下的调用会弹出审批卡片并附上 AI 给出的风险提示供你拍板；若挂机运行长任务可选「无人值守直接拒绝并返回给模型」，未通过审查的调用不会弹窗阻塞，而是把拒绝原因写回给主模型尝试更安全的方案。
            4. 倒计时自动批准与排除列表：选「倒计时自动批准」可设 `1–30` 秒等待时长，普通工具超时无操作自动放行（强制确认的高敏感操作不会走倒计时盲批）。在任意自动审批模式下，都可以在审批卡片上把特定工具加入排除列表，使其固定走手动审批（清空排除列表需你在设置页手动确认）。

            助手边界：使用助手自己的查文档和改设置能力独立于普通聊天工具中心，不会加载或运行你的自定义 MCP 工具，也不能替你清空审批排除列表、批准某次工具调用、修改记忆正文或顺手解除会话隔离。
            """
        ),
        GuideDocument(
            id: "settings-sync",
            title: "设备同步设置",
            keywords: ["同步", "iCloud", "设备", "数据库", "冲突", "导入", "多端同步", "手表同步"],
            content: """
            「设备同步」用于在你的 iPhone、iPad、Apple Watch 与 Mac 之间通过 iCloud 或配对连接同步配置、聊天记录、记忆和 Agent Skills 等数据。iPhone 与 Apple Watch 在「设置 → 同步与备份」管理可同步的数据类别，Mac 在「设置 → 数据管理」开启「iCloud 漫游同步」或点击「立即同步」。平时勾选或关闭某个同步类别只是调整偏好，不会立刻替你触发覆盖或重导数据。

            遇到多端冲突或整库覆盖时怎么操作：
            当首次接通 iCloud 同步，或者需要选「以哪台设备的数据为准」覆盖另一端时，软件会先在本机自动留存一份安全快照再执行覆盖，并且不会把本机自己的同步开关状态关掉（在 iPhone 与 Apple Watch 之间按库覆盖时，Agent Skills 文件与启用状态跟随所选配置库一端，建议两端都保持在支持 Skills 同步的新版本）。
            为防误触冲掉数据，iPhone 和 Mac 在执行覆盖前会要求你手动输入确认词；Apple Watch 不要求在小屏幕上打字，只需看清覆盖方向与影响说明，手动打开「我已确认覆盖方向」开关再点「执行覆盖」。如果确认前云端数据又发生了变化，软件会重新请你选择，不会拿旧决定悄悄覆盖新数据。

            隐私与助手边界：已保存的 API Key、密码和令牌不会作为普通配置发给使用助手。所有涉及「用另一台设备数据覆盖本机」「清空同步记录」或「重新导入」的操作都必须由你在原生界面手动确认，助手不能代点同步、打开确认开关或代填确认词。
            """
        ),
        GuideDocument(
            id: "snapshot-backup",
            title: "快照备份与云端上传（S3、R2、WebDAV、NAS、Nextcloud、坚果云）",
            keywords: ["快照", "备份", "云备份", "S3", "R2", "WebDAV", "NAS", "Nextcloud", "坚果云", "上传", "通知", "导出备份", "恢复数据", "elsbackup"],
            content: """
            在「设置 → 同步与备份 → 快照备份」（Mac 位于「数据管理」相关备份页），可以把软件配置、聊天记录打包成 `.elsbackup` 快照文件导出到本地，或上传到自己的 S3、Cloudflare R2 或 WebDAV 存储。数据库快照包含配置，完整快照还包含图片、语音等附件。快照不包含本地 Linux 系统目录或电脑上的其他文件夹。配置中可能含 API Key 和备份服务凭据，建议开启快照加密并妥善保管密码。

            区分「本页导出草稿」与「云存储配置」：
            快照类型、加密方式和快照密码只影响当前导出草稿。S3/R2 和 WebDAV 的开关和连接配置会直接保存并随应用配置同步。两个目标可以同时启用，每次由你选择上传位置。

            使用 WebDAV 备份到坚果云、Nextcloud 或 NAS
            1. 开启「启用 WebDAV 保存」，进入「WebDAV 保存设置」。填写服务商给出的完整 HTTPS 地址，例如 `https://dav.jianguoyun.com/dav/` 或 `https://cloud.example.com/remote.php/dav/files/user/`。用户名和应用专用密码分栏填写，匿名服务可同时留空。
            2. 备份目录默认是 `ETOS-Backups`。可填 `Backups/ETOS` 或留空直接使用地址对应的目录。坚果云等限制根目录写入的服务请保留子目录。点「测试连接」会检查服务器并逐级创建缺失的目录。401 时检查账号和应用专用密码，403 时检查目录权限。
            3. 在「保存快照」中选「上传到 WebDAV」，Mac 可直接点上传按钮。到保存设置中点「浏览历史归档」，选择文件后可下载并确认恢复，或确认删除服务器上的文件。加密快照恢复时需输入导出时的快照密码。

            云端上传与恢复注意事项：
            1. 后台上传：点上传后可以在软件内切去别的页面继续聊天，随时回备份页看进度，传完或失败也会发系统本地通知提醒（需开启通知权限，未开通知也可回备份页看结果）；上传期间不能重复发起新备份，也请尽量不要直接划掉关闭软件或让设备长时间挂起休眠。每次上传使用的是点击那一刻的配置和密码，中途再去修改只会影响下一次上传。
            2. 恢复备份：从 `.elsbackup` 恢复数据会完整替换当前软件里的数据（恢复前会自动停下正在进行的聊天请求与工具连接），必须由你本人在原生界面选文件、输密码并手动确认。

            已填写的快照密码、WebDAV 密码及 S3/R2 的 `Access Key ID`、`Secret Access Key`、`Session Token` 对使用助手一律只写不可读。助手可提出配置修改，须由你在原生界面确认。归档列表与详情页只读。测试连接、导出、上传、下载、覆盖恢复和删除均需本人手动操作。

            Enable WebDAV Saving and enter the full HTTPS WebDAV URL, a folder such as `ETOS-Backups`, and your username and app password. Leave both credentials blank for anonymous access. Test Connection creates missing folders. Choose Upload to WebDAV to save a snapshot. Browse Archive History to download, restore or delete a snapshot. Connection settings persist and sync with app settings. Snapshot passwords apply to the current export only. The guide cannot read passwords or perform any of these operations.
            """
        ),
        GuideDocument(
            id: "settings-memory",
            title: "记忆系统与跨对话画像",
            keywords: ["记忆", "画像", "事实", "嵌入", "检索", "跨对话", "长期记忆", "记住我是谁"],
            content: """
            「记忆系统」让 AI 能够跨对话记住你的长期偏好、习惯和背景事实，新开聊天窗口也不用每次重头交代。iPhone 与 Mac 在「设置 → 记忆系统」管理，Apple Watch 在「设置 → 拓展功能 → 记忆系统」进入。功能分为两块：
            1. 记忆库：控制聊天时是否自动检索相关记忆、是否允许 AI 写入新记忆、指定负责计算语义相似度的向量嵌入（Embedding）模型，以及增删改查单条记忆。
            2. 跨对话画像：在后台根据近期对话自动提炼结构化的用户画像事实，可单独指定整理模型、提示词和并发数，也能手动编辑归纳出来的事实（Mac 画像编辑器改完草稿后需手动点「保存」；若编辑期间后台刚好更新了画像，会阻止旧草稿误覆盖新内容）。

            导出与导入记忆备份：
            支持导出成方便直接阅读的 Markdown 文件，或完整保留条目 ID 与时间信息的 `.etosmemory` 备份归档（Mac 导出后可直接在访达查看或分享）。导入 `.etosmemory` 时会先校验文件并展示变更预览，等你手动确认后才合入；如果某条记忆你本机修改的时间比备份包更新（或时间相同），会自动保留本机版本不被旧数据冲掉。

            助手能帮什么与边界：使用助手可以经你确认后修改页面公开的开关、模型选择、单条记忆内容和画像草稿（在草稿编辑器里确认后仍需点「保存」）。像「全库重新嵌入（重新计算向量）」「批量删除清空」或「选文件确认导入」这类耗时、可能产生接口费用或会删改大批数据的操作，都必须由你亲自点击页面按钮确认。
            """
        ),
        GuideDocument(
            id: "agent-skills",
            title: "Agent Skills 管理",
            keywords: ["Agent Skills", "Skill", "技能", "目录", "文档", "启用", "macOS", "导入", "版本授权", "资源编辑", "技能包"],
            content: """
            Agent Skills 是一组按文件夹组织的「任务操作指南与配套资源」（核心是其中的 `SKILL.md` 说明文档）。在「设置 → 工具中心 → Agent Skills」开启某个技能后，普通聊天里 AI 遇到对口任务时就能按需读取那份指南，不用把所有长篇教程一直塞在系统提示词里占上下文；注意启用技能只是开放说明读取，不会把它变成一个外部 MCP 工具（若当前聊天会话开启了「会话工具隔离」，模型依然不能调用 `use_skill` 读取技能）。软件自带的内置技能如果被删除，下次启动会自动补回。

            导入新技能与编辑资源：
            1. 导入方式：在 Mac 等端支持直接粘贴 `SKILL.md` 正文新建，或从本地文件、文件夹、ZIP 压缩包、GitHub 及网页链接导入。导入前会先生成预览，由你手动确认后才写入；若与已有技能重名并选择替换，会经过二次确认后替换整个技能文件夹并启用。
            2. 编辑与脚本授权：点进技能详情可查看说明正文、适用条件、允许使用的工具、资源列表及脚本执行策略。修改 `SKILL.md` 或文本资源时改的都是草稿，点「保存」才生效（技能名称优先取 `SKILL.md` 里的 `name`，未填时用输入框名称；图片等二进制文件仅列出目录，不能按纯文本改写，新增资源文件也不能直接覆盖同名旧文件）。「启用、查看或编辑技能」本身绝不会运行脚本；当你对含脚本的技能点「允许当前版本」时，该授权只绑定当时的文件内容，一旦文件后来被改动就需要重新确认授权，实际执行脚本同样受 Agent 审批与本地运行环境约束。

            助手边界：使用助手可以在技能目录允许的范围内，经你确认后帮你修改技能开关、说明信息或编辑器里的文本草稿（编辑器草稿确认后仍需你手动点「保存」）。导入链接对助手只写不可读，助手不能替你下载导入、删除技能，也不会执行技能文档里提到的任何外部命令。
            """
        ),
        GuideDocument(
            id: "app-lock",
            title: "应用锁与数据库保护",
            keywords: ["应用锁", "Face ID", "Touch ID", "密码", "数据库", "自动锁定", "面容解锁", "软件上锁"],
            content: """
            「应用锁」可以在你切回软件时要求验证系统面容 ID（Face ID）、触控 ID（Touch ID）或设备锁屏密码，并支持设置切到后台离开多久后自动重新上锁，防止他人借用手机、手表或电脑时翻看你的聊天记录和配置。入口位于「设置 → 拓展功能 → 应用锁」（Mac 也可从安全相关设置进入）。页面还会一并展示当前设备的「数据库保护」状态——应用锁负责打开界面时的身份核验，数据库保护负责底层存储加密，两者配合工作但职责不同。

            使用助手可以按你的要求生成修改应用锁开关或自动锁定等待时间的方案（经你确认后生效），但永远读不到你的设备密码、生物识别信息或数据库密钥，也不能替你完成系统解锁验证。
            """
        ),
        GuideDocument(
            id: "background-generation",
            title: "后台生成设置",
            keywords: ["后台生成", "切换应用", "后台任务", "通知", "流式", "切后台不断线", "后台回复"],
            content: """
            模型长篇思考或流式输出大段文字时，如果你切出去回消息、看别的 App，系统往往很快就会暂停后台网络导致回复半路中断。在「设置 → 拓展功能 → 后台生成」开启此功能后，软件会尽量向系统申请延长后台运行时间，并在回复生成完时发通知提醒你回来查看。不过受苹果各平台后台省电规则、实时网络状况和接口响应时长限制，它能降低切后台断掉的概率，但无法保证在后台无限期一直运行。

            使用助手可以经你确认后修改本页公开的后台运行方式与完成通知开关；系统通知权限仍需你在系统弹窗中亲自点允许，平时关闭后台生成开关不会影响已有的对话记录。
            """
        ),
        GuideDocument(
            id: "browser-agent",
            title: "Browser Agent 设置",
            keywords: ["Browser Agent", "浏览器", "网页", "会话", "调试", "代理", "Mac", "WebKit", "接管", "登录", "标签页", "Cookie", "HTML", "etos", "workspace", "sandbox", "本地文件", "内置浏览器"],
            content: """
            Browser Agent 为当前聊天会话提供受控的内置网页浏览能力，让 AI 能在专属标签页里打开网页、提取正文与页面结构、滚动浏览、点击互动或截图，遇到账号登录或人机验证时还能随时交给你手动「接管」。它与普通的联网搜索工具、软件全局代理，以及你自己外接的第三方 MCP 浏览器服务器不是同一项功能。可从聊天输入区入口或「设置 → 工具中心 → Browser Agent」（Apple Watch 在「拓展功能」）进入。

            手动接管网页登录与状态保留规则：
            每个聊天会话都有自己的一组浏览器标签页（Mac 地址栏可直接输入网址、域名或用 Google 搜索词打开，点加号新建标签、右键关闭标签）。打开空闲浏览器页会自动进入手动控制，若 AI 正在操作网页，点「接管」就会停下当前浏览任务交给你前进、后退、刷新或输入账号密码登录；操作完退出接管（交还控制权）后不会自动发新聊天消息，回聊天框告诉 AI 接着操作即可。
            在 iOS 和 Mac 上，退出用户接管后会直接沿用刚才那个原标签页（不会在后台推倒重建），保留该页的登录态、内存状态与标签数据，直到你关闭标签、清理会话或退出软件——因此无需为本次会话的接管交接开启持久共享登录态。需要注意：同一会话下的临时标签虽然共享 Cookie 和 `localStorage`，但 `sessionStorage 仍属于各自标签`，所以交还后 `Agent 应继续操作用户登录的原标签`（Apple Watch 本机接管同样复用原页，委托给 iPhone 时则沿用 iPhone 上的对应会话与标签）；只有当内存回收导致`系统终止 WebKit 进程`或网站主动使会话过期时，页面状态才会失效（许多网站用 `HttpOnly` Cookie 维持登录，不能仅凭网页里 `document.cookie` 为空就断定登录已丢失）。
            在浏览器设置里开关「保留网站登录状态」控制的是**跨聊天会话**是否共享持久网站数据：默认关闭时不同聊天会话互相隔离（临时无痕对话固定使用临时数据）；开启后，之后新建的标签页会在本软件内部跨会话共用登录态（与系统 Safari 浏览器数据完全分开，切换开关只影响新开标签，不清除已打开标签的登录）。

            怎么直接打开会话工作区或沙盒里的本地 HTML 网页：
            AI 写好的本地网页可以直接在地址栏或通过 `browser_control` 的 `open_tab`、`navigate` 打开：
            - `etos://workspace/moments/index.html`：指向当前聊天会话工作区下的文件（文件与工作区必须已存在，不会自动创建工作区或启动 Linux；Mac 对应本机工作区）。
            - `etos://sandbox/moments/index.html`：指向软件文件根目录下的 `moments/index.html`（对应文件工具里的 `app://moments/index.html`，iPhone / 手表为应用 `Documents`，Mac 存储于 `Application Support`）。
            请不要把 `app://`、`linux://` 或设备绝对路径 `file://` 直接填进浏览器。目录地址以 `/` 结尾时自动读取 `index.html`，中文和空格可用 URL 编码，查询参数与锚点正常保留；网页内可通过相对路径加载同目录的 CSS、JavaScript、JSON、图片和字体（改完文件刷新即可）。单个本地资源上限为 `16 MB`，禁止路径越界、符号链接及外部在线网页跨源偷读本地文件，也不提供网页写文件能力（`fetch` / `download` 工具仍只接受 `http` / `https`）。三端地址写法完全一致；在 Apple Watch 上若将模型浏览操作委托给配对 iPhone 执行，读取的是 iPhone 上对应会话的文件，不会自动复制手表文件。

            隐私与助手边界：使用助手只能在浏览器设置页经确认修改「保留网站登录状态」等浏览偏好；在浏览器画面页只知道标签数量与加载/控制状态，读不到网址、标题、网页正文、搜索词、输入内容或 Cookie，也不能替你接管、交还、打开网页、填表、运行脚本、截图或下载。
            """
        ),
        GuideDocument(
            id: "built-in-prompts",
            title: "内置提示词模板",
            keywords: ["内置提示词", "模板", "分类", "系统提示词", "覆盖", "改默认提示词", "精简工具描述"],
            content: """
            软件内部许多自动化能力（如长对话摘要压缩、自动起标题、提取记忆，以及内置工具发给模型的说明文案）都有一套出厂默认的提示词模板。如果你想微调它们的语气或规则，可以从「设置 → 提示词」里的内置提示词 / 工具描述入口进入（iPhone、Apple Watch 与 Mac 均在此分类下），按分类点开具体条目编辑。

            在「工具描述」分类里精简文案省 Token：
            这里集中收录了 HTML 网页卡片（Widget）、结构化提问、系统时间，以及已添加内置 MCP 服务器各工具的描述（与在 MCP 工具详情页里编辑的是同一份自定义配置）。把冗长的默认工具描述改短一些，可以减少每次带工具聊天时占用的输入 Token（工具的参数结构 Schema 仍会占固定开销，精简时建议保留核心用途、使用边界和必要参数说明）。

            保存与恢复默认提醒：
            编辑页里的文字（`description` / 模板正文）和「使用默认」（`use_default`）开关改的都是当前草稿——想让你改的文案生效，需要关闭 `use_default` 后点击页面上的「保存」（保存为空字符串也是允许的，代表发送空模板）；想退回出厂文案，点「恢复默认」会清掉你的自定义记录（操作前请确认自己写的内容不再需要保留）。使用助手可以帮你读取和润色当前条目的草稿，确认后仍需你手动点击页面上的「保存」按钮。
            """
        ),
        GuideDocument(
            id: "local-linux",
            title: "本地 Linux 环境与终端快捷项",
            keywords: ["Linux", "iSH", "终端", "环境变量", "命令规则", "快捷键", "安全", "Mac", "Agent", "操作说明", "提示词", "命令行环境"],
            content: """
            在 iPhone 和 Apple Watch 上，软件内置了隔离的本地 Linux 运行环境（基于 iSH），供内置终端以及需要命令行的工具使用；不同环境实例的启动参数、环境变量、命令安全规则（自动放行、警告或拦截）和终端键盘上方的快捷按键栏彼此独立。在 Mac 上，软件直接使用电脑原生的系统命令行进程，并在「设置 → 工具中心 → Agent 提示词」里管理指导 AI 操作命令行的说明模板。

            Mac 的 Agent 提示词（命令行操作说明）怎么改：
            列表页可以查看各套说明模板并切换当前选用哪一套（助手提出的切换方案经你确认后直接保存）。点进单条模板编辑标题（`title`）、正文（`content`）或启用状态（`enabled`）时改的是草稿，点「恢复默认」也只是把默认内容填回草稿，最后都需要手动点「保存」才生效。软件内置模板不可删除；删除自定义模板需在弹窗中手动确认（若删掉或停用了当前选用的模板，会自动退回使用默认模板）。

            安全与助手边界：
            使用助手可以在对应页面帮你修改环境变量、命令规则、终端快捷按键或操作说明草稿（需要保存的编辑页在确认提案后仍需手动点「保存」）。改这些设置或编辑操作说明**不会自动启动、停止、重建 Linux 环境，也不会替你在终端里敲入按键或执行任何命令**；实际运行命令仍需本机环境准备就绪并遵守安全审批规则。
            """
        ),
        GuideDocument(
            id: "local-models",
            title: "本地模型管理与采样链",
            keywords: ["本地模型", "GGUF", "导入", "下载", "CLI", "采样", "Sampler", "上下文", "Mac", "LoRA", "mmproj", "VAD", "离线模型"],
            content: """
            想在断网环境下离线聊天，或者自己折腾开源权重，可以把 `.gguf` 格式的大模型文件导入设备本机运行。iPhone 与 Apple Watch 在「设置 → 拓展功能 → 本地模型」管理，Mac 在「设置 → 模型管理 → 本地模型」管理。

            三种导入权重的方式：
            1. 从文件导入：在本地模型页面手动选择设备上的 `.gguf` 文件加入模型库。
            2. 直链下载：打开「下载权重」页填入 `HTTP` / `HTTPS` 直接下载链接和可选显示名，手动点开始下载，通过 GGUF 格式校验后自动入库（下载未完成前如果关掉下载页或离开所属设置页，会取消本次传输）。
            3. Mac 拖拽或双击打开：可以直接从访达打开或把文件拖进 Mac 聊天窗口——`.gguf` 权重会导入本地模型库（同一批拖入多个文件时，首个 `mmproj` 视觉投影器会自动关联给同批第一个主模型；只拖一个 `mmproj` 无法单独建模型，请进已有模型详情页单独选择挂载），而普通文档或图片拖进窗口则会放进聊天输入区等你手动发送。

            参数设置、CLI 命令解析与采样链：
            1. 首页开关 vs 详情草稿：在 Mac 本地模型首页，总开关、性能监视（仅在前台本地模型聊天窗口采样，其中 `Metal` 显示的是已分配显存大小而非 GPU 利用率百分比）、模型常驻缓存与 KV 缓存开关改完立即保存；点进单个模型详情修改名称、激活开关、上下文长度等数值覆盖（留空恢复默认，随机种子 `seed` 填 `-1` 表示每次随机）、语音解码器/VAD 关联、挂载 `mmproj` / `LoRA`（`LoRA` 需与主模型基础架构一致）、KV 卸载、Flash Attention 和 Grammar 等，则属于详情草稿，改完记得点「保存」。
            2. CLI 解析与采样链：「CLI 导入」页可以把 `llama.cpp` 风格的命令行参数解析成表单草稿（只做文本解析，不会运行命令或自动下载，不支持的选项会忽略，核对无误后应用并保存即可）。「采样链」页支持用预设或手动增删、上下移动采样器顺序（`chain_codes` 草稿由不重复的 `e、d、s、k、y、p、m、x、t、a` 组成，留空恢复默认），调整完返回详情页后仍需点「保存」才会写入目标模型。

            隐私与助手边界：下载直链里可能带有临时签名令牌，因此 `download_url` 对使用助手只写不可读；助手可以帮你修改模型参数草稿、CLI 解析草稿和采样链实验值，但不能替你选择本机文件、开始下载、点击最终保存、删除模型文件或触发高内存占用的模型加载运行。
            """
        ),
        GuideDocument(
            id: "model-pricing",
            title: "模型价格与峰谷时段",
            keywords: ["价格", "计费", "Token", "缓存", "峰谷", "工作日", "算钱", "夜间半价", "价格设置"],
            content: """
            在单个模型的「价格设置」里填好输入、输出及缓存 Token 单价后，软件就能在消息底部和「用量统计」里帮你估算每次请求的花费。这里配置的价格只用于本机参考计算，不会影响上游服务商后台的实际账单。支持按百万 Token 计费、按次计费、按上下文长度分档的「阶梯价格」，以及按星期与时间段生效的「峰谷价格」（未配置的项留空即可，填写的小数位数会完整保留，不会强制截断；若把模型切换到非 Anthropic 协议，专属的 1 小时缓存单价会自动移除，临时关闭峰谷开关仍会保留已填好的有效时段）。

            峰谷优惠时段怎么填：
            每个峰谷时段至少要勾选一个重复生效的星期几。在 iOS 与 watchOS 上，开始和结束时间都在文本框按 24 小时制填写，例如 `12:30`，范围 `00:00–23:59`（写 `9:05` 或中文冒号也能识别；填错会提示并保留上次有效时间）。开始与结束填成相同时间代表全天 24 小时生效，结束时间早于开始时间代表跨午夜延续到次日。

            保存层级与助手字段说明：
            在 Mac 上打开模型编辑器的「价格设置」改的是独立草稿：点价格页的「完成」只是更新模型草稿，点模型页的「完成」回到提供商草稿，**最后必须点击提供商页面的「保存」才会真正写入保存**（点取消则放弃修改）。
            使用助手可以帮你填写或调整基础价格、阶梯档位、工作日选择和峰谷时段列表：移动端助手内部用一天内的分钟数 `start_minute`、`end_minute`（`0–1439`）提交修改，Mac 端使用 24 小时文本字段 `start_time`、`end_time`，经你确认后输入框会同步更新（Mac 上确认后仍需你手动完成后续保存）。
            """
        ),
        GuideDocument(
            id: "roleplay",
            title: "角色扮演、角色卡与变量",
            keywords: ["角色扮演", "角色卡", "Persona", "酒馆", "群聊", "群组", "点名", "禁言", "积极度", "变量", "宏", "会话", "导卡", "换人设", "换开场白", "小剧场", "酒馆正则", "角色脚本", "用户身份"],
            content: """
            角色扮演功能兼容 SillyTavern（酒馆）生态，支持导入和管理 `PNG`、`JSON`、`CHARX` 角色卡、设定「用户身份」（Persona）、为单个聊天会话绑定角色与开场白，以及精细调整提示词拼装位置、角色专属正则、互动脚本、自定义宏和多层变量。iPhone 在「设置 → 角色扮演与酒馆兼容」管理，Apple Watch 在「设置 → 拓展功能 → 角色扮演与酒馆兼容」进入，Mac 在「设置 → 上下文」管理角色资料库，并可直接从聊天顶部工具栏点「会话角色绑定」。

            多人角色群聊与群组库：
            1. 群组库与会话群聊：群组库支持收藏置顶，保存登场角色顺序、自定义头像、单成员禁言/积极度覆盖与群聊规则。既可在群组库直接「开启群聊」创建独立对话，也可在当前会话绑定页从单人顺滑拉入更多角色、套用群组预设或另存为新群组（随时可一键退回单人模式）。未设置自定义群头像时自动取前四位成员拼贴；新群聊支持按顺序插入成员开场白（优先随机选取角色卡的「群聊专属开场白」，为空时回退单聊开场白）。
            2. 发言调度与输入栏导演菜单：支持「自然发言」（优先响应消息提及的角色名，再按积极度概率接话）、「按成员顺序」、「轮流抽选」和「手动点名」（仅记录你的消息，等你手动指定发言人）。在 iPhone 与 Mac 聊天输入栏点击群聊导演图标（`person.2.wave.2`）即可直接点名任意角色（含临时唤醒禁言成员）、继续下一轮、开关自动连续对话、快捷禁言或打开群聊设置；输入 `@`（位于句首或空白/标点后）会浮现角色提及胶囊栏一键补全。Apple Watch 可点击输入栏上方的群聊胶囊打开导演操作面板。发言或自动连续对话进行时输入栏上方会显示实时队列胶囊并支持一键暂停/停止；开始打字、停止或切到后台会自动结束自动连续对话。
            3. 卡片组合与高级提示词子页：「仅当前角色」只发送当前发言者的资料；合并模式按登场次序拼入角色卡、世界书与深度提示词（插入深度 `0–100`），可在「高级提示词与场景覆盖」子页配置历史消息署名方式、多卡字段拼接前后缀（支持 `<FIELDNAME>` 与 `{{char}}`）、共享场景/示例对话覆盖、历史起始提示词与发言人提示词，并支持一键恢复默认引导提示词。`{{group}}` 列出未禁言成员，`{{group_muted}}` 包含全体成员；请求级署名与提示词不会篡改已保存的聊天记录正文。所有群组编辑器及成员/高级子页均修改草稿，需返回编辑器点击「保存」生效。

            管理角色卡与绑定到对话：
            1. 编辑资料库：导入卡片后可查看兼容性报告，修改角色描述、多条候选开场白、头像和初始变量，也能维护多套用户身份。资料、开场白、身份和初始变量子页改的都是草稿，子页改完（包括让助手用 JSON 方案修改初始变量草稿后）记得返回资料页点击「保存」。
            2. 会话角色绑定：给某段对话选好角色、用户身份和开场白，并控制当前对话是否开启「渲染角色 HTML」与「启用助手脚本」（Mac 绑定页改完草稿点「保存」才生效，AI 生成回复期间暂不能保存绑定）。绑给空对话时会自动生成开场白；如果对话里只有那一条开场白，换个开场白选项就能直接替换它，已有正常聊天历史不会被清空。解除绑定需在弹窗确认，这会清除该对话的角色运行变量，但聊天消息和角色卡本身都会保留。

            角色正则、互动脚本、自定义宏与七层变量：
            1. 正则与脚本：在角色详情里可分别管理正则规则（可设名称、启用开关、作用对象、正则表达式、替换文本、修剪字符串、五种运行位置及是否作用于显示或提示词，注意修剪字符串里的空格是有意义的）与助手脚本（启用后可在聊天下方显示互动按钮，与角色 HTML 卡片联动更新界面状态；脚本发送消息不会夹带或清空你输入框里没发的草稿，点网页外链会安全跳去系统浏览器）。在列表拖动排序和删除会立即保存，点进单条编辑则需手动点「保存」。
            2. 宏与变量作用域：自定义宏与酒馆变量分属两个独立保存区，修改草稿后要各自点击「保存」。自定义宏名称去掉首尾空格后不能重名（不区分大小写，填宏名时不要带花括号）；变量用 JSON 对象编辑，支持全局、预设、角色、用户身份、当前会话、脚本和单条消息七个作用域（全局与预设跨对话共享，消息级变量对应打开编辑器时最后一条消息的当前版本）。

            隐私与助手边界：已有的角色脚本正文和变量中的敏感键名对使用助手只写不可读。助手可以帮你修改当前页面公开的角色绑定、Persona、自定义宏和变量草稿（确认后仍需你手动点页面上的「保存」），但不会替你删除角色、覆盖导入文件、点击小剧场互动按钮或运行任何网页脚本。
            """
        ),
        GuideSlashCommandsKnowledge.document(),
        GuideDocument(
            id: "speech-input",
            title: "语音输入与转写模型",
            keywords: ["语音输入", "录音", "转写", "音频", "模型", "格式", "试听", "发送前", "发送前试听", "系统听写", "本地语音", "语音转文字"],
            content: """
            「语音输入」控制聊天输入框的麦克风录音方式、音频编码格式（如 `AAC` / `WAV`）、录完是「先转成文字」还是「直接发送原始音频附件」，以及负责转文字的语音模型（只有当前聊天模型本身支持听音频时才适合选原始音频模式，否则请选择转文字模式并配好可用的转写模型）。Mac 在「设置 → 通用 → 语音输入」管理，iPhone 与 Apple Watch 在语音输入设置页配置。

            三端转写模型与手表系统听写说明：
            1. iPhone / iPad / Mac：在支持系统 Speech 框架时可直接使用苹果自带语音识别（`SFSpeechRecognizer`，未选或原模型失效时默认回退到列表首项），也可以选用兼容 OpenAI `Audio Transcriptions` 接口的云端服务，或关联了解码器与 VAD 的本地语音模型。
            2. Apple Watch 特别说明：Apple Watch 的录音转写使用本地语音模型或兼容 OpenAI Audio Transcriptions 的云端服务，不提供 SFSpeechRecognizer 系统模型，也不申请该框架的语音识别权限。已保存的模型选择失效时改用列表首项；列表为空时需先配置模型，若你主动选了「未选择」则保持为空。如果你想在手表上直接用苹果自带听写，打开聊天输入框，再点系统键盘中的听写按钮即可，无需配置转写模型或开启 App 的语音输入开关。

            录音操作与发送前试听：
            录好音或选好音频附件后，不用先发出去就能直接试听：
            - iPhone：在聊天输入框上方直接点播放/暂停，拖动进度条定位。
            - Apple Watch：点待发送的语音附件进入「试听语音」，点播放或暂停，选中进度后转动数码表冠即可快进快退。
            - Mac：点聊天区的麦克风打开独立录音窗口，点击开始才申请麦克风权限并录音；录完可试听、拖进度或重录。若设为转文字模式，手动点「转写」即可识别并编辑后插入输入框草稿；若设为原始音频模式，则会作为待发附件放进输入框，最后仍由你手动点发送（如果在打开录音窗期间改了后台模型设置，关掉重开一次录音窗即可按新配置转写）。
            发送前试听不会发出聊天消息，也不会消耗转写模型请求；发送、移除附件或离开试听页会自动停播。

            隐私与助手边界：使用助手可以在语音设置页帮你修改开关、音频格式和转写模型选择，但读不到你的录音内容或转写出的文字，也不能替你授予麦克风权限、开始录音、播放试听或发送消息。
            """
        ),
        GuideStorageManagementKnowledge.document(),
        GuideDocument(
            id: "tts",
            title: "语音朗读服务",
            keywords: ["TTS", "语音朗读", "声音", "系统音色", "男声", "女声", "语音包", "服务", "API", "自动播放", "HTML", "代码过滤", "朗读内容", "语音合成", "只读台词", "读消息", "system_voice_identifier"],
            content: """
            「语音朗读」（TTS）可以把 AI 回复用语音读出来，支持设备自带的系统语音以及 12 种云端语音合成接口（注意：TTS 服务的 API Key 与聊天模型的 API Key 彼此独立）。iPhone 与 Apple Watch 在语音朗读设置页管理，Mac 在「设置 → 通用 → 语音输出」管理。朗读开关、自动播放、内容过滤（`filter_code_and_html`）、正文筛选模式（`text_selection_mode`）和当前选用服务改完立即保存；在 Mac 上修改朗读方式、系统音色/语速/音调或点进单个语音服务编辑接口参数时改的是草稿，可先试听效果，满意后记得手动点「保存」。

            系统语音音色选择（男声 / 女声与跨设备回退）：
            当播放模式设为「系统」或「自动」时，点击「系统音色」即可进入独立音色选择页（Mac 打开音色选择面板），按「全部 / 男声 / 女声」和语言筛选本机已安装的音色（iPhone 与 Mac 还支持按名称或语言搜索），无需退出页面即可连续点选不同音色并点击「试听 / 停止试听」对比声音；选「跟随系统默认」（空标识 `""`）则沿用系统朗读默认声音。
            如果通过跨设备同步或备份导入的音色标识在当前设备上尚未安装，设置页会提示本机未安装并在实际朗读时自动回退系统默认音色，同时保留原标识不被覆盖。若列表里缺少男声、女声或增强/优质语音包，可前往系统设置下载：iPhone / iPad 打开系统「设置 → 辅助功能 → 朗读与讲话（所选内容朗读）→ 声音」，Apple Watch 打开手表「设置 → 辅助功能 → 实时语音」，Mac 打开「系统设置 → 辅助功能 → 朗读与讲话 → 系统声音」，下载完成后回到本页会自动刷新。

            怎么播放朗读与控制浮窗：
            要用快捷指令听回复，把「听写文本」接到「跟进会话」，选好会话，展开动作并开启「自动朗读回复」。动作会用已选音色朗读工具进度和回复，读完再执行下一步。关闭此选项可以让单条快捷指令静音，未设置时沿用 TTS 的「回复完成后自动朗读」。如需把回答文本交给下一个动作，再开启「等待结果」并选择输出中的「回复内容」。
            开启「自动朗读」后，只会朗读当前对话刚刚生成完成的新回复，翻看历史记录不会自动出声。平时想手动听某条回复，可以从消息的「更多 → 朗读消息」（Mac 在消息右键菜单）点播放，也可以在显示设置的助手气泡功能栏里加上「朗读消息」，直接点气泡下方的小喇叭开始或停止。
            播放时聊天内会出现朗读控制条（云端语音支持拖动进度和调节倍速）。正常读完约 3 秒后控制条自动收起；加载、播放、暂停或报错重试期间保持显示，手动点停止则立即收起（iPhone 导出音频期间或开启系统 VoiceOver 旁白时会贴心保留控制条供你手动关闭）。

            跳过代码与网页标签、只读角色台词（内容过滤）：
            不想让语音机械地念出大段代码或角色卡的 HTML 标签时，可以在「朗读行为」里开启「过滤代码与 HTML 标签」（对应字段 `filter_code_and_html`，默认关闭），并按需配合正文筛选模式（`text_selection_mode`，如读全文或只读引号里的对话台词）。
            开启过滤后，会保留 HTML 里的可见正文，跳过代码围栏、行内代码、HTML 标签属性、注释、脚本、样式及隐藏节点，然后再去按引号、括号或斜体提取台词，避免把网页代码里的属性引号误当成角色台词念出来（若未筛出台词则回退读过滤后的普通正文，正文也为空则静默不读）。过滤只提取源码中的静态文字，不运行 JavaScript，不联网请求外部资源，也不解析外部样式表。点设置页顶部的「朗读内容过滤 → 进一步了解…」可打开独立说明页查看详情。

            隐私与助手边界：使用助手可通过 `system_voice_identifier`、`system_voice_gender_filter`、`system_voice_language_filter`（配合只读的 `effective_system_voice_identifier` 与 `available_system_voices`）、`filter_code_and_html`、`text_selection_mode` 及服务非敏感参数字段生成修改方案，所有改动必须经过原生确认后才会生效（移动端音色选择确认即保存并支持撤销还原原跨设备标识；Mac 全局朗读草稿与服务编辑页草稿确认后还需手动点「保存」）；已保存的语音服务 API Key 只显示为隐藏状态（可写入新密钥替换但不可读取），试听播放、导出音频和下载系统语音包仍由你手动操作。
            """
        ),
        GuideDocument(
            id: "worldbooks",
            title: "世界书与条目触发",
            keywords: ["世界书", "Lorebook", "条目", "关键词", "触发", "递归", "注入", "背景设定", "绑定世界书", "条目没触发", "全部触发"],
            content: """
            「世界书」（Lorebook）由一条条带顺序的设定条目组成，平时静默收着不占上下文，只有聊天内容命中了条目的主关键词（或条目开启了常驻、尚在 Sticky 持续轮数内），才会把对应设定注入到指定提示词位置。iPhone 在「设置 → 世界书」管理，Apple Watch 在「设置 → 拓展功能 → 世界书」进入，Mac 在「设置 → 上下文 → 世界书」管理并可从聊天顶部工具栏快捷绑定。

            怎么把世界书绑定到当前对话：
            开启「在模型选择器中显示世界书」后，从聊天顶部的模型选择器或设置页点「绑定世界书」都会进入同一多选绑定页。在 iPhone 与 Apple Watch 上勾选立即保存，只影响当前对话的手动绑定（Mac 绑定窗口改的是草稿，选好后需手动点「保存」）。注意两件事：
            1. 角色自带的世界书怎么算：绑定页会标出书籍的「角色来源」——当前绑定角色卡内嵌的世界书（`character_book`）和角色扮演设置里的附加世界书会在发请求时自动合并去重；在绑定页取消手动勾选不会卸掉角色自带的世界书，想改角色来源请去角色扮演设置。另外列表显示的「启用条目数」只是打开了开关的总条数，不等于本轮实际注入数。
            2. 多会话共享正文：同一本世界书的正文由所有引用它的对话共用，修改里面的条目会影响所有绑定了它的对话；取消勾选只是解除当前对话绑定，不会删除世界书内容。

            为什么条目「没触发」或「一下子全触发了」：
            1. 连锁递归触发：开启「递归扫描」后，已命中条目的正文里如果出现了其他条目的关键词，就会顺着把后续条目也触发出来，所以大量注入未必是关键词坏了。把某本书的「最大递归层级」设为 `0`，这本书就只扫描原始聊天内容，不参与也不传播连锁触发（就算同时绑了多本书也不会抬高它的上限）。
            2. 导入角色卡内嵌世界书：导入 `character_book` 时会读取它自带的扫描深度和递归设置（没写最大层级且 `recursive_scanning` 为 `false` 时按关闭递归处理）。如果是早期旧版导入的书发现全部触发，进详情页恢复扫描深度并将最大递归层级改为 `0` 保存即可（直接重复导入同一文件可能因正文去重跳过，不会自动改掉旧书配置），同时检查是否有常驻开关全开或单字宽泛关键词。

            保存方式与助手边界：在移动端独立绑定页，助手可通过 `current_session_worldbook_ids` 字段帮你调整当前会话手动绑定的世界书（经确认立即保存并可撤销，不能改角色来源或其他会话）；在单本书详情、条目编辑器以及 Mac 的世界书、条目和绑定编辑器（Mac 绑定使用 `selected_ids` 字段）里，助手确认提案只更新草稿，仍需你手动点击「保存」（搜索状态下暂不能拖动重排书籍）。网址导入页的链接对助手只写不可读，助手不能替你下载导入或删除世界书。
            """
        ),
        GuideDocument(
            id: "daily-pulse",
            title: "每日脉冲生成与送达",
            keywords: ["每日脉冲", "Pulse", "卡片", "继续聊", "选择会话", "接入已有会话", "勾选片段", "定时送达", "关注焦点", "策展", "每日简报", "主动推送卡片"],
            content: """
            「每日脉冲」（Daily Pulse）会根据你近期的聊天脉络、填写的「关注焦点」、未完成的待办任务以及允许参考的外部信息，每天为你整理几张简短的主动情报或话题卡片。你可以从聊天主页入口、Mac 聊天顶部工具栏或相关设置页进入，查看今日卡片、待办任务、喜好反馈记录、外部信号源及送达设置。

            卡片数量与定时提醒怎么设：
            「启用每日脉冲」「首次打开自动补生成」和「定时送达」三个开关分别控制功能总开关、当天第一次打开软件时若还没卡片是否自动补生成，以及是否按设定时间发系统本地通知（在 Mac 上需软件保持运行且未锁定时才能在后台按点准备新卡片，电脑休眠或退出软件期间不保证生成）。
            每天生成的卡片数量至少保留 `1` 张（Apple Watch 在「主动送达」区直接点「卡片数量」输入整数即可保存，并自动同步调整下方的送达时间列表；送达时间均采用 24 小时制，Mac 的送达时间编辑窗口改完草稿后需手动点「保存」）。

            怎么留存卡片与接着聊：
            软件只展示当天的脉冲卡片（为明天提前准备的草稿不会提前剧透）；遇到想长期保留的卡片，可以一键保存为正式的聊天会话，或点「继续聊」直接用完整卡片与默认引子填进新会话输入框草稿。
            如果只想挑卡片里的部分要点，或想把卡片带进正在进行的对话，可以点卡片操作区的「选择会话与内容」打开选择面板：目标可选「新建会话」（将勾选片段作为新会话首条消息归档，并把追问填入草稿）或「接入已有会话」（搜索并选择当前会话、已关联会话或最近会话，把勾选的摘要、推荐理由、详情具体段落/列表项和补充追问安全追加到该会话输入框草稿末尾，保留你原本未发送的输入内容而不覆盖，也不会自动发送）。卡片内容至少保留勾选一项，展开面板底部的折叠预览即可查看完整将写入的内容。

            助手能帮什么与边界：页面加载完成后，使用助手可以在脉冲设置页帮你调整每日卡片数量、关注焦点、明日策展偏好、外部上下文开关及各张卡片的 24 小时制送达时间（普通设置确认即生效，Mac 时间编辑窗口确认后仍需手动点「保存」）；在「选择会话与内容」面板中，助手也可通过 `session_query`、`target`、`selected_segments`、`additional_prompt` 协助筛选目标会话、调整勾选片段与补充追问（提案只更新当前打开面板的草稿，确认后仍需你手动点击面板上的「打开会话」跳转并在聊天框亲自发送）。像「立即生成卡片」、给卡片点喜好反馈、直接归档会话、删除任务或清理历史记录，仍需你点击页面上的原生按钮操作。
            """
        ),
        GuideDocument(
            id: "usage-analytics",
            title: "用量统计口径",
            keywords: ["用量", "统计", "Token", "费用", "请求", "缓存", "趋势", "花了多少钱", "账单估算", "查看消耗"],
            content: """
            「用量统计」根据本机记录的模型接口请求，帮你汇总输入与输出 Token、思考与缓存明细、成功/失败/取消次数以及估算花费，既能看全局仪表盘，也能单独看某一段聊天会话的消耗：
            1. 全局用量统计：从设置的数据管理 / 用量统计入口进入（Mac 位于「设置 → 拓展能力 / 数据管理 → 用量统计」），主页面通过全局总览、最近 52 周请求热力图和按月日历选定日期；点击下方的用量摘要卡片即可打开详细看板，切换当日、近 7 天、近 30 天或全部范围，查看总 Token 与未缓存消耗、Token 构成多色比例条与缓存命中率、时间分布柱状图，以及按提供商、按模型、按来源三个维度的排行榜。
            2. 单个会话统计：iPhone 在会话列表长按某条对话选「分析统计」，Apple Watch 在会话的「更多」操作页进入，Mac 可点聊天顶部工具栏或在左侧会话列表右键任意对话查看（右键查看其他对话不会切换当前聊天窗口），即可浏览该对话的 Token 构成比例卡片与请求状态统计。

            为什么数字和你想的不太一样（统计口径说明）：
            1. 删消息或切版本不会倒扣用量：统计按实际发生并记录下来的请求累加（包含报错重试、自动生成标题等关联请求），不是按当前屏幕上留着的气泡字数现算——所以你切回答版本或删掉某条消息，已经花掉的 Token 不会扣除；把旧对话复制出「分支会话」时也不会把历史消息重复计费，分支与子会话各自独立统计。
            2. 全局看板和单会话卡片按相同口径展示用量。输入、缓存写入、缓存读取、输出和思考是互不重叠的净额，分项完整时相加即为总 Token。输入只计未缓存的输入，输出只计正文。未缓存消耗等于总 Token 减去缓存读取，仍包含缓存写入。接口只返回总量时，这部分用量保留在总 Token 中，不分配给任何一项。
            3. 费用均为本地参考估算：统计页统一按你当前在「模型价格」里填好的单价（支持峰谷分时价、缓存价和按次价）估算，不使用旧消息保存时的历史价格快照，最终实际扣费请以上游服务商账单为准。没配价格的模型请求会提示「无法估算费用」（隐藏费用不等于零花费；早期未记录用量的历史请求或已被你手动清空的统计数据无法事后补算）。

            助手说明：统计页是纯查看页面，没有可由助手修改的设置开关。使用助手可以读取当前选定范围的汇总数字帮你分析消耗（若页面刚打开还在加载，汇总 `summary` 暂时为空，不代表零用量）；切换日期范围、清理统计记录或管理会话仍通过页面控件完成。
            """
        )
    ]
}
