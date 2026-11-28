// ============================================================================
// MacChatMessageAuxViews.swift
// ============================================================================
// ETOS LLM Studio (macOS)
//
// 承载桌面聊天消息的图片附件预览组件与消息历史/工具调用 JSON 编辑弹窗。
// ============================================================================

import AppKit
import ETOSCore
import SwiftUI

struct MacAttachmentImage: View {
    let url: URL
    var maximumHeight: CGFloat = 320
    @State private var image: NSImage?
    @State private var didFinishLoading = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: maximumHeight)
            } else if didFinishLoading {
                Label(NSLocalizedString("无法加载图片", comment: ""), systemImage: "photo.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            didFinishLoading = false
            image = nil
            let result = await DisplayImageLoader.shared.image(
                at: url,
                target: DisplayImageTarget(
                    size: CGSize(width: 600, height: maximumHeight),
                    scale: 2,
                    fillsBounds: false
                )
            )
            guard !Task.isCancelled else { return }
            image = result?.image
            didFinishLoading = true
        }
    }
}

struct MacMessageEditor: View {
    @EnvironmentObject private var workspace: MacWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    let message: ChatMessage
    let sessionID: UUID
    @State private var content: String
    @State private var reasoning: String
    @State private var toolJSON = "[]"
    @State private var isPrepared = false
    @State private var showsTools = false
    @State private var isSaving = false
    @State private var error: String?

    init(message: ChatMessage, sessionID: UUID) {
        self.message = message
        self.sessionID = sessionID
        _content = State(initialValue: message.content)
        _reasoning = State(initialValue: message.reasoningContent ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack {
                Text(NSLocalizedString("编辑消息", comment: ""))
                    .font(.headline)
                TextEditor(text: $content)
                    .font(.body)
                if message.role == .assistant {
                    DisclosureGroup(NSLocalizedString("思考过程", comment: "")) {
                        TextEditor(text: $reasoning)
                            .font(.body)
                            .frame(minHeight: 120)
                    }
                }
                if message.role == .assistant || message.role == .tool {
                    Button(NSLocalizedString("工具调用 JSON", comment: "")) { showsTools = true }
                        .disabled(!isPrepared)
                }
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                HStack {
                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) { dismiss() }
                    Spacer()
                    Button(NSLocalizedString("保存", comment: "")) {
                        isSaving = true
                        let text = content, reasoning = reasoning, json = toolJSON
                        Task {
                            defer { isSaving = false }
                            do {
                                let edited = try await Task.detached(priority: .userInitiated) {
                                    var edited = message
                                    edited.content = text
                                    edited.reasoningContent = reasoning.isEmpty ? nil : reasoning
                                    if message.role == .assistant || message.role == .tool {
                                        let calls = try MessageToolCallEditingSupport.parse(json)
                                        edited.toolCalls = calls.isEmpty ? nil : calls
                                    }
                                    return edited
                                }.value
                                try await workspace.updateMessage(edited, original: message, sessionID: sessionID)
                                dismiss()
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving || !isPrepared)
                }
            }
            .padding()
            .disabled(isSaving || !workspace.canModifyCurrentHistory || workspace.currentSession?.id != sessionID)
            .navigationDestination(isPresented: $showsTools) {
                MessageToolCallsEditor(json: $toolJSON)
            }
            .task {
                guard !isPrepared else { return }
                do {
                    let json = try await Task.detached(priority: .utility) {
                        try MessageToolCallEditingSupport.editableJSON(message.toolCalls)
                    }.value
                    if !Task.isCancelled {
                        toolJSON = json
                        isPrepared = true
                    }
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .guidePageContext(
                descriptor: GuidePageDescriptor(
                    id: GuidePageID(rawValue: "mac-message-editor-\(sessionID)-\(message.id)"),
                    title: NSLocalizedString("编辑消息", comment: ""),
                    documents: [
                        GuideDocumentReference(id: "macos-workspace", title: "macOS Workspace"),
                        GuideDocumentReference(id: "message-tool-call-editing", title: NSLocalizedString("工具调用 JSON", comment: ""))
                    ]
                ),
                isActive: !showsTools && workspace.canModifyCurrentHistory && workspace.currentSession?.id == sessionID,
                snapshot: {
                    GuidePageSnapshot(fields: [
                        "content": GuideSnapshotField(label: NSLocalizedString("消息", comment: ""), value: .string(GuideSnapshotField.hiddenValue), access: .writeOnly),
                        "reasoning": GuideSnapshotField(label: NSLocalizedString("思考过程", comment: ""), value: .string(GuideSnapshotField.hiddenValue), access: .writeOnly),
                        "editing_mode": GuideSnapshotField(label: NSLocalizedString("编辑方式", comment: ""), value: .string("manual_draft_until_save"), access: .readOnly),
                        "saving": GuideSnapshotField(label: NSLocalizedString("保存中", comment: ""), value: .bool(isSaving), access: .readOnly)
                    ])
                }
            )
        }
        .modifier(MacGuideInspector())
        .interactiveDismissDisabled(isSaving)
        .frame(minWidth: 500, minHeight: 350)
    }
}
