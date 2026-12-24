import Foundation
import Darwin

enum MihomoError: LocalizedError {
    case socketNotFound
    case socketFailed(String)
    case httpError(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .socketNotFound: return "未检测到 Clash Verge 内核接口（请确认 Clash Verge 已启动）"
        case .socketFailed(let msg): return "连接 Clash Verge 内核失败：\(msg)"
        case .httpError(let code, let body): return "内核返回 HTTP \(code)：\(body)"
        case .invalidResponse: return "内核返回数据无法解析"
        }
    }
}

final class MihomoClient {
    let socketPath: String

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    func rawRequest(method: String, path: String, body: Data? = nil, timeoutSeconds: Int = 8) throws -> (Int, Data) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw MihomoError.socketFailed("socket() errno=\(errno)")
        }
        defer { close(fd) }

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < maxLen else {
            throw MihomoError.socketFailed("socket path too long")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { ptr in
            ptr.copyBytes(from: pathBytes)
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw MihomoError.socketFailed("connect() errno=\(errno)")
        }

        var header = "\(method) \(path) HTTP/1.1\r\n"
        header += "Host: localhost\r\n"
        header += "Connection: close\r\n"
        if let body = body {
            header += "Content-Type: application/json\r\n"
            header += "Content-Length: \(body.count)\r\n"
        }
        header += "\r\n"

        var payload = Data(header.utf8)
        if let body = body {
            payload.append(body)
        }

        try payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < payload.count {
                let n = Darwin.send(fd, base.advanced(by: totalSent), payload.count - totalSent, 0)
                if n <= 0 {
                    throw MihomoError.socketFailed("send() errno=\(errno)")
                }
                totalSent += n
            }
        }

        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n > 0 {
                received.append(chunk, count: n)
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                if received.isEmpty {
                    throw MihomoError.socketFailed("recv() errno=\(errno)")
                }
                break
            }
        }

        let separator = Data("\r\n\r\n".utf8)
        guard let sepRange = received.range(of: separator) else {
            throw MihomoError.invalidResponse
        }
        let headerData = received.subdata(in: 0..<sepRange.lowerBound)
        var bodyData = received.subdata(in: sepRange.upperBound..<received.count)

        guard let headerString = String(data: headerData, encoding: .utf8) else {
            throw MihomoError.invalidResponse
        }
        let headerLines = headerString.components(separatedBy: "\r\n")
        guard let statusLine = headerLines.first else {
            throw MihomoError.invalidResponse
        }
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let statusCode = Int(parts[1]) else {
            throw MihomoError.invalidResponse
        }

        let isChunked = headerLines.contains { line in
            let l = line.lowercased()
            return l.hasPrefix("transfer-encoding:") && l.contains("chunked")
        }
        if isChunked {
            bodyData = decodeChunked(bodyData)
        }
        return (statusCode, bodyData)
    }

    private func decodeChunked(_ data: Data) -> Data {
        var out = Data()
        var idx = data.startIndex
        let crlf = Data("\r\n".utf8)
        while idx < data.endIndex {
            guard let lineEnd = data.range(of: crlf, options: [], in: idx..<data.endIndex) else {
                break
            }
            let sizeLine = String(data: data.subdata(in: idx..<lineEnd.lowerBound), encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
            let hexToken = sizeLine.split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(hexToken, radix: 16) else { break }
            if size == 0 { break }
            let start = lineEnd.upperBound
            let end = min(start + size, data.endIndex)
            out.append(data.subdata(in: start..<end))
            idx = min(end + 2, data.endIndex)
        }
        return out
    }

    func getJSON(_ path: String, timeoutSeconds: Int = 6) throws -> [String: Any] {
        let (code, data) = try rawRequest(method: "GET", path: path, timeoutSeconds: timeoutSeconds)
        guard (200...299).contains(code) else {
            throw MihomoError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard !data.isEmpty else { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MihomoError.invalidResponse
        }
        return obj
    }

    func version() throws -> String {
        let obj = try getJSON("/version")
        return (obj["version"] as? String) ?? "unknown"
    }

    func configs() throws -> [String: Any] {
        return try getJSON("/configs")
    }

    func patchConfigs(_ dict: [String: Any]) throws {
        let body = try JSONSerialization.data(withJSONObject: dict)
        let (code, data) = try rawRequest(method: "PATCH", path: "/configs", body: body)
        guard (200...299).contains(code) else {
            throw MihomoError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
    }

    func reloadConfig(path: String, payload: String? = nil) throws {
        // Clash Verge 2.6.0 enforces SAFE_PATHS on the root-owned runtime directory,
        // so fall back to inline `payload` when `path` is rejected.
        var lastError: Error?
        let pathBody = try JSONSerialization.data(withJSONObject: ["path": path])
        do {
            let (code, data) = try rawRequest(method: "PUT", path: "/configs?force=true", body: pathBody, timeoutSeconds: 15)
            if (200...299).contains(code) { return }
            lastError = MihomoError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        } catch {
            lastError = error
        }
        if let payload = payload, !payload.isEmpty {
            let payloadBody = try JSONSerialization.data(withJSONObject: ["payload": payload])
            let (code, data) = try rawRequest(method: "PUT", path: "/configs?force=true", body: payloadBody, timeoutSeconds: 15)
            if (200...299).contains(code) { return }
            throw MihomoError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
        throw lastError ?? MihomoError.invalidResponse
    }

    func proxies() throws -> [String: [String: Any]] {
        let obj = try getJSON("/proxies")
        return (obj["proxies"] as? [String: [String: Any]]) ?? [:]
    }

    func selectProxy(group: String, node: String) throws {
        let g = Self.encodePathComponent(group)
        let body = try JSONSerialization.data(withJSONObject: ["name": node])
        let (code, data) = try rawRequest(method: "PUT", path: "/proxies/\(g)", body: body)
        guard (200...299).contains(code) else {
            throw MihomoError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
    }

    func testDelay(proxyName: String, url: String = Constants.probeURL, timeoutMs: Int = Constants.defaultTimeoutMs) -> Int? {
        let p = Self.encodePathComponent(proxyName)
        let u = Self.encodeQueryValue(url)
        let timeoutSec = max(4, (timeoutMs / 1000) + 3)
        guard let obj = try? getJSON("/proxies/\(p)/delay?timeout=\(timeoutMs)&url=\(u)", timeoutSeconds: timeoutSec) else {
            return nil
        }
        if let delay = obj["delay"] as? Int, delay > 0 {
            return delay
        }
        return nil
    }

    func connections() -> [[String: Any]] {
        guard let obj = try? getJSON("/connections") else { return [] }
        return (obj["connections"] as? [[String: Any]]) ?? []
    }

    func closeConnection(id: String) {
        let eid = Self.encodePathComponent(id)
        _ = try? rawRequest(method: "DELETE", path: "/connections/\(eid)", timeoutSeconds: 3)
    }

    func closeMatchingConnections(hostsContaining tokens: [String]) -> Int {
        let lowered = tokens.map { $0.lowercased() }
        var closed = 0
        for conn in connections() {
            guard let id = conn["id"] as? String else { continue }
            let meta = conn["metadata"] as? [String: Any] ?? [:]
            let host = (meta["host"] as? String ?? "").lowercased()
            let proc = (meta["process"] as? String ?? "").lowercased()
            let ppath = (meta["processPath"] as? String ?? "").lowercased()
            if lowered.contains(where: { host.contains($0) || proc.contains($0) || ppath.contains($0) }) {
                closeConnection(id: id)
                closed += 1
            }
        }
        return closed
    }

    static func encodePathComponent(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func encodeQueryValue(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

enum ProxyHTTP {
    static func makeSession(proxyPort: Int?, timeoutSeconds: Double = 10) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds + 2
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let port = proxyPort, port > 0 {
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: true,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: port,
                kCFNetworkProxiesHTTPSEnable as String: true,
                kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: port,
            ]
        }
        return URLSession(configuration: cfg)
    }

    static func fetch(urlString: String, proxyPort: Int?, timeoutSeconds: Double = 10) async throws -> (Int, Data, Int) {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) GPTRouterHelper/1.0", forHTTPHeaderField: "User-Agent")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let session = makeSession(proxyPort: proxyPort, timeoutSeconds: timeoutSeconds)
        defer { session.finishTasksAndInvalidate() }
        let start = Date()
        let (data, resp) = try await session.data(for: req)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return (status, data, ms)
    }

    static func fetchChatGPTTrace(proxyPort: Int?, timeoutSeconds: Double = 7) async -> ExitTrace? {
        guard let (status, data, ms) = try? await fetch(urlString: Constants.probeURL, proxyPort: proxyPort, timeoutSeconds: timeoutSeconds),
              status == 200,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        var map: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                map[String(parts[0]).trimmingCharacters(in: .whitespaces)] = String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        guard let loc = map["loc"], !loc.isEmpty else { return nil }
        return ExitTrace(
            ip: map["ip"] ?? "",
            loc: loc.uppercased(),
            colo: map["colo"] ?? "",
            warp: map["warp"] ?? "",
            httpVersion: map["http"] ?? "",
            latencyMs: ms
        )
    }
}
