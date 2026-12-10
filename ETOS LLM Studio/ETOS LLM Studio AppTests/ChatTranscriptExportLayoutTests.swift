// ============================================================================
// ChatTranscriptExportLayoutTests.swift
// ============================================================================
// ETOS LLM Studio
//
// 覆盖聊天长图在异步内容改变高度时的布局稳定判定。
// ============================================================================

import Combine
import CoreGraphics
import ETOSCore
import SwiftUI
import Testing
import UIKit
@testable import ETOS_LLM_Studio_App

struct ChatTranscriptExportLayoutTests {
    @MainActor
    @Test("真实画布截图等待文字重载的后台字体完成")
    func captureWaitsForPreparedFonts() async throws {
        let enabled = FontLibrary.isCustomFontEnabled
        let scope = FontLibrary.fallbackScope
        let scale = FontLibrary.customFontScale
        defer {
            FontLibrary.updateRuntimeSettings(isCustomFontEnabled: enabled, fallbackScope: scope, customFontScale: scale)
        }
        let canvas = Text(verbatim: "字体 Font")
            .etFont(.body)
            .environment(\.sizeCategory, .extraExtraLarge)
            .frame(width: 200)
            .fixedSize(horizontal: false, vertical: true)
        FontLibrary.updateRuntimeSettings(isCustomFontEnabled: false, fallbackScope: .segment, customFontScale: 1)
        let sourceWindow = try sourceWindow()
        let regular = try await ChatTranscriptSwiftUIImageCapture.capture(
            canvas: canvas, width: 200, viewportHeight: 400, prefersDarkAppearance: false,
            sourceWindow: sourceWindow
        )
        FontLibrary.updateRuntimeSettings(isCustomFontEnabled: false, fallbackScope: .segment, customFontScale: 2)
        let enlarged = try await ChatTranscriptSwiftUIImageCapture.capture(
            canvas: canvas, width: 200, viewportHeight: 400, prefersDarkAppearance: false,
            sourceWindow: sourceWindow
        )
        #expect(enlarged.image.height > regular.image.height * 3 / 2)
    }

    @Test("导出高度连续稳定后才开始截图")
    func waitsForStableHeightBeforeCapture() {
        var tracker = ChatTranscriptExportHeightTracker()

        let firstRecordIsStable = tracker.record(800)
        let secondRecordIsStable = tracker.record(800)
        let thirdRecordIsStable = tracker.record(800)

        #expect(!firstRecordIsStable)
        #expect(!secondRecordIsStable)
        #expect(thirdRecordIsStable)
    }

    @Test("导出高度变化会重新等待布局稳定")
    func heightChangeRestartsStabilityCheck() {
        var tracker = ChatTranscriptExportHeightTracker()

        let firstRecordIsStable = tracker.record(800)
        let secondRecordIsStable = tracker.record(800)
        let changedRecordIsStable = tracker.record(1_200)
        let nearbyRecordIsStable = tracker.record(1_200.25)
        let settledRecordIsStable = tracker.record(1_200)

        #expect(!firstRecordIsStable)
        #expect(!secondRecordIsStable)
        #expect(!changedRecordIsStable)
        #expect(!nearbyRecordIsStable)
        #expect(settledRecordIsStable)
    }

    @MainActor
    @Test("导出使用挂载后稳定的完整画布高度")
    func captureUsesSettledMountedCanvasHeight() async throws {
        let model = DeferredHeightModel()
        let canvas = DeferredHeightCanvas(model: model)
            .frame(width: 200)
            .fixedSize(horizontal: false, vertical: true)

        let captured = try await ChatTranscriptSwiftUIImageCapture.capture(
            canvas: canvas,
            width: 200,
            viewportHeight: 400,
            prefersDarkAppearance: false,
            sourceWindow: try sourceWindow()
        )

        #expect(captured.image.width == 400)
        #expect(captured.image.height == 2_400)
    }

    @MainActor
    @Test("导出窗口来源随所在视图迁移，不绑定任意全局窗口")
    func sourceWindowFollowsHostingView() throws {
        let hostWindow = try sourceWindow()
        let scene = try #require(hostWindow.windowScene)
        let firstWindow = UIWindow(windowScene: scene)
        firstWindow.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let secondWindow = UIWindow(windowScene: scene)
        secondWindow.frame = CGRect(x: 0, y: 0, width: 744, height: 570)
        let view = UIView()
        let source = ChatTranscriptSourceWindow()
        source.view = view
        firstWindow.addSubview(view)
        #expect(source.window === firstWindow)
        secondWindow.addSubview(view)
        #expect(source.window === secondWindow)
        #expect(source.window?.bounds.size == CGSize(width: 744, height: 570))
        view.removeFromSuperview()
        #expect(source.window == nil)
    }

    @MainActor
    @Test("跨分片截图在小数视口高度与接缝下方不发生边缘模糊或亚像素断裂")
    func capturePreservesCrispPixelsAcrossSliceSeam() async throws {
        let width: CGFloat = 200
        let viewportHeight: CGFloat = 180.6
        let totalHeight: CGFloat = 480
        let seamY = Int(floor(viewportHeight))
        // 纯黑底色配合贯穿全高的窄纯白竖条，能直接放大任何接缝毛玻璃模糊或亚像素错位。
        let canvas = ZStack {
            Color(red: 0, green: 0, blue: 0)
            Color(red: 1, green: 1, blue: 1)
                .frame(width: 8, height: totalHeight)
        }
        .frame(width: width, height: totalHeight)
        .fixedSize(horizontal: false, vertical: true)

        let captured = try await ChatTranscriptSwiftUIImageCapture.capture(
            canvas: canvas,
            width: width,
            viewportHeight: viewportHeight,
            prefersDarkAppearance: false,
            sourceWindow: try sourceWindow()
        )

        let scale = captured.scale
        #expect(captured.image.width == Int(ceil(width * scale)))
        #expect(captured.image.height == Int(ceil(totalHeight * scale)))

        let referenceBackground = try pixelRGBA(
            in: captured.image,
            x: Int(40 * scale),
            y: Int(90 * scale)
        )
        let referenceStripe = try pixelRGBA(
            in: captured.image,
            x: Int(100 * scale),
            y: Int(90 * scale)
        )
        #expect(referenceBackground.r < 10 && referenceBackground.g < 10 && referenceBackground.b < 10)
        #expect(referenceStripe.r > 245 && referenceStripe.g > 245 && referenceStripe.b > 245)

        // 第二个分片顶部（接缝下方 2...24pt）应与第一个分片中部保持一致，无模糊混色。
        for offset in stride(from: 2, through: 24, by: 2) {
            let yPixel = Int(CGFloat(seamY + offset) * scale)
            let seamBackground = try pixelRGBA(
                in: captured.image,
                x: Int(40 * scale),
                y: yPixel
            )
            let seamStripe = try pixelRGBA(
                in: captured.image,
                x: Int(100 * scale),
                y: yPixel
            )
            #expect(maxChannelDifference(seamBackground, referenceBackground) <= 2)
            #expect(maxChannelDifference(seamStripe, referenceStripe) <= 2)
        }
    }

    @MainActor
    private func sourceWindow() throws -> UIWindow {
        // 仅测试夹具寻找宿主窗口；生产代码必须从实际发起导出的视图传入。
        try #require(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow }))
    }
}

@MainActor
private final class DeferredHeightModel: ObservableObject {
    @Published var height: CGFloat = 400
}

@MainActor
private struct DeferredHeightCanvas: View {
    @ObservedObject var model: DeferredHeightModel

    var body: some View {
        Color.red
            .frame(height: model.height)
            .task {
                await Task.yield()
                model.height = 1_200
            }
    }
}

private struct LayoutRGBAPixel {
    let r: UInt8
    let g: UInt8
    let b: UInt8
    let a: UInt8
}

private func pixelRGBA(in image: CGImage, x: Int, y: Int) throws -> LayoutRGBAPixel {
    let clampedX = min(max(0, x), image.width - 1)
    let clampedY = min(max(0, y), image.height - 1)
    let cropped = try #require(
        image.cropping(to: CGRect(x: clampedX, y: clampedY, width: 1, height: 1))
    )
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(
        CGContext(
            data: &bytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    )
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return LayoutRGBAPixel(r: bytes[0], g: bytes[1], b: bytes[2], a: bytes[3])
}

private func maxChannelDifference(_ lhs: LayoutRGBAPixel, _ rhs: LayoutRGBAPixel) -> Int {
    max(
        abs(Int(lhs.r) - Int(rhs.r)),
        abs(Int(lhs.g) - Int(rhs.g)),
        abs(Int(lhs.b) - Int(rhs.b)),
        abs(Int(lhs.a) - Int(rhs.a))
    )
}
