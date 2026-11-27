import Foundation

public enum ProviderBalanceKnowledge {
    public static var reference: GuideDocumentReference {
        GuideDocumentReference(id: "provider-balance-query", title: NSLocalizedString("Balance query", comment: ""))
    }

    // 这些参数仅供阅读，运行时没有平台识别、预填或自动选用规则。
    struct Example: Identifiable {
        var id: String { url }
        let platform: String
        let url: String
        let path: String
        let deduction: String
        let divisor: String
        let currency: String
        let currencyPath: String

        init(_ platform: String, _ url: String, _ path: String, deduction: String = "", divisor: String = "1",
             currency: String = "", currencyPath: String = "") {
            self.platform = platform
            self.url = url
            self.path = path
            self.deduction = deduction
            self.divisor = divisor
            self.currency = currency
            self.currencyPath = currencyPath
        }
    }

    static let examples = [
        Example("New API / One API", "{{origin}}/api/usage/token", "data.total_available", divisor: "500000", currency: "USD"),
        Example("New API / One API", "{{origin}}/api/user/self", "data.quota", divisor: "500000", currency: "USD"),
        Example("DeepSeek", "{{origin}}/user/balance", "balance_infos[0].total_balance", currencyPath: "balance_infos[0].currency"),
        Example("Moonshot (Kimi)", "{{baseURL}}/users/me/balance", "data.available_balance", currency: "CNY / USD"),
        Example("SiliconFlow", "{{origin}}/v1/user/info", "data.totalBalance", currency: "CNY / USD"),
        Example("OpenRouter", "{{origin}}/api/v1/credits", "data.total_credits", deduction: "data.total_usage", currency: "USD")
    ]

    static let document = GuideDocument(
        id: "provider-balance-query", title: "提供商余额查询 · Provider balance queries",
        keywords: ["余额", "额度", "配额", "balance", "credits", "quota", "New API", "One API", "OpenRouter", "DeepSeek", "Moonshot", "Kimi", "SiliconFlow"],
        content: """
        提供商配置 → 余额查询。用 {{origin}} 取协议、域名和端口，用 {{baseURL}} 保留提供商路径并去掉末尾斜杠。/ 开头的路径相对源站。{{apiKey}} 优先取独立访问令牌，否则用本次聊天实际使用的 Key，手动刷新使用首个 Key。启用 Bearer 认证且没有自定义 Authorization 时自动附加认证头。请求头和 POST 正文也支持占位符。只填写用于读取余额的接口。
        使用点号和从零开始的数组下标。余额 = (主字段 − 扣减字段) ÷ 换算除数。扣减字段可留空；动态币种字段命中非空字符串时优先于静态币种。测试请求可在尚未填好提取路径时预览响应。向导先读取本文，按需提案；用户确认仅更新草稿，返回提供商页保存后生效。独立令牌可由用户在原生输入框填写，头按名称更新，避免要求用户把真实秘密发给模型。
        下列示例均使用 GET 和 Bearer 认证。New API / One API 的 token 接口使用聊天 Key；self 接口使用独立系统访问令牌和 New-Api-User 请求头，值为用户数字 ID。示例按 1 USD = 500,000 配额单位换算，站点设置可能不同。DeepSeek 取第一个余额项目，Moonshot 和 SiliconFlow 国内站填 CNY，国际站填 USD。OpenRouter 使用有账户余额读取权限的管理 Key，已购额度需减去累计用量。OpenAI、Google Gemini 和 Anthropic 官方普通聊天 Key 目前没有对应的剩余余额查询接口。
        用量统计 → 余额可手动刷新单个或全部提供商。自动刷新只在助手最终回复后执行，同一提供商间隔至少 60 秒。失败显示原因，上次成功金额仍标有成功时间。

        Open Provider Settings → Balance query. {{origin}} is the scheme, host and optional port. {{baseURL}} retains the provider path without its trailing slash. A leading / resolves against the origin. {{apiKey}} uses the independent token first, otherwise the successful chat request's key (the primary key for manual refresh). Bearer authentication supplies Authorization unless explicitly overridden. Header values and POST bodies also support placeholders. Use a read-only balance endpoint.
        Use dotted paths and zero-based array indices. Balance = (balance field − optional deduction) ÷ divisor. A nonempty dynamic currency overrides the static currency. Send a test request to inspect the JSON even before the paths are valid. Guide proposals update the draft after confirmation. Save on the provider page to apply. Enter tokens in the native field. Proposed headers update by name and preserve other values.
        All examples below use GET and Bearer auth. For New API / One API use the current chat key for token quota. For account quota use a separate system access token plus the New-Api-User header containing the numeric user ID. The example assumes 500,000 quota units per USD. Check the site's conversion rate. DeepSeek uses the first balance entry. For Moonshot and SiliconFlow choose CNY for China or USD for the international site. OpenRouter requires a management key and subtracts cumulative usage from purchased credits. OpenAI, Google Gemini and Anthropic do not expose a remaining balance endpoint for ordinary chat keys.
        Refresh one or all providers in Usage Analytics. Automatic refresh runs after a final reply with a 60-second cooldown per provider. After a failure the last successful amount remains dated.

        平台 / Provider | GET URL | 主字段 / Balance | 扣减 / Deduction | 除数 / Divisor | 币种 / Currency | 币种字段 / Currency path
        """ + "\n" + examples.map { [$0.platform, $0.url, $0.path, $0.deduction, $0.divisor, $0.currency, $0.currencyPath].joined(separator: " | ") }.joined(separator: "\n")
    )
}
