// ============================================================================
// ChatBackdropLuminanceTests.swift
// ============================================================================
// ETOS LLM Studio
//
// 验证聊天壁纸后台一维 sRGB 明度剖面采样、画布+壁纸+玻璃三层合成及迟滞防抖逻辑。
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

    @Test("全透明清玻璃下，满不透明度亮白壁纸与纯黑壁纸可跨系统深浅外观自适应翻转前景字色")
    func fullOpacitySnowAndNightWallpapersWithClearGlassAdaptForeground() throws {
        let snowImage = try makeTestImage { ctx, rect in
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0))
            ctx.fill(rect)
        }
        let snowProfile = try #require(ChatBackdropLuminanceProfile.analyze(cgImage: snowImage))
        let composerOnSnowInDarkSystem = snowProfile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 1.0,
            glassTintOpacity: 0.10,
            usesClearGlass: true,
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
            glassTintOpacity: 0.10,
            usesClearGlass: true,
            systemColorScheme: .light
        )
        #expect(composerOnNightInLightSystem == .dark)
    }

    @Test("深色模式下中等透明度浅色雪夜壁纸叠加黑玻璃遮罩后，合成衬底仍为暗调并保持浅色前景")
    func dimmedSnowWallpaperWithDarkGlassTintKeepsDarkSchemeForeground() throws {
        let snowImage = try makeTestImage { ctx, rect in
            ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.93, blue: 0.95, alpha: 1.0))
            ctx.fill(rect)
        }
        let profile = try #require(ChatBackdropLuminanceProfile.analyze(cgImage: snowImage))
        // 还原真实用户截图场景：深色模式 + 50% 壁纸不透明度 + 30%~60% 黑玻璃底色，屏幕实际偏暗，绝不应误翻为深色字。
        let schemeWithDefaultTint = profile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 0.52,
            glassTintOpacity: 0.30,
            usesClearGlass: true,
            systemColorScheme: .dark
        )
        let schemeWithStrongTint = profile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 0.85,
            glassTintOpacity: 0.55,
            usesClearGlass: true,
            systemColorScheme: .dark
        )
        #expect(schemeWithDefaultTint == .dark)
        #expect(schemeWithStrongTint == .dark)
    }

    @Test("上夜空下雪地的分层壁纸在低底色清玻璃下可分别为顶栏和底部输入框解析出独立前景")
    func splitSkyAndSnowWallpaperResolvesTopAndBottomIndependently() throws {
        let splitImage = try makeTestImage(width: 120, height: 240) { ctx, rect in
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: rect.width, height: rect.height * 0.5))
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.10, blue: 0.15, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: rect.height * 0.5, width: rect.width, height: rect.height * 0.5))
        }

        let profile = try #require(ChatBackdropLuminanceProfile.analyze(cgImage: splitImage))
        let topScheme = profile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.topChromeRange,
            backgroundOpacity: 1.0,
            glassTintOpacity: 0.05,
            usesClearGlass: true,
            systemColorScheme: .light
        )
        let bottomScheme = profile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.bottomComposerRange,
            backgroundOpacity: 1.0,
            glassTintOpacity: 0.05,
            usesClearGlass: true,
            systemColorScheme: .dark
        )

        #expect(topScheme == .dark)
        #expect(bottomScheme == .light)
    }

    @Test("临界中灰区间具备迟滞防抖且 aspectFit 留白区正确透出系统画布明暗")
    func hysteresisStabilityAndAspectFitLetterbox() throws {
        let midGrayRow = ChatBackdropLuminanceProfile.RowSample(
            meanSRGBLightness: 0.50,
            highlightSRGBLightness: 0.50,
            coverage: 1.0
        )
        let midGrayProfile = ChatBackdropLuminanceProfile(
            rows: Array(repeating: midGrayRow, count: ChatBackdropLuminanceProfile.sampleHeight)
        )
        #expect(
            midGrayProfile.resolvedColorScheme(
                in: ChatBackdropLuminanceProfile.bottomComposerRange,
                backgroundOpacity: 1.0,
                glassTintOpacity: 0.0,
                usesClearGlass: true,
                systemColorScheme: .light,
                previousColorScheme: .dark
            ) == .dark
        )
        #expect(
            midGrayProfile.resolvedColorScheme(
                in: ChatBackdropLuminanceProfile.bottomComposerRange,
                backgroundOpacity: 1.0,
                glassTintOpacity: 0.0,
                usesClearGlass: true,
                systemColorScheme: .dark,
                previousColorScheme: .light
            ) == .light
        )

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
        #expect(
            fitProfile.resolvedColorScheme(
                in: ChatBackdropLuminanceProfile.bottomComposerRange,
                backgroundOpacity: 1.0,
                glassTintOpacity: 0.0,
                usesClearGlass: true,
                systemColorScheme: .dark
            ) == .dark
        )
        #expect(
            fitProfile.resolvedColorScheme(
                in: ChatBackdropLuminanceProfile.keyboardRaisedComposerRange,
                backgroundOpacity: 1.0,
                glassTintOpacity: 0.0,
                usesClearGlass: true,
                systemColorScheme: .dark
            ) == .light
        )
    }
}
