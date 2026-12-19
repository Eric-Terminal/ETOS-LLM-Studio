// ============================================================================
// BrowserDownloadRedirectDelegate.swift
// ============================================================================
// ETOS LLM Studio
//
// 下载只跟随用户已经批准的来源域名；跨域目标交回 Browser Agent 的审批链。
// ============================================================================

import Foundation

#if canImport(WebKit) && (canImport(UIKit) || os(macOS)) && !os(watchOS)
final class BrowserDownloadRedirectDelegate: NetworkSecuritySessionDelegate, @unchecked Sendable {
    private let allowedHosts: Set<String>
    private let lock = NSLock()
    private var blockedHostStorage: String?

    init(allowedHosts: Set<String>) {
        self.allowedHosts = Set(allowedHosts.map { $0.lowercased() })
        super.init()
    }

    var blockedHost: String? {
        lock.lock()
        defer { lock.unlock() }
        return blockedHostStorage
    }

    override func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(),
              allowedHosts.contains(host) else {
            lock.lock()
            blockedHostStorage = request.url?.host?.lowercased()
            lock.unlock()
            completionHandler(nil)
            return
        }
        super.urlSession(session, task: task, willPerformHTTPRedirection: response,
                         newRequest: request, completionHandler: completionHandler)
    }
}
#endif
