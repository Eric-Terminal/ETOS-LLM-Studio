import Foundation
import Testing
@testable import ETOSCore

@Suite("WebDAV 快照备份")
struct WebDAVSnapshotServiceTests {
    private let endpoint = URL(string: "https://cloud.example.com/dav/")!

    private func response(_ request: URLRequest, _ status: Int) throws -> HTTPURLResponse {
        let url = try #require(request.url)
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    }

    @Test("默认目录、空目录及配置同步策略与对象存储一致")
    func settings() {
        #expect(AppConfigKey.syncBackupWebDAVEnabled.defaultValue == .bool(false))
        #expect(AppConfigKey.syncBackupWebDAVPath.defaultValue == .text("ETOS-Backups"))
        #expect(WebDAVUploadConfiguration(endpoint: endpoint).remotePath == "ETOS-Backups")
        for key in [AppConfigKey.syncBackupWebDAVEndpoint, .syncBackupWebDAVUsername, .syncBackupWebDAVPassword] {
            #expect(key.defaultValue == .text(""))
        }
        for key in [AppConfigKey.syncBackupWebDAVEnabled, .syncBackupWebDAVEndpoint, .syncBackupWebDAVPath,
                    .syncBackupWebDAVUsername, .syncBackupWebDAVPassword] {
            #expect(key.participatesInSync == AppConfigKey.syncBackupS3Enabled.participatesInSync)
            #expect(!key.acceptsLegacyDefaults)
        }
    }

    @Test("服务器路径只解码一次，目录和文件按段严格编码，认证只裁剪用户名")
    func pathsAndBasicAuthentication() async throws {
        let url = try #require(URL(string: "https://cloud.example.com:8443/remote.php//dav/A%20B+%25/"))
        let configuration = WebDAVUploadConfiguration(
            endpoint: url, remotePath: "/备份//a +%#?/", username: "  用户 \n", password: " p:a ss "
        )
        let expectedURL = "https://cloud.example.com:8443/remote.php/dav/A%20B%2B%25/%E5%A4%87%E4%BB%BD/a%20%2B%25%23%3F/"
        let authorization = "Basic " + Data("用户: p:a ss ".utf8).base64EncodedString()
        let files = try await WebDAVSnapshotService.listRemoteSnapshots(webdav: configuration, timeout: 41) { request in
            #expect(request.url?.absoluteString == expectedURL)
            #expect(request.httpMethod == "PROPFIND")
            #expect(request.timeoutInterval == 41)
            #expect(request.value(forHTTPHeaderField: "Authorization") == authorization)
            #expect(request.value(forHTTPHeaderField: "Depth") == "1")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/xml; charset=utf-8")
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            for field in ["displayname", "getcontentlength", "getlastmodified", "resourcetype"] {
                #expect(body.contains("<D:\(field)/>"))
            }
            let xml = "<multistatus><response><href>one%20%2B%25%23%3F.elsbackup</href></response></multistatus>"
            return (Data(xml.utf8), try response(request, 207))
        }
        let item = try #require(files.first)
        #expect(item.remotePath == "备份/a +%#?/one +%#?.elsbackup")
        #expect(item.id == item.remotePath)
        try await WebDAVSnapshotService.deleteRemoteSnapshot(remotePath: item.remotePath, webdav: configuration) { request in
            #expect(request.url?.absoluteString == expectedURL + "one%20%2B%25%23%3F.elsbackup")
            #expect(request.httpMethod == "DELETE")
            #expect(request.value(forHTTPHeaderField: "Authorization") == authorization)
            return (Data(), try response(request, 204))
        }
    }

    @Test("空目录只检查基础地址，匿名请求没有认证头")
    func anonymousRoot() async throws {
        let configuration = WebDAVUploadConfiguration(endpoint: URL(string: "http://nas.example.com:5005")!, remotePath: "", username: "   ")
        var count = 0
        try await WebDAVSnapshotService.testConnection(webdav: configuration) { request in
            count += 1
            #expect(request.url?.absoluteString == "http://nas.example.com:5005/")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Depth") == "0")
            return (Data(), try response(request, 207))
        }
        #expect(count == 1)
    }

    @Test("拒绝非法端点、地址内凭据、穿越路径及缺少用户名的密码")
    func invalidConfiguration() async throws {
        let unexpected: WebDAVSnapshotService.RequestTransport = { _ in
            Issue.record("配置无效时不应发起网络请求")
            throw URLError(.badURL)
        }
        for raw in ["ftp://cloud.example.com/dav", "https:///dav", "dav/path", "https://x.example/?key=secret",
                    "https://x.example/#anchor", "https://u:secret@x.example/", "https://x.example/dav/%2e%2e/"] {
            let configuration = WebDAVUploadConfiguration(endpoint: try #require(URL(string: raw)))
            await #expect(throws: WebDAVSnapshotError.self) {
                try await WebDAVSnapshotService.testConnection(webdav: configuration, transport: unexpected)
            }
        }
        for path in ["..", "ETOS/./daily", "ETOS/../other", "%2e%2e", "ETOS\\..\\other"] {
            let configuration = WebDAVUploadConfiguration(endpoint: endpoint, remotePath: path)
            await #expect(throws: WebDAVSnapshotError.invalidPath) {
                try await WebDAVSnapshotService.ensureDirectoryExists(webdav: configuration, transport: unexpected)
            }
        }
        let missing = WebDAVUploadConfiguration(endpoint: endpoint, username: "  ", password: "secret")
        await #expect(throws: WebDAVSnapshotError.missingUsername) {
            try await WebDAVSnapshotService.testConnection(webdav: missing, transport: unexpected)
        }
        let configuration = WebDAVUploadConfiguration(endpoint: endpoint, remotePath: "Backups")
        for path in ["../file.elsbackup", "Other/file.elsbackup", "Backups/../evil.elsbackup", "Backups/other.txt",
                     "https://other.example/backup.elsbackup", "/Backups/file.elsbackup", "Backups/unsafe%2Ffile.elsbackup"] {
            await #expect(throws: WebDAVSnapshotError.invalidPath) {
                try await WebDAVSnapshotService.deleteRemoteSnapshot(remotePath: path, webdav: configuration, transport: unexpected)
            }
        }
        await #expect(throws: WebDAVSnapshotError.invalidPath) {
            _ = try await WebDAVSnapshotService.uploadSnapshot(
                fileURL: URL(fileURLWithPath: "/tmp/sample.elsbackup"), suggestedFileName: "../unsafe.elsbackup",
                webdav: configuration, requestTransport: unexpected, transport: { _, _ in throw URLError(.badURL) }
            )
        }
    }

    @Test("逐级检查与创建目录，遇到冲突或重定向必须再次确认", arguments: [405, 409, 301, 307])
    func createNestedDirectories(ambiguous: Int) async throws {
        let configuration = WebDAVUploadConfiguration(endpoint: endpoint, remotePath: "Backups/ETOS")
        var statuses = [207, 404, 201, 404, ambiguous, 207]
        var requests: [String] = []
        try await WebDAVSnapshotService.testConnection(webdav: configuration) { request in
            let method = try #require(request.httpMethod)
            let url = try #require(request.url)
            requests.append("\(method) \(url.absoluteString)")
            if method == "PROPFIND" {
                #expect(request.value(forHTTPHeaderField: "Depth") == "0")
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/xml; charset=utf-8")
            } else {
                #expect(request.httpBody == nil)
            }
            let status = try #require(statuses.first)
            statuses.removeFirst()
            return (Data(), try response(request, status))
        }
        #expect(statuses.isEmpty)
        let root = endpoint.absoluteString
        #expect(requests == [
            "PROPFIND \(root)", "PROPFIND \(root)Backups/", "MKCOL \(root)Backups/",
            "PROPFIND \(root)Backups/ETOS/", "MKCOL \(root)Backups/ETOS/", "PROPFIND \(root)Backups/ETOS/"
        ])
    }

    @Test("冲突后目录仍不可访问时必须报告失败")
    func failedVerification() async {
        var statuses = [404, 405, 403]
        await #expect(throws: WebDAVSnapshotError.http(403)) {
            try await WebDAVSnapshotService.ensureDirectoryExists(webdav: .init(endpoint: endpoint)) { request in
                let code = try #require(statuses.first)
                statuses.removeFirst()
                return (Data(), try response(request, code))
            }
        }
        #expect(statuses.isEmpty)
    }

    @Test("认证、权限和底层错误不会回显密码或请求头", arguments: [401, 403, 500])
    func sanitizedErrors(status: Int) async throws {
        let configuration = WebDAVUploadConfiguration(endpoint: endpoint, username: "name", password: "private-password")
        let sensitive = "Authorization: Basic \(Data("name:private-password".utf8).base64EncodedString()) https://name:private-password@example.com"
        do {
            try await WebDAVSnapshotService.testConnection(webdav: configuration) { request in
                (Data(sensitive.utf8), try response(request, status))
            }
            Issue.record("预期服务端错误")
        } catch let error as WebDAVSnapshotError {
            #expect(error == .http(status))
            #expect(error.localizedDescription.contains(String(status)))
            #expect(!error.localizedDescription.contains("private-password"))
            #expect(!error.localizedDescription.contains("Authorization"))
            #expect(!error.localizedDescription.contains("Basic"))
        }
        await #expect(throws: WebDAVSnapshotError.transport) {
            try await WebDAVSnapshotService.testConnection(webdav: configuration) { _ in
                throw NSError(domain: "WebDAVTest", code: 1, userInfo: [NSLocalizedDescriptionKey: sensitive])
            }
        }
    }

    @Test("上传检查目录后传入原文件，确认成功才报告百分之百并记录脱敏检查点")
    func uploadProgress() async throws {
        let directory = try SyncTemporaryFileCleaner.makeDirectoryURL(prefix: "WebDAV-Upload")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.elsbackup")
        try Data(repeating: 1, count: 4096).write(to: source)
        let configuration = WebDAVUploadConfiguration(endpoint: endpoint, username: "test", password: "private-password")
        let diagnostics = SnapshotDiagnostics(baseDirectory: directory)
        let events = ProgressEvents<SyncPackageUploadProgress>()
        var checked = false
        let result = try await WebDAVSnapshotService.uploadSnapshot(
            fileURL: source, suggestedFileName: "备份 +%#?.elsbackup", webdav: configuration,
            requestTransport: { request in
                #expect(request.httpMethod == "PROPFIND")
                #expect(request.url?.absoluteString == "https://cloud.example.com/dav/ETOS-Backups/")
                checked = true
                return (Data(), try response(request, 207))
            },
            transport: { request, file in
                #expect(checked)
                #expect(file == source)
                #expect(request.httpMethod == "PUT")
                #expect(request.httpBody == nil)
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
                #expect(request.url?.absoluteString == "https://cloud.example.com/dav/ETOS-Backups/%E5%A4%87%E4%BB%BD%20%2B%25%23%3F.elsbackup")
                #expect(events.values.map(\.displayPercentage) == [0])
                return (Data("Authorization: private-password".utf8), try response(request, 201))
            },
            progress: { events.append($0) }, diagnostics: diagnostics
        )
        #expect(result.statusCode == 201)
        #expect(result.responseBodyPreview == nil)
        #expect(events.values.first == SyncPackageUploadProgress(bytesSent: 0, totalBytes: 4096))
        #expect(events.values.last == SyncPackageUploadProgress(bytesSent: 4096, totalBytes: 4096, isConfirmedComplete: true))
        let enumerator = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        let log = try #require(enumerator.allObjects.compactMap { $0 as? URL }.first { $0.pathExtension == "jsonl" })
        let text = try String(contentsOf: log, encoding: .utf8)
        for stage in ["upload.directory.begin", "upload.request.begin", "upload.completed"] {
            #expect(text.contains(stage))
        }
        for secret in ["private-password", "Authorization", "cloud.example.com", Data("test:private-password".utf8).base64EncodedString()] {
            #expect(!text.contains(secret))
        }
    }

    @Test("拒绝上传时不会把传输完成误报为服务端已保存")
    func failedUpload() async {
        let events = ProgressEvents<SyncPackageUploadProgress>()
        await #expect(throws: WebDAVSnapshotError.http(403)) {
            _ = try await WebDAVSnapshotService.uploadSnapshot(
                fileURL: URL(fileURLWithPath: "/tmp/rejected.elsbackup"), webdav: .init(endpoint: endpoint, remotePath: ""),
                transport: { request, _ in (Data(), try response(request, 403)) },
                progress: { events.append($0) }
            )
        }
        #expect(events.values.map(\.displayPercentage) == [0])
    }

    @Test("归档按日期和名称降序排列，兼容不同命名空间、大小写及多组属性")
    func listing() async throws {
        let xml = """
        <?xml version="1.0"?>
        <D:multistatus xmlns:D="DAV:" xmlns:d="DAV:" xmlns:ns0="DAV:">
          <D:response><D:href>/dav/ETOS/</D:href></D:response>
          <D:response><D:href>/dav/ETOS/folder.elsbackup</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <response><href>sub.elsbackup</href><prop><resourcetype><collection/></resourcetype></prop></response>
          <d:response><d:href>note.txt</d:href></d:response>
          <ns0:Response><ns0:HREF>https://CLOUD.example.com:443/dav/ETOS/%E5%A4%87%E4%BB%BD%20B.ELSBACKUP</ns0:HREF>
            <ns0:propstat><ns0:prop>
              <ns0:displayname>other.txt</ns0:displayname>
              <ns0:getcontentlength>4567891234</ns0:getcontentlength>
              <ns0:getlastmodified>Sun, 06 Nov 1994 08:49:37 GMT</ns0:getlastmodified>
            </ns0:prop><ns0:status>HTTP/1.1 200 OK</ns0:status></ns0:propstat>
            <ns0:propstat><ns0:prop><ns0:getcontentlength/><ns0:getlastmodified/>
              <ns0:resourcetype><ns0:collection/></ns0:resourcetype>
            </ns0:prop><ns0:status>HTTP/1.1 404 Not Found</ns0:status></ns0:propstat>
          </ns0:Response>
          <response><href>new+1.elsbackup</href><propstat><prop>
            <getlastmodified>2026-03-01T15:23:00.125Z</getlastmodified>
          </prop></propstat></response>
          <d:response><d:href>/dav/ETOS/current.elsbackup</d:href>
            <d:propstat><d:status>HTTP/2 200</d:status><d:prop>
              <d:getlastmodified>2026-03-01T15:23:00Z</d:getlastmodified>
            </d:prop></d:propstat>
            <d:propstat><d:prop><d:getcontentlength>42</d:getcontentlength></d:prop></d:propstat>
          </d:response>
          <response><href>a.elsbackup</href></response>
          <response><href>z.elsbackup</href></response>
          <response><href>z.elsbackup</href></response>
          <response><href>gone.elsbackup</href><status>HTTP/1.1 404 Not Found</status></response>
          <response><href>denied.elsbackup</href><propstat><status>HTTP/1.1 403 Forbidden</status></propstat></response>
        </D:multistatus>
        """
        let files = try await WebDAVSnapshotService.listRemoteSnapshots(webdav: .init(endpoint: endpoint, remotePath: "ETOS")) { request in
            (Data(xml.utf8), try response(request, 207))
        }
        #expect(files.map(\.fileName) == ["new+1.elsbackup", "current.elsbackup", "备份 B.ELSBACKUP", "z.elsbackup", "a.elsbackup"])
        let current = try #require(files.first { $0.fileName == "current.elsbackup" })
        #expect(current.byteSize == 42)
        #expect(current.lastModified == ISO8601DateFormatter().date(from: "2026-03-01T15:23:00Z"))
        let older = try #require(files.first { $0.remotePath == "ETOS/备份 B.ELSBACKUP" })
        #expect(older.byteSize == 4_567_891_234)
        #expect(older.lastModified == ISO8601DateFormatter().date(from: "1994-11-06T08:49:37Z"))
    }

    @Test("拒绝跨源、越界、目录和伪装成快照的链接")
    func listingScope() async throws {
        let hrefs = [
            "https://evil.example/dav/ETOS/a.elsbackup", "http://cloud.example.com/dav/ETOS/b.elsbackup",
            "https://cloud.example.com:8443/dav/ETOS/c.elsbackup", "//evil.example/dav/ETOS/d.elsbackup",
            "https://u:p@cloud.example.com/dav/ETOS/e.elsbackup", "/dav/ETOS-other/f.elsbackup",
            "/dav/ETOS/sub/g.elsbackup", "/dav/ETOS/folder.elsbackup/", "../file.elsbackup",
            "%2E%2E%2Fhidden.elsbackup", "/dav/ETOS/%2e%2e/h.elsbackup", "/dav/else/i.elsbackup",
            "query.elsbackup?token=x", "fragment.elsbackup#x", "/dav/ETOS/ok.elsbackup",
            "./relative.elsbackup", "//cloud.example.com/dav/ETOS/same.elsbackup"
        ]
        let xml = "<multistatus>" + hrefs.map { "<response><href>\($0)</href></response>" }.joined() + "</multistatus>"
        let files = try await WebDAVSnapshotService.listRemoteSnapshots(webdav: .init(endpoint: endpoint, remotePath: "ETOS")) { request in
            (Data(xml.utf8), try response(request, 207))
        }
        #expect(files.map(\.remotePath) == ["ETOS/same.elsbackup", "ETOS/relative.elsbackup", "ETOS/ok.elsbackup"])
    }

    @Test("目录不存在时返回空列表且不创建，错误的 XML 必须报告失败")
    func missingDirectoryAndInvalidXML() async throws {
        let configuration = WebDAVUploadConfiguration(endpoint: endpoint)
        let files = try await WebDAVSnapshotService.listRemoteSnapshots(webdav: configuration) { request in
            #expect(request.httpMethod == "PROPFIND")
            #expect(request.value(forHTTPHeaderField: "Depth") == "1")
            return (Data(), try response(request, 404))
        }
        #expect(files.isEmpty)
        await #expect(throws: WebDAVSnapshotError.invalidListing) {
            _ = try await WebDAVSnapshotService.listRemoteSnapshots(webdav: configuration) { request in
                (Data("<html>login</html>".utf8), try response(request, 200))
            }
        }
    }

    @Test("下载使用文件传输并落到指定临时目录，报告实际字节数，删除复用原路径")
    func downloadAndDelete() async throws {
        let directory = try SyncTemporaryFileCleaner.makeDirectoryURL(prefix: "WebDAV-Download")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = WebDAVUploadConfiguration(endpoint: endpoint, remotePath: "Backups/ETOS", username: "test", password: "pass")
        let path = "Backups/ETOS/today +.elsbackup"
        let source = directory.appendingPathComponent("temporary")
        let data = Data("snapshot".utf8)
        try data.write(to: source)
        let events = ProgressEvents<SyncPackageDownloadProgress>()
        var getRequest: URLRequest?
        let url = try await WebDAVSnapshotService.downloadRemoteSnapshot(
            remotePath: path, webdav: configuration, destinationDirectory: directory,
            transport: { request in
                getRequest = request
                #expect(request.httpMethod == "GET")
                #expect(request.url?.absoluteString == "https://cloud.example.com/dav/Backups/ETOS/today%20%2B.elsbackup")
                return (source, try response(request, 200))
            },
            progress: { events.append($0) }
        )
        #expect(url.deletingLastPathComponent().path == directory.path)
        #expect(url.pathExtension == "elsbackup")
        #expect(try Data(contentsOf: url) == data)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(events.values.first?.displayPercentage == 0)
        #expect(events.values.last?.displayPercentage == 100)
        #expect(events.values.last?.bytesReceived == Int64(data.count))
        try await WebDAVSnapshotService.deleteRemoteSnapshot(remotePath: path, webdav: configuration) { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url == getRequest?.url)
            #expect(request.value(forHTTPHeaderField: "Authorization") == getRequest?.value(forHTTPHeaderField: "Authorization"))
            return (Data(), try response(request, 200))
        }
        try data.write(to: source)
        await #expect(throws: WebDAVSnapshotError.http(404)) {
            _ = try await WebDAVSnapshotService.downloadRemoteSnapshot(
                remotePath: path, webdav: configuration, destinationDirectory: directory,
                transport: { request in (source, try response(request, 404)) }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    @Test("UI 配置摘要仅回显安全主机名且前置就绪检查拦截空地址与缺省用户名")
    func uiConfigurationReadinessAndSummary() {
        #expect(WebDAVSnapshotConfigHelper.readiness(endpoint: "   ", username: "", password: "") == .missingEndpoint)
        #expect(WebDAVSnapshotConfigHelper.readiness(endpoint: "https://dav.example.com/dav/", username: "  ", password: "secret") == .missingUsername)
        #expect(WebDAVSnapshotConfigHelper.readiness(endpoint: "https://dav.example.com/dav/", username: "", password: "") == .ready)
        #expect(WebDAVSnapshotConfigHelper.readiness(endpoint: "https://dav.example.com/dav/", username: "user", password: "secret") == .ready)

        #expect(WebDAVSnapshotConfigHelper.summary(endpoint: "", username: "", password: "") == .unconfigured)
        #expect(WebDAVSnapshotConfigHelper.summary(endpoint: "https://dav.jianguoyun.com/dav/", username: "u", password: "p") == .host("dav.jianguoyun.com"))
        #expect(WebDAVSnapshotConfigHelper.summary(endpoint: "https://nas.example.com:5006/dav/", username: "", password: "") == .host("nas.example.com:5006"))
        #expect(WebDAVSnapshotConfigHelper.summary(endpoint: "https://nas.example.com:443/dav/", username: "", password: "") == .host("nas.example.com"))
        // 含 userinfo、查询参数、非 http(s) 或缺用户名的配置一律返回 incomplete，绝不回显敏感原文。
        #expect(WebDAVSnapshotConfigHelper.summary(endpoint: "https://user:secret@dav.example.com/dav/", username: "u", password: "p") == .incomplete)
        #expect(WebDAVSnapshotConfigHelper.summary(endpoint: "https://dav.example.com/dav/?token=secret", username: "u", password: "p") == .incomplete)
        #expect(WebDAVSnapshotConfigHelper.summary(endpoint: "https://dav.example.com/dav/", username: "", password: "p") == .incomplete)
    }
}

private final class ProgressEvents<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [Value] = []

    var values: [Value] { lock.withLock { events } }

    func append(_ value: Value) {
        lock.withLock { events.append(value) }
    }
}
