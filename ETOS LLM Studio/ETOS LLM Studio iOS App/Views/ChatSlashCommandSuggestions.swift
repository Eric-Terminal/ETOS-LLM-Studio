// ============================================================================
// ChatSlashCommandSuggestions.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件呈现聊天输入框上方的 iOS 斜杠命令建议面板。
// ============================================================================

import SwiftUI
import ETOSCore

struct ChatSlashCommandSuggestionPanel: View {
    @Environment(\.colorScheme) private var colorScheme

    let commands: [ChatSlashCommandSuggestion]
    let usesLiquidGlass: Bool
    let glassTintOpacity: Double
    let onSelect: (ChatSlashCommandSuggestion) -> Void

    private let rowHeight: CGFloat = 52
    private let maximumPanelHeight: CGFloat = 286

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        Group {
            if #available(iOS 26.0, *), usesLiquidGlass {
                panelContent
                    .environment(\.colorScheme, colorScheme)
                    .background {
                        shape
                            .fill(Color.clear)
                            .glassEffect(.clear.interactive(), in: shape)
                            .overlay(shape.fill(glassOverlayColor))
                            .overlay(shape.stroke(glassStrokeColor, lineWidth: 0.5))
                            .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
                    }
            } else {
                panelContent
                    .environment(\.colorScheme, colorScheme)
                    .background(
                        shape
                            .fill(.ultraThinMaterial)
                            .overlay(shape.fill(glassOverlayColor))
                            .overlay(shape.stroke(glassStrokeColor, lineWidth: 0.5))
                            .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
                    )
            }
        }
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NSLocalizedString("命令建议", comment: "Slash command suggestions accessibility label"))
    }

    private var panelContent: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(commands) { command in
                    Button {
                        onSelect(command)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: command.systemImage)
                                .etFont(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 24)

                            Text(command.invocation)
                                .etFont(.body.monospaced().weight(.semibold))
                                .foregroundStyle(TelegramColors.primaryText(for: colorScheme))

                            Text(command.displayDescription)
                                .etFont(.footnote)
                                .foregroundStyle(TelegramColors.secondaryText(for: colorScheme))
                                .lineLimit(1)

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal)
                        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        "\(command.invocation), \(command.displayDescription)"
                    )

                    if command.id != commands.last?.id {
                        Divider()
                            .padding(.leading, 52)
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        // 键盘压缩组合输入区时保留至少一行，更多建议由面板自身滚动承载。
        .frame(
            minHeight: rowHeight,
            idealHeight: min(CGFloat(commands.count) * rowHeight, maximumPanelHeight),
            maxHeight: min(CGFloat(commands.count) * rowHeight, maximumPanelHeight)
        )
    }

    private var glassOverlayColor: Color {
        TelegramColors.glassOverlay(for: colorScheme, tintOpacity: glassTintOpacity)
    }

    private var glassStrokeColor: Color {
        TelegramColors.glassStroke(for: colorScheme)
    }

    private var glassShadowColor: Color {
        TelegramColors.glassShadow(for: colorScheme)
    }
}
