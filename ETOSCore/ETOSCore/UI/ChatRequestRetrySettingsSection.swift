import SwiftUI

public struct ChatRequestRetrySettingsSection: View {
    @ObservedObject private var appConfig = AppConfigStore.shared

    public init() {}

    public var body: some View {
        Section {
            Toggle(
                NSLocalizedString("智能判断", comment: "自动重试错误筛选开关"),
                isOn: $appConfig.requestRetrySmartDetectionEnabled
            )

            #if os(watchOS)
            Picker(
                NSLocalizedString("最大重试次数", comment: ""),
                selection: $appConfig.maximumRequestRetries
            ) {
                ForEach(ChatRequestRetryPolicy.allowedMaximumRetries, id: \.self) { count in
                    Text(retryCountDisplayText(for: count))
                        .monospacedDigit()
                        .tag(count)
                }
            }
            #else
            Stepper(
                value: $appConfig.maximumRequestRetries,
                in: ChatRequestRetryPolicy.allowedMaximumRetries
            ) {
                LabeledContent(NSLocalizedString("最大重试次数", comment: "")) {
                    Text(retryCountDisplayText(for: appConfig.maximumRequestRetries))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            #endif
        } header: {
            Text(NSLocalizedString("自动重试", comment: ""))
        } footer: {
            Text(
                NSLocalizedString(
                    "retry.settings.footer",
                    value: "When Smart Detection is on, automatic retries only run for temporary network or server issues before reply text, images, or audio arrive. Turn it off to retry other errors from the start while keeping any partial reply. Set retries to 0 to turn off.",
                    comment: "自动重试设置页脚说明"
                )
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func retryCountDisplayText(for count: Int) -> String {
        if count == 0 {
            return NSLocalizedString("已关闭", comment: "")
        }
        return String(count)
    }
}
