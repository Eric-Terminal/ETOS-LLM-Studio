import Foundation
import Testing
@testable import ETOSCore

extension ChatServiceTests {
    @Test("同内容图片跨会话复用，最后一个引用移除后才清理磁盘", arguments: ["heic", "heif"])
    func sharedImageCleanupAndMIME(fileExtension: String) async throws {
        let first = createPermanentTestSession(name: "图片共享一")
        let second = createPermanentTestSession(name: "图片共享二")
        defer { chatService.deleteSessions([first, second]) }
        let bytes = Data([1, 2, 3])
        let name = try #require(Persistence.saveImageDeduplicatingByName(
            bytes, preferredFileName: "\(UUID()).\(fileExtension)"
        ))
        defer { Persistence.deleteImage(fileName: name) }
        #expect(Persistence.saveImageDeduplicatingByName(bytes, preferredFileName: name) == name)
        #expect(chatService.loadImageAttachmentFromStorage(fileName: name)?.mimeType == "image/\(fileExtension)")
        let shared = ChatMessage(role: .user, content: "", imageFileNames: [name])
        chatService.updateMessages([shared], for: first.id)
        let other = ChatMessage(role: .assistant, content: "", imageFileNames: [name])
        chatService.updateMessages([other], for: second.id)

        chatService.removeImageAttachment(fileName: name, fromMessageID: shared.id, sessionID: first.id)
        Persistence.deleteStoredAttachmentsIfUnreferenced(for: [shared])
        #expect(chatService.messagesSnapshot(for: first.id).isEmpty)
        #expect(Persistence.loadMessages(for: second.id).first?.imageFileNames == [name])
        #expect(Persistence.loadImage(fileName: name) == bytes)

        chatService.removeImageAttachment(fileName: name, fromMessageID: other.id, sessionID: second.id)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while Persistence.imageFileExists(fileName: name), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!Persistence.imageFileExists(fileName: name))
        #expect(chatService.loadImageAttachmentFromStorage(fileName: name) == nil)
    }
}

extension PersistenceTests {
    @Test("同名图片并发写入时复用相同内容，为不同内容分配独立的文件名", arguments: [true, false])
    func concurrentImageSaves(identical: Bool) async throws {
        let stem = "截图-\(UUID().uuidString)"
        let bytes = (0..<8).map { Data([identical ? 0 : UInt8($0)]) }
        let writes = bytes.map { data in
            Task.detached {
                Persistence.saveImageDeduplicatingByName(data, preferredFileName: stem, mimeType: "image/png")
            }
        }
        var names: [String] = []
        defer { for name in Set(names) { Persistence.deleteImage(fileName: name) } }
        for write in writes {
            let saved = await write.value
            names.append(try #require(saved))
        }
        #expect(Set(names).count == (identical ? 1 : bytes.count))
        #expect(names.contains("\(stem).png"))
        for (name, data) in zip(names, bytes) {
            #expect(Persistence.loadImage(fileName: name) == data)
        }
    }

    @Test("未命名图片从 MIME 补齐扩展名，子路径不能折叠成已有文件")
    func unnamedImagesAndInvalidPaths() throws {
        let data = Data([1, 2, 3])
        let name = try #require(Persistence.saveImageDeduplicatingByName(data, preferredFileName: "", mimeType: "image/jpeg"))
        defer { Persistence.deleteImage(fileName: name) }
        #expect(name.hasSuffix(".jpg"))
        #expect(Persistence.saveImageDeduplicatingByName(Data([4]), preferredFileName: "missing-\(UUID())/\(name)") == nil)
        #expect(Persistence.loadImage(fileName: name) == data)
    }

    @Test("后台并发保存同名附件不会覆盖不同内容，同内容只复用一个实体", arguments: [false, true])
    func concurrentFileDeduplicationPreservesEveryPayload(identicalContent: Bool) async throws {
        let preferredName = "concurrent-attachment-\(UUID().uuidString).bin"
        let payloads = (0..<8).map { index in
            Data(repeating: identicalContent ? 7 : UInt8(index), count: 512 * 1024)
        }
        // 同时启动真实文件写入，而不是在一个串行测试循环里验证去重结果。
        let work = payloads.map { data in
            Task.detached(priority: .userInitiated) {
                Persistence.saveFileDeduplicatingByName(data, preferredFileName: preferredName)
            }
        }
        var results: [String?] = []
        for task in work { results.append(await task.value) }
        let savedNames = Set(results.compactMap { $0 })
        defer { for name in savedNames { Persistence.deleteFile(fileName: name) } }

        #expect(results.count == payloads.count)
        #expect(savedNames.count == (identicalContent ? 1 : payloads.count))
        #expect(savedNames.contains(preferredName))
        for (result, payload) in zip(results, payloads) {
            let name = try #require(result)
            #expect(Persistence.loadFile(fileName: name) == payload)
        }
    }
}
