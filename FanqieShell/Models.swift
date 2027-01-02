import Foundation
import SwiftUI
import UIKit

// MARK: - Flexible JSON Helpers

struct FlexibleString: Decodable, Hashable {
    let value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            value = s
        } else if let d = try? c.decode(Double.self) {
            value = String(format: "%.1f", d)
        } else if let i = try? c.decode(Int.self) {
            value = String(i)
        } else {
            value = ""
        }
    }
    init(_ s: String) { value = s }
}

// MARK: - Book & Chapter Models

struct BookSummary: Identifiable, Decodable, Hashable {
    let bookId: String
    let bookName: String
    let author: String
    let category: String
    let score: String
    let status: String
    let abstract: String
    let coverURL: String
    let wordCountText: String
    let chapterCount: Int
    let subInfo: String
    let tags: [String]
    let firstChapterItemId: String
    let lastChapterTitle: String
    let sourceKind: BookSourceKind

    var id: String { "\(sourceKind.rawValue):\(bookId)" }

    enum CodingKeys: String, CodingKey {
        case bookId = "book_id"
        case bookName = "book_name"
        case author, category, score, status, abstract
        case coverURL = "cover_url"
        case wordCountText = "word_count_text"
        case chapterCount = "chapter_count"
        case subInfo = "sub_info"
        case tags
        case firstChapterItemId = "first_chapter_item_id"
        case lastChapterTitle = "last_chapter_title"
    }

    init(
        bookId: String,
        bookName: String,
        author: String,
        category: String,
        score: String,
        status: String,
        abstract: String,
        coverURL: String,
        wordCountText: String,
        chapterCount: Int,
        subInfo: String,
        tags: [String],
        firstChapterItemId: String,
        lastChapterTitle: String,
        sourceKind: BookSourceKind = .fanqieAPI
    ) {
        self.bookId = bookId
        self.bookName = bookName
        self.author = author
        self.category = category
        self.score = score
        self.status = status
        self.abstract = abstract
        self.coverURL = coverURL
        self.wordCountText = wordCountText
        self.chapterCount = chapterCount
        self.subInfo = subInfo
        self.tags = tags
        self.firstChapterItemId = firstChapterItemId
        self.lastChapterTitle = lastChapterTitle
        self.sourceKind = sourceKind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookId = (try? c.decode(FlexibleString.self, forKey: .bookId).value) ?? ""
        bookName = (try? c.decode(String.self, forKey: .bookName)) ?? ""
        author = (try? c.decode(String.self, forKey: .author)) ?? ""
        category = (try? c.decode(String.self, forKey: .category)) ?? ""
        score = (try? c.decode(FlexibleString.self, forKey: .score).value) ?? ""
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
        abstract = (try? c.decode(String.self, forKey: .abstract)) ?? ""
        coverURL = (try? c.decode(String.self, forKey: .coverURL)) ?? ""
        wordCountText = (try? c.decode(String.self, forKey: .wordCountText)) ?? ""
        chapterCount = (try? c.decode(Int.self, forKey: .chapterCount)) ?? 0
        subInfo = (try? c.decode(String.self, forKey: .subInfo)) ?? ""
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        firstChapterItemId = (try? c.decode(FlexibleString.self, forKey: .firstChapterItemId).value) ?? ""
        lastChapterTitle = (try? c.decode(String.self, forKey: .lastChapterTitle)) ?? ""
        sourceKind = .fanqieAPI
    }
}

struct HomeHotWord: Identifiable, Decodable, Hashable {
    let title: String
    let bookId: String
    let isHot: Bool
    var id: String { "\(title)-\(bookId)" }

    enum CodingKeys: String, CodingKey {
        case title
        case bookId = "book_id"
        case isHot = "is_hot"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        bookId = (try? c.decode(FlexibleString.self, forKey: .bookId).value) ?? ""
        isHot = (try? c.decode(Bool.self, forKey: .isHot)) ?? false
    }
}

struct HomeResponse: Decodable {
    let books: [BookSummary]
    let categories: [String]
    let hotWords: [HomeHotWord]

    enum CodingKeys: String, CodingKey {
        case books, categories
        case hotWords = "hot_words"
    }

    init(books: [BookSummary], categories: [String], hotWords: [HomeHotWord]) {
        self.books = books
        self.categories = categories
        self.hotWords = hotWords
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        books = (try? c.decode([BookSummary].self, forKey: .books)) ?? []
        categories = (try? c.decode([String].self, forKey: .categories)) ?? []
        hotWords = (try? c.decode([HomeHotWord].self, forKey: .hotWords)) ?? []
    }
}

struct SearchResponse: Decodable {
    let items: [BookSummary]
    let hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case items
        case hasMore = "has_more"
    }

    init(items: [BookSummary], hasMore: Bool) {
        self.items = items
        self.hasMore = hasMore
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decode([BookSummary].self, forKey: .items)) ?? []
        hasMore = (try? c.decode(Bool.self, forKey: .hasMore)) ?? false
    }
}

struct ChapterSummary: Identifiable, Decodable, Hashable {
    let index: Int
    let itemId: String
    let title: String
    var id: String { itemId }

    enum CodingKeys: String, CodingKey {
        case index
        case itemId = "item_id"
        case title
    }

    init(index: Int, itemId: String, title: String) {
        self.index = index
        self.itemId = itemId
        self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = (try? c.decode(Int.self, forKey: .index)) ?? 0
        itemId = (try? c.decode(FlexibleString.self, forKey: .itemId).value) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
    }
}

struct ChapterBlock: Codable, Hashable {
    let type: String
    let content: String
    let paraIndex: Int?

    var isImage: Bool {
        let t = type.lowercased()
        if t == "image" || t == "img" { return true }
        let c = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return c.hasPrefix("/api/proxy/image?")
    }

    enum CodingKeys: String, CodingKey {
        case type, content
        case paraIndex = "para_index"
    }

    init(type: String, content: String, paraIndex: Int?) {
        self.type = type
        self.content = content
        self.paraIndex = paraIndex
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(String.self, forKey: .type)) ?? "text"
        content = (try? c.decode(String.self, forKey: .content)) ?? ""
        paraIndex = try? c.decodeIfPresent(Int.self, forKey: .paraIndex)
    }
}

struct ChapterContent: Identifiable, Codable, Hashable {
    let bookId: String
    let bookName: String
    let itemId: String
    let title: String
    let wordCount: Int
    let blocks: [ChapterBlock]
    let prevItemId: String?
    let nextItemId: String?
    let chapterIndex: Int
    let totalChapters: Int

    var id: String { itemId }

    enum CodingKeys: String, CodingKey {
        case bookId = "book_id"
        case bookName = "book_name"
        case itemId = "item_id"
        case title
        case wordCount = "word_count"
        case blocks
        case prevItemId = "prev_item_id"
        case nextItemId = "next_item_id"
        case chapterIndex = "chapter_index"
        case totalChapters = "total_chapters"
    }

    init(
        bookId: String,
        bookName: String,
        itemId: String,
        title: String,
        wordCount: Int,
        blocks: [ChapterBlock],
        prevItemId: String?,
        nextItemId: String?,
        chapterIndex: Int,
        totalChapters: Int
    ) {
        self.bookId = bookId
        self.bookName = bookName
        self.itemId = itemId
        self.title = title
        self.wordCount = wordCount
        self.blocks = blocks
        self.prevItemId = prevItemId
        self.nextItemId = nextItemId
        self.chapterIndex = chapterIndex
        self.totalChapters = totalChapters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookId = (try? c.decode(FlexibleString.self, forKey: .bookId).value) ?? ""
        bookName = (try? c.decode(String.self, forKey: .bookName)) ?? ""
        itemId = (try? c.decode(FlexibleString.self, forKey: .itemId).value) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        wordCount = (try? c.decode(Int.self, forKey: .wordCount)) ?? 0
        blocks = (try? c.decode([ChapterBlock].self, forKey: .blocks)) ?? []
        prevItemId = try? c.decode(FlexibleString.self, forKey: .prevItemId).value
        nextItemId = try? c.decode(FlexibleString.self, forKey: .nextItemId).value
        chapterIndex = (try? c.decode(Int.self, forKey: .chapterIndex)) ?? 0
        totalChapters = (try? c.decode(Int.self, forKey: .totalChapters)) ?? 0
    }
}

struct ParagraphStat: Decodable {
    let paraIndex: Int
    let count: Int
    enum CodingKeys: String, CodingKey {
        case paraIndex = "para_index"
        case count
    }
}

struct CommentItem: Identifiable, Decodable, Hashable {
    let id: String
    let author: String
    let text: String
    let score: String
    let likes: Int
    let createdAt: TimeInterval

    var cleanText: String {
        text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var formattedDate: String {
        guard createdAt > 0 else { return "" }
        let date = Date(timeIntervalSince1970: createdAt)
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    enum CodingKeys: String, CodingKey {
        case id, author, text, score, likes
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(FlexibleString.self, forKey: .id).value) ?? UUID().uuidString
        author = (try? c.decode(String.self, forKey: .author)) ?? "书友"
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        score = (try? c.decode(FlexibleString.self, forKey: .score).value) ?? ""
        likes = (try? c.decode(Int.self, forKey: .likes)) ?? 0
        createdAt = (try? c.decode(Double.self, forKey: .createdAt)) ?? 0
    }
}

struct CommentPageResponse: Decodable {
    let items: [CommentItem]
    let cursor: String
    let hasMore: Bool
    let total: Int

    enum CodingKeys: String, CodingKey {
        case items, cursor, total
        case hasMore = "has_more"
    }

    init(items: [CommentItem], cursor: String, hasMore: Bool, total: Int) {
        self.items = items
        self.cursor = cursor
        self.hasMore = hasMore
        self.total = total
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decode([CommentItem].self, forKey: .items)) ?? []
        cursor = (try? c.decode(FlexibleString.self, forKey: .cursor).value) ?? ""
        hasMore = (try? c.decode(Bool.self, forKey: .hasMore)) ?? false
        total = (try? c.decode(Int.self, forKey: .total)) ?? 0
    }
}

// MARK: - Bookshelf Storage Models

struct BookItem: Identifiable, Codable, Equatable {
    var bookId: String
    var bookName: String
    var author: String
    var category: String
    var coverURL: String
    var itemId: String
    var chapterTitle: String
    var chapterIndex: Int?
    var totalChapters: Int?
    var blockOffset: Int? = nil
    var updatedAt: TimeInterval
    var inShelf: Bool
    var pinned: Bool
    var sourceKind: BookSourceKind? = nil

    var effectiveSourceKind: BookSourceKind {
        sourceKind ?? .fanqieAPI
    }

    var compositeKey: String {
        Self.makeCompositeKey(bookId: bookId, sourceKind: effectiveSourceKind)
    }

    static func makeCompositeKey(bookId: String, sourceKind: BookSourceKind) -> String {
        "\(sourceKind.rawValue):\(bookId)"
    }

    var id: String { compositeKey }

    var progressText: String? {
        if let idx = chapterIndex, let total = totalChapters, total > 0 {
            return "第 \(idx + 1) / \(total) 章"
        }
        if let idx = chapterIndex {
            return "第 \(idx + 1) 章"
        }
        return nil
    }

    var compactProgressText: String? {
        if let idx = chapterIndex, let total = totalChapters, total > 0 {
            return "\(idx + 1)/\(total)章"
        }
        if let idx = chapterIndex {
            return "第\(idx + 1)章"
        }
        return nil
    }

    var progressRatio: Double? {
        guard let idx = chapterIndex, let total = totalChapters, total > 0 else { return nil }
        return min(max(Double(idx + 1) / Double(total), 0), 1)
    }
}

// MARK: - Book Source Models

enum BookSourceKind: String, Codable, Hashable {
    case fanqieAPI = "fanqie_api"
    case qimaoNative = "qimao_native"

    var badgeText: String {
        switch self {
        case .fanqieAPI: return "番茄"
        case .qimaoNative: return "七猫"
        }
    }
}

struct BookSourceItem: Identifiable, Codable, Equatable, Hashable {
    var id: String
    var name: String
    var baseURL: String
    var note: String
    var isEnabled: Bool
    var isBuiltIn: Bool
    var kind: BookSourceKind
    var customHeaders: [String: String]?
    var lastCheckOK: Bool?
    var lastLatencyMs: Int?
    var lastCheckMessage: String?
    var lastCheckedAt: TimeInterval?
    var createdAt: TimeInterval

    init(
        id: String,
        name: String,
        baseURL: String,
        note: String = "",
        isEnabled: Bool = true,
        isBuiltIn: Bool = false,
        kind: BookSourceKind = .fanqieAPI,
        customHeaders: [String: String]? = nil,
        lastCheckOK: Bool? = nil,
        lastLatencyMs: Int? = nil,
        lastCheckMessage: String? = nil,
        lastCheckedAt: TimeInterval? = nil,
        createdAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.note = note
        self.isEnabled = isEnabled
        self.isBuiltIn = isBuiltIn
        self.kind = kind
        self.customHeaders = customHeaders
        self.lastCheckOK = lastCheckOK
        self.lastLatencyMs = lastLatencyMs
        self.lastCheckMessage = lastCheckMessage
        self.lastCheckedAt = lastCheckedAt
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        baseURL = (try? c.decode(String.self, forKey: .baseURL)) ?? ""
        let rawName = (try? c.decode(String.self, forKey: .name)) ?? ""
        let host = URL(string: Self.normalizeURL(baseURL))?.host
        name = rawName.isEmpty ? (host ?? "未命名书源") : rawName
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        isEnabled = (try? c.decode(Bool.self, forKey: .isEnabled)) ?? true
        isBuiltIn = (try? c.decode(Bool.self, forKey: .isBuiltIn)) ?? false
        kind = (try? c.decode(BookSourceKind.self, forKey: .kind)) ?? (id == Self.qimaoBuiltInId ? .qimaoNative : .fanqieAPI)
        customHeaders = try? c.decodeIfPresent([String: String].self, forKey: .customHeaders)
        lastCheckOK = try? c.decodeIfPresent(Bool.self, forKey: .lastCheckOK)
        lastLatencyMs = try? c.decodeIfPresent(Int.self, forKey: .lastLatencyMs)
        lastCheckMessage = try? c.decodeIfPresent(String.self, forKey: .lastCheckMessage)
        lastCheckedAt = try? c.decodeIfPresent(TimeInterval.self, forKey: .lastCheckedAt)
        createdAt = (try? c.decode(TimeInterval.self, forKey: .createdAt)) ?? Date().timeIntervalSince1970
    }

    var normalizedBaseURL: String {
        Self.normalizeURL(baseURL)
    }

    var hostLabel: String {
        let normalized = normalizedBaseURL
        if let u = URL(string: normalized), let host = u.host, !host.isEmpty {
            if let port = u.port { return "\(host):\(port)" }
            return host
        }
        return normalized
    }

    var validHeaderCount: Int {
        customHeaders?.filter {
            !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count ?? 0
    }

    var lastCheckedText: String? {
        guard let ts = lastCheckedAt, ts > 0 else { return nil }
        let date = Date(timeIntervalSince1970: ts)
        if Date().timeIntervalSince(date) < 10 {
            return "刚刚检测"
        }
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date()) + "检测"
    }

    static func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.contains("://") {
            s = "https://" + s
        }
        while s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    static func isValidBaseURL(_ raw: String) -> Bool {
        let normalized = normalizeURL(raw)
        guard let u = URL(string: normalized),
              let scheme = u.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = u.host,
              !host.isEmpty else {
            return false
        }
        return host.contains(".") || host == "localhost" || host.hasPrefix("[")
    }

    static let builtInId = "builtin-fanqiecli"
    static let qimaoBuiltInId = "builtin-qimao-native"

    static func builtInDefault() -> BookSourceItem {
        BookSourceItem(
            id: builtInId,
            name: "番茄CLI 默认源",
            baseURL: BookSourceClient.defaultBaseURL,
            note: "官方公开服务，支持书城、正文、插图与段评",
            isEnabled: true,
            isBuiltIn: true,
            kind: .fanqieAPI,
            customHeaders: nil,
            lastCheckOK: nil,
            lastLatencyMs: nil,
            lastCheckMessage: nil,
            lastCheckedAt: nil,
            createdAt: 0
        )
    }

    static func qimaoBuiltInDefault() -> BookSourceItem {
        BookSourceItem(
            id: qimaoBuiltInId,
            name: "七猫免费小说（原生）",
            baseURL: "https://api-bc.wtzw.com",
            note: "手机端纯原生直连 · 免服务器 · 整本 ZIP 秒解缓存",
            isEnabled: true,
            isBuiltIn: true,
            kind: .qimaoNative,
            customHeaders: nil,
            lastCheckOK: nil,
            lastLatencyMs: nil,
            lastCheckMessage: nil,
            lastCheckedAt: nil,
            createdAt: 1
        )
    }
}

struct SourceCheckResult: Equatable {
    let ok: Bool
    let latencyMs: Int?
    let message: String
    let checkedAt: TimeInterval
}

struct BookSourceExportFile: Codable {
    var version: Int = 1
    var exportedAt: TimeInterval
    var sources: [BookSourceItem]
}

struct BookshelfBackup: Codable {
    var version: Int = 2
    var exportedAt: TimeInterval
    var items: [BookItem]
    var webHistoryJSON: String?
    var webReaderSettingsJSON: String?
    var webSiteTheme: String?
    var sources: [BookSourceItem]?
    var activeSourceId: String?
}

struct ReaderLaunchContext: Identifiable, Equatable {
    var id: String { "\(sourceKind.rawValue)|\(bookId)|\(itemId ?? "start")" }
    let bookId: String
    let bookName: String
    let author: String
    let category: String
    let coverURL: String
    let itemId: String?
    var sourceKind: BookSourceKind = .fanqieAPI
}

// MARK: - Reader Font Options & Theme

enum ReaderFontOption: String, CaseIterable, Identifiable {
    case pingFang = "pingfang"
    case songti = "songti"
    case kaiti = "kaiti"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pingFang: return "默认黑体"
        case .songti: return "雅致宋体"
        case .kaiti: return "清润楷体"
        }
    }

    private static let fontCache: NSCache<NSString, UIFont> = {
        let c = NSCache<NSString, UIFont>()
        c.countLimit = 48
        return c
    }()

    func uiFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let isBold = weight == .bold
        let key = "\(rawValue)|\(size)|\(isBold ? 1 : 0)" as NSString
        if let hit = Self.fontCache.object(forKey: key) {
            return hit
        }
        let font: UIFont
        switch self {
        case .pingFang:
            font = UIFont(name: isBold ? "PingFangSC-Semibold" : "PingFangSC-Regular", size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        case .songti:
            font = UIFont(name: isBold ? "STSongti-SC-Bold" : "STSongti-SC-Regular", size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        case .kaiti:
            font = UIFont(name: isBold ? "STKaitiSC-Bold" : "STKaitiSC-Regular", size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        }
        Self.fontCache.setObject(font, forKey: key)
        return font
    }
}

enum ReaderCloseStyle: String, CaseIterable, Identifiable {
    case book3D = "book3d"
    case simpleSlide = "slide"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .book3D: return "3D 合书"
        case .simpleSlide: return "简约侧滑"
        }
    }
}

enum ReaderPaperTheme: String, CaseIterable, Identifiable {
    case day = "day"
    case parchment = "parchment"
    case eyeGreen = "eyegreen"
    case night = "night"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return "暖白"
        case .parchment: return "羊皮纸"
        case .eyeGreen: return "护眼绿"
        case .night: return "暗夜"
        }
    }

    var isDark: Bool { self == .night }

    var bg: Color {
        switch self {
        case .day: return Color(red: 248 / 255, green: 244 / 255, blue: 235 / 255)
        case .parchment: return Color(red: 239 / 255, green: 227 / 255, blue: 201 / 255)
        case .eyeGreen: return Color(red: 206 / 255, green: 228 / 255, blue: 209 / 255)
        case .night: return Color(red: 17 / 255, green: 18 / 255, blue: 21 / 255)
        }
    }

    var surface: Color {
        switch self {
        case .day: return Color(red: 241 / 255, green: 235 / 255, blue: 224 / 255)
        case .parchment: return Color(red: 230 / 255, green: 216 / 255, blue: 187 / 255)
        case .eyeGreen: return Color(red: 192 / 255, green: 217 / 255, blue: 196 / 255)
        case .night: return Color(red: 26 / 255, green: 27 / 255, blue: 30 / 255)
        }
    }

    var text: Color {
        switch self {
        case .day: return Color(red: 36 / 255, green: 32 / 255, blue: 28 / 255)
        case .parchment: return Color(red: 58 / 255, green: 44 / 255, blue: 28 / 255)
        case .eyeGreen: return Color(red: 32 / 255, green: 50 / 255, blue: 37 / 255)
        case .night: return Color(red: 217 / 255, green: 213 / 255, blue: 206 / 255)
        }
    }

    var textUI: UIColor {
        switch self {
        case .day: return UIColor(red: 36 / 255, green: 32 / 255, blue: 28 / 255, alpha: 1)
        case .parchment: return UIColor(red: 58 / 255, green: 44 / 255, blue: 28 / 255, alpha: 1)
        case .eyeGreen: return UIColor(red: 32 / 255, green: 50 / 255, blue: 37 / 255, alpha: 1)
        case .night: return UIColor(red: 217 / 255, green: 213 / 255, blue: 206 / 255, alpha: 1)
        }
    }

    var muted: Color {
        switch self {
        case .day: return Color(red: 142 / 255, green: 132 / 255, blue: 120 / 255)
        case .parchment: return Color(red: 135 / 255, green: 114 / 255, blue: 89 / 255)
        case .eyeGreen: return Color(red: 86 / 255, green: 114 / 255, blue: 94 / 255)
        case .night: return Color(red: 122 / 255, green: 118 / 255, blue: 112 / 255)
        }
    }

    var mutedUI: UIColor {
        switch self {
        case .day: return UIColor(red: 130 / 255, green: 120 / 255, blue: 108 / 255, alpha: 1)
        case .parchment: return UIColor(red: 126 / 255, green: 104 / 255, blue: 80 / 255, alpha: 1)
        case .eyeGreen: return UIColor(red: 78 / 255, green: 104 / 255, blue: 85 / 255, alpha: 1)
        case .night: return UIColor(red: 135 / 255, green: 130 / 255, blue: 124 / 255, alpha: 1)
        }
    }
}

enum ReaderTheme {
    // Tuned close to official Fanqie Novel reading paper
    static let lightBg = ReaderPaperTheme.day.bg
    static let lightText = ReaderPaperTheme.day.text
    static let lightTextUI = ReaderPaperTheme.day.textUI
    static let lightMuted = ReaderPaperTheme.day.muted
    static let lightMutedUI = ReaderPaperTheme.day.mutedUI
    static let lightSurface = ReaderPaperTheme.day.surface
    static let lightBubbleUI = UIColor(red: 226 / 255, green: 219 / 255, blue: 207 / 255, alpha: 1)

    static let darkBg = ReaderPaperTheme.night.bg
    static let darkText = ReaderPaperTheme.night.text
    static let darkTextUI = ReaderPaperTheme.night.textUI
    static let darkMuted = ReaderPaperTheme.night.muted
    static let darkMutedUI = ReaderPaperTheme.night.mutedUI
    static let darkSurface = ReaderPaperTheme.night.surface
    static let darkBubbleUI = UIColor(red: 44 / 255, green: 45 / 255, blue: 49 / 255, alpha: 1)

    static let accent = Color(red: 240 / 255, green: 112 / 255, blue: 48 / 255)

    static func bg(_ isDark: Bool) -> Color { isDark ? darkBg : lightBg }
    static func text(_ isDark: Bool) -> Color { isDark ? darkText : lightText }
    static func textUI(_ isDark: Bool) -> UIColor { isDark ? darkTextUI : lightTextUI }
    static func muted(_ isDark: Bool) -> Color { isDark ? darkMuted : lightMuted }
    static func mutedUI(_ isDark: Bool) -> UIColor { isDark ? darkMutedUI : lightMutedUI }
    static func surface(_ isDark: Bool) -> Color { isDark ? darkSurface : lightSurface }
    static func bubbleUI(_ isDark: Bool) -> UIColor { isDark ? darkBubbleUI : lightBubbleUI }

    static func formatCount(_ count: Int) -> String {
        if count >= 10000 {
            let w = Double(count) / 10000.0
            return w >= 10 ? String(format: "%.0f万", w) : String(format: "%.1f万", w)
        }
        return "\(count)"
    }
}
