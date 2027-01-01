// ============================================================================
// ETAdvancedMarkdownRendererMathImages.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 iOS Markdown 数学公式图片提供、缓存与 SwiftMath 渲染。
// ============================================================================

import Foundation
import SwiftUI
import MarkdownUI
import UIKit
import ETOSCore

#if canImport(SwiftMath)
import SwiftMath
#endif

struct ETIOSMarkdownImageProvider: ImageProvider {
    let textColor: ETIOSMathColorComponents
    let fontScale: Double

    @ViewBuilder
    func makeImage(url: URL?) -> some View {
        if let request = ETNativeMathMarkdownCodec.request(from: url) {
            ETIOSMathBlockImageView(
                request: request,
                textColor: textColor,
                fontScale: fontScale
            )
        } else {
            ETIOSMarkdownRemoteImageView(url: url)
        }
    }
}

private struct ETIOSMarkdownRemoteImageView: View {
    let url: URL?

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var didFail = false
    @State private var reloadToken = UUID()
    @State private var previewPayload: ImagePreviewPayload?

    private let cornerRadius: CGFloat = 14

    var body: some View {
        Group {
            if let url, MarkdownRemoteImageLoader.isSupportedImageURL(url) {
                if let image {
                    Button {
                        previewPayload = ImagePreviewPayload(image: image, remoteURL: url)
                    } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 260)
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(NSLocalizedString("图片预览", comment: ""))
                    .contextMenu {
                        Button {
                            UIPasteboard.general.image = image
                        } label: {
                            Label(NSLocalizedString("复制图片", comment: ""), systemImage: "doc.on.doc")
                        }
                        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                            Button {
                                UIPasteboard.general.string = url.absoluteString
                            } label: {
                                Label(NSLocalizedString("复制链接", comment: ""), systemImage: "link")
                            }
                        }
                    }
                } else if didFail {
                    Button {
                        Task {
                            await MarkdownRemoteImageLoader.shared.invalidate(url: url)
                            reloadToken = UUID()
                        }
                    } label: {
                        failurePlaceholder
                    }
                    .buttonStyle(.plain)
                } else {
                    loadingPlaceholder
                }
            } else {
                failurePlaceholder
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(url?.absoluteString ?? "")|\(reloadToken.uuidString)") {
            guard let url, MarkdownRemoteImageLoader.isSupportedImageURL(url) else {
                image = nil
                didFail = true
                return
            }
            let target = DisplayImageTarget(
                size: CGSize(width: 360, height: 260),
                scale: max(1, displayScale),
                fillsBounds: false
            )
            if let cached = MarkdownRemoteImageLoader.shared.cachedImage(from: url, target: target) {
                image = cached.image
                didFail = false
                return
            }
            didFail = false
            let prepared = await MarkdownRemoteImageLoader.shared.image(from: url, target: target)
            guard !Task.isCancelled else { return }
            image = prepared?.image
            didFail = prepared == nil
        }
        .fullScreenCover(item: $previewPayload) { payload in
            ChatAttachmentImagePreview(payload: payload)
        }
    }

    private var loadingPlaceholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.12))
            .frame(maxWidth: .infinity)
            .frame(height: 180)
            .overlay {
                ProgressView()
                    .tint(.secondary)
            }
    }

    private var failurePlaceholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.12))
            .frame(maxWidth: .infinity)
            .frame(height: 140)
            .overlay {
                VStack(spacing: 4) {
                    Image(systemName: "photo")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(NSLocalizedString("图片载入失败", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(NSLocalizedString("重试", comment: ""))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding()
            }
    }
}

struct ETIOSMarkdownInlineImageProvider: InlineImageProvider {
    let textColor: ETIOSMathColorComponents
    let fontScale: Double

    func image(with url: URL, label: String) async throws -> Image {
        if let request = ETNativeMathMarkdownCodec.request(from: url) {
            guard let renderedImage = await ETIOSMathImageRenderer.image(for: request, textColor: textColor, fontScale: fontScale) else {
                return Image(systemName: "function")
            }
            return Image(uiImage: renderedImage.image)
        }

        if MarkdownRemoteImageLoader.isSupportedImageURL(url) {
            let target = DisplayImageTarget(size: CGSize(width: 320, height: 220), scale: 3, fillsBounds: false)
            guard let prepared = await MarkdownRemoteImageLoader.shared.image(from: url, target: target) else {
                throw URLError(.cannotDecodeContentData)
            }
            return Image(uiImage: prepared.image)
        }

        return try await DefaultInlineImageProvider.default.image(with: url, label: label)
    }
}

private struct ETIOSMathBlockImageView: View {
    let request: ETNativeMathMarkdownCodec.Request
    let textColor: ETIOSMathColorComponents
    let fontScale: Double

    @State private var renderedImage: ETIOSRenderedMathImage?
    @State private var didAttemptRender = false

    var body: some View {
        Group {
            if let renderedImage {
                ScrollView(.horizontal, showsIndicators: false) {
                    Image(uiImage: renderedImage.image)
                        .interpolation(.high)
                        .antialiased(true)
                }
            } else if didAttemptRender {
                Text(verbatim: request.latex)
                    .font(.system(size: request.renderKind.fallbackFontSize(fontScale: fontScale), design: .serif))
                    .foregroundStyle(textColor.swiftUIColor.opacity(0.9))
                    .textSelection(.enabled)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(textColor.swiftUIColor.opacity(0.08))
                    .frame(height: request.renderKind.placeholderHeight(fontScale: fontScale))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(request.latex)
        .task(id: taskKey) {
            didAttemptRender = false
            renderedImage = nil
            let preparedImage = await ETIOSMathImageRenderer.image(for: request, textColor: textColor, fontScale: fontScale)
            guard !Task.isCancelled else { return }
            renderedImage = preparedImage
            didAttemptRender = true
        }
    }

    private var taskKey: String {
        "\(request.renderKind.rawValue)|\(request.latex)|\(textColor.cacheKey)|\(fontScale)"
    }
}

struct ETIOSMathColorComponents: Hashable, Sendable {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat
    let alpha: CGFloat

    init(_ color: Color) {
        let resolvedColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        if resolvedColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        } else {
            self.red = 0
            self.green = 0
            self.blue = 0
            self.alpha = 1
        }
    }

    var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    var swiftUIColor: Color {
        Color(uiColor: uiColor)
    }

    var cacheKey: String {
        "\(red)|\(green)|\(blue)|\(alpha)"
    }
}

/// 只传递已经完成的不可变图片，保留渲染器的像素比例，避免在另一块显示器上按新比例重解码。
final class ETIOSRenderedMathImage: @unchecked Sendable {
    let image: UIImage

    init(image: UIImage) {
        self.image = image
    }
}

enum ETIOSMathImageRenderer {
#if canImport(SwiftMath)
    private static let cache = NSCache<NSString, ETIOSRenderedMathImage>()
    // SwiftMath 共享字体及排版缓存；整个渲染操作必须串行，且不能占用主线程。
    private static let renderQueue = DispatchQueue(label: "com.ericterminal.els.math-render", qos: .userInitiated)

    static func image(
        for request: ETNativeMathMarkdownCodec.Request,
        textColor: ETIOSMathColorComponents,
        fontScale: Double
    ) async -> ETIOSRenderedMathImage? {
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<ETIOSRenderedMathImage?, Never>) in
            renderQueue.async {
                let cacheKey = "\(request.renderKind.rawValue)|\(request.latex)|\(textColor.cacheKey)|\(fontScale)" as NSString
                // 队列内复查，使并发请求同一公式时只实际渲染一次。
                if let cachedImage = cache.object(forKey: cacheKey) {
                    continuation.resume(returning: cachedImage)
                    return
                }
                let image = MTMathImage(
                    latex: request.latex,
                    fontSize: request.renderKind.fontSize(fontScale: fontScale),
                    textColor: textColor.uiColor,
                    labelMode: request.renderKind.labelMode,
                    textAlignment: .left
                )
                image.contentInsets = UIEdgeInsets(top: 1, left: 0, bottom: 1, right: 0)
                let result = image.asImage()
                guard result.0 == nil, let renderedImage = result.1 else {
                    continuation.resume(returning: nil)
                    return
                }
                let preparedImage = ETIOSRenderedMathImage(image: renderedImage)
                cache.setObject(preparedImage, forKey: cacheKey)
                continuation.resume(returning: preparedImage)
            }
        }
    }
#else
    static func image(
        for request: ETNativeMathMarkdownCodec.Request,
        textColor: ETIOSMathColorComponents,
        fontScale: Double
    ) async -> ETIOSRenderedMathImage? {
        _ = request
        _ = textColor
        _ = fontScale
        return nil
    }
#endif
}
