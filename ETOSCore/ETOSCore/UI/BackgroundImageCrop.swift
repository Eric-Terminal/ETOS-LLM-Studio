// ============================================================================
// BackgroundImageCrop.swift
// ============================================================================
// ETOSCore
//
// 背景图片的多目标归一化裁切参数、持久化配置编解码与跨端增量合并。
// - 手机与手表比例各自独立保存归一化缩放与位置参数，避免切换比例或单图覆写丢失取景
// - 提供线程安全的内存解析缓存，确保 UI 状态流不重复执行 JSON 反序列化
// ============================================================================

import CoreGraphics
import Foundation

/// 移动端背景裁切适用的设备比例角色。
public enum BackgroundCropTargetRole: String, Codable, CaseIterable, Sendable {
    case phone
    case watch
}

/// 相对于正方向原图的归一化裁切参数。
/// - `horizontal` 与 `vertical` 按当前可移动余量归一化在 `0...1`，改变比例或缩放时仍保持靠边意图。
public struct NormalizedBackgroundCrop: Codable, Equatable, Hashable, Sendable {
    public static let minimumZoom: Double = 1.0
    public static let maximumZoom: Double = 6.0
    public static let watchDefaultAspectRatio: Double = 0.82

    public let aspectRatio: Double
    public let zoom: Double
    public let horizontal: Double
    public let vertical: Double

    public init(
        aspectRatio: Double,
        zoom: Double = 1.0,
        horizontal: Double = 0.5,
        vertical: Double = 0.5
    ) {
        let safeAspect = (aspectRatio.isFinite && aspectRatio > 0) ? aspectRatio : 1.0
        let safeZoom = zoom.isFinite ? min(Self.maximumZoom, max(Self.minimumZoom, zoom)) : 1.0
        let safeHorizontal = horizontal.isFinite ? min(1.0, max(0.0, horizontal)) : 0.5
        let safeVertical = vertical.isFinite ? min(1.0, max(0.0, vertical)) : 0.5

        self.aspectRatio = Self.quantized(safeAspect)
        self.zoom = Self.quantized(safeZoom)
        self.horizontal = Self.quantized(safeHorizontal)
        self.vertical = Self.quantized(safeVertical)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let aspectRatio = try container.decode(Double.self, forKey: .aspectRatio)
        let zoom = try container.decodeIfPresent(Double.self, forKey: .zoom) ?? 1.0
        let horizontal = try container.decodeIfPresent(Double.self, forKey: .horizontal) ?? 0.5
        let vertical = try container.decodeIfPresent(Double.self, forKey: .vertical) ?? 0.5
        self.init(aspectRatio: aspectRatio, zoom: zoom, horizontal: horizontal, vertical: vertical)
    }

    public func withAspectRatio(_ nextAspectRatio: Double) -> NormalizedBackgroundCrop {
        NormalizedBackgroundCrop(
            aspectRatio: nextAspectRatio,
            zoom: zoom,
            horizontal: horizontal,
            vertical: vertical
        )
    }

    public func withZoom(_ nextZoom: Double) -> NormalizedBackgroundCrop {
        NormalizedBackgroundCrop(
            aspectRatio: aspectRatio,
            zoom: nextZoom,
            horizontal: horizontal,
            vertical: vertical
        )
    }

    public func applyingZoomMultiplier(_ multiplier: Double) -> NormalizedBackgroundCrop {
        guard multiplier.isFinite, multiplier > 0 else { return self }
        return withZoom(zoom * multiplier)
    }

    /// 仅重置缩放与偏移位置，保留当前目标比例。
    public func resettingPlacement() -> NormalizedBackgroundCrop {
        NormalizedBackgroundCrop(aspectRatio: aspectRatio, zoom: 1.0, horizontal: 0.5, vertical: 0.5)
    }

    /// 计算在正方向原图坐标系中的归一化取景矩形（`0...1`）。
    public func unitRect(for sourceSize: CGSize) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let originalRatio = Double(sourceSize.width / sourceSize.height)
        let targetRatio = aspectRatio > 0 ? aspectRatio : originalRatio
        let width = min(1.0, targetRatio / originalRatio) / zoom
        let height = min(1.0, originalRatio / targetRatio) / zoom
        let originX = (1.0 - width) * horizontal
        let originY = (1.0 - height) * vertical
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    /// 计算在正方向像素尺寸上的整数裁切框，并约束在图像边界内。
    public func pixelRect(for pixelSize: CGSize) -> CGRect {
        guard pixelSize.width >= 1, pixelSize.height >= 1 else { return .zero }
        let unit = unitRect(for: pixelSize)
        return CGRect(
            x: unit.minX * pixelSize.width,
            y: unit.minY * pixelSize.height,
            width: unit.width * pixelSize.width,
            height: unit.height * pixelSize.height
        )
        .integral
        .intersection(CGRect(origin: .zero, size: pixelSize))
    }

    /// 将画布中图片的拖动位移转换为新的归一化位置（向右/下拖动图片等同于向左/上移动取景框）。
    public func moved(
        by translation: CGSize,
        displayedImageSize: CGSize,
        sourceSize: CGSize
    ) -> NormalizedBackgroundCrop {
        let crop = unitRect(for: sourceSize)
        var nextHorizontal = horizontal
        var nextVertical = vertical

        if crop.width < 1, displayedImageSize.width > 0, translation.width.isFinite {
            let movement = Double(translation.width / displayedImageSize.width / (1 - crop.width))
            nextHorizontal = min(1.0, max(0.0, horizontal - movement))
        }
        if crop.height < 1, displayedImageSize.height > 0, translation.height.isFinite {
            let movement = Double(translation.height / displayedImageSize.height / (1 - crop.height))
            nextVertical = min(1.0, max(0.0, vertical - movement))
        }

        return NormalizedBackgroundCrop(
            aspectRatio: aspectRatio,
            zoom: zoom,
            horizontal: nextHorizontal,
            vertical: nextVertical
        )
    }

    public var cacheSignature: String {
        let a = Int((aspectRatio * 1_000_000).rounded())
        let z = Int((zoom * 1_000_000).rounded())
        let h = Int((horizontal * 1_000_000).rounded())
        let v = Int((vertical * 1_000_000).rounded())
        return "\(a)_\(z)_\(h)_\(v)"
    }

    public var propertyListDictionary: [String: Double] {
        [
            "aspectRatio": aspectRatio,
            "zoom": zoom,
            "horizontal": horizontal,
            "vertical": vertical
        ]
    }

    public init?(propertyListDictionary dictionary: [String: Any]) {
        guard let aspectRatio = (dictionary["aspectRatio"] as? NSNumber)?.doubleValue,
              let zoom = (dictionary["zoom"] as? NSNumber)?.doubleValue,
              let horizontal = (dictionary["horizontal"] as? NSNumber)?.doubleValue,
              let vertical = (dictionary["vertical"] as? NSNumber)?.doubleValue else {
            return nil
        }
        self.init(aspectRatio: aspectRatio, zoom: zoom, horizontal: horizontal, vertical: vertical)
    }

    private enum CodingKeys: String, CodingKey {
        case aspectRatio
        case zoom
        case horizontal
        case vertical
    }

    private static func quantized(_ value: Double) -> Double {
        (value * 1_000_000).rounded() / 1_000_000
    }
}

/// 单张背景图片关联的多端裁切记录。
/// - 当 `phone` 与 `watch` 同时为 `nil` 时作为删除墓碑参与跨设备 `updatedAt` 合并。
public struct BackgroundImageCropRecord: Codable, Equatable, Sendable {
    public var phone: NormalizedBackgroundCrop?
    public var watch: NormalizedBackgroundCrop?
    public var updatedAt: TimeInterval

    public init(
        phone: NormalizedBackgroundCrop? = nil,
        watch: NormalizedBackgroundCrop? = nil,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.phone = phone
        self.watch = watch
        self.updatedAt = updatedAt.isFinite ? updatedAt : 0
    }

    public var isEmpty: Bool {
        phone == nil && watch == nil
    }

    public func crop(for role: BackgroundCropTargetRole) -> NormalizedBackgroundCrop? {
        switch role {
        case .phone:
            return phone
        case .watch:
            return watch
        }
    }
}

/// 管理背景裁切参数字典的序列化、内存解析缓存与跨设备合并。
public enum BackgroundImageCropConfigurationStore {
    private static let maximumTombstoneCount = 64

    private final class ParsedCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedRaw = "{}"
        private var cachedRecords: [String: BackgroundImageCropRecord] = [:]

        func records(for rawJSON: String) -> [String: BackgroundImageCropRecord] {
            lock.lock()
            if rawJSON == cachedRaw {
                let hit = cachedRecords
                lock.unlock()
                return hit
            }
            lock.unlock()

            let decoded: [String: BackgroundImageCropRecord]
            if rawJSON.isEmpty || rawJSON == "{}" {
                decoded = [:]
            } else if let data = rawJSON.data(using: .utf8),
                      let parsed = try? JSONDecoder().decode([String: BackgroundImageCropRecord].self, from: data) {
                decoded = parsed
            } else {
                decoded = [:]
            }

            lock.lock()
            cachedRaw = rawJSON
            cachedRecords = decoded
            lock.unlock()
            return decoded
        }

        func prime(rawJSON: String, records: [String: BackgroundImageCropRecord]) {
            lock.lock()
            cachedRaw = rawJSON
            cachedRecords = records
            lock.unlock()
        }
    }

    private static let cache = ParsedCache()

    public static func decodeRecords(from rawJSON: String) -> [String: BackgroundImageCropRecord] {
        cache.records(for: rawJSON)
    }

    public static func activeRecords(from rawJSON: String) -> [String: BackgroundImageCropRecord] {
        decodeRecords(from: rawJSON).filter { !$0.value.isEmpty }
    }

    public static func crops(
        for role: BackgroundCropTargetRole,
        rawConfiguration: String
    ) -> [String: NormalizedBackgroundCrop] {
        var result: [String: NormalizedBackgroundCrop] = [:]
        for (filename, record) in decodeRecords(from: rawConfiguration) {
            if let crop = record.crop(for: role) {
                result[filename] = crop
            }
        }
        return result
    }

    public static func encodeRecords(_ records: [String: BackgroundImageCropRecord]) -> String {
        let pruned = prunedRecords(records)
        guard !pruned.isEmpty else {
            cache.prime(rawJSON: "{}", records: [:])
            return "{}"
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(pruned),
              let encoded = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        cache.prime(rawJSON: encoded, records: pruned)
        return encoded
    }

    public static func crop(
        for filename: String,
        role: BackgroundCropTargetRole,
        rawConfiguration: String
    ) -> NormalizedBackgroundCrop? {
        guard !filename.isEmpty else { return nil }
        return decodeRecords(from: rawConfiguration)[filename]?.crop(for: role)
    }

    public static func record(
        for filename: String,
        rawConfiguration: String
    ) -> BackgroundImageCropRecord? {
        guard !filename.isEmpty,
              let record = decodeRecords(from: rawConfiguration)[filename],
              !record.isEmpty else {
            return nil
        }
        return record
    }

    /// 按背景文件名逐条基于 `updatedAt` 增量合并，避免多端各自新增背景时整表互相覆盖。
    public static func merge(
        local: [String: BackgroundImageCropRecord],
        incoming: [String: BackgroundImageCropRecord]
    ) -> [String: BackgroundImageCropRecord] {
        var merged = local
        for (filename, incomingRecord) in incoming where !filename.isEmpty {
            guard let existing = merged[filename] else {
                merged[filename] = incomingRecord
                continue
            }
            if incomingRecord.updatedAt > existing.updatedAt {
                merged[filename] = incomingRecord
            } else if incomingRecord.updatedAt == existing.updatedAt, existing != incomingRecord {
                // 时间戳完全相同时，优先保留含有效裁切参数的一侧以维持确定性收敛。
                if existing.isEmpty && !incomingRecord.isEmpty {
                    merged[filename] = incomingRecord
                }
            }
        }
        return prunedRecords(merged)
    }

    public static func mergeSerialized(local: String, incoming: String) -> String {
        let localRecords = decodeRecords(from: local)
        let incomingRecords = decodeRecords(from: incoming)
        return encodeRecords(merge(local: localRecords, incoming: incomingRecords))
    }

    @MainActor
    public static func record(for filename: String) -> BackgroundImageCropRecord? {
        record(for: filename, store: .shared)
    }

    @MainActor
    public static func record(
        for filename: String,
        store: AppConfigStore
    ) -> BackgroundImageCropRecord? {
        record(for: filename, rawConfiguration: store.backgroundCropConfigurations)
    }

    @MainActor
    public static func crop(
        for filename: String,
        role: BackgroundCropTargetRole
    ) -> NormalizedBackgroundCrop? {
        crop(for: filename, role: role, store: .shared)
    }

    @MainActor
    public static func crop(
        for filename: String,
        role: BackgroundCropTargetRole,
        store: AppConfigStore
    ) -> NormalizedBackgroundCrop? {
        crop(for: filename, role: role, rawConfiguration: store.backgroundCropConfigurations)
    }

    @MainActor
    public static func saveRecord(
        _ record: BackgroundImageCropRecord,
        for filename: String
    ) {
        saveRecord(record, for: filename, store: .shared)
    }

    @MainActor
    public static func saveRecord(
        _ record: BackgroundImageCropRecord,
        for filename: String,
        store: AppConfigStore
    ) {
        guard !filename.isEmpty else { return }
        var records = decodeRecords(from: store.backgroundCropConfigurations)
        var stamped = record
        if let existing = records[filename], stamped.updatedAt <= existing.updatedAt {
            stamped.updatedAt = existing.updatedAt + 0.001
        }
        records[filename] = stamped
        let encoded = encodeRecords(records)
        if store.backgroundCropConfigurations != encoded {
            store.backgroundCropConfigurations = encoded
        }
    }

    @MainActor
    public static func markRemoved(for filename: String) {
        markRemoved(for: filename, updatedAt: Date().timeIntervalSince1970, store: .shared)
    }

    @MainActor
    public static func markRemoved(
        for filename: String,
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        store: AppConfigStore
    ) {
        guard !filename.isEmpty else { return }
        var records = decodeRecords(from: store.backgroundCropConfigurations)
        guard let existing = records[filename], !existing.isEmpty else { return }
        let stampedTime = max(updatedAt, existing.updatedAt + 0.001)
        records[filename] = BackgroundImageCropRecord(phone: nil, watch: nil, updatedAt: stampedTime)
        let encoded = encodeRecords(records)
        if store.backgroundCropConfigurations != encoded {
            store.backgroundCropConfigurations = encoded
        }
    }

    private static func prunedRecords(
        _ records: [String: BackgroundImageCropRecord]
    ) -> [String: BackgroundImageCropRecord] {
        let tombstones = records.filter { $0.value.isEmpty }
        guard tombstones.count > maximumTombstoneCount else { return records }
        let expiredKeys = Set(
            tombstones
                .sorted { $0.value.updatedAt < $1.value.updatedAt }
                .prefix(tombstones.count - maximumTombstoneCount)
                .map(\.key)
        )
        return records.filter { !expiredKeys.contains($0.key) }
    }
}
