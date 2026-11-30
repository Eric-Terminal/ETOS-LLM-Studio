// ============================================================================
// AppToolManagerExecution.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载本地拓展工具执行入口，并按工具领域分发到具体执行文件。
// ============================================================================

import Foundation

extension AppToolManager {
    static func executeResolvedTool(
        kind: AppToolKind,
        argumentsJSON: String,
        current: AppToolManager,
        sourceSessionID: UUID?,
        sourceMessageID: UUID?
    ) async throws -> String {
        switch kind {
        case .showWidget:
            return try await current.executeShowWidget(argumentsJSON: argumentsJSON, sourceSessionID: sourceSessionID, sourceMessageID: sourceMessageID)
        case .getSystemTime:
            return SystemTimeContextFormatter.description()
        case .askUserInput:
            return try current.executeAskUserInput(
                argumentsJSON: argumentsJSON,
                sourceSessionID: sourceSessionID,
                sourceMessageID: sourceMessageID
            )
        case .echoText:
            return try current.executeEchoText(argumentsJSON: argumentsJSON)
        case .fillUserInput:
            return try current.executeFillUserInput(
                argumentsJSON: argumentsJSON,
                sourceSessionID: sourceSessionID,
                sourceMessageID: sourceMessageID
            )
        case .executeJSCJavaScript:
            return try await current.executeJavaScript(argumentsJSON: argumentsJSON, engine: .javaScriptCore)
        case .createCustomJSCJSTool:
            return try await current.executeCreateCustomJSTool(argumentsJSON: argumentsJSON, engine: .javaScriptCore)
        case .executeWebKitJavaScript:
            return try await current.executeJavaScript(argumentsJSON: argumentsJSON, engine: .webKitBridge)
        case .createCustomWebKitJSTool:
            return try await current.executeCreateCustomJSTool(argumentsJSON: argumentsJSON, engine: .webKitBridge)
        case .editMemory:
            return try await current.executeEditMemory(
                argumentsJSON: argumentsJSON,
                context: MemoryMutationContext(
                    origin: .tool,
                    sourceSessionID: sourceSessionID,
                    sourceMessageID: sourceMessageID,
                    sourceToolName: kind.toolName
                )
            )
        case .submitFeedbackTicket:
            return try await current.executeSubmitFeedbackTicket(argumentsJSON: argumentsJSON)
        case .listSandboxDirectory:
            return try await current.executeListSandboxDirectory(argumentsJSON: argumentsJSON)
        case .readSandboxFile:
            return try await current.executeReadSandboxFile(argumentsJSON: argumentsJSON)
        case .writeSandboxFile:
            return try await current.executeWriteSandboxFile(argumentsJSON: argumentsJSON)
        case .searchSandboxFiles:
            return try await current.executeSearchSandboxFiles(argumentsJSON: argumentsJSON)
        case .readSandboxFileChunk:
            return try await current.executeReadSandboxFileChunk(argumentsJSON: argumentsJSON)
        case .moveSandboxItem:
            return try await current.executeMoveSandboxItem(argumentsJSON: argumentsJSON)
        case .copySandboxItem:
            return try await current.executeCopySandboxItem(argumentsJSON: argumentsJSON)
        case .createSandboxDirectory:
            return try await current.executeCreateSandboxDirectory(argumentsJSON: argumentsJSON)
        case .batchEditSandboxFile:
            return try await current.executeBatchEditSandboxFile(argumentsJSON: argumentsJSON)
        case .listMemories:
            return try await current.executeListMemories(argumentsJSON: argumentsJSON)
        case .listSQLiteTables:
            return try await current.executeListSQLiteTables(argumentsJSON: argumentsJSON)
        case .querySQLite:
            return try await current.executeQuerySQLite(argumentsJSON: argumentsJSON)
        case .mutateSQLite:
            return try await current.executeMutateSQLite(argumentsJSON: argumentsJSON)
        case .undoSandboxMutation:
            return try await current.executeUndoSandboxMutation()
        case .diffSandboxFile:
            return try await current.executeDiffSandboxFile(argumentsJSON: argumentsJSON)
        case .editSandboxFile:
            return try await current.executeEditSandboxFile(argumentsJSON: argumentsJSON)
        case .deleteSandboxItem:
            return try await current.executeDeleteSandboxItem(argumentsJSON: argumentsJSON)
        }
    }
}
