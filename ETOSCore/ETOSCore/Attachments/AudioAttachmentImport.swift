import Foundation
import UniformTypeIdentifiers

extension AudioAttachment {
    private static let audioMIMETypes = [
        "m4a": "audio/m4a", "wav": "audio/wav", "mp3": "audio/mpeg", "aac": "audio/aac",
        "caf": "audio/x-caf", "flac": "audio/flac", "ogg": "audio/ogg", "opus": "audio/opus",
        "amr": "audio/amr"
    ]

    var withCanonicalMIMEType: Self {
        guard let mime = Self.audioMIMETypes[format], mime != mimeType else { return self }
        return Self(data: data, mimeType: mime, format: format, fileName: fileName)
    }

    init?(importing file: FileAttachment, contentType: UTType? = nil) {
        let ext = (file.fileName as NSString).pathExtension.lowercased()
        let nameType = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        let mime = file.mimeType.components(separatedBy: ";")[0]
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // public.mpeg-4-audio 同时继承 public.audio 和 public.mpeg-4，不能一概排除 movie 的子类型。
        guard !VideoAttachmentSupport.isVideo(fileName: file.fileName, mimeType: mime),
              ![contentType, nameType].compactMap({ $0 }).contains(where: {
                  $0.conforms(to: .movie) && !$0.conforms(to: .audio)
              }) else { return nil }

        let audioMIME = [mime, contentType?.preferredMIMEType, nameType?.preferredMIMEType]
            .compactMap { $0 }.first { $0.hasPrefix("audio/") && $0 != "audio/*" }
        let format: String
        if Self.audioMIMETypes[ext] != nil {
            format = ext
        } else if contentType?.conforms(to: .mpeg4Audio) == true {
            format = "m4a"
        } else if let audioMIME {
            switch audioMIME {
            case "audio/m4a", "audio/x-m4a", "audio/mp4": format = "m4a"
            case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": format = "wav"
            case "audio/mp3", "audio/mpeg": format = "mp3"
            case "audio/aac", "audio/x-aac": format = "aac"
            case "audio/caf", "audio/x-caf": format = "caf"
            case "audio/ogg": format = "ogg"
            case "audio/opus": format = "opus"
            case "audio/flac", "audio/x-flac": format = "flac"
            case "audio/amr": format = "amr"
            default:
                format = UTType(mimeType: audioMIME, conformingTo: .audio)?.preferredFilenameExtension
                    ?? String(audioMIME.dropFirst("audio/".count))
            }
        } else if let nameType, nameType.conforms(to: .audio) {
            format = nameType.preferredFilenameExtension ?? ext
        } else if contentType?.conforms(to: .audio) == true || mime == "audio/*" {
            // 快捷指令可能只提供 public.audio 和没有扩展名的“录音”。
            if let preferred = contentType?.preferredFilenameExtension {
                format = preferred
            } else if file.data.starts(with: "caff".utf8) {
                format = "caf"
            } else if file.data.starts(with: "RIFF".utf8), file.data.dropFirst(8).starts(with: "WAVE".utf8) {
                format = "wav"
            } else if file.data.dropFirst(4).starts(with: "ftypM4A ".utf8) {
                format = "m4a"
            } else if file.data.starts(with: "fLaC".utf8) {
                format = "flac"
            } else {
                return nil
            }
        } else {
            return nil
        }
        // 格式还会用作持久化文件的扩展名，外部 MIME 的子类型不能引入路径分隔符。
        guard !format.isEmpty, format.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".+-".contains($0)) }) else {
            return nil
        }
        self.init(data: file.data, mimeType: Self.audioMIMETypes[format] ?? audioMIME ?? "audio/\(format)",
                  format: format, fileName: file.fileName)
    }
}
