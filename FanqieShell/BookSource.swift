import Foundation

final class BookSourceClient {
    static let defaultBaseURL = "https://api.fanqiecli.com"
    static let shared = BookSourceClient()

    private let session: URLSession
    private let cacheDir: URL
    private let lock = NSLock()
    private var activeBaseURLStorage: String = defaultBaseURL
    private var activeHeadersStorage: [String: String] = [:]
    private var activeKindStorage: BookSourceKind = .fanqieAPI

    // Always tracks the active/fallback Fanqie-API host so Fanqie books & covers
    // still work 100% even when the user switches the Discover tab to Qimao!
    private var fanqieBaseURLStorage: String = defaultBaseURL
    private var fanqieHeadersStorage: [String: String] = [:]

    private static let defaultHeaders: [String: String] = [
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
        "Origin": "https://fanqiecli.com",
        "Referer": "https://fanqiecli.com/"
    ]

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        session = URLSession(configuration: cfg)

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDir = caches.appendingPathComponent("fq_chapters_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let saved = UserDefaults.standard.string(forKey: "fanqieshell.source.baseURL") ?? ""
        let normalized = BookSourceItem.normalizeURL(saved)
        if !normalized.isEmpty && !normalized.contains("wtzw.com") {
            activeBaseURLStorage = normalized
            fanqieBaseURLStorage = normalized
        }
    }

    func applyActiveSource(
        baseURL: String,
        customHeaders: [String: String]?,
        kind: BookSourceKind = .fanqieAPI,
        fallbackFanqieBaseURL: String? = nil,
        fallbackFanqieHeaders: [String: String]? = nil
    ) {
        let normalized = BookSourceItem.normalizeURL(baseURL)
        let cleanedHeaders = Self.sanitizeHeaders(customHeaders)
        lock.lock()
        activeBaseURLStorage = normalized.isEmpty ? Self.defaultBaseURL : normalized
        activeHeadersStorage = cleanedHeaders
        activeKindStorage = kind

        if kind == .fanqieAPI {
            fanqieBaseURLStorage = normalized.isEmpty ? Self.defaultBaseURL : normalized
            fanqieHeadersStorage = cleanedHeaders
        } else if let fb = fallbackFanqieBaseURL {
            let normFb = BookSourceItem.normalizeURL(fb)
            fanqieBaseURLStorage = normFb.isEmpty ? Self.defaultBaseURL : normFb
            fanqieHeadersStorage = Self.sanitizeHeaders(fallbackFanqieHeaders)
        }
        lock.unlock()
    }

    static func sanitizeHeaders(_ headers: [String: String]?) -> [String: String] {
        guard let headers else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in headers {
            let ck = k.trimmingCharacters(in: .whitespacesAndNewlines)
            let cv = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ck.isEmpty && !cv.isEmpty {
                out[ck] = cv
            }
        }
        return out
    }

    var baseURL: String {
        lock.lock()
        let current = activeBaseURLStorage
        lock.unlock()
        return current
    }

    var fanqieBaseURL: String {
        lock.lock()
        let current = fanqieBaseURLStorage
        lock.unlock()
        return current
    }

    var activeKind: BookSourceKind {
        lock.lock()
        let k = activeKindStorage
        lock.unlock()
        return k
    }

    var fanqieRequestHeaders: [String: String] {
        lock.lock()
        let custom = fanqieHeadersStorage
        lock.unlock()
        var merged = Self.defaultHeaders
        for (k, v) in custom {
            merged[k] = v
        }
        return merged
    }

    func resolveImageURL(_ raw: String, sourceKind: BookSourceKind? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        if trimmed.hasPrefix("/") {
            // Relative paths (like /api/proxy/image?...) ALWAYS belong to Fanqie API host,
            // never to Qimao's api-bc.wtzw.com!
            let host = (sourceKind == .qimaoNative && !trimmed.hasPrefix("/api/proxy/"))
                ? baseURL
                : fanqieBaseURL
            return URL(string: host + trimmed)
        }
        return URL(string: trimmed)
    }

    private func makeRequest(for url: URL, headers: [String: String]? = nil, timeout: TimeInterval = 15) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        let effective = headers ?? fanqieRequestHeaders
        for (k, v) in effective {
            req.setValue(v, forHTTPHeaderField: k)
        }
        return req
    }

    private func fanqieURL(for path: String) throws -> URL {
        guard let u = URL(string: fanqieBaseURL + path) else {
            throw URLError(.badURL)
        }
        return u
    }

    private func fetchFanqie<T: Decodable>(_ type: T.Type, path: String) async throws -> T {
        let u = try fanqieURL(for: path)
        let req = makeRequest(for: u, headers: fanqieRequestHeaders)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Connectivity / Health Test

    func testSource(baseURL rawBase: String, customHeaders: [String: String]?, kind: BookSourceKind = .fanqieAPI) async -> SourceCheckResult {
        if kind == .qimaoNative {
            return await QimaoEngine.shared.testConnectivity()
        }
        let checkedAt = Date().timeIntervalSince1970
        let normalized = BookSourceItem.normalizeURL(rawBase)
        guard BookSourceItem.isValidBaseURL(normalized) else {
            return SourceCheckResult(ok: false, latencyMs: nil, message: "地址格式无效", checkedAt: checkedAt)
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 10
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let testSession = URLSession(configuration: cfg)
        defer { testSession.invalidateAndCancel() }

        var headers = Self.defaultHeaders
        for (k, v) in Self.sanitizeHeaders(customHeaders) {
            headers[k] = v
        }

        guard let healthURL = URL(string: normalized + "/api/health") else {
            return SourceCheckResult(ok: false, latencyMs: nil, message: "地址格式无效", checkedAt: checkedAt)
        }

        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (data, response) = try await testSession.data(for: makeRequest(for: healthURL, headers: headers, timeout: 8))
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
            guard let http = response as? HTTPURLResponse else {
                return SourceCheckResult(ok: false, latencyMs: ms, message: "响应异常", checkedAt: checkedAt)
            }
            if (200...299).contains(http.statusCode) {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let status = obj["status"] as? String {
                    let msg = status.lowercased() == "ok" ? "健康接口正常" : "状态：\(status)"
                    return SourceCheckResult(ok: true, latencyMs: ms, message: msg, checkedAt: checkedAt)
                }
                return SourceCheckResult(ok: true, latencyMs: ms, message: "HTTP \(http.statusCode) 正常", checkedAt: checkedAt)
            }
            if http.statusCode == 404 || http.statusCode == 405 {
                return await testHomeFallback(session: testSession, baseURL: normalized, headers: headers)
            }
            return SourceCheckResult(ok: false, latencyMs: ms, message: httpErrorText(http.statusCode), checkedAt: checkedAt)
        } catch {
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
            return SourceCheckResult(ok: false, latencyMs: ms, message: networkErrorText(error), checkedAt: checkedAt)
        }
    }

    private func testHomeFallback(session: URLSession, baseURL: String, headers: [String: String]) async -> SourceCheckResult {
        let checkedAt = Date().timeIntervalSince1970
        guard let homeURL = URL(string: baseURL + "/api/home") else {
            return SourceCheckResult(ok: false, latencyMs: nil, message: "地址格式无效", checkedAt: checkedAt)
        }
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (data, response) = try await session.data(for: makeRequest(for: homeURL, headers: headers, timeout: 8))
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
            guard let http = response as? HTTPURLResponse else {
                return SourceCheckResult(ok: false, latencyMs: ms, message: "响应异常", checkedAt: checkedAt)
            }
            if (200...299).contains(http.statusCode) {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   obj["books"] != nil {
                    return SourceCheckResult(ok: true, latencyMs: ms, message: "书城接口兼容", checkedAt: checkedAt)
                }
                return SourceCheckResult(ok: false, latencyMs: ms, message: "返回数据格式不兼容", checkedAt: checkedAt)
            }
            return SourceCheckResult(ok: false, latencyMs: ms, message: httpErrorText(http.statusCode), checkedAt: checkedAt)
        } catch {
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
            return SourceCheckResult(ok: false, latencyMs: ms, message: networkErrorText(error), checkedAt: checkedAt)
        }
    }

    private func httpErrorText(_ code: Int) -> String {
        switch code {
        case 401: return "HTTP 401 需要鉴权"
        case 403: return "HTTP 403 拒绝访问"
        case 404: return "HTTP 404 接口不存在"
        case 429: return "HTTP 429 请求过于频繁"
        case 500...599: return "HTTP \(code) 服务异常"
        default: return "HTTP \(code)"
        }
    }

    private func networkErrorText(_ error: Error) -> String {
        if let uerr = error as? URLError {
            switch uerr.code {
            case .timedOut: return "连接超时"
            case .cannotFindHost, .dnsLookupFailed: return "域名无法解析"
            case .cannotConnectToHost: return "无法连接服务器"
            case .notConnectedToInternet: return "当前无网络"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
                return "SSL 证书校验失败"
            case .networkConnectionLost: return "网络连接中断"
            case .badURL, .unsupportedURL: return "地址格式错误"
            default: return uerr.localizedDescription
            }
        }
        return error.localizedDescription
    }

    // MARK: - API Methods

    func fetchHome(sourceKind: BookSourceKind? = nil) async throws -> HomeResponse {
        let kind = sourceKind ?? activeKind
        if kind == .qimaoNative {
            return try await QimaoEngine.shared.fetchHome()
        }
        return try await fetchFanqie(HomeResponse.self, path: "/api/home")
    }

    func fetchQimaoRanking(isGirl: String, rankType: String) async throws -> HomeResponse {
        try await QimaoEngine.shared.fetchRankingHome(isGirl: isGirl, rankType: rankType)
    }

    func search(query: String, offset: Int = 0, sourceKind: BookSourceKind? = nil) async throws -> SearchResponse {
        let kind = sourceKind ?? activeKind
        if kind == .qimaoNative {
            let page = max(1, (offset / 10) + 1)
            return try await QimaoEngine.shared.search(query: query, page: page)
        }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        return try await fetchFanqie(SearchResponse.self, path: "/api/search?q=\(encoded)&offset=\(offset)")
    }

    func fetchBookDetail(bookId: String, sourceKind: BookSourceKind? = nil) async throws -> BookSummary {
        let kind = sourceKind ?? activeKind
        if kind == .qimaoNative {
            return try await QimaoEngine.shared.fetchBookDetail(bookId: bookId)
        }
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        return try await fetchFanqie(BookSummary.self, path: "/api/books/\(bid)")
    }

    func fetchChapters(bookId: String, sourceKind: BookSourceKind? = nil, forceRefresh: Bool = false) async throws -> [ChapterSummary] {
        let kind = sourceKind ?? activeKind
        if kind == .qimaoNative {
            return try await QimaoEngine.shared.fetchChapters(bookId: bookId, forceRefresh: forceRefresh)
        }
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        return try await fetchFanqie([ChapterSummary].self, path: "/api/books/\(bid)/chapters")
    }

    func fetchChapter(bookId: String, itemId: String, allowCache: Bool = true, sourceKind: BookSourceKind? = nil) async throws -> ChapterContent {
        let kind = sourceKind ?? activeKind
        if kind == .qimaoNative {
            return try await QimaoEngine.shared.fetchChapter(bookId: bookId, itemId: itemId)
        }
        let cacheFile = cacheFileURL(bookId: bookId, itemId: itemId)
        if allowCache,
           let cachedData = try? Data(contentsOf: cacheFile),
           let decoded = try? JSONDecoder().decode(ChapterContent.self, from: cachedData),
           !decoded.blocks.isEmpty {
            return decoded
        }

        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let iid = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let u = try fanqieURL(for: "/api/books/\(bid)/chapters/\(iid)")
        let req = makeRequest(for: u, headers: fanqieRequestHeaders)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let chapter = try JSONDecoder().decode(ChapterContent.self, from: data)
        if !chapter.blocks.isEmpty {
            try? data.write(to: cacheFile, options: .atomic)
        }
        return chapter
    }

    func fetchParagraphStats(bookId: String, itemId: String, sourceKind: BookSourceKind? = nil) async throws -> [Int: Int] {
        let kind = sourceKind ?? activeKind
        if kind == .qimaoNative { return [:] }
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let iid = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let list = try await fetchFanqie([ParagraphStat].self, path: "/api/books/\(bid)/chapters/\(iid)/paragraphs")
        var map: [Int: Int] = [:]
        for p in list where p.count > 0 {
            map[p.paraIndex] = p.count
        }
        return map
    }

    func fetchParagraphComments(bookId: String, itemId: String, paraIndex: Int, cursor: String = "0") async throws -> CommentPageResponse {
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let iid = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let cur = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cursor
        return try await fetchFanqie(CommentPageResponse.self, path: "/api/books/\(bid)/chapters/\(iid)/paragraphs/\(paraIndex)/comments?cursor=\(cur)&limit=15")
    }

    func fetchReviews(bookId: String, cursor: String = "0", sourceKind: BookSourceKind? = nil) async throws -> CommentPageResponse {
        let kind = sourceKind ?? activeKind
        if kind == .qimaoNative {
            return CommentPageResponse(items: [], cursor: "", hasMore: false, total: 0)
        }
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let cur = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cursor
        return try await fetchFanqie(CommentPageResponse.self, path: "/api/books/\(bid)/reviews?cursor=\(cur)&limit=10")
    }

    // MARK: - Local Chapter & Image Cache

    private func cacheFileURL(bookId: String, itemId: String) -> URL {
        let safeBook = bookId.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let safeItem = itemId.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return cacheDir.appendingPathComponent("\(safeBook)_\(safeItem).json")
    }

    func cacheSizeText() -> String {
        let chapterURLs = (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var total: Int64 = ImageCacheManager.shared.cacheSizeBytes()
        var fanqieChapters = 0
        var qimaoBooks = 0
        for u in chapterURLs {
            let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(sz)
            let ext = u.pathExtension.lowercased()
            if ext == "zip" {
                qimaoBooks += 1
            } else if ext == "json" {
                fanqieChapters += 1
            }
        }

        let sizeStr: String
        if total < 1024 * 1024 {
            sizeStr = String(format: "%.0f KB", Double(total) / 1024.0)
        } else {
            sizeStr = String(format: "%.1f MB", Double(total) / (1024.0 * 1024.0))
        }

        var details: [String] = []
        if fanqieChapters > 0 { details.append("\(fanqieChapters) 章") }
        if qimaoBooks > 0 { details.append("\(qimaoBooks) 本七猫") }
        if details.isEmpty {
            return sizeStr
        }
        return "\(sizeStr)（\(details.joined(separator: " · "))）"
    }

    func clearCache() {
        QimaoEngine.shared.clearMemoryCache()
        ImageCacheManager.shared.clearCache()
        try? FileManager.default.removeItem(at: cacheDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }
}
