import Foundation

final class BookSourceClient {
    static let defaultBaseURL = "https://api.fanqiecli.com"
    static let shared = BookSourceClient()

    private let session: URLSession
    private let cacheDir: URL

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
            "Origin": "https://fanqiecli.com",
            "Referer": "https://fanqiecli.com/"
        ]
        session = URLSession(configuration: cfg)

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDir = caches.appendingPathComponent("fq_chapters_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    var baseURL: String {
        let saved = UserDefaults.standard.string(forKey: "fanqieshell.source.baseURL")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = saved.isEmpty ? Self.defaultBaseURL : saved
        return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }

    func resolveImageURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        if trimmed.hasPrefix("/") {
            return URL(string: baseURL + trimmed)
        }
        return URL(string: trimmed)
    }

    private func url(for path: String) throws -> URL {
        guard let u = URL(string: baseURL + path) else {
            throw URLError(.badURL)
        }
        return u
    }

    private func fetch<T: Decodable>(_ type: T.Type, path: String) async throws -> T {
        let u = try url(for: path)
        let (data, response) = try await session.data(from: u)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func fetchHome() async throws -> HomeResponse {
        try await fetch(HomeResponse.self, path: "/api/home")
    }

    func search(query: String, offset: Int = 0) async throws -> SearchResponse {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        return try await fetch(SearchResponse.self, path: "/api/search?q=\(encoded)&offset=\(offset)")
    }

    func fetchBookDetail(bookId: String) async throws -> BookSummary {
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        return try await fetch(BookSummary.self, path: "/api/books/\(bid)")
    }

    func fetchChapters(bookId: String) async throws -> [ChapterSummary] {
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        return try await fetch([ChapterSummary].self, path: "/api/books/\(bid)/chapters")
    }

    func fetchChapter(bookId: String, itemId: String, allowCache: Bool = true) async throws -> ChapterContent {
        let cacheFile = cacheFileURL(bookId: bookId, itemId: itemId)
        if allowCache,
           let cachedData = try? Data(contentsOf: cacheFile),
           let decoded = try? JSONDecoder().decode(ChapterContent.self, from: cachedData),
           !decoded.blocks.isEmpty {
            return decoded
        }

        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let iid = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let u = try url(for: "/api/books/\(bid)/chapters/\(iid)")
        let (data, response) = try await session.data(from: u)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let chapter = try JSONDecoder().decode(ChapterContent.self, from: data)
        if !chapter.blocks.isEmpty {
            try? data.write(to: cacheFile, options: .atomic)
        }
        return chapter
    }

    func fetchParagraphStats(bookId: String, itemId: String) async throws -> [Int: Int] {
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let iid = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let list = try await fetch([ParagraphStat].self, path: "/api/books/\(bid)/chapters/\(iid)/paragraphs")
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
        return try await fetch(CommentPageResponse.self, path: "/api/books/\(bid)/chapters/\(iid)/paragraphs/\(paraIndex)/comments?cursor=\(cur)&limit=15")
    }

    func fetchReviews(bookId: String, cursor: String = "0") async throws -> CommentPageResponse {
        let bid = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let cur = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cursor
        return try await fetch(CommentPageResponse.self, path: "/api/books/\(bid)/reviews?cursor=\(cur)&limit=10")
    }

    // MARK: - Local Chapter Cache

    private func cacheFileURL(bookId: String, itemId: String) -> URL {
        let safeBook = bookId.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let safeItem = itemId.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return cacheDir.appendingPathComponent("\(safeBook)_\(safeItem).json")
    }

    func cacheSizeText() -> String {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return "0 KB"
        }
        var total: Int64 = 0
        for u in urls {
            let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(sz)
        }
        if total < 1024 * 1024 {
            return String(format: "%.0f KB（%d 章）", Double(total) / 1024.0, urls.count)
        }
        return String(format: "%.1f MB（%d 章）", Double(total) / (1024.0 * 1024.0), urls.count)
    }

    func clearCache() {
        try? FileManager.default.removeItem(at: cacheDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }
}
