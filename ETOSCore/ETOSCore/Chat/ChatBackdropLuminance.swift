// ============================================================================
// ChatBackdropLuminance.swift
// ============================================================================
// ETOS LLM Studio
//
// 聊天背景壁纸的后台低分辨率亮度剖面采样与类 Home Indicator 前景明暗自适应判定。
// 图像解码与像素统计仅在后台线程生成轻量一维行剖面；
// UI 层保持系统原有的玻璃底色材质不变，仅按透过「画布 + 壁纸 + 玻璃遮罩」三层合成后的真实屏幕明度自适应切换前景文字与图标深浅。
// ============================================================================

import CoreGraphics
import Foundation
import SwiftUI
#if !os(watchOS)
import AVFoundation
#endif

/// 壁纸与玻璃合成后的局部衬底明暗基调。
public enum ChatBackdropTone: String, Sendable, Equatable {
    /// 合成衬底偏亮（如高不透明度雪景 + 低底色浓度清玻璃），前景文字/图标应采用深色墨水（`.light`）。
    case lightBackdrop
    /// 合成衬底偏暗（如夜空、暗调壁纸或高浓度深色玻璃），前景文字/图标应采用浅色文字（`.dark`）。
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

/// 壁纸从顶到底的 64 级一维屏幕 sRGB 明度与覆盖度剖面（固定小于 2 KB，主线程 O(1) 读取）。
public struct ChatBackdropLuminanceProfile: Sendable, Equatable {
    public struct RowSample: Sendable, Equatable {
        /// 该水平采样带内壁纸像素的平均 sRGB 感知明度（0...1，直接对应屏幕帧缓冲 Alpha 混合空间）。
        public let meanSRGBLightness: Double
        /// 该水平采样带横向分块的上四分位 sRGB 感知明度（0...1），用于防范局部高亮白块吞字。
        public let highlightSRGBLightness: Double
        /// 该水平采样带被壁纸像素覆盖的平均不透明度（0...1，`fit` 留白区为 0）。
        public let coverage: Double

        public init(
            meanSRGBLightness: Double,
            highlightSRGBLightness: Double,
            coverage: Double
        ) {
            self.meanSRGBLightness = min(max(meanSRGBLightness, 0), 1)
            self.highlightSRGBLightness = min(max(highlightSRGBLightness, 0), 1)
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

    /// 暗转亮阈值（透过玻璃后的屏幕合成 sRGB 明度 >= 0.60 时，将浅色白字切换为深色墨水 `.light`）。
    public static let darkToLightThreshold: Double = 0.60
    /// 亮转暗阈值（透过玻璃后的屏幕合成 sRGB 明度 <= 0.42 时，将深色黑字切换为浅色白字 `.dark`）。
    public static let lightToDarkThreshold: Double = 0.42

    public let rows: [RowSample]

    public init(rows: [RowSample]) {
        self.rows = rows
    }

    /// 在后台线程将壁纸位图降采样为 `32×64` sRGB 网格并生成一维明度剖面。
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
            var weightedLightnessSum = 0.0
            var alphaSum = 0.0
            var bucketLightnessSums = [Double](repeating: 0, count: bucketCount)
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
                // 直接在屏幕帧缓冲 sRGB 空间计算感知明度，与 SwiftUI `.opacity(...)` 硬件混合严格一致。
                let srgbLuma = 0.2126 * r + 0.7152 * g + 0.0722 * b

                weightedLightnessSum += srgbLuma * alpha
                bucketLightnessSums[bucketIndex] += srgbLuma * alpha
            }

            let columnCount = Double(endX - startX)
            let coverage = alphaSum / max(1, columnCount)
            let meanLuma = alphaSum > 1e-4 ? (weightedLightnessSum / alphaSum) : 0

            var bucketMeans: [Double] = []
            bucketMeans.reserveCapacity(bucketCount)
            for i in 0..<bucketCount where bucketAlphaSums[i] > 1e-4 {
                bucketMeans.append(bucketLightnessSums[i] / bucketAlphaSums[i])
            }
            bucketMeans.sort()
            let highlightLuma: Double
            if bucketMeans.isEmpty {
                highlightLuma = meanLuma
            } else {
                let highlightIndex = min(bucketMeans.count - 1, (bucketMeans.count * 3) / 4)
                highlightLuma = bucketMeans[highlightIndex]
            }

            rowSamples.append(
                RowSample(
                    meanSRGBLightness: meanLuma,
                    highlightSRGBLightness: highlightLuma,
                    coverage: coverage
                )
            )
        }

        return ChatBackdropLuminanceProfile(rows: rowSamples)
    }

    #if !os(watchOS)
    /// 提取视频壁纸首帧并在后台生成一维明度剖面，避免播放期逐帧采样耗电。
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

    /// 计算「系统底色画布 + 壁纸层 + 系统同向玻璃遮罩层」三层 Alpha 混合后，文字正下方的真实屏幕明度（0...1）。
    public func effectivePerceptualLightness(
        in verticalRange: ClosedRange<Double>,
        backgroundOpacity: Double,
        glassTintOpacity: Double = 0,
        usesClearGlass: Bool = true,
        systemColorScheme: ColorScheme
    ) -> Double {
        let clampedWallOpacity = min(max(backgroundOpacity.isFinite ? backgroundOpacity : 0, 0), 1)
        let clampedTintOpacity = min(max(glassTintOpacity.isFinite ? glassTintOpacity : 0, 0), 1)
        // 非清玻璃（如 ultraThinMaterial）自身带有系统同向毛玻璃底衬，叠加在用户 tintOpacity 之上。
        let materialBaseAlpha = usesClearGlass ? 0.0 : 0.32
        let effectiveGlassAlpha = 1.0 - (1.0 - materialBaseAlpha) * (1.0 - clampedTintOpacity)

        let canvasLuma = systemColorScheme == .dark ? 0.02 : 0.96
        let glassTintLuma = systemColorScheme == .dark ? 0.0 : 1.0

        guard !rows.isEmpty, clampedWallOpacity > 0.001 else {
            return canvasLuma * (1.0 - effectiveGlassAlpha) + glassTintLuma * effectiveGlassAlpha
        }

        let lowerRatio = min(max(verticalRange.lowerBound, 0), 1)
        let upperRatio = min(max(verticalRange.upperBound, lowerRatio), 1)
        let startIndex = min(rows.count - 1, max(0, Int((lowerRatio * Double(rows.count)).rounded(.down))))
        let endIndex = min(rows.count - 1, max(startIndex, Int((upperRatio * Double(rows.count)).rounded(.up)) - 1))

        var compositedSum = 0.0
        var count = 0
        for index in startIndex...endIndex {
            let row = rows[index]
            let representativeWallLuma = row.meanSRGBLightness * 0.70 + row.highlightSRGBLightness * 0.30
            let wallAlpha = clampedWallOpacity * row.coverage
            let afterWallLuma = canvasLuma * (1.0 - wallAlpha) + representativeWallLuma * wallAlpha
            let afterGlassLuma = afterWallLuma * (1.0 - effectiveGlassAlpha) + glassTintLuma * effectiveGlassAlpha
            compositedSum += afterGlassLuma
            count += 1
        }

        let meanLuma = count > 0 ? (compositedSum / Double(count)) : canvasLuma
        return min(max(meanLuma, 0), 1)
    }

    /// 解析悬浮控件应采用的【前景文字/图标】明暗方案（玻璃底色本身始终维持 `systemColorScheme` 不反转）。
    public func resolvedColorScheme(
        in verticalRange: ClosedRange<Double>,
        backgroundOpacity: Double,
        glassTintOpacity: Double = 0,
        usesClearGlass: Bool = true,
        systemColorScheme: ColorScheme,
        previousColorScheme: ColorScheme? = nil
    ) -> ColorScheme {
        let clampedWallOpacity = min(max(backgroundOpacity.isFinite ? backgroundOpacity : 0, 0), 1)
        guard !rows.isEmpty, clampedWallOpacity > 0.02 else {
            return systemColorScheme
        }

        let lightness = effectivePerceptualLightness(
            in: verticalRange,
            backgroundOpacity: clampedWallOpacity,
            glassTintOpacity: glassTintOpacity,
            usesClearGlass: usesClearGlass,
            systemColorScheme: systemColorScheme
        )
        let anchor = previousColorScheme ?? systemColorScheme
        switch anchor {
        case .dark:
            return lightness >= Self.darkToLightThreshold ? .light : .dark
        case .light:
            return lightness <= Self.lightToDarkThreshold ? .dark : .light
        @unknown default:
            return lightness >= 0.51 ? .light : .dark
        }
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
        let scaleX: Double
        let scaleY: Double
        if fillsBounds {
            if imageAspect > viewportAspect {
                scaleY = 1.0
                scaleX = imageAspect / viewportAspect
            } else {
                scaleX = 1.0
                scaleY = viewportAspect / imageAspect
            }
        } else {
            if imageAspect > viewportAspect {
                scaleX = 1.0
                scaleY = viewportAspect / imageAspect
            } else {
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
