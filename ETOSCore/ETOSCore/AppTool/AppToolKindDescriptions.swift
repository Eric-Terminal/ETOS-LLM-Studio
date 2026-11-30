// ============================================================================
// AppToolKindDescriptions.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载本地拓展工具发送给模型的自然语言说明。
// ============================================================================

import Foundation

extension AppToolKind {
    public var toolDescription: String {
        switch self {
        case .showWidget:
            return NSLocalizedString(
                "widget.protocol.description",
                value: "Create, edit or read an HTML Widget on the visible conversation branch. create (default) requires widget_code. Reuse widget_id for a full rewrite. edit requires widget_id and exact-text edits or changed metadata. read without an ID lists Widgets; read with an ID returns the latest source, optionally by line range. Use responsive HTML fragments inside the provided host. Use floating only on explicit user request. Apple Watch opens Widgets full screen.",
                comment: "发送给模型的版本化网页卡片协议"
            )
        case .askUserInput:
            return NSLocalizedString(
                "向用户展示结构化问答面板。支持 single_select / multi_select、可选的“其他输入”、必填校验与自定义提交按钮文案。此工具用于在回答前收集关键信息，调用后应等待用户补充。",
                comment: "Ask user input tool description sent to model"
            )
        case .getSystemTime:
            return NSLocalizedString(
                "获取当前设备系统时间。无需参数；当用户询问当前时间、日期或需要实时本地时间线索时调用。",
                comment: "Get system time tool description sent to model"
            )
        case .echoText:
            return NSLocalizedString(
                "示例工具：把 text 参数中的文本原样返回，仅用于验证本地拓展工具链路与参数生成是否正常。",
                comment: "Example echo tool description sent to model"
            )
        case .fillUserInput:
            return NSLocalizedString(
                "把文本放入用户当前聊天输入框。text 为要填入的内容；mode=replace 会覆盖输入框，mode=append 会追加到末尾。适合为用户准备可编辑的草稿，而不是直接代替用户发送。",
                comment: "Fill user input tool description sent to model"
            )
        case .executeJSCJavaScript:
            return NSLocalizedString(
                "使用 Apple JavaScriptCore（JSC）执行一段同步 JavaScript 算法代码。代码必须声明 function main(input)，工具会把 input 作为 JSON 值传入，并返回 main 的 JSON 可序列化结果与 console 输出。能力边界：不提供 Node.js、require/import、文件系统、原生网络 API、长时间后台任务或 Promise 返回值，适合计算、解析、格式转换等本地算法。此工具只在支持 JSC 的平台暴露。",
                comment: "Execute JSC JavaScript description sent to model"
            )
        case .createCustomJSCJSTool:
            return NSLocalizedString(
                "创建或覆盖一个 AI 可复用的 JavaScriptCore（JSC）自定义工具。脚本会保存到应用 Application Support 下的 CustomJSTools 独立目录，每个工具包含 manifest.json 与 script.js。脚本必须声明同步 function main(input)，创建前会用 validation_input 试运行；如果工具需要参数，请提供一份能通过校验的 validation_input，否则验证失败不会保存。以后会以 app_custom_jsc_<tool_id> 暴露给模型。能力边界：没有 Node.js、文件系统、原生网络 API 或 Promise 返回值能力。",
                comment: "Create custom JSC JS tool description sent to model"
            )
        case .executeWebKitJavaScript:
            return NSLocalizedString(
                "使用 watchOS 系统 WebKit JavaScript bridge 执行一段同步 JavaScript 算法代码。代码必须声明 function main(input)，工具会把 input 作为 JSON 值传入，并返回 main 的 JSON 可序列化结果与 console 输出。能力边界：这是 WebKit JS bridge，不是 JavaScriptCore.framework；不提供 Node.js、require/import、文件系统、原生网络 API、外部页面 DOM 或 Promise 返回值。此工具只在 watchOS 暴露。",
                comment: "Execute WebKit JavaScript description sent to model"
            )
        case .createCustomWebKitJSTool:
            return NSLocalizedString(
                "创建或覆盖一个 AI 可复用的 watchOS WebKit JavaScript bridge 自定义工具。脚本会保存到应用 Application Support 下的 CustomJSTools 独立目录，每个工具包含 manifest.json 与 script.js。脚本必须声明同步 function main(input)，创建前会用 validation_input 试运行；如果工具需要参数，请提供一份能通过校验的 validation_input，否则验证失败不会保存。以后会以 app_custom_webkit_js_<tool_id> 暴露给模型。能力边界：这是 WebKit JS bridge，不是 JavaScriptCore.framework；没有 Node.js、文件系统、原生网络 API、外部页面 DOM 或 Promise 返回值能力。",
                comment: "Create custom WebKit JS tool description sent to model"
            )
        case .editMemory:
            return NSLocalizedString(
                "编辑或归档长期记忆。先从列表或搜索中核对目标正文，再使用同一条目的 label 和 version。遇到冲突时重新读取并核对目标。",
                comment: "Memory edit tool description sent to model"
            )
        case .submitFeedbackTicket:
            return NSLocalizedString(
                "向反馈助手提交一条问题或建议工单。title 和 detail 必填；category 可选 bug 或 suggestion（默认 bug）；可附带复现步骤、预期行为、实际行为、补充信息，或引用本机 Linux 诊断编号。",
                comment: "Submit feedback ticket tool description sent to model"
            )
        case .listSandboxDirectory:
            return NSLocalizedString(
                "查看应用沙盒 Documents 目录中的文件与子目录。path 留空时表示根目录，只能访问沙盒内部路径。",
                comment: "List sandbox directory description sent to model"
            )
        case .readSandboxFile:
            return NSLocalizedString(
                "读取应用沙盒 Documents 目录中的 UTF-8 文本文件。只能访问沙盒内部路径。",
                comment: "Read sandbox file description sent to model"
            )
        case .writeSandboxFile:
            return NSLocalizedString(
                "写入或覆盖应用沙盒 Documents 目录中的 UTF-8 文本文件。只能访问沙盒内部路径。",
                comment: "Write sandbox file description sent to model"
            )
        case .searchSandboxFiles:
            return NSLocalizedString(
                "按路径名或 UTF-8 文本内容搜索应用沙盒 Documents 目录下的文件。只能访问沙盒内部路径。",
                comment: "Search sandbox files description sent to model"
            )
        case .readSandboxFileChunk:
            return NSLocalizedString(
                "按行号分块读取应用沙盒 Documents 目录中的 UTF-8 文本文件，适合大文件场景。只能访问沙盒内部路径。",
                comment: "Read sandbox file chunk description sent to model"
            )
        case .moveSandboxItem:
            return NSLocalizedString(
                "在应用沙盒 Documents 目录内移动或重命名文件、子目录。只能访问沙盒内部路径。",
                comment: "Move sandbox item description sent to model"
            )
        case .copySandboxItem:
            return NSLocalizedString(
                "在应用沙盒 Documents 目录内复制文件或子目录，可选是否覆盖已有路径。只能访问沙盒内部路径。",
                comment: "Copy sandbox item description sent to model"
            )
        case .createSandboxDirectory:
            return NSLocalizedString(
                "在应用沙盒 Documents 目录内创建目录，可选自动创建父目录。只能访问沙盒内部路径。",
                comment: "Create sandbox directory description sent to model"
            )
        case .batchEditSandboxFile:
            return NSLocalizedString(
                "按多条规则批量编辑应用沙盒 Documents 目录中的 UTF-8 文本文件。只能访问沙盒内部路径。",
                comment: "Batch edit sandbox file description sent to model"
            )
        case .listMemories:
            return NSLocalizedString(
                "分页列出长期记忆并支持关键词筛选，可选择是否包含归档记忆。",
                comment: "List memories description sent to model"
            )
        case .listSQLiteTables:
            return NSLocalizedString(
                "列出指定 SQLite 数据库（chat/config/memory）的表与字段结构，可选返回建表 SQL。",
                comment: "List SQLite tables description sent to model"
            )
        case .querySQLite:
            return NSLocalizedString(
                "执行只读 SQL 查询。database 选择 chat/config/memory；sql 仅支持 SELECT/WITH/PRAGMA 且必须是单条语句；parameters 可选，用于按顺序绑定 ? 占位符；max_rows 默认 50。",
                comment: "Query SQLite description sent to model"
            )
        case .mutateSQLite:
            return NSLocalizedString(
                "执行写入 SQL。database 选择 chat/config/memory；sql 仅支持 INSERT/UPDATE/DELETE/REPLACE 且必须是单条语句；parameters 可选；UPDATE/DELETE 默认要求带 WHERE，除非 allow_without_where=true。",
                comment: "Mutate SQLite description sent to model"
            )
        case .undoSandboxMutation:
            return NSLocalizedString(
                "撤销最近一次由拓展工具造成的沙盒文件修改。",
                comment: "Undo sandbox mutation description sent to model"
            )
        case .diffSandboxFile:
            return NSLocalizedString(
                "比较应用沙盒 Documents 目录中文本文件的当前内容与拟修改内容之间的差异，只能访问沙盒内部路径。",
                comment: "Diff sandbox file description sent to model"
            )
        case .editSandboxFile:
            return NSLocalizedString(
                "按旧文本和新文本对应用沙盒 Documents 目录中的 UTF-8 文本文件做局部替换。只能访问沙盒内部路径。",
                comment: "Edit sandbox file description sent to model"
            )
        case .deleteSandboxItem:
            #if os(macOS)
            return NSLocalizedString("删除应用沙盒 Documents 目录中的文件或子目录。只能访问沙盒内部路径，不能删除 Documents 根目录。", comment: "Delete sandbox item description sent to model") + " " + filePathDescription("")
            #else
            return NSLocalizedString(
                "删除文件或子目录。相对路径和 app:// 访问 Documents；Agent 模式还可访问 linux:// 与 mount:// 后端。Documents 与挂载根本身保持为文件空间边界；linux:/// 会递归清空 guest 根目录。",
                comment: "Delete sandbox item description sent to model"
            )
            #endif
        }
    }
}
