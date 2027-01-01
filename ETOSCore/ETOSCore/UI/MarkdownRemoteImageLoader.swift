// ============================================================================
// MarkdownRemoteImageLoader.swift
// ============================================================================
// ETOSCore
//
// 负责三端 Markdown 内联图片（HTTP/HTTPS 与 data:image Base64）的后台下载、
// ImageIO 按目标尺寸降采样解码、并发请求合并与内存缓存。
// ============================================================================

import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public actor MarkdownRemoteImageLoader {
    public typealias DataFetcher = @Sendable (URL) async throws -> Data

    public static let shared = MarkdownRemoteImageLoader()

    private struct DisplayRequest: Hashable {
        let sourceKey: String
        let target: DisplayImageTarget
    }

    private final class DisplayEntry {
        let value: PreparedDisplayImage
        init(_ value: PreparedDisplayImage) { self.value = value }
    }

    nonisolated(unsafe) private let rawDataCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 96
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    nonisolated(unsafe) private let displayCache: NSCache<NSString, DisplayEntry> = {
        let cache = NSCache<NSString, DisplayEntry>()
        cache.countLimit = 192
        return cache
    }()

    private var pendingDataTasks: [String: Task<Data, Error>] = [:]
    private var pendingDisplayTasks: [DisplayRequest: Task<PreparedDisplayImage?, Never>] = [:]
    private let fetcher: DataFetcher

    public init(fetcher: DataFetcher? = nil) {
        self.fetcher = fetcher ?? Self.defaultFetchData
    }

    public nonisolated static func isSupportedImageURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "http", "https":
            return true
        case "data":
            return url.absoluteString.lowercased().hasPrefix("data:image/")
        default:
            return false
        }
    }

    /// 供流式封口交接与列表复用时零闪烁命中内存位图，不执行任何磁盘或解码操作。
    public nonisolated func cachedImage(from url: URL, target: DisplayImageTarget) -> PreparedDisplayImage? {
        guard !target.isEmpty, Self.isSupportedImageURL(url) else { return nil }
        let key = Self.displayCacheKey(sourceKey: url.absoluteString, target: target)
        return displayCache.object(forKey: key)?.value
    }

    public func image(from url: URL, target: DisplayImageTarget) async -> PreparedDisplayImage? {
        guard !target.isEmpty, Self.isSupportedImageURL(url) else { return nil }
        let sourceKey = url.absoluteString
        let cacheKey = Self.displayCacheKey(sourceKey: sourceKey, target: target)
        if let entry = displayCache.object(forKey: cacheKey) {
            return entry.value
        }

        let displayRequest = DisplayRequest(sourceKey: sourceKey, target: target)
        if let existingTask = pendingDisplayTasks[displayRequest] {
            return await existingTask.value
        }

        // 在首个挂起点之前登记在途任务，防止并发调用在等待原始数据期间发生 actor 重入并重复解码出多份位图。
        let pipelineTask = Task<PreparedDisplayImage?, Never> { [weak self] in
            guard let self,
                  let rawData = try? await self.imageData(from: url) else {
                return nil
            }
            return await Task.detached(priority: .userInitiated) {
                Self.decodeThumbnail(from: rawData, target: target, sourceRevision: sourceKey)
            }.value
        }
        pendingDisplayTasks[displayRequest] = pipelineTask
        let result = await pipelineTask.value
        pendingDisplayTasks[displayRequest] = nil

        if let result {
            displayCache.setObject(DisplayEntry(result), forKey: cacheKey)
        }
        return result
    }

    /// 全屏缩放预览按需解码高清原图，不在常规滚动列表中常驻原尺寸位图。
    public func original(from url: URL) async -> ETPlatformImage? {
        guard Self.isSupportedImageURL(url),
              let data = try? await imageData(from: url) else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) {
            Self.decodeOriginal(from: data)
        }.value
    }

    public func imageData(from url: URL) async throws -> Data {
        guard Self.isSupportedImageURL(url) else {
            throw URLError(.unsupportedURL)
        }
        let sourceKey = url.absoluteString
        let nsKey = sourceKey as NSString
        if let cached = rawDataCache.object(forKey: nsKey) {
            return Data(referencing: cached)
        }
        if let inFlight = pendingDataTasks[sourceKey] {
            return try await inFlight.value
        }

        let fetcher = self.fetcher
        let task = Task.detached(priority: .userInitiated) {
            let data = try await fetcher(url)
            guard Self.isValidEncodedImageData(data) else {
                throw URLError(.cannotDecodeContentData)
            }
            return data
        }
        pendingDataTasks[sourceKey] = task
        do {
            let data = try await task.value
            pendingDataTasks[sourceKey] = nil
            rawDataCache.setObject(data as NSData, forKey: nsKey, cost: data.count)
            return data
        } catch {
            pendingDataTasks[sourceKey] = nil
            throw error
        }
    }

    public func invalidate(url: URL) {
        let sourceKey = url.absoluteString
        rawDataCache.removeObject(forKey: sourceKey as NSString)
    }

    nonisolated private static func displayCacheKey(sourceKey: String, target: DisplayImageTarget) -> NSString {
        "\(sourceKey)|\(target.cacheKeyFragment)" as NSString
    }

    nonisolated private static func defaultFetchData(_ url: URL) async throws -> Data {
        if url.scheme?.lowercased() == "data" {
            guard let data = decodeDataImageURL(url.absoluteString) else {
                throw URLError(.cannotDecodeContentData)
            }
            return data
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let (data, response) = try await NetworkSessionConfiguration.shared.securedData(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw URLError(.badServerResponse)
        }
        guard !data.isEmpty else {
            throw URLError(.zeroByteResource)
        }
        return data
    }

    nonisolated private static func decodeDataImageURL(_ raw: String) -> Data? {
        guard raw.lowercased().hasPrefix("data:image/"),
              let commaIndex = raw.firstIndex(of: ",") else {
            return nil
        }
        let header = raw[..<commaIndex].lowercased()
        let payload = String(raw[raw.index(after: commaIndex)...])
        if header.contains(";base64") {
            return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        }
        return payload.removingPercentEncoding?.data(using: .utf8)
    }

    nonisolated private static func isValidEncodedImageData(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            return false
        }
        return CGImageSourceGetCount(source) > 0
    }

    nonisolated private static func decodeThumbnail(
        from data: Data,
        target: DisplayImageTarget,
        sourceRevision: String
    ) -> PreparedDisplayImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            return nil
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapsAxes = (5...8).contains(orientation)
        let sourceWidth = swapsAxes ? height.doubleValue : width.doubleValue
        let sourceHeight = swapsAxes ? width.doubleValue : height.doubleValue
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }

        let widthRatio = Double(target.width) / sourceWidth
        let heightRatio = Double(target.height) / sourceHeight
        let ratio = min(1, target.fillsBounds ? max(widthRatio, heightRatio) : min(widthRatio, heightRatio))
        let maximumDimension = max(1, Int((max(sourceWidth, sourceHeight) * ratio).rounded(.up)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        #if canImport(UIKit)
        let platformImage = UIImage(cgImage: cgImage)
        #else
        let platformImage = NSImage(cgImage: cgImage, size: .zero)
        #endif
        return PreparedDisplayImage(
            image: platformImage,
            sourceRevision: sourceRevision,
            sourcePixelScale: CGFloat(cgImage.width) / CGFloat(max(1, sourceWidth))
        )
    }

    nonisolated private static func decodeOriginal(from data: Data) -> ETPlatformImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            return nil
        }
        let nativeMaxDimension = max(width.intValue, height.intValue)
        guard nativeMaxDimension > 0 else { return nil }

        #if os(watchOS)
        // 手表表冠缩放上限受物理内存约束，限制峰值解码边长防止超大图触发系统强杀。
        let maxPixelSize = min(nativeMaxDimension, 1_600)
        #else
        let maxPixelSize = min(nativeMaxDimension, 4_096)
        #endif
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        #if canImport(UIKit)
        return UIImage(cgImage: cgImage)
        #else
        return NSImage(cgImage: cgImage, size: .zero)
        #endif
    }
}
