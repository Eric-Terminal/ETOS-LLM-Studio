import SwiftUI

/// iCloud 覆盖恢复期间保留当前视图树与导航栈，只在顶部安全区呈现非侵入式状态横幅。
private struct CloudOverwriteBrowser: ViewModifier {
    @ObservedObject private var sync = CloudSyncManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let animation: Animation = reduceMotion
            ? .easeInOut(duration: 0.2)
            : .spring(response: 0.35, dampingFraction: 1.0)
        let transition: AnyTransition = reduceMotion
            ? .opacity
            : .move(edge: .top).combined(with: .opacity)

        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if sync.isReplacingWithCloudData {
                    banner
                        .allowsHitTesting(false)
                        .transition(transition)
                }
            }
            .animation(animation, value: sync.isReplacingWithCloudData)
    }

    @ViewBuilder
    private var banner: some View {
        #if os(watchOS)
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            Text(NSLocalizedString("正在从 iCloud 恢复数据", comment: "Cloud overwrite non-blocking banner title"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        #else
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 1) {
                Text(NSLocalizedString("正在从 iCloud 恢复数据", comment: "Cloud overwrite non-blocking banner title"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)

                Text(NSLocalizedString("暂时仅限浏览，完成后会自动恢复编辑。", comment: "Cloud overwrite non-blocking banner subtitle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.vertical, 6)
        #endif
    }
}

public extension View {
    func cloudOverwriteBrowser() -> some View {
        modifier(CloudOverwriteBrowser())
    }
}
