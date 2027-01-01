import CommonCrypto
import Compression
import CryptoKit
import Foundation

// MARK: - Qimao Pure-Swift Native Engine (Zero External Dependencies, iOS 16+)
// Adapted from YUKI0104/novel-downloader (Sources/Core/Qimao/*).

enum QimaoCrypto {
    private static let aesKeyHex = "32343263636238323330643730396531"

    private static let aesKey: [UInt8] = {
        var out: [UInt8] = []
        var idx = aesKeyHex.startIndex
        while let next = aesKeyHex.index(idx, offsetBy: 2, limitedBy: aesKeyHex.endIndex), next > idx {
            if let b = UInt8(aesKeyHex[idx..<next], radix: 16) { out.append(b) }
            idx = next
        }
        return out
    }()

    /// AES-128-CBC: base64 -> first 16 bytes IV + ciphertext, PKCS7 unpad.
    static func decrypt(_ text: String) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: cleaned), raw.count >= 16 else { return text }
        let iv = [UInt8](raw.prefix(16))
        let cipher = [UInt8](raw.dropFirst(16))
        guard !cipher.isEmpty, cipher.count % kCCBlockSizeAES128 == 0 else { return text }

        var plain = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCDecrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(0),
            aesKey,
            aesKey.count,
            iv,
            cipher,
            cipher.count,
            &plain,
            plain.count,
            &moved
        )
        guard status == kCCSuccess else { return text }
        plain = Array(plain.prefix(moved))
        if let last = plain.last {
            let pad = Int(last)
            if pad >= 1 && pad <= 16 && pad <= plain.count {
                plain = Array(plain.prefix(plain.count - pad))
            }
        }
        return String(decoding: plain, as: UTF8.self)
    }
}

enum QimaoZipReader {
    enum ZipError: Error, LocalizedError {
        case badArchive(String)
        var errorDescription: String? {
            switch self {
            case .badArchive(let why): return "七猫章节包解析失败（\(why)）"
            }
        }
    }

    struct EntryMeta {
        let chapterId: String
        let method: UInt16
        let compSize: Int
        let rawSize: Int
        let localOffset: Int
    }

    /// Reads the central directory index only (super fast, minimal RAM even for 4,000+ chapter novels!).
    static func indexEntries(in data: Data) throws -> [String: EntryMeta] {
        return try data.withUnsafeBytes { rawBuf -> [String: EntryMeta] in
            let countBytes = rawBuf.count
            guard countBytes >= 22, let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                throw ZipError.badArchive("文件过小")
            }

            // Locate EOCD scanning backwards from end (max comment size 65535)
            let minPos = max(0, countBytes - 65557)
            var eocd = -1
            var i = countBytes - 22
            while i >= minPos {
                if readU32(base, i) == 0x0605_4B50 {
                    eocd = i
                    break
                }
                i -= 1
            }
            guard eocd >= 0 else { throw ZipError.badArchive("找不到 EOCD") }

            let total = Int(readU16(base, eocd + 10))
            let cdOffset = Int(readU32(base, eocd + 16))
            var map: [String: EntryMeta] = [:]
            map.reserveCapacity(total)

            var p = cdOffset
            for _ in 0..<total {
                guard p + 46 <= countBytes, readU32(base, p) == 0x0201_4B50 else {
                    break
                }
                let method = readU16(base, p + 10)
                let compSize = Int(readU32(base, p + 20))
                let rawSize = Int(readU32(base, p + 24))
                let nameLen = Int(readU16(base, p + 28))
                let extraLen = Int(readU16(base, p + 30))
                let commentLen = Int(readU16(base, p + 32))
                let localOffset = Int(readU32(base, p + 42))
                guard p + 46 + nameLen <= countBytes else { break }

                let namePtr = UnsafeBufferPointer(start: base.advanced(by: p + 46), count: nameLen)
                let name = String(decoding: namePtr, as: UTF8.self)
                p += 46 + nameLen + extraLen + commentLen

                if name.hasSuffix("/") { continue }
                let chapterId = name.hasSuffix(".txt") ? String(name.dropLast(4)) : name
                map[chapterId] = EntryMeta(
                    chapterId: chapterId,
                    method: method,
                    compSize: compSize,
                    rawSize: rawSize,
                    localOffset: localOffset
                )
            }
            return map
        }
    }

    static func extractAndDecrypt(data: Data, meta: EntryMeta) -> String? {
        let compressed: Data? = data.withUnsafeBytes { rawBuf in
            let countBytes = rawBuf.count
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let lo = meta.localOffset
            guard lo + 30 <= countBytes, readU32(base, lo) == 0x0403_4B50 else { return nil }
            let lNameLen = Int(readU16(base, lo + 26))
            let lExtraLen = Int(readU16(base, lo + 28))
            let start = lo + 30 + lNameLen + lExtraLen
            let end = start + meta.compSize
            guard end <= countBytes else { return nil }
            return Data(bytes: base.advanced(by: start), count: meta.compSize)
        }
        guard let raw = compressed else { return nil }

        let payload: Data?
        switch meta.method {
        case 0:
            payload = raw
        case 8:
            payload = inflateRawDeflate(raw, expected: meta.rawSize)
        default:
            return nil
        }
        guard let unwrapped = payload else { return nil }
        let encString = String(decoding: unwrapped, as: UTF8.self)
        return QimaoCrypto.decrypt(encString)
    }

    private static func inflateRawDeflate(_ input: Data, expected: Int) -> Data? {
        guard !input.isEmpty else { return Data() }
        var capacity = max(expected, input.count * 2, 1024) + 1024
        for _ in 0..<4 {
            var out = Data(count: capacity)
            let written = out.withUnsafeMutableBytes { dst -> Int in
                input.withUnsafeBytes { src -> Int in
                    guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                          let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, capacity, s, input.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 && written < capacity {
                return out.prefix(written)
            }
            capacity *= 2
        }
        return nil
    }

    private static func readU16(_ b: UnsafePointer<UInt8>, _ i: Int) -> UInt16 {
        UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
    }

    private static func readU32(_ b: UnsafePointer<UInt8>, _ i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }
}

enum QimaoSign {
    private static let signKey = "d3dGiJc651gSQ8w1"
    private static let versions = [
        "73720", "73700", "73620", "73600", "73500", "73420", "73400",
        "73328", "73325", "73320", "73300", "73220", "73200", "73100",
        "73000", "72900", "72820", "72800", "70720", "62010", "62112",
    ]

    static func sign(_ params: [String: String]) -> String {
        var joined = ""
        for k in params.keys.sorted() {
            joined += k + "=" + (params[k] ?? "")
        }
        let digest = Insecure.MD5.hash(data: Data((joined + signKey).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func stableHash(_ s: String) -> Int32 {
        var h: Int64 = 0
        for scalar in s.unicodeScalars {
            h = (h &* 31 &+ Int64(scalar.value)) & 0xFFFF_FFFF
        }
        if h >= 0x8000_0000 { h -= 0x1_0000_0000 }
        return Int32(truncatingIfNeeded: h)
    }

    static func requestHeaders(bookID: String = "") -> [String: String] {
        let h = bookID.isEmpty ? Int64(0) : Int64(stableHash(bookID))
        let idx = h < 0 ? Int(-h % Int64(versions.count)) : Int(h % Int64(versions.count))
        var headers: [String: String] = [
            "AUTHORIZATION": "",
            "app-version": versions[idx],
            "application-id": "com.****.reader",
            "channel": "unknown",
            "net-env": "1",
            "platform": "android",
            "qm-params": "",
            "reg": "0",
        ]
        headers["sign"] = sign(headers)
        headers["User-Agent"] = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"
        return headers
    }

    static func extractBookID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in [#"qimao\.com/shuku/(\d+)"#, #"wtzw\.com/article-detail/(\d+)"#] {
            if let range = trimmed.range(of: pattern, options: .regularExpression),
               let digits = String(trimmed[range]).range(of: #"\d+"#, options: .regularExpression) {
                return String(String(trimmed[range])[digits])
            }
        }
        return trimmed
    }

    static func isAllDigits(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
    }

    static func extractWords(_ s: String) -> String {
        guard let range = s.range(of: #"\d+(?:\.\d+)?万?字"#, options: .regularExpression) else { return "" }
        return String(s[range])
    }

    static func formatWords(_ n: Int) -> String {
        if n >= 10000 { return String(format: "%.0f万字", Double(n) / 10000.0) }
        return n > 0 ? "\(n)字" : ""
    }

    static func queryEncode(_ params: [String: String]) -> String {
        params.keys.sorted().map { "\(escape($0))=\(escape(params[$0] ?? ""))" }.joined(separator: "&")
    }

    private static func escape(_ s: String) -> String {
        var out = ""
        for byte in s.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x5F, 0x2E, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            case 0x20:
                out.append("+")
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}

final class QimaoEngine {
    static let shared = QimaoEngine()

    private let session: URLSession
    private let cacheDir: URL
    private let lock = NSLock()

    // Lightweight in-memory cache of the active book ZIP + catalog so chapter flips are 0ms
    private var cachedZipBookId: String?
    private var cachedZipData: Data?
    private var cachedZipIndex: [String: QimaoZipReader.EntryMeta]?
    private var catalogCache: [String: [ChapterSummary]] = [:]
    private var detailCache: [String: BookSummary] = [:]

    private static let bcBase = "https://api-bc.wtzw.com"
    private static let ksBase = "https://api-ks.wtzw.com"
    private static let rankAPI = "https://www.qimao.com/qimaoapi/api/rank/book-list"

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 60
        session = URLSession(configuration: cfg)

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDir = caches.appendingPathComponent("fq_chapters_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    func clearMemoryCache() {
        lock.lock()
        cachedZipBookId = nil
        cachedZipData = nil
        cachedZipIndex = nil
        catalogCache.removeAll()
        detailCache.removeAll()
        lock.unlock()
    }

    /// Release active ZIP memory mapping when exiting a Qimao reader session (disk cache stays intact).
    func releaseActiveZipMemory() {
        lock.lock()
        cachedZipBookId = nil
        cachedZipData = nil
        cachedZipIndex = nil
        lock.unlock()
    }

    func hasDiskCache(bookId rawId: String) -> Bool {
        let bid = QimaoSign.extractBookID(rawId)
        return FileManager.default.fileExists(atPath: zipCacheURL(bookId: bid).path)
    }

    func invalidateBookCache(bookId rawId: String) {
        let bid = QimaoSign.extractBookID(rawId)
        let fileURL = zipCacheURL(bookId: bid)
        try? FileManager.default.removeItem(at: fileURL)
        lock.lock()
        if cachedZipBookId == bid {
            cachedZipBookId = nil
            cachedZipData = nil
            cachedZipIndex = nil
        }
        catalogCache.removeValue(forKey: bid)
        detailCache.removeValue(forKey: bid)
        lock.unlock()
    }

    /// Force-refresh both catalog & full ZIP cache for a serialized Qimao novel.
    func refreshBookCache(bookId rawId: String) async throws -> Int {
        let bid = QimaoSign.extractBookID(rawId)
        invalidateBookCache(bookId: bid)
        let catalog = try await fetchChapters(bookId: bid, forceRefresh: true)
        _ = try await ensureBookZip(bookId: bid, forceRedownload: true)
        return catalog.count
    }

    /// Export full decrypted Qimao book as a clean UTF-8 .txt file ready for ShareSheet.
    func exportBookAsTXT(bookId rawId: String, fallbackName: String, fallbackAuthor: String) async throws -> URL {
        let bid = QimaoSign.extractBookID(rawId)
        let detail = try? await fetchBookDetail(bookId: bid)
        let catalog = try await fetchChapters(bookId: bid)
        guard !catalog.isEmpty else { throw URLError(.resourceUnavailable) }
        let (zipData, idx) = try await ensureBookZip(bookId: bid)

        let title = (detail?.bookName.isEmpty == false ? detail!.bookName : fallbackName)
        let author = (detail?.author.isEmpty == false ? detail!.author : fallbackAuthor)

        var output = "\(title)\n"
        if !author.isEmpty { output += "作者：\(author)\n" }
        output += "共 \(catalog.count) 章\n\n"

        for ch in catalog {
            guard let meta = idx[ch.itemId],
                  let plain = QimaoZipReader.extractAndDecrypt(data: zipData, meta: meta) else {
                continue
            }
            output += "\(ch.title)\n\n"
            let normalized = plain
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            output += normalized + "\n\n"
        }

        let safeTitle = title
            .replacingOccurrences(of: #"[<>:"/\\|?*]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeTitle.isEmpty ? "qimao-\(bid)" : safeTitle) + ".txt"
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try Data(output.utf8).write(to: fileURL, options: .atomic)
        return fileURL
    }

    // MARK: - JSON Helpers

    private func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            let d = n.doubleValue
            return d == d.rounded() ? String(n.int64Value) : String(d)
        }
        return ""
    }

    private func intVal(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) ?? 0 }
        return 0
    }

    private func qgetJSON(base: String, path: String, params: [String: String], bookID: String) async throws -> [String: Any] {
        var p = params
        p["sign"] = QimaoSign.sign(p)
        guard let url = URL(string: base + path + "?" + QimaoSign.queryEncode(p)) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        for (k, v) in QimaoSign.requestHeaders(bookID: bookID) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        return obj
    }

    // MARK: - Connectivity Check

    func testConnectivity() async -> SourceCheckResult {
        let checkedAt = Date().timeIntervalSince1970
        guard let url = URL(string: Self.rankAPI + "?is_girl=0&rank_type=1&page=1&date_type=2") else {
            return SourceCheckResult(ok: false, latencyMs: nil, message: "地址格式无效", checkedAt: checkedAt)
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (data, resp) = try await session.data(for: req)
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
            guard let http = resp as? HTTPURLResponse else {
                return SourceCheckResult(ok: false, latencyMs: ms, message: "响应异常", checkedAt: checkedAt)
            }
            if (200...299).contains(http.statusCode),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let d = obj["data"] as? [String: Any],
               d["table_data"] is [[String: Any]] {
                return SourceCheckResult(ok: true, latencyMs: ms, message: "七猫原生接口正常", checkedAt: checkedAt)
            }
            return SourceCheckResult(ok: false, latencyMs: ms, message: "HTTP \(http.statusCode) 异常", checkedAt: checkedAt)
        } catch {
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
            return SourceCheckResult(ok: false, latencyMs: ms, message: error.localizedDescription, checkedAt: checkedAt)
        }
    }

    // MARK: - Home / Ranking

    private func fetchRanking(isGirl: String, rankType: String) async -> [BookSummary] {
        let params: [String: String] = [
            "is_girl": isGirl,
            "rank_type": rankType,
            "page": "1",
            "date_type": (rankType == "4" || rankType == "6") ? "1" : "2",
        ]
        guard let url = URL(string: Self.rankAPI + "?" + QimaoSign.queryEncode(params)) else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = obj["data"] as? [String: Any],
              let arr = d["table_data"] as? [[String: Any]] else { return [] }

        return arr.compactMap { it in
            let id = str(it["book_id"])
            guard !id.isEmpty else { return nil }
            let cat1 = str(it["category1_name"])
            let hot = (str(it["number"]) + str(it["unit"])).trimmingCharacters(in: .whitespacesAndNewlines)
            return BookSummary(
                bookId: id,
                bookName: str(it["title"]),
                author: str(it["author"]),
                category: cat1,
                score: "",
                status: str(it["is_over"]) == "1" ? "已完结" : "连载中",
                abstract: str(it["intro"]),
                coverURL: str(it["image_link"]),
                wordCountText: str(it["words_num"]),
                chapterCount: 0,
                subInfo: hot,
                tags: [],
                firstChapterItemId: "",
                lastChapterTitle: "",
                sourceKind: .qimaoNative
            )
        }
    }

    func fetchRankingHome(isGirl: String, rankType: String) async throws -> HomeResponse {
        let books = await fetchRanking(isGirl: isGirl, rankType: rankType)
        if books.isEmpty {
            throw URLError(.badServerResponse)
        }
        var catSet: [String] = []
        for b in books where !b.category.isEmpty && !catSet.contains(b.category) {
            catSet.append(b.category)
        }
        return HomeResponse(books: books, categories: Array(catSet.prefix(10)), hotWords: [])
    }

    func fetchHome() async throws -> HomeResponse {
        try await fetchRankingHome(isGirl: "0", rankType: "1")
    }

    // MARK: - Search

    func search(query: String, page: Int = 1) async throws -> SearchResponse {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SearchResponse(items: [], hasMore: false) }

        let extracted = QimaoSign.extractBookID(trimmed)
        if page == 1 && QimaoSign.isAllDigits(extracted) && extracted.count >= 5 {
            let detail = try await fetchBookDetail(bookId: extracted)
            return SearchResponse(items: [detail], hasMore: false)
        }

        let obj = try await qgetJSON(base: Self.bcBase, path: "/search/v1/words", params: [
            "extend": "",
            "tab": "0",
            "gender": "0",
            "refresh_state": "8",
            "page": String(max(1, page)),
            "wd": trimmed,
            "is_short_story_user": "0",
        ], bookID: "00000000")

        let dataObj = obj["data"] as? [String: Any]
        let list = dataObj?["books"] as? [[String: Any]] ?? []
        let items: [BookSummary] = list.compactMap { it in
            let id = str(it["id"])
            guard !id.isEmpty else { return nil }
            let rawScore = str(it["score"])
            let score = (rawScore == "0" || rawScore == "0.0") ? "" : rawScore
            return BookSummary(
                bookId: id,
                bookName: QimaoSign.stripHTML(str(it["title"])),
                author: QimaoSign.stripHTML(str(it["author"])),
                category: str(it["category1_name"]),
                score: score,
                status: str(it["is_over"]) == "1" ? "已完结" : "连载中",
                abstract: QimaoSign.stripHTML(str(it["intro"])),
                coverURL: str(it["image_link"]),
                wordCountText: QimaoSign.extractWords(str(it["sub_title"])),
                chapterCount: 0,
                subInfo: "",
                tags: [],
                firstChapterItemId: "",
                lastChapterTitle: "",
                sourceKind: .qimaoNative
            )
        }
        return SearchResponse(items: items, hasMore: items.count >= 10)
    }

    // MARK: - Detail & Catalog

    func fetchBookDetail(bookId rawId: String) async throws -> BookSummary {
        let bid = QimaoSign.extractBookID(rawId)
        lock.lock()
        let cached = detailCache[bid]
        lock.unlock()
        if let cached { return cached }

        let obj = try await qgetJSON(base: Self.bcBase, path: "/api/v4/book/detail", params: [
            "id": bid,
            "imei_ip": "2937357107",
            "teeny_mode": "0",
        ], bookID: bid)

        guard let dm = obj["data"] as? [String: Any],
              let b = dm["book"] as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let attr = b["attribute"] as? [String: Any]
        let rawScore = str(attr?["score"])
        let score = (rawScore == "0" || rawScore == "0.0") ? "" : rawScore
        let pop = str(attr?["popularity"])
        let reading = str(attr?["reading"])
        var subParts: [String] = []
        if !pop.isEmpty && pop != "0" { subParts.append("\(pop)万 人气") }
        if !reading.isEmpty && reading != "0" { subParts.append("\(reading)万 在读") }

        let wordsNum = intVal(b["words_num"])
        let tags = (b["book_tag_list"] as? [[String: Any]] ?? []).compactMap {
            let t = str($0["title"])
            return t.isEmpty ? nil : t
        }
        let cat = str(b["category1_name"])
        let summary = BookSummary(
            bookId: str(b["id"]).isEmpty ? bid : str(b["id"]),
            bookName: str(b["title"]),
            author: str(b["author"]),
            category: cat,
            score: score,
            status: str(b["is_over"]) == "1" ? "已完结" : "连载中",
            abstract: str(b["intro"]),
            coverURL: str(b["image_link"]),
            wordCountText: QimaoSign.formatWords(wordsNum),
            chapterCount: 0,
            subInfo: subParts.joined(separator: " · "),
            tags: tags,
            firstChapterItemId: "",
            lastChapterTitle: "",
            sourceKind: .qimaoNative
        )
        lock.lock()
        detailCache[bid] = summary
        lock.unlock()
        return summary
    }

    func fetchChapters(bookId rawId: String, forceRefresh: Bool = false) async throws -> [ChapterSummary] {
        let bid = QimaoSign.extractBookID(rawId)
        if !forceRefresh {
            lock.lock()
            let mem = catalogCache[bid]
            lock.unlock()
            if let mem, !mem.isEmpty { return mem }
        }

        let obj = try await qgetJSON(base: Self.ksBase, path: "/api/v1/chapter/chapter-list", params: [
            "chapter_ver": "0",
            "id": bid,
        ], bookID: bid)

        let list = (obj["data"] as? [String: Any])?["chapter_lists"] as? [[String: Any]] ?? []
        var parsed: [(sort: Int, offset: Int, id: String, title: String)] = []
        parsed.reserveCapacity(list.count)
        for (idx, item) in list.enumerated() {
            let cid = str(item["id"])
            guard !cid.isEmpty else { continue }
            parsed.append((intVal(item["chapter_sort"]), idx, cid, str(item["title"])))
        }
        parsed.sort { a, b in
            a.sort != b.sort ? a.sort < b.sort : a.offset < b.offset
        }
        let chapters = parsed.enumerated().map { idx, item in
            ChapterSummary(index: idx, itemId: item.id, title: item.title)
        }
        lock.lock()
        catalogCache[bid] = chapters
        lock.unlock()
        return chapters
    }

    // MARK: - Chapter Download & On-Demand Decryption

    private func zipCacheURL(bookId: String) -> URL {
        let safe = bookId.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return cacheDir.appendingPathComponent("qm_zip_\(safe).zip")
    }

    private func ensureBookZip(bookId: String, forceRedownload: Bool = false) async throws -> (Data, [String: QimaoZipReader.EntryMeta]) {
        if !forceRedownload {
            lock.lock()
            if cachedZipBookId == bookId, let d = cachedZipData, let idx = cachedZipIndex {
                lock.unlock()
                return (d, idx)
            }
            lock.unlock()

            let fileURL = zipCacheURL(bookId: bookId)
            // Memory-map disk ZIP so OS virtual memory manages large 15MB+ archives automatically!
            if let diskData = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
               !diskData.isEmpty,
               let idx = try? QimaoZipReader.indexEntries(in: diskData),
               !idx.isEmpty {
                lock.lock()
                cachedZipBookId = bookId
                cachedZipData = diskData
                cachedZipIndex = idx
                lock.unlock()
                return (diskData, idx)
            }
        }

        // Request signed ZIP link from Qimao API
        let dlObj = try await qgetJSON(base: Self.bcBase, path: "/api/v1/book/download", params: [
            "id": bookId,
            "source": "1",
            "type": "2",
            "is_vip": "1",
        ], bookID: bookId)
        let link = str((dlObj["data"] as? [String: Any])?["link"])
        guard !link.isEmpty, let zipURL = URL(string: link) else {
            throw URLError(.resourceUnavailable)
        }

        var zreq = URLRequest(url: zipURL, timeoutInterval: 60)
        for (k, v) in QimaoSign.requestHeaders(bookID: "") {
            zreq.setValue(v, forHTTPHeaderField: k)
        }
        let (zipData, resp) = try await session.data(for: zreq)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !zipData.isEmpty else {
            throw URLError(.badServerResponse)
        }
        let idx = try QimaoZipReader.indexEntries(in: zipData)
        guard !idx.isEmpty else {
            throw URLError(.cannotDecodeContentData)
        }
        let fileURL = zipCacheURL(bookId: bookId)
        try? zipData.write(to: fileURL, options: .atomic)
        let mapped = (try? Data(contentsOf: fileURL, options: .mappedIfSafe)) ?? zipData

        lock.lock()
        cachedZipBookId = bookId
        cachedZipData = mapped
        cachedZipIndex = idx
        lock.unlock()
        return (mapped, idx)
    }

    func fetchChapter(bookId rawId: String, itemId: String) async throws -> ChapterContent {
        let bid = QimaoSign.extractBookID(rawId)
        let catalog = try await fetchChapters(bookId: bid)
        guard !catalog.isEmpty else {
            throw URLError(.resourceUnavailable)
        }
        let pos = catalog.firstIndex(where: { $0.itemId == itemId }) ?? 0
        let chapter = catalog[pos]
        let prevId = pos > 0 ? catalog[pos - 1].itemId : nil
        let nextId = pos + 1 < catalog.count ? catalog[pos + 1].itemId : nil

        var (zipData, idx) = try await ensureBookZip(bookId: bid, forceRedownload: false)
        // Auto-refresh stale ZIP cache when a serialized novel releases new chapters!
        if idx[chapter.itemId] == nil {
            (zipData, idx) = try await ensureBookZip(bookId: bid, forceRedownload: true)
        }
        guard let meta = idx[chapter.itemId],
              let plainText = QimaoZipReader.extractAndDecrypt(data: zipData, meta: meta) else {
            throw URLError(.cannotDecodeContentData)
        }

        let lines = plainText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}"))) }
            .filter { !$0.isEmpty }

        let blocks = lines.map { ChapterBlock(type: "text", content: $0, paraIndex: nil) }
        let wordCount = lines.reduce(0) { $0 + $1.count }
        let bookName = (try? await fetchBookDetail(bookId: bid))?.bookName ?? ""

        return ChapterContent(
            bookId: bid,
            bookName: bookName,
            itemId: chapter.itemId,
            title: chapter.title,
            wordCount: wordCount,
            blocks: blocks,
            prevItemId: prevId,
            nextItemId: nextId,
            chapterIndex: pos,
            totalChapters: catalog.count
        )
    }
}
