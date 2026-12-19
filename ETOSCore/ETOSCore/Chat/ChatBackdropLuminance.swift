// ============================================================================
// ChatBackdropLuminance.swift
// ============================================================================
// ETOS LLM Studio
//
// 聊天背景壁纸的后台低分辨率亮度剖面采样与类 Home Indicator 前景明暗自适应判定。
// 图像解码与像素统计仅在后台线程生成轻量一维行剖面；UI 层通过 O(1) 区间合成读取局部 ColorScheme。
// ============================================================================

import CoreGraphics
import Foundation
import SwiftUI
#if !os(watchOS)
import AVFoundation
#endif

/// 壁纸局部区域的明暗基调。
public enum ChatBackdropTone: String, Sendable, Equatable {
    /// 背景偏亮（如雪景、浅色插画），前景控件应采用深色墨水（`.light` ColorScheme）。
    case lightBackdrop
    /// 背景偏暗（如夜空、深色壁纸），前景控件应采用浅色文字（`.dark` ColorScheme）。
    case darkBackdrop

    public var preferredForegroundColorScheme: ColorScheme {
        switch self {
        case .lightBackdrop:
            return .light
        case .darkBackdrop:
            return .dark
        }
    }
}

/// 壁纸从顶到底的 64 级一维亮度与覆盖度剖面（固定小于 2 KB，主线程 O(1) 读取）。
public struct ChatBackdropLuminanceProfile: Sendable, Equatable {
    public struct RowSample: Sendable, Equatable {
        /// 该水平采样带内壁纸像素的平均线性相对亮度（Rec.709，0...1）。
        public let meanLinearLuminance: Double
        /// 该水平采样带横向分块的上四分位线性相对亮度（0...1），用于防范局部高亮白块吞字。
        public let highlightLinearLuminance: Double
        /// 该水平采样带被壁纸像素覆盖的平均不透明度（0...1，`fit` 留白区为 0）。
        public let coverage: Double

        public init(
            meanLinearLuminance: Double,
            highlightLinearLuminance: Double,
            coverage: Double
        ) {
            self.meanLinearLuminance = min(max(meanLinearLuminance, 0), 1)
            self.highlightLinearLuminance = min(max(highlightLinearLuminance, 0), 1)
            self.coverage = min(max(coverage, 0), 1)
        }
    }

    public static let sampleWidth = 32
    public static let sampleHeight = 64

    /// 顶部导航栏默认采样带（屏幕顶部 0%...16%）。
    public static let topChromeRange: ClosedRange<Double> = 0.0...0.16
    /// 底部收起态输入栏默认采样带（屏幕底部 78%...98%）。
    public static let bottomComposerRange: ClosedRange<Double> = 0.78...0.98
    /// 键盘弹起时输入栏上移后的采样带（屏幕中部偏下 38%...64%）。
    public static let keyboardRaisedComposerRange: ClosedRange<Double> = 0.38...0.64

    /// 暗转亮阈值（感知明度 >= 0.55 时切换为深色前景 `.light`）。
    public static let darkToLightThreshold: Double = 0.55
    /// 亮转暗阈值（感知明度 <= 0.45 时切换为浅色前景 `.dark`）。
    public static let lightToDarkThreshold: Double = 0.45

    public let rows: [RowSample]

    public init(rows: [RowSample]) {
        self.rows = rows
    }

    /// 在后台线程将壁纸位图降采样为 `32×64` sRGB 网格并生成一维亮度剖面。
    /// - Parameters:
    ///   - cgImage: 已准备或原始的壁纸 `CGImage`。
    ///   - fillsBounds: `true` 表示 `aspectFill` 铺满视口，`false` 表示 `aspectFit` 居中缩放。
    ///   - viewportAspectRatio: 视口宽高比（`width / height`）。若位图已按目标视口裁剪好可传 `nil`。
    public static func analyze(
        cgImage: CGImage,
        fillsBounds: Bool = true,
        viewportAspectRatio: Double? = nil
    ) -> ChatBackdropLuminanceProfile? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }
        let width = sampleWidth
        let height = sampleHeight
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let rendered = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            let canvasRect = CGRect(x: 0, y: 0, width: width, height: height)
            context.clear(canvasRect)
            context.interpolationQuality = .low
            let drawRect = resolvedDrawRect(
                imageWidth: Double(cgImage.width),
                imageHeight: Double(cgImage.height),
                canvasWidth: Double(width),
                canvasHeight: Double(height),
                fillsBounds: fillsBounds,
                viewportAspectRatio: viewportAspectRatio
            )
            context.draw(cgImage, in: drawRect)
            return true
        }
        guard rendered else { return nil }

        // 横向避开左右最外侧各 2 列圆角外留白，分为 4 个 7 列子块统计均值与高亮分位。
        let startX = 2
        let endX = width - 2
        let bucketCount = 4
        let columnsPerBucket = max(1, (endX - startX) / bucketCount)

        var rowSamples: [RowSample] = []
        rowSamples.reserveCapacity(height)

        // CoreGraphics 位图内存第 0 行对应画布顶部（top），第 height - 1 行对应画布底部（bottom）。
        for row in 0..<height {
            let rowOffset = row * bytesPerRow
            var weightedLumSum = 0.0
            var alphaSum = 0.0
            var bucketLumSums = [Double](repeating: 0, count: bucketCount)
            var bucketAlphaSums = [Double](repeating: 0, count: bucketCount)

            for col in startX..<endX {
                let offset = rowOffset + col * bytesPerPixel
                let pr = Double(pixels[offset]) / 255.0
                let pg = Double(pixels[offset + 1]) / 255.0
                let pb = Double(pixels[offset + 2]) / 255.0
                let alpha = Double(pixels[offset + 3]) / 255.0

                let bucketIndex = min(bucketCount - 1, (col - startX) / columnsPerBucket)
                alphaSum += alpha
                bucketAlphaSums[bucketIndex] += alpha

                guard alpha > 1e-4 else { continue }
                let r = min(max(pr / alpha, 0), 1)
                let g = min(max(pg / alpha, 0), 1)
                let b = min(max(pb / alpha, 0), 1)
                let linearY = 0.2126 * srgbToLinear(r) + 0.7152 * srgbToLinear(g) + 0.0722 * srgbToLinear(b)

                weightedLumSum += linearY * alpha
                bucketLumSums[bucketIndex] += linearY * alpha
            }

            let columnCount = Double(endX - startX)
            let coverage = alphaSum / max(1, columnCount)
            let meanLinearY = alphaSum > 1e-4 ? (weightedLumSum / alphaSum) : 0

            var bucketMeans: [Double] = []
            bucketMeans.reserveCapacity(bucketCount)
            for i in 0..<bucketCount where bucketAlphaSums[i] > 1e-4 {
                bucketMeans.append(bucketLumSums[i] / bucketAlphaSums[i])
            }
            bucketMeans.sort()
            let highlightLinearY: Double
            if bucketMeans.isEmpty {
                highlightLinearY = meanLinearY
            } else {
                // 取排序后约 75% 分位子块（4 块中的第 3 块，下标 min(count - 1, count * 3 / 4)）。
                let highlightIndex = min(bucketMeans.count - 1, (bucketMeans.count * 3) / 4)
                highlightLinearY = bucketMeans[highlightIndex]
            }

            rowSamples.append(
                RowSample(
                    meanLinearLuminance: meanLinearY,
                    highlightLinearLuminance: highlightLinearY,
                    coverage: coverage
                )
            )
        }

        return ChatBackdropLuminanceProfile(rows: rowSamples)
    }

    #if !os(watchOS)
    /// 提取视频壁纸首帧并在后台生成一维亮度剖面，避免播放期逐帧采样耗电。
    public static func analyzeVideo(
        at url: URL,
        fillsBounds: Bool = true,
        viewportAspectRatio: Double? = nil
    ) async -> ChatBackdropLuminanceProfile? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 96, height: 96)
        do {
            try Task.checkCancellation()
            let frame = try await withTaskCancellationHandler {
                try await generator.image(at: .zero)
            } onCancel: {
                generator.cancelAllCGImageGeneration()
            }
            guard !Task.isCancelled else { return nil }
            return analyze(
                cgImage: frame.image,
                fillsBounds: fillsBounds,
                viewportAspectRatio: viewportAspectRatio
            )
        } catch {
            return nil
        }
    }
    #endif

    /// 计算指定垂直区间（0 为屏幕顶部，1 为屏幕底部）叠加系统画布底色后的有效感知明度（0...1）。
    public func effectivePerceptualLightness(
        in verticalRange: ClosedRange<Double>,
        backgroundOpacity: Double,
        systemColorScheme: ColorScheme
    ) -> Double {
        let clampedOpacity = min(max(backgroundOpacity.isFinite ? backgroundOpacity : 0, 0), 1)
        let canvasLinearY = systemColorScheme == .dark ? 0.02 : 0.96
        guard !rows.isEmpty, clampedOpacity > 0.001 else {
            return pow(canvasLinearY, 1.0 / 2.2)
        }

        let lowerRatio = min(max(verticalRange.lowerBound, 0), 1)
        let upperRatio = min(max(verticalRange.upperBound, lowerRatio), 1)
        let startIndex = min(rows.count - 1, max(0, Int((lowerRatio * Double(rows.count)).rounded(.down))))
        let endIndex = min(rows.count - 1, max(startIndex, Int((upperRatio * Double(rows.count)).rounded(.up)) - 1))

        var compositedLinearSum = 0.0
        var count = 0
        for index in startIndex...endIndex {
            let row = rows[index]
            let representativeWallY = row.meanLinearLuminance * 0.65 + row.highlightLinearLuminance * 0.35
            let effectiveAlpha = clampedOpacity * row.coverage
            let compositedY = canvasLinearY * (1.0 - effectiveAlpha) + representativeWallY * effectiveAlpha
            compositedLinearSum += compositedY
            count += 1
        }

        let meanLinearY = count > 0 ? (compositedLinearSum / Double(count)) : canvasLinearY
        return pow(min(max(meanLinearY, 0), 1), 1.0 / 2.2)
    }

    /// 结合迟滞防抖阈值，解析该局部区域应采用的前景 `ColorScheme`（`.light` 表示深色文字，`.dark` 表示浅色文字）。
    public func resolvedColorScheme(
        in verticalRange: ClosedRange<Double>,
        backgroundOpacity: Double,
        systemColorScheme: ColorScheme,
        previousColorScheme: ColorScheme? = nil
    ) -> ColorScheme {
        let clampedOpacity = min(max(backgroundOpacity.isFinite ? backgroundOpacity : 0, 0), 1)
        guard !rows.isEmpty, clampedOpacity > 0.02 else {
            return systemColorScheme
        }

        let lightness = effectivePerceptualLightness(
            in: verticalRange,
            backgroundOpacity: clampedOpacity,
            systemColorScheme: systemColorScheme
        )
        let anchor = previousColorScheme ?? systemColorScheme
        switch anchor {
        case .dark:
            return lightness >= Self.darkToLightThreshold ? .light : .dark
        case .light:
            return lightness <= Self.lightToDarkThreshold ? .dark : .light
        @unknown default:
            return lightness >= 0.50 ? .light : .dark
        }
    }

    private static func srgbToLinear(_ component: Double) -> Double {
        if component <= 0.04045 {
            return component / 12.92
        }
        return pow((component + 0.055) / 1.055, 2.4)
    }

    private static func resolvedDrawRect(
        imageWidth: Double,
        imageHeight: Double,
        canvasWidth: Double,
        canvasHeight: Double,
        fillsBounds: Bool,
        viewportAspectRatio: Double?
    ) -> CGRect {
        guard let viewportAspect = viewportAspectRatio,
              viewportAspect.isFinite,
              viewportAspect > 0.05,
              imageWidth > 0,
              imageHeight > 0 else {
            return CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
        }

        let imageAspect = imageWidth / imageHeight
        // 先在归一化视口坐标系（宽 = viewportAspect, 高 = 1.0）计算投影，再线性映射到 32×64 采样画布。
        let scaleX: Double
        let scaleY: Double
        if fillsBounds {
            if imageAspect > viewportAspect {
                // 图片更宽：高度对齐 1.0，水平超出并居中裁切
                scaleY = 1.0
                scaleX = imageAspect / viewportAspect
            } else {
                // 图片更高：宽度对齐 1.0，垂直超出并居中裁切
                scaleX = 1.0
                scaleY = viewportAspect / imageAspect
            }
        } else {
            if imageAspect > viewportAspect {
                // 图片更宽：宽度贴边 1.0，上下留白
                scaleX = 1.0
                scaleY = viewportAspect / imageAspect
            } else {
                // 图片更高：高度贴边 1.0，左右留白
                scaleY = 1.0
                scaleX = imageAspect / viewportAspect
            }
        }

        let targetWidth = canvasWidth * scaleX
        let targetHeight = canvasHeight * scaleY
        return CGRect(
            x: (canvasWidth - targetWidth) * 0.5,
            y: (canvasHeight - targetHeight) * 0.5,
            width: targetWidth,
            height: targetHeight
        )
    }
}
