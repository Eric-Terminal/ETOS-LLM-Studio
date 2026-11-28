// ============================================================================
// ToolApprovalReviewerModelCatalog.swift
// ============================================================================
// ETOS LLM Studio
//
// 在后台队列预计算可供智能自动审批选用的已激活聊天模型目录，避免在三端 SwiftUI 渲染链路中遍历整理。
// ============================================================================

import Combine
import Foundation

public struct ToolApprovalReviewerModelSnapshot: Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        public let id: String
        public let modelDisplayName: String
        public let providerName: String

        public var combinedTitle: String {
            "\(modelDisplayName) (\(providerName))"
        }

        public init(id: String, modelDisplayName: String, providerName: String) {
            self.id = id
            self.modelDisplayName = modelDisplayName
            self.providerName = providerName
        }
    }

    public let items: [Item]
    public let allowedIDsIncludingDefault: [String]
    public let itemsByID: [String: Item]

    public init(providers: [Provider]) {
        var collected: [Item] = []
        for provider in providers {
            for model in provider.models where model.isActivated && model.isConversationModel && model.isChatModel {
                let runnable = RunnableModel(provider: provider, model: model)
                collected.append(Item(
                    id: runnable.id,
                    modelDisplayName: model.displayName,
                    providerName: provider.name
                ))
            }
        }
        items = collected
        allowedIDsIncludingDefault = [""] + collected.map(\.id)
        itemsByID = Dictionary(uniqueKeysWithValues: collected.map { ($0.id, $0) })
    }
}

@MainActor
public final class ToolApprovalReviewerModelCatalog: ObservableObject {
    public static let shared = ToolApprovalReviewerModelCatalog()

    @Published public private(set) var snapshot: ToolApprovalReviewerModelSnapshot
    private var cancellable: AnyCancellable?

    public init(chatService: ChatService = .shared) {
        snapshot = ToolApprovalReviewerModelSnapshot(providers: chatService.providersSubject.value)
        let queue = DispatchQueue(label: "com.etos.tool.approval.model-catalog", qos: .userInitiated)
        cancellable = chatService.providersSubject
            .receive(on: queue)
            .map(ToolApprovalReviewerModelSnapshot.init(providers:))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] prepared in
                self?.snapshot = prepared
            }
    }

    public func displayTitle(for identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSLocalizedString(
                "tool.approval.reviewerModel.followSession",
                value: "Follow Current Session Model",
                comment: "Default reviewer model option"
            )
        }
        if let item = snapshot.itemsByID[trimmed] {
            return item.combinedTitle
        }
        return NSLocalizedString(
            "tool.approval.reviewerModel.unavailable",
            value: "Selected Model Unavailable",
            comment: "Unavailable reviewer model label"
        )
    }
}
