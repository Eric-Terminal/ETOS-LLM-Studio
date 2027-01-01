// ============================================================================
// MacMarkdownImageView.swift
// ============================================================================
// ETOS LLM Studio (macOS)
//
// 负责桌面端 Markdown 内联图片的后台降采样加载、圆角细描边卡片呈现、点击放大
// 预览弹窗以及右键复制/导出菜单。
// ============================================================================

import AppKit
import ETOSCore
import MarkdownUI
import SwiftUI
import UniformTypeIdentifiers

struct MacMarkdownImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View {
        MacMarkdownRemoteImageView(url: url)
    }
}

struct MacMarkdownInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        if MarkdownRemoteImageLoader.isSupportedImageURL(url) {
            let target = DisplayImageTarget(size: CGSize(width: 560, height: 360), scale: 2, fillsBounds: false)
            guard let prepared = await MarkdownRemoteImageLoader.shared.image(from: url, target: target) else {
                throw URLError(.cannotDecodeContentData)
            }
            return Image(nsImage: prepared.image)
        }
        return try await DefaultInlineImageProvider.default.image(with: url, label: label)
    }
}

private struct MacMarkdownImagePreviewItem: Identifiable {
    let url: URL
    let fallbackImage: NSImage

    var id: String { url.absoluteString }
}

private struct MacMarkdownRemoteImageView: View {
    let url: URL?

    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?
    @State private var didFail = false
    @State private var reloadToken = UUID()
    @State private var previewItem: MacMarkdownImagePreviewItem?

    private let cornerRadius: CGFloat = 12

    var body: some View {
        Group {
            if let url, MarkdownRemoteImageLoader.isSupportedImageURL(url) {
                if let image {
                    Button {
                        previewItem = MacMarkdownImagePreviewItem(url: url, fallbackImage: image)
                    } label: {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 340)
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .stroke(Color(nsColor: .separatorColor).opacity(0.22), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(NSLocalizedString("图片预览", comment: ""))
                    .contextMenu {
                        Button {
                            previewItem = MacMarkdownImagePreviewItem(url: url, fallbackImage: image)
                        } label: {
                            Label(NSLocalizedString("图片预览", comment: ""), systemImage: "eye")
                        }
                        Button {
                            Self.copyImageToPasteboard(image)
                        } label: {
                            Label(NSLocalizedString("复制图片", comment: ""), systemImage: "doc.on.doc")
                        }
                        Button {
                            Task { await Self.exportImage(from: url) }
                        } label: {
                            Label(NSLocalizedString("导出", comment: ""), systemImage: "square.and.arrow.up")
                        }
                        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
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
                    .buttonStyle(.borderless)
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
                size: CGSize(width: 560, height: 340),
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
        .sheet(item: $previewItem) { item in
            MacMarkdownImagePreviewSheet(
                url: item.url,
                fallbackImage: item.fallbackImage,
                onCopy: { Self.copyImageToPasteboard($0) },
                onExport: { Task { await Self.exportImage(from: item.url) } },
                onDismiss: { previewItem = nil }
            )
        }
    }

    private var loadingPlaceholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.10))
            .frame(width: 240, height: 150)
            .overlay {
                ProgressView()
                    .controlSize(.small)
            }
    }

    private var failurePlaceholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.secondary.opacity(0.10))
            .frame(width: 240, height: 120)
            .overlay {
                VStack(spacing: 4) {
                    Image(systemName: "photo")
                        .font(.system(size: 16, weight: .medium))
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

    @MainActor
    private static func copyImageToPasteboard(_ image: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    @MainActor
    private static func exportImage(from url: URL) async {
        guard let data = try? await MarkdownRemoteImageLoader.shared.imageData(from: url) else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let ext = suggestedFileExtension(for: data, url: url)
        let baseName = url.lastPathComponent.isEmpty || url.scheme?.lowercased() == "data"
            ? "markdown-image"
            : URL(fileURLWithPath: url.lastPathComponent).deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(baseName.isEmpty ? "markdown-image" : baseName).\(ext)"
        if let utType = UTType(filenameExtension: ext) {
            panel.allowedContentTypes = [utType]
        }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        await Task.detached(priority: .userInitiated) {
            try? data.write(to: destination, options: .atomic)
        }.value
    }

    private static func suggestedFileExtension(for data: Data, url: URL) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.count >= 12,
           bytes.starts(with: [0x52, 0x49, 0x46, 0x46]),
           bytes[8...11].elementsEqual([0x57, 0x45, 0x42, 0x50]) { return "webp" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        let candidate = url.pathExtension.lowercased()
        return candidate.isEmpty ? "png" : candidate
    }
}

private struct MacMarkdownImagePreviewSheet: View {
    let url: URL
    let fallbackImage: NSImage
    let onCopy: (NSImage) -> Void
    let onExport: () -> Void
    let onDismiss: () -> Void

    @State private var originalImage: NSImage?

    var body: some View {
        let displayed = originalImage ?? fallbackImage
        VStack {
            ScrollView {
                Image(nsImage: displayed)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 720)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack {
                Button(NSLocalizedString("复制图片", comment: "")) {
                    onCopy(displayed)
                }
                .buttonStyle(.borderless)

                Button(NSLocalizedString("导出", comment: "")) {
                    onExport()
                }
                .buttonStyle(.borderless)

                Spacer()

                Button(NSLocalizedString("完成", comment: "")) {
                    onDismiss()
                }
            }
        }
        .padding()
        .frame(minWidth: 520, minHeight: 420)
        .task(id: url) {
            originalImage = await MarkdownRemoteImageLoader.shared.original(from: url)
        }
    }
}
