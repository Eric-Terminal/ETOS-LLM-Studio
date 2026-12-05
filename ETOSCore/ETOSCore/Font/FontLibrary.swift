// ============================================================================
// FontLibrary.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责字体资产、路由配置、运行时缓存与字体解析回退逻辑。
// ============================================================================

import Foundation
#if canImport(CoreText)
import CoreText
#endif
import os.log

private let fontLibraryLogger = Logger(subsystem: "com.ETOS.LLM.Studio", category: "FontLibrary")

private actor FontRouteConfigurationWriter {
    func updateCustomTextRules(_ rules: [ChatAppearanceTextFontRule]) {
        FontLibrary.updateCustomTextRules(rules)
    }
}

public enum FontLibrary {
    private static let manifestFileName = "font-manifest-v1.json"
    private static let routeConfigFileName = "font-routes-v1.json"
    private static let supportedFontFileExtensions: Set<String> = ["ttf", "otf", "ttc", "woff", "woff2"]
    public static let minimumFontScale = 0.5
    public static let maximumFontScale = 2.0
    public static let defaultFontScale = 1.0
    public static let fontScaleStep = 0.05
    public static let minimumLineSpacingEm = 0.0
    public static let maximumLineSpacingEm = 1.0
    public static let defaultIOSLineSpacingEm = 0.2
    public static let defaultWatchLineSpacingEm = 0.15
    public static let lineSpacingStepEm = 0.025
    private static let cacheLock = NSLock()
    private static let preparationLock = NSLock()
    private static let routeConfigurationWriter = FontRouteConfigurationWriter()
    private static let sampledResolutionCacheLimit = 256

    private enum FontResolutionCacheEntry {
        case resolved(String)
        case unresolved
    }

    private struct RuntimeSnapshot {
        var isPrepared = false
        var adapterCacheRevision: UInt64 = 0
        var assets: [FontAssetRecord] = []
        var routeConfiguration = FontRouteConfiguration()
        var fallbackPostScriptNamesByRole: [FontSemanticRole: [String]] = [:]
        var preferredPostScriptNameByRole: [FontSemanticRole: String] = [:]
        var resolvedTextFontRules: [ChatAppearanceResolvedTextFontRule] = []
        var sampledResolutionCache: [String: FontResolutionCacheEntry] = [:]
        var sampledResolutionOrder: [String] = []
        var fontsByPostScriptName: [String: CTFont] = [:]
        var isCustomFontEnabled = true
        var fallbackScope: FontFallbackScope = .segment
        var customFontScale = FontLibrary.defaultFontScale
    }

    private static var runtimeSnapshot = RuntimeSnapshot()

    private static var manifestURL: URL {
        Persistence.getFontDirectory().appendingPathComponent(manifestFileName)
    }

    private static var routeConfigURL: URL {
        Persistence.getFontDirectory().appendingPathComponent(routeConfigFileName)
    }

    public static var isCustomFontEnabled: Bool {
        return withRuntimeSnapshot { $0.isCustomFontEnabled }
    }

    public static var fallbackScope: FontFallbackScope {
        return withRuntimeSnapshot { $0.fallbackScope }
    }

    public static var customFontScale: Double {
        return withRuntimeSnapshot { $0.customFontScale }
    }

    /// 将设置对象中的最新值同步到内存快照，供 SwiftUI 渲染链路直接读取。
    public static func updateRuntimeSettings(
        isCustomFontEnabled: Bool,
        fallbackScope: FontFallbackScope,
        customFontScale: Double
    ) {
        let normalizedScale = normalizedFontScale(customFontScale)
        updateRuntimeSnapshot { snapshot in
            let didChangeCustomFontState = snapshot.isCustomFontEnabled != isCustomFontEnabled
            guard didChangeCustomFontState
                    || snapshot.fallbackScope != fallbackScope
                    || snapshot.customFontScale != normalizedScale else {
                return
            }

            snapshot.isCustomFontEnabled = isCustomFontEnabled
            snapshot.fallbackScope = fallbackScope
            snapshot.customFontScale = normalizedScale
            snapshot.sampledResolutionCache.removeAll(keepingCapacity: true)
            snapshot.sampledResolutionOrder.removeAll(keepingCapacity: true)

            if didChangeCustomFontState {
                let roleMappings = buildRoleMappings(
                    assets: snapshot.assets,
                    routeConfiguration: snapshot.routeConfiguration,
                    isCustomFontEnabled: isCustomFontEnabled
                )
                snapshot.fallbackPostScriptNamesByRole = roleMappings.fallback
                snapshot.preferredPostScriptNameByRole = roleMappings.preferred
                snapshot.resolvedTextFontRules = buildResolvedTextFontRules(
                    assets: snapshot.assets,
                    routeConfiguration: snapshot.routeConfiguration,
                    isCustomFontEnabled: isCustomFontEnabled
                )
            }
            snapshot.adapterCacheRevision &+= 1
        }
    }

    public static func normalizedFontScale(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFontScale }
        return min(max(value, minimumFontScale), maximumFontScale)
    }

    public static func normalizedLineSpacingEm(
        _ value: Double,
        fallback: Double
    ) -> Double {
        guard value.isFinite else {
            return min(max(fallback, minimumLineSpacingEm), maximumLineSpacingEm)
        }
        return min(max(value, minimumLineSpacingEm), maximumLineSpacingEm)
    }

    public static func lineSpacingPoints(
        basePointSize: Double,
        lineSpacingEm: Double,
        fontScale: Double,
        isCustomFontEnabled: Bool,
        fallbackLineSpacingEm: Double
    ) -> Double {
        basePointSize
            * normalizedLineSpacingEm(lineSpacingEm, fallback: fallbackLineSpacingEm)
            * effectiveFontScale(fontScale, isCustomFontEnabled: isCustomFontEnabled)
    }

    public static func effectiveFontScale(_ value: Double, isCustomFontEnabled _: Bool) -> Double {
        // 保留参数标签以兼容现有调用点；字号倍率现在同时作用于系统字体与自定义字体。
        normalizedFontScale(value)
    }

    public static func effectiveFontScale(isCustomFontEnabled: Bool) -> Double {
        effectiveFontScale(customFontScale, isCustomFontEnabled: isCustomFontEnabled)
    }

    public static func scaledPointSize(_ pointSize: Double, scale: Double, isCustomFontEnabled: Bool) -> Double {
        pointSize * effectiveFontScale(scale, isCustomFontEnabled: isCustomFontEnabled)
    }

    public static func scaledPointSize(_ pointSize: Double, isCustomFontEnabled: Bool) -> Double {
        pointSize * effectiveFontScale(isCustomFontEnabled: isCustomFontEnabled)
    }

    public static func scaledPointSize(_ pointSize: Double) -> Double {
        pointSize * customFontScale
    }

    public static func preloadRuntimeCacheAsync(forceReload: Bool = false) {
        Task.detached(priority: .utility) {
            preloadRuntimeCache(forceReload: forceReload)
            await MainActor.run {
                NotificationCenter.default.post(name: .syncFontsUpdated, object: nil)
            }
        }
    }

    public static func preloadRuntimeCache(forceReload: Bool = false) {
        if !forceReload, withRuntimeSnapshot({ $0.isPrepared }) {
            return
        }

        // 启动预热和首批消息可能同时抵达；只让一个后台调用执行文件读取与注册。
        preparationLock.lock()
        defer { preparationLock.unlock() }
        if !forceReload, withRuntimeSnapshot({ $0.isPrepared }) { return }

        let assets = loadAssetsFromDisk()
        let routeConfiguration = loadRouteConfigurationFromDisk()
        let shouldRegisterFonts = withRuntimeSnapshot { $0.isCustomFontEnabled }

        if shouldRegisterFonts {
            for asset in assets where asset.isEnabled {
                registerFontFileIfNeeded(fileName: asset.fileName)
            }
        }

        var fonts: [String: CTFont] = [:]
        for asset in assets where asset.isEnabled {
            let name = asset.postScriptName
            guard fonts[name] == nil else { continue }
            let font = CTFontCreateWithName(name as CFString, 16, nil)
            guard (CTFontCopyPostScriptName(font) as String).caseInsensitiveCompare(name) == .orderedSame else {
                continue
            }
            // 提前触达字形映射表，并持有字体对象；新消息只检查短样本，不重新按名称创建字体。
            // 关闭自定义字体时也保留本进程已经注册的字体，重新启用不会丢失可用对象。
            var characters = Array("Aa测试あア한ع".utf16)
            var glyphs = Array(repeating: CGGlyph(), count: characters.count)
            CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
            fonts[name] = font
        }

        updateRuntimeSnapshot { snapshot in
            let roleMappings = buildRoleMappings(
                assets: assets,
                routeConfiguration: routeConfiguration,
                isCustomFontEnabled: snapshot.isCustomFontEnabled
            )
            snapshot.isPrepared = true
            snapshot.adapterCacheRevision &+= 1
            snapshot.assets = assets
            snapshot.fontsByPostScriptName = fonts
            snapshot.routeConfiguration = routeConfiguration
            snapshot.fallbackPostScriptNamesByRole = roleMappings.fallback
            snapshot.preferredPostScriptNameByRole = roleMappings.preferred
            snapshot.resolvedTextFontRules = buildResolvedTextFontRules(
                assets: assets,
                routeConfiguration: routeConfiguration,
                isCustomFontEnabled: snapshot.isCustomFontEnabled
            )
            snapshot.sampledResolutionCache.removeAll(keepingCapacity: true)
            snapshot.sampledResolutionOrder.removeAll(keepingCapacity: true)
        }
    }

    public static func loadAssets() -> [FontAssetRecord] {
        ensureRuntimeCachePrepared()
        return withRuntimeSnapshot { $0.assets }
    }

    @discardableResult
    public static func saveAssets(_ assets: [FontAssetRecord]) -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let sorted = assets.sorted { lhs, rhs in
            if lhs.importedAt != rhs.importedAt {
                return lhs.importedAt > rhs.importedAt
            }
            return lhs.fileName.localizedCaseInsensitiveCompare(rhs.fileName) == .orderedAscending
        }
        guard let data = try? JSONEncoder().encode(sorted) else { return false }
        do {
            try data.write(to: manifestURL, options: [.atomic])
            preloadRuntimeCache(forceReload: true)
            return true
        } catch {
            fontLibraryLogger.error("Failed to save font manifest: \(error.localizedDescription)")
            return false
        }
    }

    public static func loadRouteConfiguration() -> FontRouteConfiguration {
        ensureRuntimeCachePrepared()
        return withRuntimeSnapshot { $0.routeConfiguration }
    }

    @discardableResult
    public static func saveRouteConfiguration(_ configuration: FontRouteConfiguration) -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let data = try? JSONEncoder().encode(configuration) else { return false }
        do {
            try data.write(to: routeConfigURL, options: [.atomic])
            preloadRuntimeCache(forceReload: true)
            return true
        } catch {
            fontLibraryLogger.error("Failed to save font route configuration: \(error.localizedDescription)")
            return false
        }
    }

    public static func loadRouteConfigurationData() -> Data? {
        try? Data(contentsOf: routeConfigURL)
    }

    @discardableResult
    public static func saveRouteConfigurationData(_ data: Data?) -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let directory = Persistence.getFontDirectory()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard let data else {
            do {
                if FileManager.default.fileExists(atPath: routeConfigURL.path) {
                    try FileManager.default.removeItem(at: routeConfigURL)
                }
                preloadRuntimeCache(forceReload: true)
                return true
            } catch {
                fontLibraryLogger.error("Failed to remove route config file: \(error.localizedDescription)")
                return false
            }
        }
        do {
            try data.write(to: routeConfigURL, options: [.atomic])
            preloadRuntimeCache(forceReload: true)
            return true
        } catch {
            fontLibraryLogger.error("Failed to save route config data: \(error.localizedDescription)")
            return false
        }
    }

    public static func importFont(
        data: Data,
        fileName: String,
        preferredDisplayName: String? = nil,
        id: UUID = UUID()
    ) throws -> FontAssetRecord {
        guard CloudOverwriteAccess.shared.admitMutation() else { throw CancellationError() }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let normalizedExt = (fileName as NSString).pathExtension.lowercased()
        guard supportedFontFileExtensions.contains(normalizedExt) else {
            throw FontLibraryError.unsupportedFontFileExtension
        }

        guard let postScriptName = extractPostScriptName(from: data), !postScriptName.isEmpty else {
            throw FontLibraryError.invalidFontData
        }

        var assets = loadAssets()
        let checksum = data.sha256Hex
        if let existing = assets.first(where: { $0.checksum == checksum }) {
            registerFontFileIfNeeded(fileName: existing.fileName)
            return existing
        }

        let safeBaseName = sanitizeBaseName((fileName as NSString).deletingPathExtension)
        let targetFileName = uniqueFontFileName(
            baseName: safeBaseName.isEmpty ? "font" : safeBaseName,
            fileExtension: normalizedExt
        )

        guard Persistence.saveFont(data, fileName: targetFileName) != nil else {
            throw FontLibraryError.saveFailed
        }
        registerFontFileIfNeeded(fileName: targetFileName)

        let record = FontAssetRecord(
            id: id, fileName: targetFileName,
            checksum: checksum,
            displayName: preferredDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? postScriptName,
            postScriptName: postScriptName
        )

        assets.append(record)
        _ = saveAssets(assets)
        var routes = loadRouteConfiguration()
        for role in FontSemanticRole.allCases {
            var chain = routes.chain(for: role)
            if !chain.contains(record.id) {
                chain.append(record.id)
                routes.setChain(chain, for: role)
            }
        }
        _ = saveRouteConfiguration(routes)
        return record
    }

    public static func deleteFontAsset(id: UUID) throws {
        guard CloudOverwriteAccess.shared.admitMutation() else { throw CancellationError() }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        var assets = loadAssets()
        guard let target = assets.first(where: { $0.id == id }) else { return }
        assets.removeAll { $0.id == id }
        if !saveAssets(assets) {
            throw FontLibraryError.deleteFailed
        }
        Persistence.deleteFont(fileName: target.fileName)
        var routes = loadRouteConfiguration()
        for role in FontSemanticRole.allCases {
            let chain = routes.chain(for: role).filter { $0 != id }
            routes.setChain(chain, for: role)
        }
        routes.customTextRules = routes.customTextRules.map { rule in
            var updated = rule
            updated.fontAssetIDs.removeAll { $0 == id }
            return updated
        }
        _ = saveRouteConfiguration(routes)
    }

    public static func updateChain(_ chain: [UUID], for role: FontSemanticRole) {
        var configuration = loadRouteConfiguration()
        let validIDs = Set(loadAssets().map(\.id))
        let normalizedChain = chain.filter { validIDs.contains($0) }
        configuration.setChain(normalizedChain, for: role)
        _ = saveRouteConfiguration(configuration)
    }

    public static func updateCustomTextRules(_ rules: [ChatAppearanceTextFontRule]) {
        var configuration = loadRouteConfiguration()
        let validIDs = Set(loadAssets().map(\.id))
        configuration.customTextRules = rules.map { rule in
            var updated = rule
            var seen = Set<UUID>()
            updated.fontAssetIDs = rule.fontAssetIDs.filter {
                validIDs.contains($0) && seen.insert($0).inserted
            }
            return updated
        }
        _ = saveRouteConfiguration(configuration)
    }

    public static func updateCustomTextRulesInBackground(
        _ rules: [ChatAppearanceTextFontRule]
    ) async {
        await routeConfigurationWriter.updateCustomTextRules(rules)
    }

    @discardableResult
    public static func setAssetEnabled(id: UUID, isEnabled: Bool) -> Bool {
        var assets = loadAssets()
        guard let index = assets.firstIndex(where: { $0.id == id }) else { return false }
        guard assets[index].isEnabled != isEnabled else { return true }
        assets[index].isEnabled = isEnabled
        return saveAssets(assets)
    }

    public static func registerAllFontsIfNeeded() {
        preloadRuntimeCache(forceReload: true)
    }

    public static func fallbackPostScriptNames(for role: FontSemanticRole) -> [String] {
        return withRuntimeSnapshot { snapshot in
            guard snapshot.isPrepared else { return [] }
            return snapshot.fallbackPostScriptNamesByRole[role] ?? []
        }
    }

    public static func resolvedPostScriptName(for role: FontSemanticRole) -> String? {
        return withRuntimeSnapshot { snapshot in
            guard snapshot.isPrepared else { return nil }
            return snapshot.preferredPostScriptNameByRole[role]
        }
    }

    public static func resolvedTextFontRules() -> [ChatAppearanceResolvedTextFontRule] {
        withRuntimeSnapshot { snapshot in
            guard snapshot.isPrepared, snapshot.isCustomFontEnabled else { return [] }
            return snapshot.resolvedTextFontRules
        }
    }

    public static func adapterCacheToken() -> String {
        withRuntimeSnapshot { String($0.adapterCacheRevision) }
    }

    public static func resolvePostScriptName(
        for role: FontSemanticRole,
        sampleText: String
    ) -> String? {
        let context = withRuntimeSnapshot { snapshot in
            (
                isPrepared: snapshot.isPrepared,
                isCustomFontEnabled: snapshot.isCustomFontEnabled,
                fallbackScope: snapshot.fallbackScope,
                revision: snapshot.adapterCacheRevision,
                candidates: snapshot.fallbackPostScriptNamesByRole[role] ?? []
            )
        }
        guard context.isPrepared, context.isCustomFontEnabled else { return nil }
        let candidates = context.candidates
        guard !candidates.isEmpty else { return nil }

        // 逐字级联的首选字体与正文无关，不能让每条消息占用相同结果的另一份缓存。
        let normalizedSample = context.fallbackScope == .character ? "" : normalizedSampleText(sampleText)
        let cacheKey = [
            role.rawValue,
            context.fallbackScope.rawValue,
            candidates.joined(separator: ","),
            normalizedSample
        ].joined(separator: "|")

        let cached = sampledResolution(forKey: cacheKey)
        if cached.hit {
            return cached.value
        }

        let resolved: String?
        switch context.fallbackScope {
        case .segment:
            resolved = resolveFontForSegmentFallback(
                candidates: candidates,
                normalizedSample: normalizedSample
            )
        case .character:
            resolved = resolveFontForCharacterFallback(
                candidates: candidates,
                normalizedSample: normalizedSample
            )
        }

        storeSampledResolution(resolved, forKey: cacheKey, revision: context.revision)
        return resolved
    }

    private static func sanitizeBaseName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = trimmed.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        return String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func uniqueFontFileName(baseName: String, fileExtension: String) -> String {
        var candidate = "\(baseName).\(fileExtension)"
        var counter = 1
        while FileManager.default.fileExists(atPath: Persistence.getFontDirectory().appendingPathComponent(candidate).path) {
            candidate = "\(baseName)-\(counter).\(fileExtension)"
            counter += 1
        }
        return candidate
    }

    static func normalizedSampleText(_ text: String) -> String {
        // 与字体适配器保持同一固定扫描上界；长正文不能在查询缓存前先被完整遍历。
        let scalars = text.unicodeScalars.prefix(384)
            .filter { !$0.properties.isWhitespace && $0.properties.generalCategory != .control }
        let prefix = String(String.UnicodeScalarView(scalars.prefix(96)))
        return prefix.isEmpty ? "Aa测试あア한ع" : prefix
    }

    private static func resolveFontForSegmentFallback(
        candidates: [String],
        normalizedSample: String
    ) -> String? {
        for postScriptName in candidates {
            if fontCanRenderSample(postScriptName: postScriptName, sample: normalizedSample) {
                return postScriptName
            }
        }
        return nil
    }

    private static func resolveFontForCharacterFallback(
        candidates: [String],
        normalizedSample: String
    ) -> String? {
        _ = normalizedSample
        for postScriptName in candidates where !postScriptName.isEmpty {
#if canImport(CoreText)
            if createFontIfExists(postScriptName: postScriptName) != nil {
                return postScriptName
            }
#else
            return postScriptName
#endif
        }
        return nil
    }

    private static func registerFontFileIfNeeded(fileName: String) {
#if canImport(CoreText)
        let fileURL = Persistence.getFontDirectory().appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        var error: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(fileURL as CFURL, .process, &error)
        if !registered, let nsError = error?.takeRetainedValue() {
            fontLibraryLogger.warning("Failed to register font file \(fileName): \(nsError)")
        }
#else
        _ = fileName
#endif
    }

    private static func fontCanRenderSample(postScriptName: String, sample: String) -> Bool {
#if canImport(CoreText)
        guard !sample.isEmpty else { return true }
        guard let font = createFontIfExists(postScriptName: postScriptName) else { return false }
        let characters = sampleCharacters(sample)
        guard !characters.isEmpty else { return true }

        var mutableCharacters = characters
        var glyphs = Array(repeating: CGGlyph(), count: mutableCharacters.count)
        let mapped = CTFontGetGlyphsForCharacters(font, &mutableCharacters, &glyphs, mutableCharacters.count)
        return mapped && !glyphs.contains(0)
#else
        _ = postScriptName
        _ = sample
        return true
#endif
    }

    private static func sampleCharacters(_ sample: String) -> [UniChar] {
        let filteredScalars = sample.unicodeScalars.filter { scalar in
            !scalar.properties.isWhitespace && scalar.properties.generalCategory != .control
        }
        return filteredScalars.prefix(96).map { scalar -> UniChar in
            if scalar.value <= 0xFFFF {
                return UniChar(scalar.value)
            }
            return UniChar(0xFFFD)
        }
    }

    private static func createFontIfExists(postScriptName: String) -> CTFont? {
#if canImport(CoreText)
        return withRuntimeSnapshot { $0.fontsByPostScriptName[postScriptName] }
#else
        _ = postScriptName
        return nil
#endif
    }

    private static func ensureRuntimeCachePrepared() {
        if withRuntimeSnapshot({ !$0.isPrepared }) {
            preloadRuntimeCache(forceReload: false)
        }
    }

    private static func sampledResolution(forKey key: String) -> (hit: Bool, value: String?) {
        withRuntimeSnapshot { snapshot in
            guard let cached = snapshot.sampledResolutionCache[key] else {
                return (false, nil)
            }
            switch cached {
            case .resolved(let postScriptName):
                return (true, postScriptName)
            case .unresolved:
                return (true, nil)
            }
        }
    }

    private static func storeSampledResolution(_ value: String?, forKey key: String, revision: UInt64) {
        updateRuntimeSnapshot { snapshot in
            // 字体配置切换期间完成的旧查询不能污染新配置的缓存。
            guard snapshot.adapterCacheRevision == revision else { return }
            if snapshot.sampledResolutionCache[key] == nil {
                if snapshot.sampledResolutionOrder.count >= sampledResolutionCacheLimit {
                    let oldest = snapshot.sampledResolutionOrder.removeFirst()
                    snapshot.sampledResolutionCache.removeValue(forKey: oldest)
                }
                snapshot.sampledResolutionOrder.append(key)
            }
            if let value {
                snapshot.sampledResolutionCache[key] = .resolved(value)
            } else {
                snapshot.sampledResolutionCache[key] = .unresolved
            }
        }
    }

    private static func withRuntimeSnapshot<T>(_ body: (RuntimeSnapshot) -> T) -> T {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return body(runtimeSnapshot)
    }

    private static func updateRuntimeSnapshot(_ body: (inout RuntimeSnapshot) -> Void) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        body(&runtimeSnapshot)
    }

    private static func loadAssetsFromDisk() -> [FontAssetRecord] {
        guard let data = try? Data(contentsOf: manifestURL),
              let assets = try? JSONDecoder().decode([FontAssetRecord].self, from: data) else {
            return []
        }
        return assets
    }

    private static func loadRouteConfigurationFromDisk() -> FontRouteConfiguration {
        guard let data = try? Data(contentsOf: routeConfigURL),
              let configuration = try? JSONDecoder().decode(FontRouteConfiguration.self, from: data) else {
            return FontRouteConfiguration()
        }
        return configuration
    }

    private static func buildRoleMappings(
        assets: [FontAssetRecord],
        routeConfiguration: FontRouteConfiguration,
        isCustomFontEnabled: Bool
    ) -> (fallback: [FontSemanticRole: [String]], preferred: [FontSemanticRole: String]) {
        guard isCustomFontEnabled else {
            return ([:], [:])
        }

        let enabledAssets = Dictionary(
            uniqueKeysWithValues: assets
                .filter(\.isEnabled)
                .map { ($0.id, $0) }
        )

        var fallbackByRole: [FontSemanticRole: [String]] = [:]
        var preferredByRole: [FontSemanticRole: String] = [:]

        for role in FontSemanticRole.allCases {
            let names = routeConfiguration
                .chain(for: role)
                .compactMap { enabledAssets[$0]?.postScriptName }
                .filter { !$0.isEmpty }
            fallbackByRole[role] = names
            if let first = names.first {
                preferredByRole[role] = first
            }
        }
        return (fallbackByRole, preferredByRole)
    }

    private static func buildResolvedTextFontRules(
        assets: [FontAssetRecord],
        routeConfiguration: FontRouteConfiguration,
        isCustomFontEnabled: Bool
    ) -> [ChatAppearanceResolvedTextFontRule] {
        guard isCustomFontEnabled else { return [] }
        let enabledAssets = Dictionary(
            uniqueKeysWithValues: assets
                .filter(\.isEnabled)
                .map { ($0.id, $0) }
        )

        return routeConfiguration.customTextRules.compactMap { rule in
            let names = rule.fontAssetIDs.compactMap {
                enabledAssets[$0]?.postScriptName.nonEmpty
            }
            guard rule.isEnabled, rule.hasConfiguredMatch, !names.isEmpty else {
                return nil
            }
            return ChatAppearanceResolvedTextFontRule(rule: rule, postScriptNames: names)
        }
    }

    private static func extractPostScriptName(from data: Data) -> String? {
#if canImport(CoreText)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
              let firstDescriptor = descriptors.first else {
            return nil
        }
        let postScriptName = CTFontDescriptorCopyAttribute(firstDescriptor, kCTFontNameAttribute) as? String
        if let postScriptName, !postScriptName.isEmpty {
            return postScriptName
        }
        let displayName = CTFontDescriptorCopyAttribute(firstDescriptor, kCTFontDisplayNameAttribute) as? String
        return displayName?.nonEmpty
#else
        _ = data
        return nil
#endif
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
