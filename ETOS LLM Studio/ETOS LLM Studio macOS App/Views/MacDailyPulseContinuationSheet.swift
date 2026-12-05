import ETOSCore
import SwiftUI

struct MacDailyPulseContinuationSheet: View {
    let card: MacDailyPulsePresentation.Card
    @ObservedObject var model: MacDailyPulseModel
    let onOpenConversation: () -> Void
    @EnvironmentObject private var workspace: MacWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor = DailyPulseContinuationEditor()
    @State private var isArchivePreviewExpanded = false
    @State private var isDraftPreviewExpanded = false

    private var destinationModeBinding: Binding<DailyPulseContinuationEditor.DestinationMode> {
        Binding(
            get: { editor.destinationMode },
            set: { editor.selectDestinationMode($0) }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                destinationSection
                contentSection
                promptSection
                previewSection
            }
            .formStyle(.grouped)
            .navigationTitle(DailyPulseContinuationLabels.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("取消", value: "Cancel", comment: "放弃脉冲选择")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(DailyPulseContinuationLabels.confirm) {
                        submit()
                    }
                    .disabled(!editor.canSubmit || !model.canEdit || model.isPreparing)
                }
            }
            .modifier(MacGuideInspector())
            .guideSettingsPageContext(
                id: GuidePageID(rawValue: "macos-daily-pulse-continuation-\(card.id)-\(editor.presentationID)"),
                title: DailyPulseContinuationLabels.title,
                documents: [GuideDocumentReference(id: "daily-pulse", title: "Daily Pulse")],
                isActive: editor.content != nil && !editor.isSubmitting && model.canEdit && !model.isPreparing,
                settings: editor.guideSettings
            )
        }
        .disabled(editor.isSubmitting)
        .interactiveDismissDisabled(editor.isSubmitting)
        .frame(minWidth: 540, idealWidth: 580, minHeight: 460, idealHeight: 540)
        .task {
            if let service = workspace.service {
                await editor.prepare(card: card.source, prepared: card.selectableContent, service: service)
            }
        }
    }

    private var destinationSection: some View {
        Section {
            if editor.hasAnyEligibleSessions {
                Picker(DailyPulseContinuationLabels.target, selection: destinationModeBinding) {
                    Text(DailyPulseContinuationLabels.newSession)
                        .tag(DailyPulseContinuationEditor.DestinationMode.newSession)
                    Text(DailyPulseContinuationLabels.existingSession)
                        .tag(DailyPulseContinuationEditor.DestinationMode.existingSession)
                }
                .pickerStyle(.segmented)
            } else {
                Label(DailyPulseContinuationLabels.newSession, systemImage: "plus.bubble")
                    .foregroundStyle(.primary)
            }

            if editor.destinationMode == .existingSession && editor.hasAnyEligibleSessions {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(DailyPulseContinuationLabels.search, text: $editor.query)
                    if !editor.query.isEmpty {
                        Button {
                            editor.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if editor.targetIsMissing {
                    Label(DailyPulseContinuationLabels.missing, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                if editor.candidates.isEmpty {
                    Text(DailyPulseContinuationLabels.noMatchingSessions)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(editor.candidates) { row in
                        sessionRow(row)
                    }
                }
            }
        } header: {
            Text(DailyPulseContinuationLabels.target)
        } footer: {
            if !editor.hasAnyEligibleSessions {
                Text(DailyPulseContinuationLabels.noEligibleSessions)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(
                    editor.destinationMode == .newSession
                        ? DailyPulseContinuationLabels.newSessionHint
                        : DailyPulseContinuationLabels.existingSessionHint
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func sessionRow(_ row: DailyPulseSessionCandidate) -> some View {
        let isSelected = editor.target == .existing(row.id)
        return Button {
            editor.target = .existing(row.id)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(row.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !row.statusBadges.isEmpty {
                        Text(row.statusBadges.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.tint)
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.displayTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var contentSection: some View {
        Section {
            if let content = editor.content {
                ForEach(content.segments) { item in
                    segmentRow(item)
                }
            } else {
                ProgressView()
            }
        } header: {
            HStack {
                Text(DailyPulseContinuationLabels.content)
                Spacer()
                if editor.content != nil {
                    Button(DailyPulseContinuationLabels.all) {
                        editor.selectAll()
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .disabled(editor.isAllSelected)
                }
            }
        } footer: {
            if editor.selectedIDs.count == 1 {
                Text(DailyPulseContinuationLabels.minimumSelection)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func segmentRow(_ item: DailyPulseSelectableSegment) -> some View {
        let isSelected = editor.selectedIDs.contains(item.id)
        let isLastSelected = isSelected && editor.selectedIDs.count == 1
        return Button {
            editor.setSelected(item.id, included: !isSelected)
        } label: {
            HStack(alignment: .top) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .imageScale(.large)
                VStack(alignment: .leading) {
                    Label(item.label, systemImage: item.kind.iconName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(item.previewText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLastSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var promptSection: some View {
        Section {
            TextField(DailyPulseContinuationLabels.prompt, text: $editor.additionalPrompt, axis: .vertical)
                .lineLimit(2...5)
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        if let text = editor.text {
            Section {
                if editor.target == .new {
                    DisclosureGroup(DailyPulseContinuationLabels.archive, isExpanded: $isArchivePreviewExpanded) {
                        Text(text.archive)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                DisclosureGroup(DailyPulseContinuationLabels.preview, isExpanded: $isDraftPreviewExpanded) {
                    Text(editor.draftAddition.isEmpty ? DailyPulseContinuationLabels.emptyDraft : editor.draftAddition)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } header: {
                Text(DailyPulseContinuationLabels.previewSection)
            } footer: {
                VStack(alignment: .leading) {
                    Text(DailyPulseContinuationLabels.review)
                    if editor.failed {
                        Text(DailyPulseContinuationLabels.unavailable)
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        } else if editor.failed {
            Section {
                Text(DailyPulseContinuationLabels.unavailable)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func submit() {
        Task {
            let openedID = await editor.submit { source, target, text in
                await model.continueCard(source, runID: card.runID, target: target, text: text)
            }
            if openedID != nil {
                onOpenConversation()
            }
        }
    }
}
