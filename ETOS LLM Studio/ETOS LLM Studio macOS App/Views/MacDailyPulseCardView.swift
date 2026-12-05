import ETOSCore
import SwiftUI

@MainActor
struct MacDailyPulseCardView: View {
    @ObservedObject var model: MacDailyPulseModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var continuationCard: MacDailyPulsePresentation.Card?
    @State private var cachedCard: MacDailyPulsePresentation.Card?
    @State private var pendingWorkspaceNavigation = false
    @State private var isClosingToWorkspace = false
    @State private var visible = false

    private var liveCard: MacDailyPulsePresentation.Card? {
        guard let id = model.selectedCardID else { return nil }
        return model.presentation?.cards[id]
    }

    private var displayedCard: MacDailyPulsePresentation.Card? {
        if let liveCard { return liveCard }
        if isClosingToWorkspace || pendingWorkspaceNavigation { return cachedCard }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let card = displayedCard {
                    Section {
                        HStack(alignment: .firstTextBaseline) {
                            Text(card.source.title)
                                .font(.headline)
                                .textSelection(.enabled)
                            Spacer()
                            feedbackBadge(for: card)
                        }
                        Text(card.source.summary)
                            .textSelection(.enabled)
                    }

                    Section(NSLocalizedString("为什么推荐给你", comment: "")) {
                        Text(card.source.whyRecommended)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    Section(NSLocalizedString("详情", comment: "")) {
                        MacMessageTextView(text: card.detail)
                            .textSelection(.enabled)
                    }

                    if !card.source.suggestedPrompt.isEmpty {
                        Section(NSLocalizedString("建议追问", comment: "")) {
                            Text(card.source.suggestedPrompt)
                                .textSelection(.enabled)
                        }
                    }

                    actionsSection(for: card)
                    feedbackSection(for: card)
                } else if model.presentation == nil || model.isPreparing {
                    ProgressView(NSLocalizedString("正在加载…", comment: ""))
                } else {
                    Text(NSLocalizedString("这张卡片已不可用。", comment: ""))
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(NSLocalizedString("每日脉冲", comment: ""))
            .toolbar {
                if model.isWorking { ProgressView().controlSize(.small) }
                Button(NSLocalizedString("完成", comment: "")) { dismiss() }
            }
            .modifier(MacGuideInspector())
            .sheet(item: $continuationCard, onDismiss: handleContinuationDismiss) { card in
                MacDailyPulseContinuationSheet(
                    card: card,
                    model: model,
                    onOpenConversation: {
                        pendingWorkspaceNavigation = true
                        continuationCard = nil
                    }
                )
            }
            .guideSettingsPageContext(
                id: GuidePageID(rawValue: "mac-pulse-card-\(model.selectedCardID?.uuidString ?? "none")-\(model.revision)"),
                title: NSLocalizedString("每日脉冲", comment: ""),
                documents: [GuideDocumentReference(id: "daily-pulse", title: "Daily Pulse")],
                isActive: visible && continuationCard == nil && !isClosingToWorkspace && model.canEdit && !model.isPreparing && liveCard != nil,
                settings: [
                    .readOnly("card_id", label: NSLocalizedString("卡片", comment: ""), value: { .string(liveCard?.id.uuidString ?? "") }),
                    .readOnly("title", label: NSLocalizedString("标题", comment: ""), value: { .string(liveCard?.source.title ?? "") }),
                    .readOnly("feedback", label: NSLocalizedString("反馈", comment: ""), value: { .string(liveCard?.source.feedback.rawValue ?? "none") }),
                    .readOnly("saved_session_id", label: NSLocalizedString("会话", comment: ""), value: { .string(liveCard?.source.savedSessionID?.uuidString ?? "") })
                ]
            )
        }
        .frame(minWidth: 600, minHeight: 480)
        .onAppear {
            visible = true
            if let liveCard { cachedCard = liveCard }
        }
        .onChange(of: liveCard?.id) { _, _ in
            if let liveCard { cachedCard = liveCard }
        }
        .onDisappear { visible = false }
    }

    private func actionsSection(for card: MacDailyPulsePresentation.Card) -> some View {
        Section(NSLocalizedString("操作", comment: "")) {
            HStack {
                Button {
                    cachedCard = card
                    model.save(card, continueChat: true) {
                        navigateToWorkspace()
                    }
                } label: {
                    Label(
                        NSLocalizedString("继续聊", value: "Continue chat", comment: "快捷打开卡片会话"),
                        systemImage: "arrow.up.right.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)

                Button {
                    cachedCard = card
                    continuationCard = card
                } label: {
                    Label(DailyPulseContinuationLabels.title, systemImage: "bubble.left.and.bubble.right")
                }
                .buttonStyle(.bordered)
                Spacer()
            }

            HStack {
                Button {
                    model.save(card, continueChat: false)
                } label: {
                    Label(
                        card.source.savedSessionID == nil
                            ? NSLocalizedString("保存为会话", comment: "")
                            : NSLocalizedString("已保存为会话", comment: ""),
                        systemImage: card.source.savedSessionID == nil ? "bookmark" : "bookmark.fill"
                    )
                }
                .buttonStyle(.bordered)

                Button {
                    model.addTask(card)
                } label: {
                    Label(
                        card.taskID == nil
                            ? NSLocalizedString("加入 Pulse 任务", comment: "")
                            : NSLocalizedString("已在 Pulse 任务中", comment: ""),
                        systemImage: card.taskID == nil ? "checklist" : "checkmark.circle.fill"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(card.taskID != nil)
                Spacer()
            }
        }
        .disabled(!model.canEdit || model.isPreparing || isClosingToWorkspace)
    }

    private func feedbackSection(for card: MacDailyPulsePresentation.Card) -> some View {
        Section(NSLocalizedString("偏好反馈", value: "Feedback", comment: "脉冲卡片偏好反馈分组")) {
            HStack {
                Button {
                    model.feedback(.liked, card: card)
                } label: {
                    Label(
                        NSLocalizedString("喜欢", comment: ""),
                        systemImage: card.source.feedback == .liked ? "hand.thumbsup.fill" : "hand.thumbsup"
                    )
                }
                .buttonStyle(.bordered)
                .tint(card.source.feedback == .liked ? .pink : nil)

                Button {
                    model.feedback(.disliked, card: card)
                } label: {
                    Label(
                        NSLocalizedString("降权", comment: ""),
                        systemImage: card.source.feedback == .disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                    )
                }
                .buttonStyle(.bordered)
                .tint(card.source.feedback == .disliked ? .orange : nil)

                Button {
                    cachedCard = card
                    isClosingToWorkspace = true
                    model.feedback(.hidden, card: card)
                    dismiss()
                    model.selectedCardID = nil
                } label: {
                    Label(
                        NSLocalizedString("隐藏", comment: ""),
                        systemImage: card.source.feedback == .hidden ? "eye.slash.fill" : "eye.slash"
                    )
                }
                .buttonStyle(.bordered)

                if card.source.feedback != .none {
                    Button {
                        model.feedback(.none, card: card)
                    } label: {
                        Label(NSLocalizedString("重置反馈", comment: ""), systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
            }
        }
        .disabled(!model.canEdit || model.isPreparing || isClosingToWorkspace)
    }

    @ViewBuilder
    private func feedbackBadge(for card: MacDailyPulsePresentation.Card) -> some View {
        switch card.source.feedback {
        case .liked:
            Label(card.feedbackTitle, systemImage: "heart.fill")
                .font(.caption)
                .foregroundStyle(.pink)
        case .disliked:
            Label(card.feedbackTitle, systemImage: "hand.thumbsdown.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        case .hidden:
            Label(card.feedbackTitle, systemImage: "eye.slash.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .none:
            if card.source.savedSessionID != nil {
                Label(NSLocalizedString("已保存", comment: ""), systemImage: "bookmark.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)
            } else {
                Text(card.feedbackTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func handleContinuationDismiss() {
        guard pendingWorkspaceNavigation else { return }
        pendingWorkspaceNavigation = false
        navigateToWorkspace()
    }

    private func navigateToWorkspace() {
        isClosingToWorkspace = true
        dismiss()
        model.completeNavigationToWorkspace {
            openWindow(id: "workspace")
        }
    }
}
