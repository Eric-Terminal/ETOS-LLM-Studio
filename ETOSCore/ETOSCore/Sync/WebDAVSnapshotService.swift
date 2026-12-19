import Foundation

public struct WebDAVUploadConfiguration: Equatable, Sendable {
    public let endpoint: URL
    public let remotePath: String
    public let username: String
    public let password: String

    public init(endpoint: URL, remotePath: String = "ETOS-Backups", username: String = "", password: String = "") {
        self.endpoint = endpoint
        self.remotePath = remotePath
        self.username = username
        self.password = password
    }

    @MainActor
    public init(store: AppConfigStore) throws {
        guard let url = URL(string: store.syncBackupWebDAVEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw WebDAVSnapshotError.invalidEndpoint
        }
        self.init(endpoint: url, remotePath: store.syncBackupWebDAVPath,
                  username: store.syncBackupWebDAVUsername, password: store.syncBackupWebDAVPassword)
        _ = try WebDAVLocation(self)
    }
}

public struct WebDAVRemoteSnapshot: Equatable, Identifiable, Sendable {
    /// 相对于服务器基础地址的解码路径，包含用户设置的备份目录。
    public let remotePath: String
    public let fileName: String
    public let byteSize: Int64?
    public let lastModified: Date?
    public var id: String { remotePath }

    public init(remotePath: String, fileName: String, byteSize: Int64?, lastModified: Date?) {
        self.remotePath = remotePath
        self.fileName = fileName
        self.byteSize = byteSize
        self.lastModified = lastModified
    }
}

enum WebDAVSnapshotError: LocalizedError, Equatable {
    case invalidEndpoint, invalidPath, missingUsername, invalidListing, transport
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return NSLocalizedString("请输入完整的 HTTP 或 HTTPS WebDAV 地址，不要包含账号、密码、查询参数或片段。", comment: "")
        case .invalidPath:
            return NSLocalizedString("WebDAV 路径无效。请检查备份目录和快照文件名，避免使用 . 或 .. 路径段。", comment: "")
        case .missingUsername:
            return NSLocalizedString("填写 WebDAV 密码后还需填写用户名。", comment: "")
        case .invalidListing:
            return NSLocalizedString("远端快照列表解析失败。", comment: "")
        case .transport:
            return NSLocalizedString("WebDAV 请求失败，请检查服务器地址和网络连接。", comment: "")
        case .http(401):
            return NSLocalizedString("WebDAV 认证失败（401）。请检查用户名和应用专用密码。", comment: "")
        case .http(403):
            return NSLocalizedString("WebDAV 拒绝访问（403）。请检查备份目录的读写权限。", comment: "")
        case .http(let status):
            return String(format: NSLocalizedString("WebDAV 请求失败（HTTP %d）。", comment: ""), status)
        }
    }
}

/// 配置与归档标识使用原文，URL 中的路径只解码一次。所有操作都从已校验的服务器地址重新构造请求。
struct WebDAVLocation: Sendable {
    let endpoint: URLComponents
    let base: [String]
    let directory: [String]
    let origin: NetworkConnectionOrigin
    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    init(_ configuration: WebDAVUploadConfiguration) throws {
        guard let origin = NetworkConnectionOrigin(url: configuration.endpoint),
              (1...65535).contains(origin.port),
              let endpoint = URLComponents(url: configuration.endpoint, resolvingAgainstBaseURL: false),
              endpoint.user == nil, endpoint.password == nil, endpoint.query == nil, endpoint.fragment == nil,
              let host = endpoint.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw WebDAVSnapshotError.invalidEndpoint
        }
        guard !configuration.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || configuration.password.isEmpty else {
            throw WebDAVSnapshotError.missingUsername
        }
        self.origin = origin
        self.endpoint = endpoint
        base = try Self.decodedSegments(endpoint.percentEncodedPath)
        directory = configuration.remotePath.split(separator: "/").map(String.init)
        guard directory.allSatisfy(Self.isSafeSegment) else { throw WebDAVSnapshotError.invalidPath }
    }

    static func decodedSegments(_ encodedPath: String) throws -> [String] {
        try encodedPath.split(separator: "/").map {
            guard let segment = String($0).removingPercentEncoding, isSafeSegment(segment) else {
                throw WebDAVSnapshotError.invalidPath
            }
            return segment
        }
    }

    private static func isSafeSegment(_ segment: String) -> Bool {
        guard !segment.isEmpty, segment != ".", segment != "..",
              !segment.contains("/"), !segment.contains("\\"),
              segment.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        // 某些代理会在服务端再次解码，不能让编码后的分隔符或上级目录通过。
        if let decoded = segment.removingPercentEncoding, decoded != segment {
            return decoded != "." && decoded != ".." && !decoded.contains("/") && !decoded.contains("\\")
        }
        return true
    }

    static func isSnapshot(_ name: String) -> Bool {
        isSafeSegment(name) && name.lowercased().hasSuffix(".\(SnapshotBuilder.fileExtension)")
    }

    func fileName(for path: String) throws -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.last, Self.isSnapshot(name),
              parts.count == 1 || parts.dropLast().elementsEqual(directory) else {
            throw WebDAVSnapshotError.invalidPath
        }
        return name
    }

    func url(depth: Int? = nil, fileName: String? = nil) throws -> URL {
        var segments = base + Array(directory.prefix(depth ?? directory.count))
        if let fileName {
            guard Self.isSnapshot(fileName) else { throw WebDAVSnapshotError.invalidPath }
            segments.append(fileName)
        }
        let encoded = try segments.map { part in
            guard let value = part.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else {
                throw WebDAVSnapshotError.invalidPath
            }
            return value
        }
        var target = endpoint
        target.percentEncodedPath = "/" + encoded.joined(separator: "/") + (fileName == nil && !encoded.isEmpty ? "/" : "")
        guard let url = target.url else { throw WebDAVSnapshotError.invalidEndpoint }
        return url
    }
}

public enum WebDAVSnapshotService {
    public typealias RequestTransport = SyncPackageUploadService.RequestTransport
    public typealias FileTransport = SyncPackageUploadService.FileTransport
    public typealias DownloadTransport = SyncPackageUploadService.DownloadTransport

    private static let delegate = SnapshotTransferDelegate(followsRedirects: false)

    private struct Client {
        let location: WebDAVLocation
        let timeout: TimeInterval
        private let authorization: String?

        init(_ configuration: WebDAVUploadConfiguration, timeout: TimeInterval) throws {
            location = try WebDAVLocation(configuration)
            self.timeout = timeout
            let user = configuration.username.trimmingCharacters(in: .whitespacesAndNewlines)
            authorization = user.isEmpty ? nil : "Basic " + Data("\(user):\(configuration.password)".utf8).base64EncodedString()
        }

        func request(_ method: String, url: URL, depth: Int = 0) -> URLRequest {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.httpMethod = method
            request.httpShouldHandleCookies = false
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            if method == "PROPFIND" {
                request.setValue(String(depth), forHTTPHeaderField: "Depth")
                request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data("""
                <?xml version="1.0" encoding="utf-8"?>
                <D:propfind xmlns:D="DAV:"><D:prop>
                  <D:displayname/><D:getcontentlength/><D:getlastmodified/><D:resourcetype/>
                </D:prop></D:propfind>
                """.utf8)
            } else if method == "PUT" {
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            }
            return request
        }

        func send(_ request: URLRequest, transport: RequestTransport?) async throws -> (Data, Int) {
            let (data, response) = try await transfer {
                if let transport { return try await transport(request) }
                return try await NetworkSessionConfiguration.shared.securedData(for: request, delegate: delegate)
            }
            return (data, try statusCode(response))
        }

        func ensureDirectoryExists(transport: RequestTransport?) async throws {
            for index in location.directory.indices {
                let url = try location.url(depth: index + 1)
                let check = request("PROPFIND", url: url)
                let (_, status) = try await send(check, transport: transport)
                guard status == 404 else {
                    try requireSuccess(status)
                    continue
                }
                let (_, creation) = try await send(request("MKCOL", url: url), transport: transport)
                // 同时建目录、网关重定向等情况必须重新确认，不能直接把冲突当成成功。
                if creation == 405 || creation == 409 || (300...399).contains(creation) {
                    let (_, verified) = try await send(check, transport: transport)
                    try requireSuccess(verified)
                } else {
                    try requireSuccess(creation)
                }
            }
        }
    }

    public static func ensureDirectoryExists(
        webdav: WebDAVUploadConfiguration, timeout: TimeInterval = 30, transport: RequestTransport? = nil
    ) async throws {
        try await Client(webdav, timeout: timeout).ensureDirectoryExists(transport: transport)
    }

    public static func testConnection(
        webdav: WebDAVUploadConfiguration, timeout: TimeInterval = 30, transport: RequestTransport? = nil
    ) async throws {
        let client = try Client(webdav, timeout: timeout)
        let request = client.request("PROPFIND", url: try client.location.url(depth: 0))
        let (_, status) = try await client.send(request, transport: transport)
        try requireSuccess(status)
        try await client.ensureDirectoryExists(transport: transport)
    }

    public static func uploadSnapshot(
        fileURL: URL,
        suggestedFileName: String? = nil,
        webdav: WebDAVUploadConfiguration,
        timeout: TimeInterval = 180,
        requestTransport: RequestTransport? = nil,
        transport: FileTransport? = nil,
        progress: SyncPackageUploadService.ProgressHandler? = nil,
        diagnostics: SnapshotDiagnostics? = nil
    ) async throws -> SyncPackageUploadResult {
        let client = try Client(webdav, timeout: timeout)
        let url = try client.location.url(fileName: suggestedFileName ?? fileURL.lastPathComponent)
        let request = client.request("PUT", url: url)
        SyncPackageUploadService.reportInitialProgress(for: fileURL, progress: progress)
        diagnostics?.record("upload.directory.begin", fileURL: fileURL)
        try await client.ensureDirectoryExists(transport: requestTransport)
        diagnostics?.record("upload.request.begin", fileURL: fileURL)
        let (_, response) = try await transfer {
            if let transport { return try await transport(request, fileURL) }
            return try await SyncPackageUploadService.uploadFile(
                request: request, fileURL: fileURL, progress: progress, followsRedirects: false
            )
        }
        let status = try statusCode(response)
        try requireSuccess(status)
        SyncPackageUploadService.reportCompletedProgress(for: fileURL, progress: progress)
        diagnostics?.record("upload.completed", details: ["httpStatus": String(status)])
        // 部分网关会在响应中回显认证信息，因此不提供响应预览。
        return SyncPackageUploadResult(statusCode: status, responseBodyPreview: nil)
    }

    public static func listRemoteSnapshots(
        webdav: WebDAVUploadConfiguration, timeout: TimeInterval = 30, transport: RequestTransport? = nil
    ) async throws -> [WebDAVRemoteSnapshot] {
        let client = try Client(webdav, timeout: timeout)
        let location = client.location
        let request = client.request("PROPFIND", url: try location.url(), depth: 1)
        let (data, status) = try await client.send(request, transport: transport)
        if status == 404 { return [] }
        try requireSuccess(status)
        return try await Task.detached(priority: .userInitiated) {
            try WebDAVSnapshotListParser(location: location).parse(data)
        }.value
    }

    public static func downloadRemoteSnapshot(
        remotePath: String,
        webdav: WebDAVUploadConfiguration,
        destinationDirectory: URL = SyncTemporaryFileCleaner.currentSessionDirectoryURL(),
        timeout: TimeInterval = 180,
        transport: DownloadTransport? = nil,
        progress: SyncPackageUploadService.DownloadProgressHandler? = nil
    ) async throws -> URL {
        let client = try Client(webdav, timeout: timeout)
        let name = try client.location.fileName(for: remotePath)
        let request = client.request("GET", url: try client.location.url(fileName: name))
        progress?(.init(bytesReceived: 0, totalBytes: 0))
        let (temporary, response) = try await transfer {
            if let transport { return try await transport(request) }
            return try await SyncPackageUploadService.downloadFile(request: request, progress: progress, followsRedirects: false)
        }
        let manager = FileManager.default
        defer { try? manager.removeItem(at: temporary) }
        try requireSuccess(statusCode(response))
        try Task.checkCancellation()
        try manager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let file = destinationDirectory.appendingPathComponent("Remote-\(UUID().uuidString)-\(name)", isDirectory: false)
        try manager.moveItem(at: temporary, to: file)
        SyncPackageUploadService.reportCompletedDownloadProgress(for: file, response: response, progress: progress)
        return file
    }

    public static func deleteRemoteSnapshot(
        remotePath: String, webdav: WebDAVUploadConfiguration, timeout: TimeInterval = 30, transport: RequestTransport? = nil
    ) async throws {
        let client = try Client(webdav, timeout: timeout)
        let name = try client.location.fileName(for: remotePath)
        let request = client.request("DELETE", url: try client.location.url(fileName: name))
        let (_, status) = try await client.send(request, transport: transport)
        try requireSuccess(status)
    }

    private static func statusCode(_ response: URLResponse) throws -> Int {
        guard let http = response as? HTTPURLResponse else { throw WebDAVSnapshotError.transport }
        return http.statusCode
    }

    private static func requireSuccess(_ status: Int) throws {
        guard (200...299).contains(status) else { throw WebDAVSnapshotError.http(status) }
    }

    /// 不透传可能携带请求头、URL 或响应正文的底层错误。
    private static func transfer<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            try Task.checkCancellation()
            return try await operation()
        } catch let error as NetworkConnectionSecurityError {
            throw error
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            throw WebDAVSnapshotError.http(401)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WebDAVSnapshotError.transport
        }
    }
}
