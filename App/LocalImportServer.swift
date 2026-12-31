import Foundation
import SwiftUI
import UIKit
import Network
import CoreImage
import CoreImage.CIFilterBuiltins

// 手机扫码导入：在局域网起一个极简 HTTP 服务，手机浏览器打开表单页，
// 填名称（可选）+ 地址提交后，通过 onImport 回调把（名称, 地址）交给上层。
// 只处理 GET /（表单页）和 POST /import（提交），其余路径返回 404。
final class LocalImportServer: ObservableObject {
    /// 服务地址，如 http://192.168.9.10:8765；未启动或取不到局域网 IP 时为空串
    @Published var urlString: String = ""
    /// 监听是否已就绪
    @Published var running: Bool = false
    /// 收到提交时在主线程回调：（名称, 地址），名称可能为空串
    var onImport: ((String, String) -> Void)?

    /// 优先端口，被占用时依次往后试
    private static let candidatePorts: [UInt16] = [8765, 8766, 8767, 8768, 8769, 8770]
    /// 单个请求（头+体）大小上限，防止异常连接无限堆数据
    private static let maxRequestBytes = 1_048_576

    private let queue = DispatchQueue(label: "com.rookie.qiying.local-import-server")
    // 以下状态只在 queue 上读写
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    /// 每次 start/stop 递增，旧监听的回调靠它作废
    private var generation = 0

    deinit {
        listener?.cancel()
    }

    /// 启动服务；已在运行/启动中则忽略。端口 8765 被占自动换 8766-8770。
    func start() {
        queue.async { [weak self] in
            guard let self = self, self.listener == nil else { return }
            self.generation += 1
            self.attemptStart(ports: Self.candidatePorts, generation: self.generation)
        }
    }

    /// 停止服务并断开现有连接。
    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.generation += 1
            self.listener?.cancel()
            self.listener = nil
            for conn in self.connections { conn.cancel() }
            self.connections.removeAll()
            self.publish(running: false, urlString: "")
        }
    }

    // MARK: - 监听

    private func attemptStart(ports: [UInt16], generation: Int) {
        guard generation == self.generation else { return }
        guard let portRaw = ports.first else {
            // 8765-8770 全被占，放弃
            publish(running: false, urlString: "")
            return
        }
        guard let port = NWEndpoint.Port(rawValue: portRaw),
              let listener = try? NWListener(using: .tcp, on: port) else {
            attemptStart(ports: Array(ports.dropFirst()), generation: generation)
            return
        }
        self.listener = listener
        var becameReady = false
        listener.newConnectionHandler = { [weak self] conn in
            self?.accept(conn)
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self = self, generation == self.generation else { return }
            switch state {
            case .ready:
                becameReady = true
                let actualPort = listener.port?.rawValue ?? portRaw
                let ip = Self.lanIPAddress()
                self.publish(running: true,
                             urlString: ip.map { "http://\($0):\(actualPort)" } ?? "")
            case .failed:
                listener.cancel()
                if self.listener === listener { self.listener = nil }
                if becameReady {
                    // 已成功监听后才失败（如网络变化），不换端口，直接报停
                    self.publish(running: false, urlString: "")
                } else {
                    // 多半是端口被占，换下一个端口重试
                    self.attemptStart(ports: Array(ports.dropFirst()), generation: generation)
                }
            default:
                break
            }
        }
        listener.start(queue: queue)
    }

    /// @Published 只能在主线程改
    private func publish(running: Bool, urlString: String) {
        if Thread.isMainThread {
            self.running = running
            self.urlString = urlString
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.running = running
                self.urlString = urlString
            }
        }
    }

    // MARK: - 连接与 HTTP 解析

    private func accept(_ conn: NWConnection) {
        connections.append(conn)
        conn.start(queue: queue)
        receive(on: conn, buffer: Data())
    }

    private func finish(_ conn: NWConnection) {
        connections.removeAll { $0 === conn }
        conn.cancel()
    }

    /// 累积接收，直到请求头结束且 Content-Length 的正文收齐才处理（处理分包）
    private func receive(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                conn.cancel()
                return
            }
            var buffer = buffer
            if let data = data { buffer.append(data) }
            if buffer.count > Self.maxRequestBytes {
                self.finish(conn)
                return
            }
            switch Self.parse(buffer) {
            case .complete(let method, let path, let body):
                self.respond(to: conn, method: method, path: path, body: body)
            case .invalid:
                self.send(html: Self.messagePage(title: "请求有误", message: "没能看懂这个请求，请返回重试。"),
                          status: "400 Bad Request", on: conn)
            case .incomplete:
                if isComplete || error != nil {
                    self.finish(conn)
                } else {
                    self.receive(on: conn, buffer: buffer)
                }
            }
        }
    }

    private enum ParseResult {
        case incomplete
        case invalid
        case complete(method: String, path: String, body: Data)
    }

    private static func parse(_ buffer: Data) -> ParseResult {
        let headerEnd: Range<Data.Index>
        if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
            headerEnd = range
        } else if let range = buffer.range(of: Data("\n\n".utf8)) {
            headerEnd = range
        } else {
            // 头还没收全；头大得离谱还没结束的判为无效
            return buffer.count > 65536 ? .invalid : .incomplete
        }
        let headerText = String(decoding: buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound),
                                as: UTF8.self)
        let lines = headerText.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        guard let requestLine = lines.first else { return .invalid }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return .invalid }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            if key == "content-length" {
                let value = String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: .whitespaces)
                contentLength = Int(value) ?? 0
            }
        }
        if contentLength < 0 || contentLength > maxRequestBytes { return .invalid }

        let bodyStart = headerEnd.upperBound
        if buffer.count - bodyStart < contentLength { return .incomplete }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
        return .complete(method: method, path: path, body: body)
    }

    private func respond(to conn: NWConnection, method: String, path: String, body: Data) {
        let cleanPath: String
        if let queryStart = path.firstIndex(of: "?") {
            cleanPath = String(path[..<queryStart])
        } else {
            cleanPath = path
        }

        if method == "GET" && (cleanPath == "/" || cleanPath == "/index.html") {
            send(html: Self.formPage, status: "200 OK", on: conn)
        } else if method == "POST" && cleanPath == "/import" {
            let fields = Self.parseForm(body)
            let name = (fields["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let url = (fields["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty {
                send(html: Self.messagePage(title: "导入失败", message: "地址不能为空，请返回重新填写。"),
                     status: "400 Bad Request", on: conn)
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.onImport?(name, url)
                }
                send(html: Self.successPage(name: name, url: url), status: "200 OK", on: conn)
            }
        } else {
            send(html: Self.messagePage(title: "找不到页面", message: "这个地址不存在。"),
                 status: "404 Not Found", on: conn)
        }
    }

    private func send(html: String, status: String, on conn: NWConnection) {
        let body = Data(html.utf8)
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: text/html; charset=utf-8\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "\r\n"
        conn.send(content: Data(head.utf8) + body,
                  completion: .contentProcessed { [weak self] _ in
                      self?.finish(conn)
                  })
    }

    // MARK: - 表单解析

    /// 解析 application/x-www-form-urlencoded：& 分字段、首个 = 分键值、+ 转空格、百分号解码
    private static func parseForm(_ body: Data) -> [String: String] {
        let text = String(decoding: body, as: UTF8.self)
        var fields: [String: String] = [:]
        for pair in text.split(separator: "&") {
            if let eq = pair.firstIndex(of: "=") {
                let key = formDecode(String(pair[..<eq]))
                let value = formDecode(String(pair[pair.index(after: eq)...]))
                fields[key] = value
            } else {
                fields[formDecode(String(pair))] = ""
            }
        }
        return fields
    }

    private static func formDecode(_ string: String) -> String {
        let spaced = string.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }

    // MARK: - 局域网 IP

    /// 取本机局域网 IPv4：优先 en0（Wi-Fi/有线），其次其他非回环、非链路本地地址
    private static func lanIPAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [(name: String, ip: String)] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            pointer = current.pointee.ifa_next
            let flags = current.pointee.ifa_flags
            guard (flags & UInt32(IFF_UP)) != 0,
                  (flags & UInt32(IFF_LOOPBACK)) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                     &host, socklen_t(host.count),
                                     nil, 0, NI_NUMERICHOST)
            guard result == 0 else { continue }
            candidates.append((name: String(cString: current.pointee.ifa_name),
                               ip: String(cString: host)))
        }
        if let en0 = candidates.first(where: { $0.name == "en0" }) { return en0.ip }
        if let normal = candidates.first(where: { !$0.ip.hasPrefix("169.254.") }) { return normal.ip }
        return candidates.first?.ip
    }

    // MARK: - 网页

    private static func pageShell(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title>
        <style>
        body { font-family: -apple-system, sans-serif; margin: 0; padding: 24px 20px;
               background: #f2f2f7; color: #1c1c1e; }
        h1 { font-size: 22px; margin: 8px 0 20px; }
        label { display: block; font-size: 15px; margin-bottom: 16px; }
        input { display: block; width: 100%; box-sizing: border-box; margin-top: 6px;
                padding: 12px; font-size: 16px; border: 1px solid #c7c7cc;
                border-radius: 10px; background: #fff; color: inherit; }
        button, .back { display: block; width: 100%; box-sizing: border-box; padding: 14px;
                font-size: 17px; text-align: center; border: none; border-radius: 10px;
                background: #007aff; color: #fff; text-decoration: none; }
        .tip { color: #8e8e93; font-size: 14px; margin-top: 16px; line-height: 1.5; }
        .detail { word-break: break-all; background: #fff; border-radius: 10px;
                  padding: 12px; font-size: 15px; line-height: 1.6; margin-bottom: 16px; }
        @media (prefers-color-scheme: dark) {
          body { background: #000; color: #f2f2f7; }
          input, .detail { background: #1c1c1e; border-color: #38383a; }
        }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    private static var formPage: String {
        pageShell(title: "奇影 · 导入源", body: """
        <h1>导入到奇影</h1>
        <form method="post" action="/import">
          <label>名称（可选）
            <input type="text" name="name" placeholder="例如：我的源" autocomplete="off">
          </label>
          <label>地址
            <input type="text" name="url" placeholder="把源地址粘贴到这里" inputmode="url"
                   autocapitalize="off" autocorrect="off" autocomplete="off" required>
          </label>
          <button type="submit">导入</button>
        </form>
        <p class="tip">填好后点「导入」，奇影那边就会收到这个地址。</p>
        """)
    }

    private static func successPage(name: String, url: String) -> String {
        let detail = name.isEmpty
            ? escapeHTML(url)
            : "\(escapeHTML(name))<br>\(escapeHTML(url))"
        return pageShell(title: "奇影 · 导入成功", body: """
        <h1>导入成功</h1>
        <div class="detail">\(detail)</div>
        <a class="back" href="/">再导入一个</a>
        <p class="tip">已经发送到奇影，可以关掉这个页面了。</p>
        """)
    }

    private static func messagePage(title: String, message: String) -> String {
        pageShell(title: "奇影 · \(title)", body: """
        <h1>\(title)</h1>
        <p class="tip">\(message)</p>
        <a class="back" href="/">返回</a>
        """)
    }

    private static func escapeHTML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// 把地址生成二维码显示；生成失败（或地址为空）时显示地址文字。
/// 尺寸由外层 frame 决定。
struct QRCodeView: View {
    let urlString: String

    var body: some View {
        if let image = Self.makeQRCode(urlString) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .background(Color.white)
                .accessibilityLabel("导入地址二维码")
        } else {
            Text(urlString)
                .font(.body)
                .multilineTextAlignment(.center)
        }
    }

    private static func makeQRCode(_ string: String) -> UIImage? {
        guard !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.inputMessage = Data(string.utf8)
        filter.inputCorrectionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // 原始二维码只有几十像素，放大 10 倍再渲染，避免模糊
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
