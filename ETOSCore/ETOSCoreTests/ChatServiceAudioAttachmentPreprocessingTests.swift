import Foundation
import Testing
@testable import ETOSCore

extension ChatServiceTests {
    @Test("文件选择器和同次附带的录音分别保存，发送回执保留各自的来源")
    func prepareRecordingFiles() throws {
        let direct = AudioAttachment(data: Data([0xff, 1]), mimeType: "audio/mpeg", format: "mp3", fileName: "录音.mp3")
        let file = FileAttachment(data: Data([0xff, 2]), mimeType: "audio/mpeg", fileName: "无扩展名录音")
        let result = ChatSendMessagePreparation.prepare(
            content: "", audioAttachment: direct, imageAttachments: [], fileAttachments: [file],
            placeholders: ("语音", "图片", "文件", "视频"), authorKind: .user,
            sourceSessionID: nil, sourceMessageID: nil, conversationEventID: nil)
        defer { Persistence.deleteAudioFiles(for: result.messages) }
        let names = result.messages.compactMap(\.audioFileName)
        try #require(names.count == 2)
        #expect(names[0] != names[1])
        #expect(names.allSatisfy { $0.hasSuffix(".mp3") })
        #expect(Persistence.loadAudio(fileName: names[0]) == direct.data)
        #expect(Persistence.loadAudio(fileName: names[1]) == file.data)
        #expect(result.messageIDsBySource[.audio(direct.id)] == result.messages[0].id)
        #expect(result.messageIDsBySource[.file(file.id)] == result.messages[1].id)
    }

    @Test("旧消息中的录音只进入音频请求，同一消息中的文档仍提取正文")
    func promoteHistoricalRecordingFiles() throws {
        let message = ChatMessage(role: .user, content: "会议")
        let previous = ChatMessage(role: .user, content: "")
        let original = AudioAttachment(data: Data([0xff, 1]), mimeType: "audio/wav", format: "wav", fileName: "原声.wav")
        let first = FileAttachment(data: Data([0xff, 2]), mimeType: "application/octet-stream", fileName: "录音.caf")
        let second = FileAttachment(data: Data([0xff, 3]), mimeType: "audio/mpeg", fileName: "访谈")
        let notes = FileAttachment(data: Data("议程".utf8), mimeType: "text/plain", fileName: "notes.txt")
        var audio = [previous.id: original]
        let result = chatService.preprocessDocumentAttachments(
            messages: [previous, message], fileAttachments: [previous.id: [second], message.id: [first, notes]],
            audioAttachments: &audio)

        #expect(result.errorMessage == nil && result.fileAttachments.isEmpty)
        try #require(result.messages.count == 3)
        #expect(result.messages.first?.id == previous.id && result.messages.last?.id == message.id)
        #expect(audio[previous.id]?.id == original.id)
        let extra = try #require(audio[result.messages[1].id])
        #expect(extra.data == second.data && extra.format == "mp3" && extra.mimeType == "audio/mpeg")
        let promoted = try #require(audio[message.id])
        #expect(promoted.data == first.data && promoted.format == "caf" && promoted.mimeType == "audio/x-caf")
        #expect(result.messages.last?.content.contains("议程") == true)
    }

    @Test("视频声明优先于音频后缀，重新加载后仍是视频")
    func reloadMovieWithMisleadingExtension() throws {
        let file = FileAttachment(data: Data([0, 1]), mimeType: "video/quicktime", fileName: "\(UUID()).wav")
        let result = ChatSendMessagePreparation.prepare(
            content: "", audioAttachment: nil, imageAttachments: [], fileAttachments: [file],
            placeholders: ("语音", "图片", "文件", "视频"), authorKind: .user,
            sourceSessionID: nil, sourceMessageID: nil, conversationEventID: nil)
        let name = try #require(result.messages.first?.fileFileNames?.first)
        defer { Persistence.deleteFile(fileName: name) }
        let reloaded = try #require(chatService.loadFileAttachmentFromStorage(fileName: name))
        #expect(VideoAttachmentSupport.isVideo(reloaded))
        #expect(AudioAttachment(importing: reloaded) == nil)
    }
}
