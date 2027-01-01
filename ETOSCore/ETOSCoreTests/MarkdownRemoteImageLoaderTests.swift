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

@Suite("Markdown 远程与内联图片后台加载", .serialized)
struct MarkdownRemoteImageLoaderTests {
    private actor FetchCounter {
        private(set) var count = 0
        var shouldFail = false

        func record(data: Data) throws -> Data {
            count += 1
            if shouldFail {
                throw URLError(.cannotConnectToHost)
            }
            return data
        }

        func setShouldFail(_ value: Bool) {
            shouldFail = value
        }
    }

    @Test("并发请求同一远程图片仅触发一次网络拉取，并支持同步内存命中与比例降采样")
    func deduplicatesInFlightRequestsAndDownsamples() async throws {
        let pngData = try makePNGData(width: 900, height: 1_200)
        let counter = FetchCounter()
        let loader = MarkdownRemoteImageLoader { _ in
            try await Task.sleep(for: .milliseconds(20))
            return try await counter.record(data: pngData)
        }
        let url = try #require(URL(string: "https://example.org/roses.png"))
        let target = DisplayImageTarget(size: CGSize(width: 300, height: 200), scale: 1, fillsBounds: false)

        #expect(loader.cachedImage(from: url, target: target) == nil)

        let loadedImages = await withTaskGroup(of: PreparedDisplayImage?.self) { group in
            for _ in 0..<8 {
                group.addTask { await loader.image(from: url, target: target) }
            }
            var collected: [PreparedDisplayImage] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            return collected
        }

        #expect(loadedImages.count == 8)
        #expect(await counter.count == 1)

        let first = try #require(loadedImages.first)
        // 900x1200 的 3:4 竖图按 aspect-fit 降采样入 300x200 目标框，输出应为 150x200
        #expect(pixelSize(of: first.image) == CGSize(width: 150, height: 200))
        #expect(loader.cachedImage(from: url, target: target)?.image === first.image)

        let cachedBytes = try await loader.imageData(from: url)
        #expect(cachedBytes == pngData)
        #expect(await counter.count == 1)
    }

    @Test("支持 data:image Base64 内联图片解码，并拒绝非图像响应体与支持失败后失效重试")
    func supportsDataURLAndInvalidationRetry() async throws {
        let pngData = try makePNGData(width: 120, height: 80)
        let dataURL = try #require(URL(string: "data:image/png;base64,\(pngData.base64EncodedString())"))
        let target = DisplayImageTarget(size: CGSize(width: 200, height: 200), scale: 1, fillsBounds: false)

        let defaultLoader = MarkdownRemoteImageLoader()
        let decodedDataURL = try #require(await defaultLoader.image(from: dataURL, target: target))
        #expect(pixelSize(of: decodedDataURL.image) == CGSize(width: 120, height: 80))

        let invalidLoader = MarkdownRemoteImageLoader { _ in
            Data("<html>404 Not Found</html>".utf8)
        }
        let badURL = try #require(URL(string: "https://example.org/not-an-image.png"))
        #expect(await invalidLoader.image(from: badURL, target: target) == nil)

        let counter = FetchCounter()
        await counter.setShouldFail(true)
        let retryLoader = MarkdownRemoteImageLoader { _ in
            try await counter.record(data: pngData)
        }
        let flakyURL = try #require(URL(string: "https://example.org/flaky.png"))
        #expect(await retryLoader.image(from: flakyURL, target: target) == nil)

        await counter.setShouldFail(false)
        await retryLoader.invalidate(url: flakyURL)
        let recovered = try #require(await retryLoader.image(from: flakyURL, target: target))
        #expect(pixelSize(of: recovered.image) == CGSize(width: 120, height: 80))
        #expect(await counter.count == 2)
    }

    private func makePNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw URLError(.cannotCreateFile)
        }
        context.setFillColor(red: 0.92, green: 0.86, blue: 0.78, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = context.makeImage() else {
            throw URLError(.cannotCreateFile)
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw URLError(.cannotCreateFile)
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw URLError(.cannotCreateFile)
        }
        return mutableData as Data
    }

    private func pixelSize(of image: ETPlatformImage) -> CGSize {
        #if canImport(UIKit)
        if let cgImage = image.cgImage {
            return CGSize(width: cgImage.width, height: cgImage.height)
        }
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        #elseif canImport(AppKit)
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return CGSize(width: cgImage.width, height: cgImage.height)
        }
        return image.size
        #endif
    }
}
