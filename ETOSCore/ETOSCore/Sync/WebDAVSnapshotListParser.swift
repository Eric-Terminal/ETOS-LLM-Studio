import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// 每个 propstat 的状态可能在属性之后出现，必须等整组结束再合并。
final class WebDAVSnapshotListParser: NSObject, XMLParserDelegate {
    private struct Properties {
        var size: Int64?
        var modified: Date?
        var collection = false
        var success = true
    }

    private let location: WebDAVLocation
    private let httpDate = DateFormatter()
    private let isoDate = ISO8601DateFormatter()
    private let fractionalDate = ISO8601DateFormatter()
    private var stack: [String] = []
    private var text = ""
    private var multistatus = false
    private var href = ""
    private var response = Properties()
    private var group = Properties()
    private var hasGroup = false
    private var acceptedGroup = false
    private var snapshots: [String: WebDAVRemoteSnapshot] = [:]

    init(location: WebDAVLocation) {
        self.location = location
        super.init()
        httpDate.locale = Locale(identifier: "en_US_POSIX")
        httpDate.timeZone = TimeZone(secondsFromGMT: 0)
        httpDate.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        fractionalDate.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func parse(_ data: Data) throws -> [WebDAVRemoteSnapshot] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), multistatus else { throw WebDAVSnapshotError.invalidListing }
        return snapshots.values.sorted { lhs, rhs in
            let left = lhs.lastModified ?? .distantPast
            let right = rhs.lastModified ?? .distantPast
            if left != right { return left > right }
            if lhs.fileName != rhs.fileName { return lhs.fileName > rhs.fileName }
            return lhs.remotePath > rhs.remotePath
        }
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        let name = elementName.split(separator: ":").last?.lowercased() ?? ""
        let parent = stack.last
        stack.append(name)
        text = ""
        switch name {
        case "multistatus" where stack.count == 1:
            multistatus = true
        case "response" where parent == "multistatus":
            href = ""
            response = Properties()
            group = Properties()
            hasGroup = false
            acceptedGroup = false
        case "propstat" where parent == "response":
            group = Properties()
            hasGroup = true
        case "collection" where parent == "resourcetype":
            group.collection = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text.append(String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
    ) {
        guard let name = stack.popLast() else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        switch (name, stack.last) {
        case ("href", "response"):
            href = value
        case ("status", "propstat"):
            group.success = isSuccess(value)
        case ("status", "response"):
            response.success = isSuccess(value)
        case ("getcontentlength", "prop"):
            if let size = Int64(value), size >= 0 { group.size = size }
        case ("getlastmodified", "prop"):
            group.modified = httpDate.date(from: value) ?? isoDate.date(from: value) ?? fractionalDate.date(from: value)
        case ("propstat", "response") where group.success:
            acceptedGroup = true
            response.collection = response.collection || group.collection
            response.size = group.size ?? response.size
            response.modified = group.modified ?? response.modified
        case ("response", "multistatus"):
            // 个别实现直接返回 prop，省略了 propstat 包装和状态行。
            let properties = hasGroup ? response : group
            guard response.success, !properties.collection, !hasGroup || acceptedGroup,
                  let name = snapshotName(from: href) else { return }
            // displayname 可与实际资源名不同，下载和删除必须使用 href 指向的同一个文件。
            let path = (location.directory + [name]).joined(separator: "/")
            snapshots[path] = WebDAVRemoteSnapshot(
                remotePath: path, fileName: name, byteSize: properties.size, lastModified: properties.modified
            )
        default:
            break
        }
    }

    private func isSuccess(_ value: String) -> Bool {
        let tokens = value.split(whereSeparator: \.isWhitespace)
        guard let code = tokens.compactMap({ Int($0) }).first else { return value.isEmpty }
        return (200...299).contains(code)
    }

    private func snapshotName(from href: String) -> String? {
        guard !href.isEmpty, var components = URLComponents(string: href),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !components.percentEncodedPath.hasSuffix("/") else { return nil }
        let path = components.percentEncodedPath
        let relative = components.scheme == nil && components.host == nil && !href.hasPrefix("/")
        let rawPath = relative && path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        guard let segments = try? WebDAVLocation.decodedSegments(rawPath),
              let name = segments.last, WebDAVLocation.isSnapshot(name) else { return nil }

        // 仅接受 Depth: 1 的直接子项。在任何 URL 解析器折叠 .. 之前先检查原始路径段。
        let expected = location.base + location.directory
        if components.scheme != nil || components.host != nil {
            if components.scheme == nil { components.scheme = location.origin.scheme }
            guard let url = components.url, NetworkConnectionOrigin(url: url) == location.origin,
                  segments.dropLast().elementsEqual(expected) else { return nil }
        } else if href.hasPrefix("/") {
            guard segments.dropLast().elementsEqual(expected) else { return nil }
        } else {
            guard segments.count == 1 else { return nil }
        }
        return name
    }
}
