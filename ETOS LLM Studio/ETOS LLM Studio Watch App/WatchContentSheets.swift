// ============================================================================
// WatchContentSheets.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件负责 watchOS 主聊天界面使用的导入与请求控制 Sheet。
// ============================================================================

import SwiftUI
import Foundation
import ETOSCore

struct WatchGlobalToolPermissionView: View {
    let request: ToolPermissionRequest
    let onDecision: (ToolPermissionDecision) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var permissionCenter = ToolPermissionCenter.shared

    private var toolName: String {
        request.displayName ?? request.toolName
    }

    private var argumentText: String {
        watchFormattedToolCallJSONOrRaw(request.arguments)
    }

    private var decisionItems: [(decision: ToolPermissionDecision, label: String, iconName: String)] {
        [
            (.allowOnce, NSLocalizedString("允许", comment: ""), "checkmark.circle.fill"),
            (.deny, NSLocalizedString("拒绝", comment: ""), "xmark.circle.fill"),
            (.supplement, NSLocalizedString("补充提示", comment: ""), "text.badge.plus"),
            (.allowForTool, NSLocalizedString("保持允许", comment: ""), "checkmark.shield.fill"),
            (.allowAll, NSLocalizedString("完全权限", comment: ""), "shield.fill")
        ]
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(toolName)
                                .font(.headline)
                            Text(NSLocalizedString("等待你的审批后继续执行。", comment: ""))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let reviewSummary = request.autoReviewSummary {
                                Text(reviewSummary)
                                    .font(.caption2)
                                    .foregroundStyle(request.autoReviewRiskLevel == .high ? .red : .orange)
                            }
                            if let countdownText {
                                Text(countdownText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "hand.raised.circle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section(NSLocalizedString("工具参数", comment: "Tool detail arguments section title")) {
                    WatchToolCallLongTextPreview(
                        title: NSLocalizedString("工具参数", comment: "Tool detail arguments section title"),
                        text: argumentText,
                        usesMonospacedFont: true,
                        lineLimit: 6
                    )
                }

                Section(NSLocalizedString("审批操作", comment: "")) {
                    ForEach(Array(decisionItems.enumerated()), id: \.offset) { _, item in
                        Button {
                            onDecision(item.decision)
                            dismiss()
                        } label: {
                            Label(item.label, systemImage: item.iconName)
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("调用工具", comment: ""))
        }
    }

    private var countdownText: String? {
        guard let remaining = permissionCenter.autoApproveRemainingSeconds(for: request) else {
            return nil
        }
        return String(format: NSLocalizedString("将在 %ds 后自动允许", comment: ""), remaining)
    }

}

struct WatchImportSourceView: View {
    @Binding var source: String
    let history: [String]
    let isImporting: Bool
    let title: String
    let placeholder: String
    let progressTitle: String
    let confirmTitle: String
    let onImport: () -> Void
    let onCancel: () -> Void

    private var canImport: Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isImporting
    }

    var body: some View {
        Form {
            Section {
                TextField(placeholder, text: $source.watchKeyboardNewlineBinding())
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)

                if isImporting {
                    ProgressView(progressTitle)
                }
            }

            if !history.isEmpty {
                Section(NSLocalizedString("最近链接", comment: "")) {
                    ForEach(history, id: \.self) { item in
                        Button {
                            source = item
                        } label: {
                            HStack(spacing: 6) {
                                Text(item)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                if source == item {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(NSLocalizedString("取消", comment: ""), action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(confirmTitle, action: onImport)
                    .disabled(!canImport)
            }
        }
    }
}

// 独立的请求控制快速面板，供输入框左划快捷入口使用
struct WatchQuickRequestControlsView: View {
    let runnableModel: RunnableModel
    let sessionID: UUID?
    let isLocked: Bool
    let onDone: () -> Void

    @ObservedObject private var appConfig = AppConfigStore.shared
    @State private var state: ModelRequestBodyControlState?
    @State private var pendingSaveTask: Task<Void, Never>?
    @State private var sliderDescriptors: [String: ModelRequestBodyControlSliderDescriptor] = [:]
    @State private var localAgentMode = LocalAgentMode.chat
    @State private var localAgentModeSelectionRevision: UInt = 0
    @State private var sessionApprovalMode = SessionToolApprovalMode.followGlobal
    @State private var sessionApprovalModeRevision: UInt = 0
    @State private var hasActiveRun = false
    @State private var isLocalAgentModeReady = false
    @State private var isSessionApprovalModeReady = false

    var body: some View {
        let controls = runnableModel.model.requestBodyControls.filter(\.isEnabled)
        List {
            if appConfig.localLinuxEnabled, let sessionID {
                Section(NSLocalizedString("会话模式", comment: "Watch local Agent mode section")) {
                    Picker(NSLocalizedString("模式", comment: "Watch local Agent mode picker"), selection: Binding(
                        get: { localAgentMode },
                        set: { mode in
                            guard localAgentMode != mode else { return }
                            localAgentModeSelectionRevision &+= 1
                            localAgentMode = mode
                        }
                    )) {
                        ForEach(LocalAgentMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .disabled(isLocked || hasActiveRun || !isLocalAgentModeReady)
                    .onChange(of: localAgentMode) { _, mode in
                        _ = Persistence.saveLocalAgentMode(mode, sessionID: sessionID)
                    }
                    if hasActiveRun {
                        Text(NSLocalizedString("当前 Agent Run 尚未结束；请先在任务页停止它，再切换会话模式。", comment: "Active Agent run mode switch guidance"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let sessionID {
                Section(
                    NSLocalizedString(
                        "tool.approval.sessionOverride.label",
                        value: "Session Tool Approval",
                        comment: ""
                    )
                ) {
                    Picker(
                        NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: ""),
                        selection: Binding(
                            get: { sessionApprovalMode },
                            set: { updated in
                                guard sessionApprovalMode != updated else { return }
                                sessionApprovalModeRevision &+= 1
                                sessionApprovalMode = updated
                            }
                        )
                    ) {
                        ForEach(SessionToolApprovalMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .disabled(isLocked || !isSessionApprovalModeReady)
                    .onChange(of: sessionApprovalMode) { _, updated in
                        Task.detached(priority: .userInitiated) {
                            _ = Persistence.saveSessionToolApprovalMode(updated, sessionID: sessionID)
                        }
                    }
                }
            }

            if controls.isEmpty && sessionID == nil {
                Text(NSLocalizedString("当前模型没有可用请求控制。", comment: ""))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controls) { control in
                    switch control.kind {
                    case .toggle:
                        Toggle(isOn: toggleBinding(for: control)) {
                            Text(control.title)
                        }
                        .disabled(state == nil)
                    case .optionGroup:
                        NavigationLink {
                            if let descriptor = sliderDescriptors[control.id] {
                                WatchRequestBodySliderView(
                                    runnableModel: runnableModel,
                                    control: control,
                                    descriptor: descriptor,
                                    onCommit: { position in
                                        updateSliderPosition(
                                            position,
                                            for: control,
                                            descriptor: descriptor
                                        )
                                    },
                                    onDone: onDone
                                )
                            } else {
                                WatchRequestBodyControlDetailView(
                                    runnableModel: runnableModel,
                                    control: control,
                                    onDone: onDone
                                )
                            }
                        } label: {
                            HStack {
                                Text(control.title)
                                if let descriptor = sliderDescriptors[control.id],
                                   let state {
                                    Spacer()
                                    Text(descriptor.displayValue(at: descriptor.position(in: state)))
                                        .etFont(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("请求控制", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .disabled(state == nil)
        .task(id: runnableModel.id) {
            await ChatService.shared.waitForInitialPersistenceStateIfNeeded()
            await loadState()
            if let sessionID {
                let selectionRevision = localAgentModeSelectionRevision
                let approvalRevision = sessionApprovalModeRevision
                let sessionState = await Task.detached(priority: .userInitiated) {
                    let run = Persistence.loadLatestConversationRun(sessionID: sessionID)
                    return (
                        mode: Persistence.localAgentMode(sessionID: sessionID),
                        approvalMode: Persistence.sessionToolApprovalMode(sessionID: sessionID),
                        hasActiveRun: run.map { !$0.status.isTerminal } ?? false
                    )
                }.value
                if !Task.isCancelled,
                   localAgentModeSelectionRevision == selectionRevision {
                    localAgentMode = sessionState.mode
                }
                if !Task.isCancelled,
                   sessionApprovalModeRevision == approvalRevision {
                    sessionApprovalMode = sessionState.approvalMode
                }
                hasActiveRun = sessionState.hasActiveRun
                isLocalAgentModeReady = !Task.isCancelled
                isSessionApprovalModeReady = !Task.isCancelled
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cloudSyncLocalDataDidChange)) { _ in
            guard let sessionID else { return }
            Task {
                hasActiveRun = await Task.detached(priority: .utility) {
                    Persistence.loadLatestConversationRun(sessionID: sessionID).map { !$0.status.isTerminal } ?? false
                }.value
            }
        }
    }

    private func toggleBinding(for control: ModelRequestBodyControl) -> Binding<Bool> {
        Binding(
            get: {
                state?.toggleValuesByControlID[control.id] ?? control.defaultIsActive
            },
            set: { isActive in
                guard var updatedState = state else { return }
                updatedState.toggleValuesByControlID[control.id] = isActive
                state = updatedState
                enqueueToggleSave(isActive, controlID: control.id)
            }
        )
    }

    private func loadState() async {
        state = nil
        let modelKey = runnableModel.id
        let modelControls = runnableModel.model.requestBodyControls
        let loaded = await Task.detached(priority: .userInitiated) {
            let loadedState = ModelRequestBodyControlRuntimeStore.state(
                forModelKey: modelKey,
                controls: modelControls
            )
            let descriptors: [String: ModelRequestBodyControlSliderDescriptor] = Dictionary(
                uniqueKeysWithValues: modelControls.compactMap { control in
                    guard control.isSliderEnabled,
                          let descriptor = ModelRequestBodyControlSliderDescriptor(control: control) else {
                        return nil
                    }
                    return (control.id, descriptor)
                }
            )
            return (loadedState, descriptors)
        }.value
        guard !Task.isCancelled else { return }
        state = loaded.0
        sliderDescriptors = loaded.1
    }

    private func enqueueToggleSave(_ isActive: Bool, controlID: String) {
        let previousSaveTask = pendingSaveTask
        let modelKey = runnableModel.id
        let modelControls = runnableModel.model.requestBodyControls
        pendingSaveTask = Task(priority: .utility) {
            await previousSaveTask?.value
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                ModelRequestBodyControlRuntimeStore.saveToggleValue(
                    isActive,
                    forControlID: controlID,
                    forModelKey: modelKey,
                    controls: modelControls
                )
            }.value
        }
    }

    private func updateSliderPosition(
        _ position: Double,
        for control: ModelRequestBodyControl,
        descriptor: ModelRequestBodyControlSliderDescriptor
    ) {
        guard var updatedState = state else { return }
        let normalizedPosition = descriptor.normalized(position)
        updatedState.sliderPositionsByControlID[control.id] = normalizedPosition
        updatedState.selectedOptionIDsByControlID[control.id] = descriptor.nearestOptionID(
            at: normalizedPosition
        )
        state = updatedState
    }
}

private struct WatchRequestBodyControlDetailView: View {
    let runnableModel: RunnableModel
    let control: ModelRequestBodyControl
    let onDone: () -> Void
    @State private var state: ModelRequestBodyControlState

    init(
        runnableModel: RunnableModel,
        control: ModelRequestBodyControl,
        onDone: @escaping () -> Void
    ) {
        self.runnableModel = runnableModel
        self.control = control
        self.onDone = onDone
        _state = State(initialValue: runnableModel.requestBodyControlState)
    }

    var body: some View {
        List {
            switch control.kind {
            case .toggle:
                Toggle(isOn: toggleBinding(for: control)) {
                    Text(control.title)
                }
            case .optionGroup:
                if control.options.isEmpty {
                    Text(NSLocalizedString("这个控制还没有选项。", comment: ""))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(control.options) { option in
                        Button {
                            state.selectedOptionIDsByControlID[control.id] = option.id
                            saveState()
                        } label: {
                            HStack {
                                Text(option.title)
                                Spacer()
                                if selectedOptionID(for: control) == option.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(control.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(NSLocalizedString("完成", comment: ""), action: onDone)
            }
        }
    }

    private func toggleBinding(for control: ModelRequestBodyControl) -> Binding<Bool> {
        Binding(
            get: { state.toggleValuesByControlID[control.id] ?? control.defaultIsActive },
            set: { newValue in
                state.toggleValuesByControlID[control.id] = newValue
                saveState()
            }
        )
    }

    private func selectedOptionID(for control: ModelRequestBodyControl) -> String {
        state.selectedOptionIDsByControlID[control.id]
            ?? control.defaultOptionID
            ?? control.options.first?.id
            ?? ""
    }

    private func saveState() {
        state = ModelRequestBodyControlCompiler.normalized(state, for: runnableModel.model.requestBodyControls)
        runnableModel.saveRequestBodyControlState(state)
    }
}

struct WatchAskUserInputView: View {
    let request: AppToolAskUserInputRequest
    let privacyNotice: String?
    let navigationTitle: String
    let dismissesAfterSubmit: Bool
    let dismissesAfterCancel: Bool
    let onSubmit: ([AppToolAskUserInputQuestionAnswer]) -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedOptionIDsByQuestion: [String: Set<String>] = [:]
    @State private var otherTextByQuestion: [String: String] = [:]
    @State private var currentQuestionIndex = 0
    @State private var hasHandledAction = false

    init(
        request: AppToolAskUserInputRequest,
        privacyNotice: String? = nil,
        navigationTitle: String = NSLocalizedString("结构化问答", comment: ""),
        dismissesAfterSubmit: Bool = true,
        dismissesAfterCancel: Bool = true,
        onSubmit: @escaping ([AppToolAskUserInputQuestionAnswer]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.request = request
        self.privacyNotice = privacyNotice
        self.navigationTitle = navigationTitle
        self.dismissesAfterSubmit = dismissesAfterSubmit
        self.dismissesAfterCancel = dismissesAfterCancel
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    private var canSubmit: Bool {
        request.questions.allSatisfy { question in
            !question.required || isQuestionAnswered(question)
        }
    }

    private var currentQuestion: AppToolAskUserInputQuestion? {
        guard request.questions.indices.contains(currentQuestionIndex) else { return nil }
        return request.questions[currentQuestionIndex]
    }

    private var progressText: String {
        let total = max(request.questions.count, 1)
        let current = min(currentQuestionIndex + 1, total)
        return "\(current) / \(total)"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let title = request.title, !title.isEmpty {
                        Text(title)
                            .etFont(.headline)
                    } else {
                        Text(NSLocalizedString("请补充信息", comment: ""))
                            .etFont(.headline)
                    }
                    if let description = request.description, !description.isEmpty {
                        Text(description)
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let privacyNotice, !privacyNotice.isEmpty {
                        Text(privacyNotice)
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(progressText)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let question = currentQuestion {
                    Section {
                        ForEach(question.options) { option in
                            Button {
                                toggleOption(question: question, optionID: option.id)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: optionIconName(question: question, optionID: option.id))
                                        .foregroundStyle(.blue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.label)
                                            .foregroundStyle(.primary)
                                        if let description = option.description, !description.isEmpty {
                                            Text(description)
                                                .etFont(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(
                                !AppToolAskUserInputAnswerPolicy.canSelectOption(
                                    type: question.type,
                                    customText: otherTextByQuestion[question.id]
                                )
                            )
                        }
                    } header: {
                        HStack(spacing: 4) {
                            Text(question.question)
                            if question.required {
                                Text("*")
                                    .foregroundStyle(.red)
                            }
                        }
                    }

                    Section {
                        if question.allowOther {
                            TextField(
                                NSLocalizedString("请输入自定义偏好", comment: ""),
                                text: Binding(
                                    get: { otherTextByQuestion[question.id, default: ""] },
                                    set: { newValue in
                                        otherTextByQuestion[question.id] = newValue
                                        if AppToolAskUserInputAnswerPolicy.shouldClearSelectedOptionsAfterTypingCustomText(
                                            type: question.type,
                                            customText: newValue
                                        ) {
                                            selectedOptionIDsByQuestion[question.id] = []
                                        }
                                    }
                                )
                            )
                        }
                        Button(skipButtonTitle(for: question)) {
                            handleSkipOrSubmit(for: question)
                        }
                        .disabled(!canContinue(from: question))
                    }
                } else {
                    Section {
                        Text(NSLocalizedString("暂无可填写问题", comment: ""))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        goToPreviousQuestion()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(currentQuestionIndex == 0)
                    .opacity(currentQuestionIndex == 0 ? 0.45 : 1)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("取消", comment: "")) {
                        handleCancelAndDismiss()
                    }
                }
            }
            .onAppear {
                resetSelectionState()
                hasHandledAction = false
            }
            .onChange(of: request) {
                resetSelectionState()
                hasHandledAction = false
            }
            .onDisappear {
                guard !hasHandledAction else { return }
                onCancel()
            }
        }
    }

    private func optionIconName(question: AppToolAskUserInputQuestion, optionID: String) -> String {
        let isSelected = selectedOptionIDsByQuestion[question.id, default: []].contains(optionID)
        switch question.type {
        case .singleSelect:
            return isSelected ? "largecircle.fill.circle" : "circle"
        case .multiSelect:
            return isSelected ? "checkmark.square.fill" : "square"
        }
    }

    private func toggleOption(question: AppToolAskUserInputQuestion, optionID: String) {
        guard AppToolAskUserInputAnswerPolicy.canSelectOption(
            type: question.type,
            customText: otherTextByQuestion[question.id]
        ) else {
            return
        }
        switch question.type {
        case .singleSelect:
            let current = selectedOptionIDsByQuestion[question.id, default: []]
            if current.contains(optionID) {
                selectedOptionIDsByQuestion[question.id] = []
            } else {
                selectedOptionIDsByQuestion[question.id] = [optionID]
                autoAdvanceIfNeeded(afterSelecting: question)
            }
        case .multiSelect:
            var current = selectedOptionIDsByQuestion[question.id, default: []]
            if current.contains(optionID) {
                current.remove(optionID)
            } else {
                current.insert(optionID)
            }
            selectedOptionIDsByQuestion[question.id] = current
        }
    }

    private func autoAdvanceIfNeeded(afterSelecting question: AppToolAskUserInputQuestion) {
        guard question.type == .singleSelect else { return }
        if isLastQuestion(question) {
            if canSubmit {
                submit()
            }
            return
        }
        guard canContinue(from: question) else { return }
        currentQuestionIndex = min(currentQuestionIndex + 1, request.questions.count - 1)
    }

    private func goToPreviousQuestion() {
        guard currentQuestionIndex > 0 else { return }
        currentQuestionIndex -= 1
    }

    private func handleSkipOrSubmit(for question: AppToolAskUserInputQuestion) {
        guard canContinue(from: question) else { return }
        if isLastQuestion(question) {
            submit()
            return
        }
        currentQuestionIndex = min(currentQuestionIndex + 1, request.questions.count - 1)
    }

    private func isQuestionAnswered(_ question: AppToolAskUserInputQuestion) -> Bool {
        let selected = selectedOptionIDsByQuestion[question.id] ?? []
        return AppToolAskUserInputAnswerPolicy.hasAnswer(
            selectedOptionIDs: selected,
            customText: otherTextByQuestion[question.id]
        )
    }

    private func canContinue(from question: AppToolAskUserInputQuestion) -> Bool {
        if question.required && !isQuestionAnswered(question) {
            return false
        }
        if isLastQuestion(question) {
            return canSubmit
        }
        return true
    }

    private func isLastQuestion(_ question: AppToolAskUserInputQuestion) -> Bool {
        request.questions.last?.id == question.id
    }

    private func skipButtonTitle(for question: AppToolAskUserInputQuestion) -> String {
        if isLastQuestion(question) {
            return request.submitLabel
        }
        return isQuestionAnswered(question) ? NSLocalizedString("下一题", comment: "") : NSLocalizedString("跳过", comment: "")
    }

    private func submit() {
        let answers = request.questions.map { question -> AppToolAskUserInputQuestionAnswer in
            let selectedIDs = question.options
                .map(\.id)
                .filter { selectedOptionIDsByQuestion[question.id, default: []].contains($0) }
            let selectedLabels = question.options
                .filter { selectedOptionIDsByQuestion[question.id, default: []].contains($0.id) }
                .map(\.label)
            let otherText = AppToolAskUserInputAnswerPolicy.normalizedCustomText(
                otherTextByQuestion[question.id]
            )
            return AppToolAskUserInputQuestionAnswer(
                questionID: question.id,
                question: question.question,
                type: question.type,
                selectedOptionIDs: selectedIDs,
                selectedOptionLabels: selectedLabels,
                otherText: otherText
            )
        }
        hasHandledAction = true
        onSubmit(answers)
        if dismissesAfterSubmit {
            dismiss()
        }
    }

    private func handleCancelAndDismiss() {
        if dismissesAfterCancel {
            hasHandledAction = true
        }
        onCancel()
        if dismissesAfterCancel {
            dismiss()
        }
    }

    private func resetSelectionState() {
        selectedOptionIDsByQuestion = [:]
        otherTextByQuestion = [:]
        currentQuestionIndex = 0
    }
}

struct FullErrorContentView: View {
    let content: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(content)
                    .etFont(.system(.caption, design: .monospaced))
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(NSLocalizedString("完整响应", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("完成", comment: "")) { dismiss() }
                }
            }
        }
    }
}
