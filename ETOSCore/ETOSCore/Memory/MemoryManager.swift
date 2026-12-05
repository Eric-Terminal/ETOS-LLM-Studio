// ============================================================================
// MemoryManager.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件定义了新版的 MemoryManager。
// 它作为 SimilaritySearchKit 的一个包装层 (Wrapper)，为上层业务逻辑
// 提供一个简洁、稳定的接口来管理长期记忆。
// ============================================================================

import Foundation
import Combine
import NaturalLanguage
import os

private struct MemoryReembeddingWorkItem {
    let memory: MemoryItem
    let chunkTexts: [String]
}

private struct PreparedMemoryReembedding {
    let memory: MemoryItem
    let chunkTexts: [String]
    let result: Result<[[Float]], Error>
}

public class MemoryManager {

    // MARK: - 单例
    
    private static weak var currentInstance: MemoryManager?
    static func currentInstanceForSnapshotRestore() -> MemoryManager { currentInstance ?? shared }
    public static let shared = {
        let instance = MemoryManager()
        currentInstance = instance
        return instance
    }()

    public static func flushCurrentInstancePersistenceWritesForSnapshot() {
        if let currentInstance {
            currentInstance.flushPendingPersistenceWritesForSnapshot()
        } else {
            MemoryRawStore.flushPendingSQLiteWritesForSnapshot()
        }
    }

    // MARK: - 公开属性
    
    /// 一个发布者，当记忆库发生变化时发出通知，并按创建日期降序排列。
    public var memoriesPublisher: AnyPublisher<[MemoryItem], Never> {
        internalMemoriesPublisher.eraseToAnyPublisher()
    }
    
    /// 嵌入错误发布者，用于通知UI层显示错误弹窗（如400硬错误）。
    public var embeddingErrorPublisher: AnyPublisher<MemoryEmbeddingError, Never> {
        internalEmbeddingErrorPublisher.eraseToAnyPublisher()
    }
    
    /// 维度不匹配警告发布者，用于提示用户需要重新生成嵌入。
    public var dimensionMismatchPublisher: AnyPublisher<(query: Int, index: Int), Never> {
        internalDimensionMismatchPublisher.eraseToAnyPublisher()
    }
    
    /// 嵌入进度发布者，用于 UI 展示全量重嵌入与自动补偿进度。
    public var embeddingProgressPublisher: AnyPublisher<MemoryEmbeddingProgress, Never> {
        internalEmbeddingProgressPublisher.eraseToAnyPublisher()
    }

    // MARK: - 私有属性

    let logger = Logger(subsystem: "com.ETOS.LLM.Studio", category: "MemoryManager")
    var similarityIndex: SimilarityIndex!
    let rawStore: MemoryRawStore
    let internalMemoriesPublisher = CurrentValueSubject<[MemoryItem], Never>([])
    let internalEmbeddingErrorPublisher = PassthroughSubject<MemoryEmbeddingError, Never>()
    let internalDimensionMismatchPublisher = PassthroughSubject<(query: Int, index: Int), Never>()
    let internalEmbeddingProgressPublisher = PassthroughSubject<MemoryEmbeddingProgress, Never>()
    let persistenceQueue = DispatchQueue(label: "com.etos.memory.persistence.queue")
    let mutationQueue = DispatchQueue(label: "com.etos.memory.mutation.queue")
    let persistenceQueueSpecificKey = DispatchSpecificKey<UInt8>()
    let operationBarrier = MemoryOperationBarrier()
    var initializationTask: Task<Void, Never>!
    // 读取只取一份写时复制的数组快照，不必等待 mutationQueue 上的磁盘事务。
    private let memoryCache = OSAllocatedUnfairLock(initialState: [MemoryItem]())
    var cachedMemories: [MemoryItem] {
        get { memoryCache.withLock { $0 } }
        set { memoryCache.withLock { $0 = newValue } }
    }
    let dateFormatter = ISO8601DateFormatter()
    let chunker: MemoryChunker
    let embeddingGenerator: MemoryEmbeddingGenerating
    let embeddingRetryPolicy: MemoryEmbeddingRetryPolicy
    let consistencyCheckDefaultDelay: TimeInterval = 2.0
    let storageRootDirectory: URL?
    let maxAutoReconcileAttemptsPerMemory: Int = 3
    let autoRetryStateQueue = DispatchQueue(label: "com.etos.memory.auto-retry.state.queue")
    var autoReconcileFailureCounts: [UUID: Int] = [:]
    var autoReconcileSuspendedByHardError: Bool = false
    var autoReconcileModelIdentifierSnapshot: String = ""
    var consistencyCheckScheduled: Bool = false

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static func defaultStorageRootDirectory(forTests: Bool) -> URL? {
        guard forTests else { return nil }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    // MARK: - 初始化

    /// 公开的初始化方法，用于生产环境。
    public init(
        embeddingGenerator: MemoryEmbeddingGenerating? = nil,
        chunkSize: Int = 200,
        retryPolicy: MemoryEmbeddingRetryPolicy = .default,
        storageRootDirectory: URL? = nil
    ) {
        self.embeddingGenerator = embeddingGenerator ?? CloudEmbeddingService()
        self.chunker = MemoryChunker(chunkSize: chunkSize)
        self.embeddingRetryPolicy = retryPolicy
        self.storageRootDirectory = storageRootDirectory ?? Self.defaultStorageRootDirectory(forTests: Self.isRunningUnitTests)
        self.rawStore = MemoryRawStore(rootDirectory: self.storageRootDirectory)
        self.persistenceQueue.setSpecific(key: persistenceQueueSpecificKey, value: 1)
        Self.currentInstance = self
        logger.info("MemoryManager 正在初始化...")
        self.initializationTask = operationBarrier.start { [weak self] in
            guard let self else { return }
            await self.setup()
        }
    }
    
    /// 内部的初始化方法，用于测试环境，允许注入一个自定义的 SimilarityIndex。
    internal init(
        testIndex: SimilarityIndex,
        embeddingGenerator: MemoryEmbeddingGenerating? = nil,
        chunkSize: Int = 200,
        retryPolicy: MemoryEmbeddingRetryPolicy = .default,
        storageRootDirectory: URL? = nil
    ) {
        logger.info("MemoryManager 正在使用测试索引进行初始化...")
        self.embeddingGenerator = embeddingGenerator ?? CloudEmbeddingService()
        self.chunker = MemoryChunker(chunkSize: chunkSize)
        self.embeddingRetryPolicy = retryPolicy
        self.storageRootDirectory = storageRootDirectory ?? Self.defaultStorageRootDirectory(forTests: Self.isRunningUnitTests)
        self.rawStore = MemoryRawStore(rootDirectory: self.storageRootDirectory)
        self.persistenceQueue.setSpecific(key: persistenceQueueSpecificKey, value: 1)
        self.similarityIndex = testIndex
        Self.currentInstance = self
        self.initializationTask = operationBarrier.start { [weak self] in
            guard let self else { return }
            do {
                let loadedItems = (try self.similarityIndex.loadIndex()) ?? self.similarityIndex.indexItems
                let memories = loadedItems
                    .map { MemoryItem(from: $0) }
                    .sorted(by: { $0.createdAt > $1.createdAt })
                self.cachedMemories = memories
                self.internalMemoriesPublisher.send(memories)
                logger.info("  - 测试初始化完成。从磁盘加载了 \(memories.count) 条记忆。")
            } catch {
                logger.error("  - (测试) 加载记忆索引失败: \(error.localizedDescription)")
                self.internalMemoriesPublisher.send([])
            }
        }
    }
    
    // MARK: - 公开方法
    
    /// 等待异步初始化过程完成。仅用于测试。
    public func waitForInitialization() async {
        await initializationTask.value
    }

    /// 阻塞等待记忆原文与向量索引的持久化队列清空，确保随后读取拿到最新快照。
    public func flushPendingPersistenceWritesForSnapshot() {
        mutationQueue.sync {}
        if DispatchQueue.getSpecific(key: persistenceQueueSpecificKey) == nil {
            persistenceQueue.sync {}
        }
        MemoryRawStore.flushPendingSQLiteWritesForSnapshot()
    }

    /// 快照恢复会替换底层数据库，恢复完成后需要重新加载原文记忆与向量索引。
    public func reloadFromPersistenceAfterSnapshotRestore() {
        guard let operation = operationBarrier.begin() else { return }
        defer { operationBarrier.finish(operation) }
        let previousInitialization = initializationTask!
        previousInitialization.cancel()
        resetAllAutoRetryState()
        if let task = operationBarrier.start(operation: { [weak self] in
            // 恢复通知可能紧随核心重载到达，必须等上一轮真正退出后再替换索引。
            await previousInitialization.value
            guard let self, !Task.isCancelled else { return }
            await self.setup(allowLegacyVectorMigration: false)
        }) { initializationTask = task }
    }

    /// 返回当前内存中的记忆快照，按显示时间倒序排列。
    public func currentMemoriesSnapshot() -> [MemoryItem] {
        cachedMemories.sorted(by: { $0.displayDate > $1.displayDate })
    }
    
    func setup(allowLegacyVectorMigration: Bool = true) async {
        guard !Task.isCancelled else { return }
        MemoryStoragePaths.ensureRootDirectory(rootDirectory: storageRootDirectory)
        let nativeEmbeddings = NativeEmbeddings(language: NLLanguage.simplifiedChinese)
        let vectorStore = SQLiteVectorStore()
        let index = await SimilarityIndex(
            name: MemoryStoragePaths.vectorStoreName,
            model: nativeEmbeddings,
            vectorStore: vectorStore
        )
        guard !Task.isCancelled else { return }
        self.similarityIndex = index
        
        do {
            let vectorDirectory = MemoryStoragePaths.vectorStoreDirectory(rootDirectory: storageRootDirectory)
            _ = try self.similarityIndex.loadIndex(
                fromDirectory: vectorDirectory,
                name: MemoryStoragePaths.vectorStoreName
            )
            logger.info("  - 向量索引初始化完成，当前条目: \(self.similarityIndex.indexItems.count)。")
        } catch {
            logger.error("  - 加载记忆索引失败: \(error.localizedDescription)")
        }
        
        var rawMemories = rawStore.loadMemories()
            .sorted(by: { $0.createdAt > $1.createdAt })

        if allowLegacyVectorMigration, rawMemories.isEmpty, !self.similarityIndex.indexItems.isEmpty {
            rawMemories = self.similarityIndex.indexItems
                .map { MemoryItem(from: $0) }
                .sorted(by: { $0.createdAt > $1.createdAt })
            do {
                try rawStore.saveMemories(rawMemories)
                logger.info("  - 从旧索引迁移 \(rawMemories.count) 条记忆到原文存储。")
            } catch {
                logger.error("  - 从旧索引补录原文记忆失败: \(error.localizedDescription)")
            }
        }

        cachedMemories = rawMemories
        if !allowLegacyVectorMigration {
            // 已恢复的数据库是原文来源，不能把旧索引当作待迁移的记忆重新导入。
            removeOrphanedVectorEntries(validMemoryIDs: Set(rawMemories.map(\.id)))
        }
        internalMemoriesPublisher.send(rawMemories)
        logger.info("  - 原文记忆初始化完成，当前条目: \(rawMemories.count)。")
        
        await reconcilePendingEmbeddings()
    }

    // MARK: - 公开方法 (CRUD)

    /// 添加一条新的记忆。
    @discardableResult
    public func addMemory(content: String) async -> UUID? {
        await addMemory(MemoryWriteRequest(content: content))
    }

    /// 返回已持久化原文的 ID；嵌入失败仍保留原文，并单独通过错误发布者通知。
    @discardableResult
    public func addMemory(_ request: MemoryWriteRequest) async -> UUID? {
        guard CloudOverwriteAccess.shared.admitMutation() else { return nil }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operation = operationBarrier.begin() else { return nil }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return nil }
        let trimmed = request.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        
        let chunkTexts = chunker.chunk(text: trimmed)
        guard !chunkTexts.isEmpty else { return nil }
        
        let memory = MemoryItem(
            id: UUID(),
            content: trimmed,
            embedding: [],
            createdAt: Date(),
            kind: request.kind,
            source: request.source,
            importance: request.importance,
            confidence: request.confidence,
            entities: request.entities,
            validFrom: request.validFrom,
            validUntil: request.validUntil,
            sourceSessionID: request.sourceSessionID
        )
        guard commitMemoryMutation(
            before: nil,
            after: memory,
            operation: .created,
            context: request.mutationContext
        ) else {
            logger.error("保存新记忆及其审计记录失败。")
            return nil
        }
        
        // 如果没有选择嵌入模型，只保存原文，跳过嵌入生成
        guard hasConfiguredEmbeddingModel() else {
            logger.warning("尚未选择嵌入模型，记忆已保存但无法生成嵌入向量。")
            return memory.id
        }
        
        do {
            let embeddings = try await embeddingsWithRetry(for: chunkTexts)
            ingest(memory: memory, chunkTexts: chunkTexts, embeddings: embeddings)
            logger.info("已添加新的记忆。")
        } catch {
            logger.error("添加记忆失败：\(error.localizedDescription)")
            notifyEmbeddingErrorIfNeeded(error)
            if shouldScheduleAutoRetry(for: memory.id, error: error) {
                scheduleConsistencyCheck(after: consistencyCheckDefaultDelay)
            }
        }
        return memory.id
    }
    
    /// 从外部导入一条记忆（用于设备同步等场景）。
    @discardableResult
    public func restoreMemory(id: UUID, content: String, createdAt: Date) async -> Bool {
        await restoreMemory(
            MemoryItem(
                id: id,
                content: content,
                embedding: [],
                createdAt: createdAt,
                source: .imported
            ),
            context: MemoryMutationContext(origin: .sync)
        )
    }

    /// 同步包的正文和审计记录一次性提交；向量沿用既有补偿队列，避免每条记忆重写全库。
    @concurrent func restoreSyncedMemories(_ incoming: [MemoryItem]) async -> Int {
        guard CloudOverwriteAccess.shared.admitMutation() else { return 0 }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operation = operationBarrier.begin() else { return 0 }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return 0 }

        let authoritative = CloudOverwriteAccess.owner != nil
        let context = MemoryMutationContext(origin: .sync)
        let result = mutationQueue.sync { () -> (Int, [MemoryItem]) in
            var items = cachedMemories
            var ids = Set(items.map(\.id))
            var contents = authoritative ? Set<String>() : Set(items.map { SyncEngine.normalizeContent($0.content) })
            var mutations: [MemoryPendingMutation] = []
            for var memory in incoming {
                memory.content = memory.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !memory.content.isEmpty else { continue }
                if !authoritative && !contents.insert(SyncEngine.normalizeContent(memory.content)).inserted { continue }
                if !ids.insert(memory.id).inserted {
                    guard !authoritative else { continue }
                    memory.id = UUID()
                    ids.insert(memory.id)
                }
                memory.embedding = []
                items.append(memory)
                let record = MemoryMutationRecord(memoryID: memory.id, operation: .created, context: context,
                                                  before: nil, after: MemoryVersionSnapshot(memory: memory))
                mutations.append(MemoryPendingMutation(before: nil, after: memory, record: record))
            }
            guard !mutations.isEmpty else { return (0, []) }
            items.sort { $0.createdAt > $1.createdAt }
            guard rawStore.commitMutations(mutations, resultingMemories: items) else { return (0, []) }
            cachedMemories = items
            return (mutations.count, items)
        }
        if result.0 > 0 {
            internalMemoriesPublisher.send(result.1)
            scheduleConsistencyCheck(after: consistencyCheckDefaultDelay)
        }
        return result.0
    }

    /// 从同步或备份中恢复完整记忆元数据。
    @discardableResult
    public func restoreMemory(
        _ restoredMemory: MemoryItem,
        context: MemoryMutationContext = MemoryMutationContext(origin: .sync)
    ) async -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operation = operationBarrier.begin() else { return false }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return false }
        let trimmed = restoredMemory.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let chunkTexts = chunker.chunk(text: trimmed)
        guard !chunkTexts.isEmpty else { return false }
        
        var memory = restoredMemory
        memory.content = trimmed
        memory.embedding = []
        let existingMemory = cachedMemories.first { $0.id == memory.id }
        guard commitMemoryMutation(
            before: existingMemory,
            after: memory,
            operation: context.origin == .imported ? .imported : (existingMemory == nil ? .created : .edited),
            context: context
        ) else {
            logger.error("恢复记忆及其审计记录失败。")
            return false
        }
        
        // 如果没有选择嵌入模型，只保存原文，跳过嵌入生成
        guard hasConfiguredEmbeddingModel() else {
            logger.warning("尚未选择嵌入模型，记忆已保存但无法生成嵌入向量。")
            return true
        }
        
        do {
            let embeddings = try await embeddingsWithRetry(for: chunkTexts)
            ingest(memory: memory, chunkTexts: chunkTexts, embeddings: embeddings)
            logger.info("已恢复外部记忆。")
            return true
        } catch {
            logger.error("恢复外部记忆失败：\(error.localizedDescription)")
            notifyEmbeddingErrorIfNeeded(error)
            if shouldScheduleAutoRetry(for: memory.id, error: error) {
                scheduleConsistencyCheck(after: consistencyCheckDefaultDelay)
            }
            // 正文和审计已原子落盘；嵌入失败由补偿任务处理，不把成功恢复误报为失败。
            return true
        }
    }

    /// 返回原文是否保存成功；编辑草稿可传入预期快照，防止覆盖同步或其他页面的新版本。
    @discardableResult
    public func updateMemory(
        item: MemoryItem,
        context: MemoryMutationContext = MemoryMutationContext(),
        expectedSnapshot: MemoryVersionSnapshot? = nil
    ) async -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        if item.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 编辑草稿不能借空白正文删除；无预期版本的既有调用仍保留删除语义。
            guard expectedSnapshot == nil, let operation = operationBarrier.begin() else { return false }
            defer { operationBarrier.finish(operation) }
            guard await waitForOperationInitialization() else { return false }
            await deleteMemories([item], context: context)
            return !cachedMemories.contains { $0.id == item.id }
        }
        return await saveMemoryEdit(item: item, context: context, expectedSnapshot: expectedSnapshot, operation: .edited) != nil
    }

    /// 返回本次实际提交的快照；嵌入等待期间可能已有下一次编辑，不能重读缓存来拼写入回执。
    func saveMemoryEdit(
        item: MemoryItem,
        context: MemoryMutationContext,
        expectedSnapshot: MemoryVersionSnapshot?,
        operation: MemoryMutationOperation
    ) async -> (memory: MemoryItem, reembedded: Bool)? {
        guard CloudOverwriteAccess.shared.admitMutation() else { return nil }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operationID = operationBarrier.begin() else { return nil }
        defer { operationBarrier.finish(operationID) }
        guard await waitForOperationInitialization() else { return nil }
        let trimmed = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let existingMemory = cachedMemories.first { $0.id == item.id }
        let contentChanged = existingMemory?.content != trimmed
        
        // 更新时设置 updatedAt 为当前时间
        let updatedMemory = MemoryItem(
            id: item.id,
            content: trimmed,
            embedding: existingMemory?.embedding ?? item.embedding,
            createdAt: item.createdAt,
            updatedAt: Date(),
            isArchived: item.isArchived,
            kind: item.kind,
            source: item.source,
            importance: item.importance,
            confidence: item.confidence,
            entities: item.entities,
            validFrom: item.validFrom,
            validUntil: item.validUntil,
            sourceSessionID: item.sourceSessionID,
            accessCount: item.accessCount,
            lastAccessedAt: item.lastAccessedAt
        )
        guard commitMemoryMutation(
            before: existingMemory,
            after: updatedMemory,
            operation: operation,
            context: context,
            expectedSnapshot: expectedSnapshot
        ) else {
            logger.error("更新记忆及其审计记录失败。")
            return nil
        }

        // 仅修改分类、重要度或有效期时，已有文本向量仍然有效。
        guard contentChanged else {
            logger.info("已更新记忆元数据。")
            return (updatedMemory, false)
        }
        
        // 如果没有选择嵌入模型，只更新原文，跳过嵌入生成
        guard hasConfiguredEmbeddingModel() else {
            logger.warning("尚未选择嵌入模型，记忆已更新但无法生成嵌入向量。")
            return (updatedMemory, false)
        }
        
        do {
            let chunkTexts = chunker.chunk(text: trimmed)
            let embeddings = try await embeddingsWithRetry(for: chunkTexts)
            let reembedded = ingest(memory: updatedMemory, chunkTexts: chunkTexts, embeddings: embeddings)
            logger.info("已更新记忆项。")
            return (updatedMemory, reembedded)
        } catch {
            logger.error("更新记忆失败：\(error.localizedDescription)")
            notifyEmbeddingErrorIfNeeded(error)
            if shouldScheduleAutoRetry(for: updatedMemory.id, error: error) {
                scheduleConsistencyCheck(after: consistencyCheckDefaultDelay)
            }
        }
        return (updatedMemory, false)
    }

    /// 删除一条或多条记忆。
    public func deleteMemories(
        _ items: [MemoryItem],
        context: MemoryMutationContext = MemoryMutationContext()
    ) async {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operationID = operationBarrier.begin() else { return }
        defer { operationBarrier.finish(operationID) }
        guard await waitForOperationInitialization() else { return }
        let idsToDelete = Set(items.map { $0.id })
        let existingItems = cachedMemories.filter { idsToDelete.contains($0.id) }
        guard !existingItems.isEmpty else { return }
        let operation = resolvedMutationOperation(.deleted, context: context)
        let mutations = existingItems.map { memory in
            MemoryPendingMutation(
                before: memory,
                after: nil,
                record: MemoryMutationRecord(
                    memoryID: memory.id,
                    operation: operation,
                    context: context,
                    before: MemoryVersionSnapshot(memory: memory),
                    after: nil
                )
            )
        }
        guard commitMemoryMutations(mutations) else {
            logger.error("删除记忆及其审计记录失败。")
            return
        }
        resetAutoRetryState(for: idsToDelete)
        
        removeVectorEntries(for: idsToDelete)
        saveIndex()
        logger.info("已删除 \(items.count) 条记忆。")
    }
    
    /// 归档记忆（被遗忘），不再参与检索，但保留原文和向量。
    public func archiveMemory(
        _ item: MemoryItem,
        context: MemoryMutationContext = MemoryMutationContext()
    ) async {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operation = operationBarrier.begin() else { return }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return }
        guard let existing = cachedMemories.first(where: { $0.id == item.id }), !existing.isArchived else { return }
        var archived = existing
        archived.isArchived = true
        archived.updatedAt = Date()
        guard commitMemoryMutation(before: existing, after: archived, operation: .archived, context: context) else {
            logger.error("归档记忆及其审计记录失败。")
            return
        }
        logger.info("记忆已归档：\(item.id.uuidString)")
    }
    
    /// 恢复归档的记忆，使其重新参与检索。
    public func unarchiveMemory(
        _ item: MemoryItem,
        context: MemoryMutationContext = MemoryMutationContext()
    ) async {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operation = operationBarrier.begin() else { return }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return }
        guard let existing = cachedMemories.first(where: { $0.id == item.id }), existing.isArchived else { return }
        var restored = existing
        restored.isArchived = false
        restored.updatedAt = Date()
        guard commitMemoryMutation(before: existing, after: restored, operation: .restored, context: context) else {
            logger.error("恢复记忆及其审计记录失败。")
            return
        }
        logger.info("记忆已恢复：\(item.id.uuidString)")
    }
    
    /// 获取所有记忆（包括归档的），用于 UI 显示。
    public func getAllMemories() async -> [MemoryItem] {
        await initializationTask.value
        return cachedMemories
    }

    public func mutationHistory(for memoryID: UUID, limit: Int = 200) async -> [MemoryMutationRecord] {
        await initializationTask.value
        return await Task.detached(priority: .utility) { [rawStore] in
            rawStore.loadMutationHistory(memoryID: memoryID, limit: limit)
        }.value
    }

    public func recentMutationHistory(limit: Int = 200) async -> [MemoryMutationRecord] {
        await initializationTask.value
        return await Task.detached(priority: .utility) { [rawStore] in
            rawStore.loadMutationHistory(limit: limit)
        }.value
    }

    public func transferReceipts(limit: Int = 100) async -> [MemoryTransferReceipt] {
        await initializationTask.value
        return await Task.detached(priority: .utility) { [rawStore] in
            rawStore.loadTransferReceipts(limit: limit)
        }.value
    }

    @discardableResult
    public func saveTransferReceipt(_ receipt: MemoryTransferReceipt) -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let operation = operationBarrier.begin() else { return false }
        defer { operationBarrier.finish(operation) }
        return rawStore.saveTransferReceipt(receipt)
    }
    
    /// 获取激活的记忆（不包括归档的），用于发送给模型。
    public func getActiveMemories() async -> [MemoryItem] {
        await initializationTask.value
        let now = Date()
        return cachedMemories.filter { $0.isValid(at: now) }
    }

    /// 重新构建所有记忆的嵌入，并清空旧的向量存储。
    @discardableResult
    public func reembedAllMemories(concurrencyLimit: Int = 1) async throws -> MemoryReembeddingSummary {
        let results = try await reembedAllMemoriesDetailed(concurrencyLimit: concurrencyLimit)
        let failedResults = results.filter { !$0.succeeded }
        if let firstFailure = failedResults.first {
            throw MemoryReembeddingError.failedMemories(
                count: failedResults.count,
                firstMessage: firstFailure.errorMessage ?? NSLocalizedString("未知错误", comment: "")
            )
        }

        return MemoryReembeddingSummary(
            processedMemories: results.count,
            chunkCount: results.reduce(0) { $0 + $1.chunkCount }
        )
    }

    /// 重新构建所有记忆的嵌入，并逐条返回处理结果，供维护页面展示状态。
    @discardableResult
    public func reembedAllMemoriesDetailed(
        concurrencyLimit: Int = 1,
        itemProgressHandler: MemoryReembeddingItemProgressHandler? = nil
    ) async throws -> [MemoryReembeddingItemResult] {
        try await reembedMemories(
            memoryIDs: nil,
            concurrencyLimit: concurrencyLimit,
            shouldResetVectorStore: true,
            itemProgressHandler: itemProgressHandler
        )
    }

    /// 重新构建指定记忆的嵌入，用于失败条目的单独重试。
    @discardableResult
    public func reembedMemories(
        withIDs memoryIDs: Set<UUID>,
        concurrencyLimit: Int = 1,
        itemProgressHandler: MemoryReembeddingItemProgressHandler? = nil
    ) async throws -> [MemoryReembeddingItemResult] {
        guard !memoryIDs.isEmpty else { return [] }
        return try await reembedMemories(
            memoryIDs: memoryIDs,
            concurrencyLimit: concurrencyLimit,
            shouldResetVectorStore: false,
            itemProgressHandler: itemProgressHandler
        )
    }

    private func reembedMemories(
        memoryIDs: Set<UUID>?,
        concurrencyLimit: Int,
        shouldResetVectorStore: Bool,
        itemProgressHandler: MemoryReembeddingItemProgressHandler?
    ) async throws -> [MemoryReembeddingItemResult] {
        guard let operation = operationBarrier.begin() else { throw CancellationError() }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { throw CancellationError() }
        guard hasConfiguredEmbeddingModel() else {
            logger.warning("尚未选择嵌入模型，无法重新生成嵌入。")
            throw MemoryEmbeddingError.noAvailableModel
        }
        logger.info("正在重新生成记忆嵌入...")
        let memories = cachedMemories.filter { memory in
            guard let memoryIDs else { return true }
            return memoryIDs.contains(memory.id)
        }
        if shouldResetVectorStore {
            resetAllAutoRetryState()
        } else {
            resetAutoRetryState(for: Set(memories.map(\.id)))
        }
        let totalMemories = memories.count
        let jobID = UUID()
        publishEmbeddingProgress(
            jobID: jobID,
            kind: .reembedAll,
            phase: .running,
            processedMemories: 0,
            totalMemories: totalMemories,
            failedMemories: 0,
            currentMemoryPreview: nil,
            errorMessage: nil
        )

        if shouldResetVectorStore {
            similarityIndex.removeAll()
            purgePersistedVectorStores()
        } else {
            removeVectorEntries(for: Set(memories.map(\.id)))
        }

        guard !memories.isEmpty else {
            saveIndex()
            publishEmbeddingProgress(
                jobID: jobID,
                kind: .reembedAll,
                phase: .completed,
                processedMemories: 0,
                totalMemories: 0,
                failedMemories: 0,
                currentMemoryPreview: nil,
                errorMessage: nil
            )
            logger.info(" 记忆列表为空，已写入空索引。")
            return []
        }

        let workItems = memories.map { memory in
            MemoryReembeddingWorkItem(
                memory: memory,
                chunkTexts: chunker.chunk(text: memory.content)
            )
        }
        let maxActiveCount = min(max(1, concurrencyLimit), workItems.count)
        var results: [MemoryReembeddingItemResult] = []
        var processedMemories = 0
        var failedMemories = 0
        var chunkCount = 0
        var wasCancelled = false

        await withTaskGroup(of: PreparedMemoryReembedding.self) { group in
            var nextWorkItemIndex = 0
            var activeTaskCount = 0

            while activeTaskCount < maxActiveCount,
                  nextWorkItemIndex < workItems.count,
                  !Task.isCancelled {
                let workItem = workItems[nextWorkItemIndex]
                nextWorkItemIndex += 1
                group.addTask { [self] in
                    await prepareReembedding(for: workItem)
                }
                activeTaskCount += 1
            }

            while activeTaskCount > 0 {
                guard let prepared = await group.next() else { break }
                activeTaskCount -= 1
                processedMemories += 1

                let memory = prepared.memory
                let memoryPreview = embeddingProgressPreview(for: memory)
                let itemResult: MemoryReembeddingItemResult
                var currentErrorMessage: String?

                switch prepared.result {
                case .success(let embeddings):
                    var memoryChunkCount = 0
                    for (index, chunkText) in prepared.chunkTexts.enumerated() {
                        let chunkID = UUID().uuidString
                        let metadata = chunkMetadata(for: memory, chunkIndex: index, chunkId: chunkID)
                        await similarityIndex.addItem(
                            id: chunkID,
                            text: chunkText,
                            metadata: metadata,
                            embedding: embeddings[index]
                        )
                        memoryChunkCount += 1
                    }
                    chunkCount += memoryChunkCount
                    resetAutoRetryState(for: memory.id)
                    itemResult = MemoryReembeddingItemResult(
                        memoryID: memory.id,
                        chunkCount: memoryChunkCount,
                        errorMessage: nil
                    )

                case .failure(let error):
                    if error is CancellationError { wasCancelled = true }
                    failedMemories += 1
                    notifyEmbeddingErrorIfNeeded(error)
                    let message = error.localizedDescription
                    currentErrorMessage = message
                    logger.error("记忆重嵌入失败：\(message)")
                    itemResult = MemoryReembeddingItemResult(
                        memoryID: memory.id,
                        chunkCount: 0,
                        errorMessage: message
                    )
                }

                results.append(itemResult)
                publishEmbeddingProgress(
                    jobID: jobID,
                    kind: .reembedAll,
                    phase: .running,
                    processedMemories: processedMemories,
                    totalMemories: totalMemories,
                    failedMemories: failedMemories,
                    currentMemoryPreview: memoryPreview,
                    errorMessage: currentErrorMessage
                )
                await itemProgressHandler?(itemResult)

                if Task.isCancelled || wasCancelled {
                    group.cancelAll()
                    continue
                }

                if nextWorkItemIndex < workItems.count {
                    let workItem = workItems[nextWorkItemIndex]
                    nextWorkItemIndex += 1
                    group.addTask { [self] in
                        await prepareReembedding(for: workItem)
                    }
                    activeTaskCount += 1
                }
            }
        }

        saveIndex()
        publishEmbeddingProgress(
            jobID: jobID,
            kind: .reembedAll,
            phase: failedMemories == 0 ? .completed : .failed,
            processedMemories: totalMemories,
            totalMemories: totalMemories,
            failedMemories: failedMemories,
            currentMemoryPreview: nil,
            errorMessage: failedMemories == 0 ? nil : NSLocalizedString("部分记忆重嵌入失败，可点击失败项单独重试。", comment: "Memory reembedding partial failure message")
        )
        logger.info("记忆重嵌入完成：\(processedMemories) 条记忆 -> \(chunkCount) 个分块，失败 \(failedMemories) 条。")
        return results
    }

    private func prepareReembedding(for workItem: MemoryReembeddingWorkItem) async -> PreparedMemoryReembedding {
        guard !workItem.chunkTexts.isEmpty else {
            return PreparedMemoryReembedding(
                memory: workItem.memory,
                chunkTexts: workItem.chunkTexts,
                result: .failure(MemoryEmbeddingError.emptyInput)
            )
        }

        do {
            let embeddings = try await embeddingsWithRetry(for: workItem.chunkTexts)
            return PreparedMemoryReembedding(
                memory: workItem.memory,
                chunkTexts: workItem.chunkTexts,
                result: .success(embeddings)
            )
        } catch {
            return PreparedMemoryReembedding(
                memory: workItem.memory,
                chunkTexts: workItem.chunkTexts,
                result: .failure(error)
            )
        }
    }

    // MARK: - 公开方法 (搜索)

    /// 使用文本与图片向量、词法、实体和时间信息进行混合检索；向量不可用时自动退化为本地检索。
    public func searchMemoriesHybrid(
        query: String,
        imageAttachments: [ImageAttachment] = [],
        topK: Int
    ) async -> [MemoryItem] {
        await searchMemoriesHybridExplained(
            query: query,
            imageAttachments: imageAttachments,
            topK: topK
        ).map(\.memory)
    }

    /// 返回混合检索结果及其真实排序分项，不暴露内部向量。
    public func searchMemoriesHybridExplained(
        query: String,
        imageAttachments: [ImageAttachment] = [],
        topK: Int
    ) async -> [ExplainedMemoryResult] {
        guard let operation = operationBarrier.begin() else { return [] }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return [] }
        guard topK > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !imageAttachments.isEmpty else { return [] }

        var semanticScores: [UUID: Double] = [:]
        if hasConfiguredEmbeddingModel(), !similarityIndex.indexItems.isEmpty {
            do {
                let preferredModelID = preferredEmbeddingModelIdentifier()
                let embeddings = try await operationBarrier.run { [embeddingGenerator] in
                    try await embeddingGenerator.generateEmbeddings(
                        for: [MemoryEmbeddingInput(text: trimmed, imageAttachments: imageAttachments)],
                        preferredModelID: preferredModelID
                    )
                }
                if let queryEmbedding = embeddings.first,
                   similarityIndex.dimension == 0 || similarityIndex.dimension == queryEmbedding.count {
                    let candidateCount = min(max(topK * 8, 32), similarityIndex.indexItems.count)
                    let results = similarityIndex.search(usingQueryEmbedding: queryEmbedding, top: candidateCount)
                    semanticScores = parentSemanticScores(from: results)
                } else if let queryEmbedding = embeddings.first {
                    internalDimensionMismatchPublisher.send((query: queryEmbedding.count, index: similarityIndex.dimension))
                }
            } catch {
                logger.warning("混合检索的向量通道不可用，继续使用本地词法通道：\(error.localizedDescription)")
            }
        }

        let matches = MemoryHybridRetriever.rank(
            query: trimmed,
            tokens: keywordTokens(from: trimmed),
            memories: cachedMemories,
            semanticScores: semanticScores,
            limit: topK
        )
        let results = matches.map {
            ExplainedMemoryResult(memory: $0.memory, explanation: $0.explanation)
        }
        let memories = results.map(\.memory)
        recordMemoryAccess(memories)
        return results
    }

    /// 根据查询文本和图片搜索最相关的记忆。
    public func searchMemories(
        query: String,
        imageAttachments: [ImageAttachment] = [],
        topK: Int
    ) async -> [MemoryItem] {
        guard let operation = operationBarrier.begin() else { return [] }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return [] }
        guard topK > 0 else { return [] }
        
        guard hasConfiguredEmbeddingModel() else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !imageAttachments.isEmpty else { return [] }
        
        do {
            let preferredModelID = preferredEmbeddingModelIdentifier()
            let embeddings = try await operationBarrier.run { [embeddingGenerator] in
                try await embeddingGenerator.generateEmbeddings(
                    for: [MemoryEmbeddingInput(text: trimmed, imageAttachments: imageAttachments)],
                    preferredModelID: preferredModelID
                )
            }
            guard let queryEmbedding = embeddings.first else { return [] }
            let totalChunks = similarityIndex.indexItems.count
            guard totalChunks > 0 else { return [] }
            
            // 检测维度不匹配
            let indexDimension = similarityIndex.dimension
            if indexDimension > 0 && indexDimension != queryEmbedding.count {
                logger.fault("嵌入维度不匹配！查询维度: \(queryEmbedding.count), 索引维度: \(indexDimension)。需要重新生成全部嵌入。")
                internalDimensionMismatchPublisher.send((query: queryEmbedding.count, index: indexDimension))
                return []
            }
            
            var requestedCount = min(max(topK * 3, topK), totalChunks)
            var resolvedMemories: [MemoryItem] = []
            var previousRequested = 0
            
            while requestedCount > previousRequested {
                let results = similarityIndex.search(usingQueryEmbedding: queryEmbedding, top: requestedCount)
                resolvedMemories = resolveUniqueMemories(from: results, limit: topK)
                if resolvedMemories.count >= topK || requestedCount >= totalChunks {
                    break
                }
                previousRequested = requestedCount
                requestedCount = min(requestedCount + topK, totalChunks)
            }
            
            recordMemoryAccess(resolvedMemories)
            return resolvedMemories
        } catch {
            logger.error("记忆检索失败：\(error.localizedDescription)")
            return []
        }
    }

    /// 根据关键词检索相关记忆（不依赖向量）。
    public func searchMemoriesByKeyword(query: String, topK: Int) async -> [MemoryItem] {
        await searchMemoriesByKeywordExplained(query: query, topK: topK).map(\.memory)
    }

    /// 返回纯本地关键词检索结果及其真实排序分项。
    public func searchMemoriesByKeywordExplained(query: String, topK: Int) async -> [ExplainedMemoryResult] {
        guard let operation = operationBarrier.begin() else { return [] }
        defer { operationBarrier.finish(operation) }
        guard await waitForOperationInitialization() else { return [] }
        guard topK > 0 else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let tokens = keywordTokens(from: trimmed)
        guard !tokens.isEmpty else { return [] }

        let matches = MemoryHybridRetriever.rank(
            query: trimmed,
            tokens: tokens,
            memories: cachedMemories,
            semanticScores: [:],
            limit: topK
        )
        let results = matches.map {
            ExplainedMemoryResult(memory: $0.memory, explanation: $0.explanation)
        }
        let memories = results.map(\.memory)
        recordMemoryAccess(memories)
        return results
    }
}
