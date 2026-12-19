import Foundation

/// WebDAV 需要检查原始 3xx，避免向重定向地址重放凭据、文件或删除请求。
class SnapshotTransferDelegate: NetworkSecuritySessionDelegate, @unchecked Sendable {
    private let followsRedirects: Bool

    init(followsRedirects: Bool) {
        self.followsRedirects = followsRedirects
        super.init()
    }

    override func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard followsRedirects else {
            completionHandler(nil)
            return
        }
        super.urlSession(session, task: task, willPerformHTTPRedirection: response,
                         newRequest: request, completionHandler: completionHandler)
    }
}
