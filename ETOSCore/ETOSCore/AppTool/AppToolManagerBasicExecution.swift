// ============================================================================
// AppToolManagerBasicExecution.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载本地拓展工具中的基础交互类工具执行逻辑。
// ============================================================================

import Foundation

extension AppToolManager {
    func executeShowWidget(argumentsJSON: String, sourceSessionID: UUID?, sourceMessageID: UUID?) async throws -> String {
        let result = try await Task.detached(priority: .userInitiated) {
            let messages: [ChatMessage] = try sourceSessionID.map { id in
                // 续聊只继承当前会话保存的最近原文，不追溯来源会话或其其他回复分支。
                let retained = try Persistence.loadConversationContinuationContext(for: id)?.retainedMessages ?? []
                return retained + (ChatService.shared.runtimeMessagesSnapshot(for: id) ?? ChatService.shared.messagesSnapshot(for: id))
            } ?? []
            return try ToolWidgetEngine.execute(argumentsJSON, messages: messages)
        }.value
        if let payload = result.snapshot, payload.presentation == .floating, let sourceSessionID {
            let request = ToolWidgetFloatingRequest(sessionID: sourceSessionID, sourceMessageID: sourceMessageID, payload: payload)
            #if os(iOS) || os(macOS)
            ToolWidgetFloatingController.shared.observe(ChatService.shared)
            ToolWidgetFloatingController.shared.requestPresentation(request)
            #endif
            NotificationCenter.default.post(name: .toolWidgetFloatingRequested, object: request)
        }
        return result.json
    }

    func executeAskUserInput(
        argumentsJSON: String,
        sourceSessionID: UUID?,
        sourceMessageID: UUID?
    ) throws -> String {
        struct AskUserInputArgs: Decodable {
            struct Question: Decodable {
                struct Option: Decodable {
                    let id: String?
                    let label: String
                    let description: String?
                }

                let id: String?
                let question: String
                let type: String
                let options: [Option]
                let allow_other: Bool?
                let required: Bool?
            }

            let request_id: String?
            let title: String?
            let description: String?
            let submit_label: String?
            let questions: [Question]
        }

        guard let argsData = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(AskUserInputArgs.self, from: argsData) else {
            throw AppToolExecutionError.invalidArguments(
                NSLocalizedString("错误：无法解析 ask_user_input 的参数，请提供 questions。", comment: "Ask user input tool invalid arguments")
            )
        }

        var seenQuestionIDs: Set<String> = []
        let normalizedQuestions = args.questions.enumerated().compactMap { questionIndex, question -> AppToolAskUserInputQuestion? in
            let questionText = question.question.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !questionText.isEmpty else { return nil }

            let normalizedTypeRaw = question.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let type = AppToolAskUserInputQuestionType(rawValue: normalizedTypeRaw) else { return nil }

            let baseQuestionID = Self.normalizedQuestionID(question.id, fallbackIndex: questionIndex)
            let questionID = Self.uniqueIdentifier(from: baseQuestionID, seen: &seenQuestionIDs)
            var seenOptionIDs: Set<String> = []
            let normalizedOptions = question.options.enumerated().compactMap { optionIndex, option -> AppToolAskUserInputOption? in
                let label = option.label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { return nil }
                let baseID = Self.normalizedOptionalText(option.id) ?? "option_\(optionIndex + 1)"
                let optionID = Self.uniqueIdentifier(from: baseID, seen: &seenOptionIDs)
                return AppToolAskUserInputOption(
                    id: optionID,
                    label: label,
                    description: Self.normalizedOptionalText(option.description)
                )
            }
            guard !normalizedOptions.isEmpty else { return nil }

            return AppToolAskUserInputQuestion(
                id: questionID,
                question: questionText,
                type: type,
                options: normalizedOptions,
                allowOther: question.allow_other ?? false,
                required: question.required ?? true
            )
        }

        guard !normalizedQuestions.isEmpty else {
            throw AppToolExecutionError.invalidArguments(
                NSLocalizedString("错误：ask_user_input 至少需要一个有效问题，且每个问题都要包含非空 question、合法 type 和非空 options。", comment: "Ask user input tool invalid normalized questions")
            )
        }

        let requestID = Self.normalizedRequestID(args.request_id)
        let request = AppToolAskUserInputRequest(
            requestID: requestID,
            title: Self.normalizedOptionalText(args.title),
            description: Self.normalizedOptionalText(args.description),
            submitLabel: Self.normalizedOptionalText(args.submit_label) ?? NSLocalizedString("提交", comment: "Ask user input default submit label"),
            questions: normalizedQuestions,
            sourceSessionID: sourceSessionID,
            sourceMessageID: sourceMessageID
        )

        let receipt = AppToolUIRequestDeliveryReceipt()
        var userInfo = request.userInfo
        userInfo[AppToolUIRequestDeliveryReceipt.userInfoKey] = receipt
        NotificationCenter.default.post(
            name: .appToolAskUserInputRequested,
            object: nil,
            userInfo: userInfo
        )
        guard let delivery = receipt.delivery else {
            throw AppToolExecutionError.uiRequestUnavailable
        }

        let payload: [String: Any] = [
            "request_id": request.requestID,
            "question_count": request.questions.count,
            "displayed": delivery == .displayed,
            "queued": delivery == .queued,
            "await_user_supplement": true
        ]
        return prettyPrintedJSONString(from: payload)
    }

    func executeEchoText(argumentsJSON: String) throws -> String {
        struct EchoArgs: Decodable {
            let text: String
        }

        guard let argsData = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(EchoArgs.self, from: argsData) else {
            throw AppToolExecutionError.invalidArguments(
                NSLocalizedString("错误：无法解析 echo_text 的参数，请提供 text 字段。", comment: "Echo tool invalid arguments")
            )
        }

        let text = args.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw AppToolExecutionError.invalidArguments(
                NSLocalizedString("错误：echo_text 的 text 不能为空。", comment: "Echo tool empty text")
            )
        }

        return String(
            format: NSLocalizedString("文本回显结果：%@", comment: "Echo tool result format"),
            text
        )
    }

    func executeFillUserInput(
        argumentsJSON: String,
        sourceSessionID: UUID?,
        sourceMessageID: UUID?
    ) throws -> String {
        struct FillUserInputArgs: Decodable {
            let text: String
            let mode: String?
        }

        guard let argsData = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(FillUserInputArgs.self, from: argsData) else {
            throw AppToolExecutionError.invalidArguments(
                NSLocalizedString("错误：无法解析 fill_user_input 的参数，请提供 text。", comment: "Fill user input tool invalid arguments")
            )
        }

        let content = args.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            throw AppToolExecutionError.invalidArguments(
                NSLocalizedString("错误：fill_user_input 的 text 不能为空。", comment: "Fill user input tool empty text")
            )
        }

        let mode = AppToolInputDraftMode(rawValue: (args.mode ?? AppToolInputDraftMode.replace.rawValue).lowercased()) ?? .replace
        let request = AppToolInputDraftRequest(
            text: args.text,
            mode: mode,
            sourceSessionID: sourceSessionID,
            sourceMessageID: sourceMessageID
        )
        let receipt = AppToolUIRequestDeliveryReceipt()
        var userInfo = request.userInfo
        userInfo[AppToolUIRequestDeliveryReceipt.userInfoKey] = receipt
        NotificationCenter.default.post(
            name: .appToolFillUserInputRequested,
            object: nil,
            userInfo: userInfo
        )
        guard let delivery = receipt.delivery else {
            throw AppToolExecutionError.uiRequestUnavailable
        }

        let payload: [String: Any] = [
            "mode": mode.rawValue,
            "characterCount": args.text.count,
            "applied": delivery == .applied,
            "queued": delivery == .queued
        ]
        return prettyPrintedJSONString(from: payload)
    }
}
