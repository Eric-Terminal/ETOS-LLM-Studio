import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 显示尺寸只决定派生位图的像素数，不限制原始附件的大小或数量。
public struct DisplayImageTarget: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let fillsBounds: Bool
    public let crop: NormalizedBackgroundCrop?

    public init(
        size: CGSize,
        scale: CGFloat,
        fillsBounds: Bool = true,
        crop: NormalizedBackgroundCrop? = nil
    ) {
        width = max(0, Int((size.width * scale).rounded(.up)))
        height = max(0, Int((size.height * scale).rounded(.up)))
        self.fillsBounds = fillsBounds
        self.crop = crop
    }

    public var isEmpty: Bool { width == 0 || height == 0 }

    public var cacheKeyFragment: String {
        if let crop {
            return "\(width)x\(height)|\(fillsBounds)|\(crop.cacheSignature)"
        }
        return "\(width)x\(height)|\(fillsBounds)"
    }
}

public struct PreparedDisplayImage: @unchecked Sendable {
    public let image: ETPlatformImage
    public let sourceRevision: String
    /// 模糊半径原本以源图像素为单位，缩图后按同一比例换算，保持视觉强度。
    public let sourcePixelScale: CGFloat
}

/// 双端共用后台解码和进行中的请求；缓存可由系统回收，不按附件张数拒绝加载。
public actor DisplayImageLoader {
    public static let shared = DisplayImageLoader()

    private struct Request: Hashable {
        let sourceID: String
        let target: DisplayImageTarget
        let revision: String
    }

    private final class Entry {
        let value: PreparedDisplayImage
        init(_ value: PreparedDisplayImage) { self.value = value }
    }

    private let cache = NSCache<NSString, Entry>()
    private var pending: [Request: Task<PreparedDisplayImage?, Never>] = [:]

    public init() {}

    public func attachment(named fileName: String, target: DisplayImageTarget) async -> PreparedDisplayImage? {
        await image(at: Persistence.getImageDirectory().appendingPathComponent(fileName), target: target)
    }

    public func background(named fileName: String, target: DisplayImageTarget) async -> PreparedDisplayImage? {
        await image(at: ConfigLoader.getBackgroundsDirectory().appendingPathComponent(fileName), target: target)
    }

    public func image(at url: URL, target: DisplayImageTarget) async -> PreparedDisplayImage? {
        guard !target.isEmpty else { return nil }
        let revision = Self.fileSourceRevision(at: url) ?? "missing"
        let request = Request(sourceID: "file:\(url.absoluteString)", target: target, revision: revision)
        return await preparedImage(for: request) {
            Self.decode(at: url, target: target, sourceRevision: revision)
        }
    }

    /// 显示缓存和启动缓存必须使用同一版本编码，只允许在后台读取元数据。
    nonisolated static func fileSourceRevision(at url: URL) -> String? {
        guard let metadata = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path) else { return nil }
        // 快照恢复可保留大小和修改时间；原子替换产生的新文件不能命中旧位图。
        // 采用文件系统编号，避免依赖不透明资源标识的调试文本。
        let device = (metadata[.systemNumber] as? NSNumber)?.stringValue ?? ""
        let inode = (metadata[.systemFileNumber] as? NSNumber)?.stringValue ?? ""
        let created = (metadata[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let modified = (metadata[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (metadata[.size] as? NSNumber)?.uint64Value ?? 0
        return "\(device):\(inode)|\(created)|\(modified)|\(size)"
    }

    /// 待发送附件尚未落盘；身份只取不可变附件 ID，不能在视图更新中哈希整份图片数据。
    public func pendingAttachment(_ attachment: ImageAttachment, target: DisplayImageTarget) async -> PreparedDisplayImage? {
        guard !target.isEmpty else { return nil }
        let revision = attachment.id.uuidString
        let request = Request(sourceID: "pending:\(revision)", target: target, revision: revision)
        return await preparedImage(for: request) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(attachment.data as CFData, options) else { return nil }
            // 旧 thumbnailData 可能已经被压成方图；原始 data 才能保留方向与完整裁切范围。
            return Self.decode(source: source, target: target, sourceRevision: revision)
        }
    }

    private func preparedImage(
        for request: Request,
        decode: @escaping @Sendable () -> PreparedDisplayImage?
    ) async -> PreparedDisplayImage? {
        let target = request.target
        let key = "\(request.sourceID)|\(target.cacheKeyFragment)|\(request.revision)" as NSString
        if let entry = cache.object(forKey: key) { return entry.value }
        if let task = pending[request] { return await task.value }

        let task = Task.detached(priority: .userInitiated, operation: decode)
        pending[request] = task
        let result = await task.value
        pending[request] = nil
        if let result {
            cache.setObject(Entry(result), forKey: key)
        }
        return result
    }

    /// 高清原图只由正在预览的页面持有，避免滚动过的附件都在缓存中留下原图。
    public nonisolated func original(at url: URL) async -> ETPlatformImage? {
        await Task.detached(priority: .userInitiated) {
            Self.decodeOriginal(at: url)
        }.value
    }

    public nonisolated func originalAttachment(named fileName: String) async -> ETPlatformImage? {
        await Task.detached(priority: .userInitiated) {
            let url = Persistence.getImageDirectory().appendingPathComponent(fileName)
            return Self.decodeOriginal(at: url)
        }.value
    }

    nonisolated private static func decodeOriginal(at url: URL) -> ETPlatformImage? {
        #if canImport(UIKit)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientationValue = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let orientation: UIImage.Orientation
        switch orientationValue {
        case 2: orientation = .upMirrored
        case 3: orientation = .down
        case 4: orientation = .downMirrored
        case 5: orientation = .leftMirrored
        case 6: orientation = .right
        case 7: orientation = .rightMirrored
        case 8: orientation = .left
        default: orientation = .up
        }
        return UIImage(cgImage: image, scale: 1, orientation: orientation)
        #else
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        // NSImage 不携带 UIImage 的方向枚举；在后台将 EXIF 方向应用到原尺寸位图。
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width.intValue, height.intValue)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
        #endif
    }

    nonisolated private static func decode(at url: URL, target: DisplayImageTarget, sourceRevision: String) -> PreparedDisplayImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        return decode(source: source, target: target, sourceRevision: sourceRevision)
    }

    nonisolated private static func decode(source: CGImageSource, target: DisplayImageTarget, sourceRevision: String) -> PreparedDisplayImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapsAxes = (5...8).contains(orientation)
        let sourceWidth = swapsAxes ? height.doubleValue : width.doubleValue
        let sourceHeight = swapsAxes ? width.doubleValue : height.doubleValue
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }

        let sourceSize = CGSize(width: sourceWidth, height: sourceHeight)
        let cropUnit = target.crop?.unitRect(for: sourceSize) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let effectiveSourceWidth = max(1, sourceWidth * Double(cropUnit.width))
        let effectiveSourceHeight = max(1, sourceHeight * Double(cropUnit.height))

        // 气泡与背景采用 aspect-fill 时也须让短边足够清晰；存在归一化裁切时按有效取景区域反推解码尺寸，小图不放大解码。
        let widthRatio = Double(target.width) / effectiveSourceWidth
        let heightRatio = Double(target.height) / effectiveSourceHeight
        let ratio = min(1, target.fillsBounds ? max(widthRatio, heightRatio) : min(widthRatio, heightRatio))
        let maximumDimension = max(1, Int((max(sourceWidth, sourceHeight) * ratio).rounded(.up)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension
        ]
        guard let decodedImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let finalCGImage: CGImage
        if let crop = target.crop {
            let rect = crop.pixelRect(for: CGSize(width: CGFloat(decodedImage.width), height: CGFloat(decodedImage.height)))
            if rect.width >= 1, rect.height >= 1, let cropped = decodedImage.cropping(to: rect) {
                finalCGImage = cropped
            } else {
                finalCGImage = decodedImage
            }
        } else {
            finalCGImage = decodedImage
        }
        #if canImport(UIKit)
        let platformImage = UIImage(cgImage: finalCGImage)
        #else
        let platformImage = NSImage(cgImage: finalCGImage, size: .zero)
        #endif
        return PreparedDisplayImage(
            image: platformImage,
            sourceRevision: sourceRevision,
            sourcePixelScale: CGFloat(finalCGImage.width) / CGFloat(effectiveSourceWidth)
        )
    }
}
