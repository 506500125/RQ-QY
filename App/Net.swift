import Foundation

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // 不跟随跳转，把 3xx 原样返回（源靠它解直链）
    }
}

enum Net {
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    // 按超时档位缓存 session：timeoutIntervalForResource 是总时长上限，
    // 防止慢速滴水响应无限拖（只设 request 超时只是「无数据间隔」）。
    private static var sessions: [String: URLSession] = [:]
    private static let lock = NSLock()

    private static func session(timeout: TimeInterval, followRedirects: Bool) -> URLSession {
        let key = "\(Int(timeout))|\(followRedirects)"
        lock.lock()
        defer { lock.unlock() }
        if let s = sessions[key] { return s }
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        cfg.waitsForConnectivity = false
        let s = followRedirects
            ? URLSession(configuration: cfg)
            : URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
        sessions[key] = s
        return s
    }

    static func getText(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval = 30) async throws -> String {
        let (data, _) = try await request(urlString, method: "GET", body: nil, headers: headers, timeout: timeout)
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    static func request(_ urlString: String, method: String, body: Data?,
                        headers: [String: String], timeout: TimeInterval = 30,
                        followRedirects: Bool = true) async throws -> (Data, HTTPURLResponse?) {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw NSError(domain: "Net", code: -1, userInfo: [NSLocalizedDescriptionKey: "地址不正确：\(urlString)"])
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        if headers["User-Agent"] == nil && headers["user-agent"] == nil {
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
        }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session(timeout: timeout, followRedirects: followRedirects).data(for: req)
        return (data, resp as? HTTPURLResponse)
    }

    // 把底层错误翻译成用户能懂的中文
    static func friendlyError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut: return "连接超时，源站太慢或节点不通"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "找不到这个地址（域名解析失败）"
            case NSURLErrorCannotConnectToHost: return "连不上源站"
            case NSURLErrorNotConnectedToInternet: return "设备没联网"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
                return "安全连接失败（证书问题）"
            case NSURLErrorCancelled: return "已取消"
            default: break
            }
        }
        return error.localizedDescription
    }
}
