import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
@testable import ETOSCore

@Suite("背景图片双比例归一化裁切与同步", .serialized)
struct BackgroundImageCropTests {
    @Test("归一化裁切矩形与拖动边界始终保持在原图范围内")
    func geometryAndDragClamping() {
        let size = CGSize(width: 1_200, height: 800)
        for aspect in [0.46, NormalizedBackgroundCrop.watchDefaultAspectRatio, 1.3] {
            for zoom in [1.0, 2.5, 6.0] {
                for position in [0.0, 0.5, 1.0] {
                    let crop = NormalizedBackgroundCrop(
                        aspectRatio: aspect,
                        zoom: zoom,
                        horizontal: position,
                        vertical: position
                    )
                    let unit = crop.unitRect(for: size)
                    #expect(unit.minX >= 0 && unit.minY >= 0 && unit.maxX <= 1.000001 && unit.maxY <= 1.000001)
                    let actualRatio = (unit.width * size.width) / (unit.height * size.height)
                    #expect(abs(actualRatio - aspect) < 0.001)
                    let pixels = crop.pixelRect(for: size)
                    #expect(CGRect(origin: .zero, size: size).contains(pixels))
                    #expect(pixels.width >= 1 && pixels.height >= 1)
                }
            }
        }

        let base = NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 2.0, horizontal: 0.5, vertical: 0.5)
        let clampedEdge = base.moved(
            by: CGSize(width: -10_000, height: 10_000),
            displayedImageSize: size,
            sourceSize: size
        )
        #expect(clampedEdge.horizontal == 1.0)
        #expect(clampedEdge.vertical == 0.0)
        #expect(clampedEdge.resettingPlacement() == NormalizedBackgroundCrop(aspectRatio: 0.82))

        let invalid = NormalizedBackgroundCrop(aspectRatio: .nan, zoom: .infinity, horizontal: -3, vertical: 9)
        #expect(invalid.aspectRatio == 1.0)
        #expect(invalid.zoom == 1.0)
        #expect(invalid.horizontal == 0.0)
        #expect(invalid.vertical == 1.0)
    }

    @Test("同一张原图按手机与手表独立裁切参数解码出各自对应区域")
    func loaderDecodesDistinctPhoneAndWatchRegionsFromSingleSource() async throws {
        let name = "crop-quadrant-\(UUID().uuidString).png"
        let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }

        // 构造四象限纯色图：左上红、右上绿、左下蓝、右下黄（CGContext 原点在左下，图像顶部对应 CGContext 高 y 区）。
        let width = 400
        let height = 400
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 200, width: 200, height: 200))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 200, y: 200, width: 200, height: 200))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 200))

        let sourceCG = try #require(context.makeImage())
        try writePNG(sourceCG, to: url)

        let loader = DisplayImageLoader()
        // 手表比例放大 3 倍取右上角（绿色）
        let watchCrop = NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 3.0, horizontal: 1.0, vertical: 0.0)
        // 手机比例放大 3 倍取左下角（蓝色）
        let phoneCrop = NormalizedBackgroundCrop(aspectRatio: 0.46, zoom: 3.0, horizontal: 0.0, vertical: 1.0)

        let watchPrepared = try #require(
            await loader.background(
                named: name,
                target: DisplayImageTarget(size: CGSize(width: 82, height: 100), scale: 1, fillsBounds: true, crop: watchCrop)
            )
        )
        let phonePrepared = try #require(
            await loader.background(
                named: name,
                target: DisplayImageTarget(size: CGSize(width: 46, height: 100), scale: 1, fillsBounds: true, crop: phoneCrop)
            )
        )

        let watchPixel = try sampleCenterRGBA(of: try #require(extractCGImage(from: watchPrepared.image)))
        #expect(watchPixel.r < 30 && watchPixel.g > 220 && watchPixel.b < 30)

        let phonePixel = try sampleCenterRGBA(of: try #require(extractCGImage(from: phonePrepared.image)))
        #expect(phonePixel.r < 30 && phonePixel.g < 30 && phonePixel.b > 220)
    }

    @Test("多端裁切配置按文件名与时间戳增量合并，删除墓碑不会覆盖其他背景")
    func configurationMergePreservesDisjointRecordsAndHonorsTimestamps() {
        let localRecordA = BackgroundImageCropRecord(
            phone: NormalizedBackgroundCrop(aspectRatio: 0.46, zoom: 1.5, horizontal: 0.2, vertical: 0.3),
            watch: NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 2.0, horizontal: 0.8, vertical: 0.1),
            updatedAt: 100
        )
        let incomingRecordAUpdated = BackgroundImageCropRecord(
            phone: NormalizedBackgroundCrop(aspectRatio: 0.46, zoom: 1.5, horizontal: 0.2, vertical: 0.3),
            watch: NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 2.8, horizontal: 0.9, vertical: 0.2),
            updatedAt: 120
        )
        let incomingRecordB = BackgroundImageCropRecord(
            phone: NormalizedBackgroundCrop(aspectRatio: 0.5, zoom: 1.2, horizontal: 0.5, vertical: 0.5),
            watch: NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 1.0, horizontal: 0.5, vertical: 0.5),
            updatedAt: 110
        )

        let localEncoded = BackgroundImageCropConfigurationStore.encodeRecords(["bg-a.jpg": localRecordA])
        let incomingEncoded = BackgroundImageCropConfigurationStore.encodeRecords([
            "bg-a.jpg": incomingRecordAUpdated,
            "bg-b.jpg": incomingRecordB
        ])

        let mergedJSON = BackgroundImageCropConfigurationStore.mergeSerialized(local: localEncoded, incoming: incomingEncoded)
        let merged = BackgroundImageCropConfigurationStore.decodeRecords(from: mergedJSON)
        #expect(merged["bg-a.jpg"] == incomingRecordAUpdated)
        #expect(merged["bg-b.jpg"] == incomingRecordB)

        // 较旧的记录不能反盖已更新的裁切参数
        let staleEncoded = BackgroundImageCropConfigurationStore.encodeRecords(["bg-a.jpg": localRecordA])
        let afterStale = BackgroundImageCropConfigurationStore.decodeRecords(
            from: BackgroundImageCropConfigurationStore.mergeSerialized(local: mergedJSON, incoming: staleEncoded)
        )
        #expect(afterStale["bg-a.jpg"] == incomingRecordAUpdated)
    }

    @Test("启动缓存会持久化裁切参数并在裁切变更后自动失效")
    func startupCacheInvalidatesWhenCropChanges() async throws {
        let suite = "background-crop-startup-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "\(suite).png"
        let sourceURL = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(name)
        try FileManager.default.createDirectory(at: sourceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: sourceURL)
        }

        let context = try #require(CGContext(
            data: nil, width: 120, height: 120, bitsPerComponent: 8, bytesPerRow: 480,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        try writePNG(try #require(context.makeImage()), to: sourceURL)

        let cropA = NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 2.0, horizontal: 0.1, vertical: 0.9)
        let cropB = NormalizedBackgroundCrop(aspectRatio: 0.82, zoom: 2.0, horizontal: 0.9, vertical: 0.1)
        let targetA = DisplayImageTarget(size: CGSize(width: 41, height: 50), scale: 1, fillsBounds: true, crop: cropA)
        let targetB = DisplayImageTarget(size: CGSize(width: 41, height: 50), scale: 1, fillsBounds: true, crop: cropB)

        let prepared = try #require(await DisplayImageLoader().background(named: name, target: targetA))
        let cacheURL = directory.appendingPathComponent("bitmap.png")
        let cache = ChatBackgroundStartupCache(userDefaults: defaults, cacheURL: cacheURL)
        await cache.store(prepared.image, named: name, radius: 0, target: targetA, sourceRevision: prepared.sourceRevision)

        let restored = ChatBackgroundStartupCache(userDefaults: defaults, cacheURL: cacheURL)
        #expect(restored.initialTarget == targetA)
        #expect(await restored.image(named: name, radius: 0, target: targetA) != nil)
        #expect(await restored.image(named: name, radius: 0, target: targetB) == nil)
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func extractCGImage(from image: ETPlatformImage) -> CGImage? {
        #if canImport(UIKit)
        return image.cgImage
        #else
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    private func sampleCenterRGBA(of image: CGImage) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let pixel = try #require(image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)))
        let sample = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        sample.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(sample.data?.assumingMemoryBound(to: UInt8.self))
        return (bytes[0], bytes[1], bytes[2], bytes[3])
    }
}
