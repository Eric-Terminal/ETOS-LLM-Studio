import CoreGraphics
import ETOSCore
import Foundation
import Testing
import UIKit
@testable import ETOS_LLM_Studio_Watch_App

@Suite("手表背景显示尺寸与状态切换", .serialized)
@MainActor
struct ChatDisplayImageTests {
    @Test("实际背景按显示尺寸准备，旋转重算且关闭后旧任务不能覆盖")
    func backgroundUsesDisplayPixels() async throws {
        let config = AppConfigStore.shared
        let saved = (config.enableBackground, config.currentBackgroundImage, config.backgroundBlur, config.backgroundContentMode)
        let name = "display-background-test-\(UUID().uuidString).png"
        let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try #require(CGContext(
            data: nil, width: 1_200, height: 800, bitsPerComponent: 8, bytesPerRow: 4_800,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1_200, height: 800))
        let source = try #require(context.makeImage())
        try #require(UIImage(cgImage: source).pngData()).write(to: url)
        let model = ChatViewModel(chatService: ChatService())
        defer {
            model.enableBackground = false
            config.enableBackground = saved.0
            config.currentBackgroundImage = saved.1
            config.backgroundBlur = saved.2
            config.backgroundContentMode = saved.3
            try? FileManager.default.removeItem(at: url)
        }
        model.enableBackground = true
        model.currentBackgroundImage = name
        model.backgroundContentMode = "fill"
        model.backgroundBlur = 0
        model.updateBackgroundDisplayTarget(size: CGSize(width: 100, height: 100), scale: 2)
        await model.waitForBackgroundImage()
        #expect(model.currentBackgroundImageBlurredUIImage?.size == CGSize(width: 300, height: 200))
        let luminanceProfile = try #require(model.currentBackgroundLuminanceProfile)
        #expect(
            luminanceProfile.resolvedColorScheme(
                in: ChatBackdropLuminanceProfile.bottomComposerRange,
                backgroundOpacity: 1.0,
                systemColorScheme: .dark
            ) == .light
        )

        model.backgroundContentMode = "fit"
        model.updateBackgroundDisplayTarget(size: CGSize(width: 100, height: 100), scale: 2)
        await model.waitForBackgroundImage()
        let fitted = try #require(model.currentBackgroundImageBlurredUIImage)
        #expect(fitted.size.width == 200)
        #expect(fitted.size.height <= 134)

        model.backgroundBlur = 12
        await model.waitForBackgroundImage()
        #expect(model.currentBackgroundImageBlurredUIImage?.size == fitted.size)
        model.blurredBackgroundImageCache.removeAllObjects()
        model.refreshBlurredBackgroundImage()
        await model.waitForBackgroundImage()
        #expect(model.currentBackgroundImageBlurredUIImage?.size == fitted.size)
        model.updateBackgroundDisplayTarget(size: CGSize(width: 200, height: 100), scale: 2)
        model.enableBackground = false
        await model.waitForBackgroundImage()
        #expect(model.currentBackgroundImageBlurredUIImage == nil)
        #expect(model.currentBackgroundLuminanceProfile == nil)
    }

    @Test("手表背景优先重放同步过来的手表比例裁切参数，忽略手机窄框裁切")
    func watchReplaysWatchCropParameters() async throws {
        let config = AppConfigStore.shared
        let saved = (
            config.enableBackground,
            config.currentBackgroundImage,
            config.backgroundBlur,
            config.backgroundContentMode,
            config.backgroundCropConfigurations
        )
        let name = "watch-crop-replay-\(UUID().uuidString).png"
        let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        // 左半红、右半绿：手机裁切指向最左（红），手表裁切指向最右（绿）
        let context = try #require(CGContext(
            data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 2_400,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
        let source = try #require(context.makeImage())
        try #require(UIImage(cgImage: source).pngData()).write(to: url)

        let record = BackgroundImageCropRecord(
            phone: NormalizedBackgroundCrop(aspectRatio: 0.46, zoom: 2.5, horizontal: 0.0, vertical: 0.5),
            watch: NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 2.5, horizontal: 1.0, vertical: 0.5),
            updatedAt: 1_000
        )
        BackgroundImageCropConfigurationStore.saveRecord(record, for: name, store: config)

        let model = ChatViewModel(chatService: ChatService())
        defer {
            model.enableBackground = false
            config.enableBackground = saved.0
            config.currentBackgroundImage = saved.1
            config.backgroundBlur = saved.2
            config.backgroundContentMode = saved.3
            config.backgroundCropConfigurations = saved.4
            try? FileManager.default.removeItem(at: url)
        }

        model.enableBackground = true
        model.backgroundBlur = 0
        model.backgroundContentMode = "fill"
        model.currentBackgroundImage = name
        model.updateBackgroundDisplayTarget(size: CGSize(width: 82, height: 100), scale: 1)
        await model.waitForBackgroundImage()

        let rendered = try #require(model.currentBackgroundImageBlurredUIImage?.cgImage)
        let pixel = try #require(rendered.cropping(to: CGRect(x: rendered.width / 2, y: rendered.height / 2, width: 1, height: 1)))
        let sample = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        sample.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(sample.data?.assumingMemoryBound(to: UInt8.self))
        #expect(bytes[0] < 30 && bytes[1] > 220 && bytes[2] < 30)
    }
}
