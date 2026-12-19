// ============================================================================
// ChatViewNavigationBar.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载 ChatView 顶部 Telegram 风格导航栏与选择器开关逻辑。
// ============================================================================

import SwiftUI
import ETOSCore

extension ChatView {
    /// Telegram 风格导航栏
    @ViewBuilder
    var telegramNavBar: some View {
        HStack(spacing: 12) {
            navBarSessionButton

            Spacer(minLength: 12)

            Button {
                presentModelPickerSheet()
            } label: {
                navBarCenterPill
            }
            .buttonStyle(.plain)

            Spacer(minLength: 12)

            navBarQuickActionButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, navBarVerticalPadding)
        .opacity(isChatQuickActionFolderPresented ? 0 : 1)
        .allowsHitTesting(!isChatQuickActionFolderPresented)
        .accessibilityHidden(isChatQuickActionFolderPresented)
    }

    @ViewBuilder
    var navBarSessionButton: some View {
        if isMessageSelectionMode {
            Menu {
                Button {
                    exitMessageSelection()
                } label: {
                    Label(NSLocalizedString("退出多选", comment: "Exit message selection mode"), systemImage: "xmark.circle")
                }

                Button {
                    invertMessageSelection()
                } label: {
                    Label(NSLocalizedString("反选", comment: "Invert message selection"), systemImage: "arrow.left.arrow.right.circle")
                }

                Button {
                    isSelectedMessagesExportPresented = true
                } label: {
                    Label(NSLocalizedString("导出所选", comment: "Export selected messages"), systemImage: "square.and.arrow.up")
                }
                .disabled(selectedMessageIDs.isEmpty)

                Button(role: .destructive) {
                    showSelectedMessagesDeleteConfirm = true
                } label: {
                    Label(NSLocalizedString("删除所选", comment: "Delete selected messages"), systemImage: "trash")
                }
                .disabled(selectedMessageIDs.isEmpty)
            } label: {
                navBarMessageSelectionLabel
            }
            .buttonStyle(.plain)
        } else {
            Button {
                presentSessionPicker()
            } label: {
                navBarSessionLabel
            }
            .buttonStyle(.plain)
        }
    }

    var navBarMessageSelectionLabel: some View {
        navBarIconSurface(
            Image(systemName: "ellipsis")
                .etFont(.system(size: 17, weight: .semibold))
                .foregroundColor(TelegramColors.primaryText(for: resolvedTopChromeColorScheme))
                .frame(width: navBarIconSize, height: navBarIconSize),
            strokeColor: Color.red.opacity(0.7),
            lineWidth: 1
        )
            .contentShape(Circle())
            .accessibilityLabel(
                String(
                    format: NSLocalizedString("批量操作，已选择 %d 条消息", comment: "Selected messages batch menu accessibility label"),
                    selectedMessageIDs.count
                )
            )
    }

    var navBarSessionLabel: some View {
        navBarIconSurface(
            Image(systemName: navBarSessionIconName)
                .etFont(.system(size: 17, weight: .semibold))
                .foregroundColor(TelegramColors.primaryText(for: resolvedTopChromeColorScheme))
                .frame(width: navBarIconSize, height: navBarIconSize),
            strokeColor: TelegramColors.glassStroke(
                for: resolvedTopChromeColorScheme,
                emphasized: isSessionPickerPresented
            ),
            lineWidth: 0.6
        )
            .contentShape(Circle())
            .accessibilityLabel(navBarSessionAccessibilityLabel)
    }

    func navBarIconLabel(systemName: String, accessibilityLabel: String) -> some View {
        navBarIconSurface(
            Image(systemName: systemName)
                .etFont(.system(size: 17, weight: .semibold))
                .foregroundColor(TelegramColors.primaryText(for: resolvedTopChromeColorScheme))
                .frame(width: navBarIconSize, height: navBarIconSize),
            strokeColor: TelegramColors.glassStroke(for: resolvedTopChromeColorScheme),
            lineWidth: 0.5
        )
            .contentShape(Circle())
            .accessibilityLabel(accessibilityLabel)
    }

    var navBarCenterPill: some View {
        Group {
            if #available(iOS 26.0, *), isLiquidGlassEnabled {
                navBarCenterPillContent
                    .environment(\.colorScheme, resolvedTopChromeColorScheme)
                    .background(Capsule().fill(navBarGlassOverlayColor))
                    .glassEffect(.clear.interactive(), in: Capsule())
            } else {
                navBarCenterPillContent
                    .environment(\.colorScheme, resolvedTopChromeColorScheme)
                    .background(navBarPillBackground)
            }
        }
        .overlay(
            Capsule()
                .stroke(
                    TelegramColors.glassStroke(
                        for: resolvedTopChromeColorScheme,
                        emphasized: isModelPickerPresented
                    ),
                    lineWidth: 0.6
                )
        )
        .shadow(color: TelegramColors.glassShadow(for: resolvedTopChromeColorScheme), radius: 6, x: 0, y: 2)
    }

    var navBarCenterPillContent: some View {
        let primaryText = TelegramColors.primaryText(for: resolvedTopChromeColorScheme)
        let secondaryText = TelegramColors.secondaryText(for: resolvedTopChromeColorScheme)

        return VStack(spacing: navBarPillSpacing) {
            MarqueeText(
                content: viewModel.currentSession?.name ?? NSLocalizedString("新的对话", comment: ""),
                uiFont: navBarTitleFont
            )
            .foregroundColor(primaryText)
            .allowsHitTesting(false)

            if viewModel.activatedConversationModels.isEmpty {
                MarqueeText(content: NSLocalizedString("选择模型以开始", comment: ""), uiFont: navBarSubtitleFont)
                    .foregroundColor(secondaryText)
                    .allowsHitTesting(false)
            } else {
                MarqueeText(content: modelSubtitle, uiFont: navBarSubtitleFont)
                    .foregroundColor(secondaryText)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, navBarPillVerticalPadding)
        .frame(height: navBarPillHeight)
        .overlay(alignment: .trailing) {
            Image(systemName: isModelPickerPresented ? "chevron.up" : "chevron.down")
                .etFont(.system(size: 11, weight: .semibold))
                .foregroundColor(secondaryText)
                .padding(.trailing, 10)
        }
    }

    @ViewBuilder
    func navBarIconSurface<Content: View>(
        _ content: Content,
        strokeColor: Color,
        lineWidth: CGFloat
    ) -> some View {
        Group {
            if #available(iOS 26.0, *), isLiquidGlassEnabled {
                // 玻璃必须包住完整标签，系统才能依据触点位置绘制膨胀与移动高光。
                content
                    .environment(\.colorScheme, resolvedTopChromeColorScheme)
                    .background(Circle().fill(navBarGlassOverlayColor))
                    .glassEffect(.clear.interactive(), in: Circle())
            } else {
                content
                    .environment(\.colorScheme, resolvedTopChromeColorScheme)
                    .background(navBarIconBackground)
            }
        }
        .overlay(Circle().stroke(strokeColor, lineWidth: lineWidth))
        .shadow(color: TelegramColors.glassShadow(for: resolvedTopChromeColorScheme), radius: 6, x: 0, y: 2)
    }

    var navBarIconBackground: some View {
        Circle()
            .fill(.ultraThinMaterial)
    }

    var navBarPillBackground: some View {
        Capsule()
            .fill(.ultraThinMaterial)
    }

    var modelSubtitle: String {
        if let selectedModel = viewModel.selectedModel {
            return "\(selectedModel.model.displayName) · \(selectedModel.provider.name)"
        }
        return NSLocalizedString("选择模型", comment: "")
    }

    var navBarSessionIconName: String {
        guard usesLandscapeSessionSidebar else { return "list.bullet" }
        return isLandscapeSessionSidebarPresented ? "sidebar.right" : "sidebar.left"
    }

    var navBarSessionAccessibilityLabel: String {
        guard usesLandscapeSessionSidebar else {
            return NSLocalizedString("会话列表", comment: "")
        }
        return isLandscapeSessionSidebarPresented
            ? NSLocalizedString("隐藏会话列表", comment: "")
            : NSLocalizedString("显示会话列表", comment: "")
    }

    func presentModelPickerSheet() {
        prepareSelectedModelPickerProvider()
        modelPickerShowsAllModels = false
        activeChatPickerDetent = .medium
        activeChatPickerSheet = .model
    }

    func dismissModelPickerSheet() {
        activeChatPickerSheet = nil
    }

    func presentSessionPicker() {
        guard !usesLandscapeSessionSidebar else {
            activeChatPickerSheet = nil
            withAnimation(chatPickerAnimation) {
                isLandscapeSessionSidebarPresented.toggle()
                if !isLandscapeSessionSidebarPresented {
                    resetSessionPickerSearchState()
                }
            }
            return
        }
        activeChatPickerDetent = .medium
        activeChatPickerSheet = .session
    }

    func dismissSessionPicker() {
        if usesLandscapeSessionSidebar {
            withAnimation(chatPickerAnimation) {
                isLandscapeSessionSidebarPresented = false
                resetSessionPickerSearchState()
            }
            return
        }
        activeChatPickerSheet = nil
        resetSessionPickerSearchState()
    }

    func resetSessionPickerSearchState() {
        sessionPickerPendingSearchWorkItem?.cancel()
        sessionPickerPendingSearchWorkItem = nil
        sessionPickerSearchText = ""
        sessionPickerSearchHits = [:]
        sessionPickerFolderID = nil
        isSessionPickerSearching = false
        sessionPickerSearchFocused = false
        loadedSessionPickerSearchResults = []
        isLoadingMoreSessionPickerSessions = false
        isLoadingMoreSessionPickerSearchResults = false
    }

    func handleChatPickerSheetDismissed() {
        awaitsChatPickerDismissalForMessageJump = false
        activeChatPickerDetent = .medium
        quickModelSettingsTarget = nil
        isQuickPromptEditorPresented = false
        isQuickWorldbookBindingPresented = false
        modelPickerShowsAllModels = false
        resetSessionPickerSearchState()
        if let pendingSession = pendingContextCompressionSourceSession {
            pendingContextCompressionSourceSession = nil
            DispatchQueue.main.async {
                contextCompressionSourceSession = pendingSession
            }
        }
        if let destination = chatPickerDismissDestination {
            chatPickerDismissDestination = nil
            navigationDestination = destination
        }
        resolvePendingSearchJumpIfNeeded()
    }

    func handleChatLayoutChange(isWide: Bool) {
        // 折叠不等于用户关闭侧栏，也不应关闭正在操作的原生会话 sheet。
        isChatLayoutWide = isWide
    }

    @ViewBuilder
    func chatPickerSheet(for sheet: ChatPickerSheet) -> some View {
        switch sheet {
        case .session:
            nativeSessionPickerSheet
        case .model:
            nativeModelPickerSheet
        }
    }
}
