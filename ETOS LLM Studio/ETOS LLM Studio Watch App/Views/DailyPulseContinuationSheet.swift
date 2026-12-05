import ETOSCore
import SwiftUI

struct DailyPulseContinuationSheet: View {
    let card: DailyPulseCard
    let runID: UUID
    @ObservedObject var viewModel: ChatViewModel
    let onOpen: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor = DailyPulseContinuationEditor(candidateLimit: 6)

    var body: some View {
        NavigationStack {
            List {
                Section(DailyPulseContinuationLabels.target) {
                    newSessionRow
                    if editor.targetIsMissing {
                        Label(DailyPulseContinuationLabels.missing, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if editor.hasAnyEligibleSessions {
                    Section(DailyPulseContinuationLabels.recentSessions) {
                        TextField(DailyPulseContinuationLabels.search, text: $editor.query.watchKeyboardNewlineBinding())
                        if editor.candidates.isEmpty {
                            Text(DailyPulseContinuationLabels.noMatchingSessions)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(editor.candidates) { row in
                                existingSessionRow(row)
                            }
                        }
                    }
                }

                Section {
                    if let content = editor.content {
                        if !editor.isAllSelected {
                            Button {
                                editor.selectAll()
                            } label: {
                                Label(DailyPulseContinuationLabels.all, systemImage: "checkmark.circle")
                            }
                        }
                        ForEach(content.segments) { item in
                            segmentRow(item)
                        }
                    } else {
                        ProgressView()
                    }
                } header: {
                    Text(DailyPulseContinuationLabels.content)
                } footer: {
                    if editor.selectedIDs.count == 1 {
                        Text(DailyPulseContinuationLabels.minimumSelection)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    TextField(DailyPulseContinuationLabels.prompt, text: $editor.additionalPrompt.watchKeyboardNewlineBinding())
                }

                if let text = editor.text {
                    Section {
                        if editor.target == .new {
                            NavigationLink {
                                ScrollView {
                                    Text(text.archive)
                                        .font(.caption2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding()
                                }
                                .navigationTitle(DailyPulseContinuationLabels.archive)
                            } label: {
                                Label(DailyPulseContinuationLabels.archive, systemImage: "doc.text")
                            }
                        }
                        NavigationLink {
                            ScrollView {
                                Text(editor.draftAddition.isEmpty ? DailyPulseContinuationLabels.emptyDraft : editor.draftAddition)
                                    .font(.caption2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding()
                            }
                            .navigationTitle(DailyPulseContinuationLabels.preview)
                        } label: {
                            Label(DailyPulseContinuationLabels.preview, systemImage: "text.bubble")
                        }
                    } header: {
                        Text(DailyPulseContinuationLabels.previewSection)
                    } footer: {
                        Text(DailyPulseContinuationLabels.review)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if editor.failed {
                    Section {
                        Text(DailyPulseContinuationLabels.unavailable)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        Label(DailyPulseContinuationLabels.confirm, systemImage: "arrow.up.right.circle.fill")
                    }
                    .disabled(!editor.canSubmit)
                }
            }
            .navigationTitle(DailyPulseContinuationLabels.title)
            .guideSettingsPageContext(
                id: GuidePageID(rawValue: "watch-daily-pulse-continuation-\(card.id)-\(editor.presentationID)"),
                title: DailyPulseContinuationLabels.title,
                documents: [GuideDocumentReference(id: "daily-pulse", title: "Daily Pulse")],
                isActive: editor.content != nil && !editor.isSubmitting,
                settings: editor.guideSettings
            )
            .watchGuideEntry()
        }
        .disabled(editor.isSubmitting)
        .interactiveDismissDisabled(editor.isSubmitting)
        .task { await editor.prepare(card: card, service: viewModel.chatService) }
    }

    private var newSessionRow: some View {
        let isSelected = editor.target == .new
        return Button {
            editor.target = .new
        } label: {
            HStack {
                Label(DailyPulseContinuationLabels.newSession, systemImage: "plus.bubble")
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func existingSessionRow(_ row: DailyPulseSessionCandidate) -> some View {
        let isSelected = editor.target == .existing(row.id)
        return Button {
            editor.target = .existing(row.id)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(row.title)
                        .lineLimit(2)
                    if !row.statusBadges.isEmpty {
                        Text(row.statusBadges.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
        .accessibilityLabel(row.displayTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                VStack(alignment: .leading) {
                    Text(item.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(item.previewText)
                        .font(.footnote)
                        .lineLimit(2)
                }
            }
        }
        .disabled(isLastSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func submit() {
        Task {
            let openedID = await editor.submit { source, target, text in
                await viewModel.continueDailyPulseCard(source, from: runID, target: target, text: text)
            }
            if let openedID {
                dismiss()
                onOpen(openedID)
            }
        }
    }
}
