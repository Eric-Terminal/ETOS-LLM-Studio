// ============================================================================
// ChatBackdropLuminanceTests.swift
// ============================================================================
// ETOS LLM Studio
//
// 验证聊天壁纸后台一维亮度剖面采样、上下分层识别、不透明度物理合成与迟滞防抖逻辑。
// ============================================================================

import CoreGraphics
import ETOSCore
import SwiftUI
import Testing

@Suite("聊天壁纸亮度采样与前景明暗自适应")
struct ChatBackdropLuminanceTests {
    private func makeTestImage(
        width: Int = 120,
        height: Int = 240,
        draw: (CGContext, CGRect) -> Void
    ) throws -> CGImage {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(rect)
        draw(context, rect)
        return try #require(context.makeImage())
    }

    @Test("亮白雪景壁纸在深色系统下将输入框自适应为深色前景，纯黑壁纸在浅色系统下自适应为浅色前景")
    func solidWhiteAndBlackWallpapersOverrideOppositeSystemSchemes() throws {
        let snowImage = try makeTestImage { ctx, rect in
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0))
            ctx.fill(rect)
        }
        let snowProfile = try #require(ChatBackdropLuminanceProfile.analyze(cgImage: snowImage))
        let composerOnSnowInDarkSystem = snowProfile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 1.0,
            systemColorScheme: .dark
        )
        #expect(composerOnSnowInDarkSystem == .light)

        let nightImage = try makeTestImage { ctx, rect in
            ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 1.0))
            ctx.fill(rect)
        }
        let nightProfile = try #require(ChatBackdropLuminanceProfile.analyze(cgImage: nightImage))
        let composerOnNightInLightSystem = nightProfile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 1.0,
            systemColorScheme: .light
        )
        #expect(composerOnNightInLightSystem == .dark)
    }

    @Test("上夜空下雪地的分层壁纸可分别为顶栏和底部输入框解析出独立明暗方案")
    func splitSkyAndSnowWallpaperResolvesTopAndBottomIndependently() throws {
        let splitImage = try makeTestImage(width: 120, height: 240) { ctx, rect in
            // CoreGraphics 原点在左下角：下半区 y: 0..<120 填充白雪，上半区 y: 120..<240 填充深色夜空。
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: rect.width, height: rect.height * 0.5))
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.10, blue: 0.15, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: rect.height * 0.5, width: rect.width, height: rect.height * 0.5))
        }

        let profile = try #require(ChatBackdropLuminanceProfile.analyze(cgImage: splitImage))
        let topScheme = profile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.topChromeRange,
            backgroundOpacity: 1.0,
            systemColorScheme: .light
        )
        let bottomScheme = profile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 1.0,
            systemColorScheme: .dark
        )

        #expect(topScheme == .dark)
        #expect(bottomScheme == .light)
    }

    @Test("低壁纸不透明度与系统画布混合后不会误翻转前景，且临界中灰区间具备迟滞防抖")
    func lowOpacityCompositingAndHysteresisStability() throws {
        let whiteImage = try makeTestImage { ctx, rect in
            ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
            ctx.fill(rect)
        }
        let whiteProfile = try #require(ChatBackdropLuminanceProfile.analyze(cgImage: whiteImage))
        // 深色模式下仅 12% 透明度的白壁纸实际呈现深灰黑底，仍应维持浅色白字（.dark）。
        let faintWhiteInDark = whiteProfile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 0.12,
            systemColorScheme: .dark
        )
        #expect(faintWhiteInDark == .dark)

        // 中灰壁纸（感知明度约 0.50，位于 0.45...0.55 迟滞带内）应保持前序状态不闪烁。
        let midGrayRow = ChatBackdropLuminanceProfile.RowSample(
            meanLinearLuminance: 0.218,
            highlightLinearLuminance: 0.218,
            coverage: 1.0
        )
        let midGrayProfile = ChatBackdropLuminanceProfile(
            rows: Array(repeating: midGrayRow, count: ChatBackdropLuminanceProfile.sampleHeight)
        )
        let lightness = midGrayProfile.effectivePerceptualLightness(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 1.0,
            systemColorScheme: .dark
        )
        #expect(lightness > ChatBackdropLuminanceProfile.lightToDarkThreshold)
        #expect(lightness < ChatBackdropLuminanceProfile.darkToLightThreshold)
        #expect(
            midGrayProfile.resolvedColorScheme(
                in: ChatBackdropLuminanceProfile.bottomComposerRange,
                backgroundOpacity: 1.0,
                systemColorScheme: .light,
                previousColorScheme: .dark
            ) == .dark
        )
        #expect(
            midGrayProfile.resolvedColorScheme(
                in: ChatBackdropLuminanceProfile.bottomComposerRange,
                backgroundOpacity: 1.0,
                systemColorScheme: .dark,
                previousColorScheme: .light
            ) == .light
        )
    }

    @Test("aspectFit 宽幅壁纸上下留白区正确透出系统画布明暗，中部画面区按壁纸自身亮度识别")
    func aspectFitLetterboxExposesCanvasAtTopAndBottom() throws {
        // 16:9 亮白横图放入 1:2 竖屏视口，aspectFit 下顶部与底部均为未覆盖留白区。
        let wideBrightImage = try makeTestImage(width: 160, height: 90) { ctx, rect in
            ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1.0))
            ctx.fill(rect)
        }
        let fitProfile = try #require(
            ChatBackdropLuminanceProfile.analyze(
                cgImage: wideBrightImage,
                fillsBounds: false,
                viewportAspectRatio: 0.5
            )
        )
        let bottomInDarkCanvas = fitProfile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 1.0,
            systemColorScheme: .dark
        )
        let centerKeyboardInDarkCanvas = fitProfile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.keyboardRaisedComposerRange,
            backgroundOpacity: 1.0,
            systemColorScheme: .dark
        )
        #expect(bottomInDarkCanvas == .dark)
        #expect(centerKeyboardInDarkCanvas == .light)
    }
}
