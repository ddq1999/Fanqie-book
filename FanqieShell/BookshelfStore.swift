import Foundation
import SwiftUI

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
    var updatedAt: TimeInterval
    var inShelf: Bool
    var pinned: Bool

    var id: String { bookId }

    var resolvedCoverURL: URL? {
        Self.resolveURL(coverURL)
    }

    static func resolveURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        if trimmed.hasPrefix("/") {
            return URL(string: "https://api.fanqiecli.com" + trimmed)
        }
        return URL(string: trimmed)
    }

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

    var readURL: URL? {
        let encodedBook = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        if !itemId.isEmpty {
            let encodedItem = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
            return URL(string: "https://fanqiecli.com/book/\(encodedBook)/read/\(encodedItem)")
        }
        return URL(string: "https://fanqiecli.com/book/\(encodedBook)")
    }

    var detailURL: URL? {
        let encodedBook = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        return URL(string: "https://fanqiecli.com/book/\(encodedBook)")
    }
}

struct ParsedRoute: Equatable {
    var path: String
    var bookId: String?
    var itemId: String?

    var isReading: Bool {
        bookId != nil && !(itemId ?? "").isEmpty
    }

    static func parse(_ rawPath: String) -> ParsedRoute {
        let clean = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath
        let parts = clean.split(separator: "/").map(String.init)
        if parts.count >= 2 && parts[0] == "book" {
            let bId = parts[1].removingPercentEncoding ?? parts[1]
            if parts.count >= 4 && parts[2] == "read" {
                let iId = parts[3].removingPercentEncoding ?? parts[3]
                return ParsedRoute(path: clean, bookId: bId, itemId: iId)
            }
            return ParsedRoute(path: clean, bookId: bId, itemId: nil)
        }
        return ParsedRoute(path: clean, bookId: nil, itemId: nil)
    }
}

struct BookshelfBackup: Codable {
    var version: Int = 1
    var exportedAt: TimeInterval
    var items: [BookItem]
    var webHistoryJSON: String?
    var webReaderSettingsJSON: String?
    var webSiteTheme: String?
}

private struct WebHistoryEntry: Decodable {
    let book_id: String?
    let book_name: String?
    let author: String?
    let category: String?
    let cover_url: String?
    let item_id: String?
    let chapter_title: String?
    let chapter_index: Int?
    let total_chapters: Int?
    let updated_at: Double?
}

@MainActor
final class BookshelfStore: ObservableObject {
    @Published private(set) var items: [BookItem] = []
    @Published var currentRoute: ParsedRoute = ParsedRoute(path: "/", bookId: nil, itemId: nil)
    @Published var pendingNavigationURL: URL?
    @Published var pendingWebRestore: BookshelfBackup?
    @Published var refreshSnapshotToken: Int = 0
    @Published var isBusyFetchingBook = false
    @Published var toastMessage: String?

    // Scheme A: Reader overlay auto-hide state
    @Published var readerOverlayVisible: Bool = false

    // Theme synced directly from fanqiecli.com
    @Published var pageBackgroundColor: Color = Color(red: 250 / 255, green: 248 / 255, blue: 245 / 255)
    @Published var isDarkPage: Bool = false

    // Raw web localStorage snapshot for backup/restore
    var lastWebHistoryJSON: String = "[]"
    var lastWebReaderSettingsJSON: String = ""
    var lastWebSiteTheme: String = ""

    private let storageKey = "fanqieshell.bookshelf.v1"
    private var toastTask: Task<Void, Never>?
    private var overlayHideTask: Task<Void, Never>?
    private var activeChapterFetchKey: String?

    init() {
        load()
    }

    var shelfBooks: [BookItem] {
        items
            .filter { $0.inShelf }
            .sorted {
                if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
                return $0.updatedAt > $1.updatedAt
            }
    }

    var recentBooks: [BookItem] {
        items.sorted { $0.updatedAt > $1.updatedAt }
    }

    var currentBook: BookItem? {
        guard let bId = currentRoute.bookId else { return nil }
        return items.first { $0.bookId == bId }
    }

    func requestWebSnapshot() {
        refreshSnapshotToken &+= 1
    }

    func toggleReaderOverlay() {
        if readerOverlayVisible {
            hideReaderOverlay()
        } else {
            showReaderOverlay()
        }
    }

    func showReaderOverlay() {
        overlayHideTask?.cancel()
        withAnimation(.easeOut(duration: 0.22)) {
            readerOverlayVisible = true
        }
        overlayHideTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.22)) {
                self.readerOverlayVisible = false
            }
        }
    }

    func hideReaderOverlay() {
        overlayHideTask?.cancel()
        guard readerOverlayVisible else { return }
        withAnimation(.easeIn(duration: 0.2)) {
            readerOverlayVisible = false
        }
    }

    func applyTheme(red: Double, green: Double, blue: Double, isDark: Bool) {
        let clampedR = min(max(red, 0), 1)
        let clampedG = min(max(green, 0), 1)
        let clampedB = min(max(blue, 0), 1)
        let nextColor = Color(red: clampedR, green: clampedG, blue: clampedB)
        withAnimation(.easeInOut(duration: 0.18)) {
            self.pageBackgroundColor = nextColor
            self.isDarkPage = isDark
        }
    }

    func updateRoute(_ rawPath: String) {
        let parsed = ParsedRoute.parse(rawPath)
        guard parsed != currentRoute else { return }
        let wasReading = currentRoute.isReading
        currentRoute = parsed

        if parsed.isReading && !wasReading {
            hideReaderOverlay()
        } else if !parsed.isReading {
            overlayHideTask?.cancel()
            readerOverlayVisible = false
        }

        if let bookId = parsed.bookId, let itemId = parsed.itemId, !itemId.isEmpty {
            let key = "\(bookId)|\(itemId)"
            if activeChapterFetchKey != key {
                activeChapterFetchKey = key
                Task { await fetchAndMergeBookAndChapter(bookId: bookId, itemId: itemId, addToShelf: nil, silent: true) }
            }
        }
    }

    func syncFromWebHistoryJSON(_ jsonString: String) {
        lastWebHistoryJSON = jsonString
        guard let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([WebHistoryEntry].self, from: data) else {
            return
        }
        var changed = false
        for entry in decoded {
            guard let bookId = entry.book_id, !bookId.isEmpty else { continue }
            let rawTs = entry.updated_at ?? 0
            let incomingUpdated: TimeInterval = rawTs > 10_000_000_000
                ? rawTs / 1000.0
                : (rawTs > 0 ? rawTs : Date().timeIntervalSince1970)
            let incomingName = (entry.book_name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let incomingItemId = entry.item_id ?? ""
            let isLiveBook = (currentRoute.bookId == bookId)
            let liveItemId = isLiveBook ? currentRoute.itemId : nil

            if let idx = items.firstIndex(where: { $0.bookId == bookId }) {
                var existing = items[idx]
                if !incomingName.isEmpty && existing.bookName != incomingName {
                    existing.bookName = incomingName; changed = true
                }
                if let author = entry.author, !author.isEmpty, existing.author != author {
                    existing.author = author; changed = true
                }
                if let category = entry.category, !category.isEmpty, existing.category != category {
                    existing.category = category; changed = true
                }
                if let cover = entry.cover_url, !cover.isEmpty, existing.coverURL != cover {
                    existing.coverURL = cover; changed = true
                }

                let matchesLive = (liveItemId == nil || liveItemId == incomingItemId)
                let newerOrEmpty = incomingUpdated >= existing.updatedAt - 1.0
                    || existing.itemId.isEmpty
                    || (liveItemId != nil && incomingItemId == liveItemId)

                if matchesLive && newerOrEmpty && !incomingItemId.isEmpty {
                    if existing.itemId != incomingItemId {
                        existing.itemId = incomingItemId; changed = true
                    }
                    if let title = entry.chapter_title, !title.isEmpty, existing.chapterTitle != title {
                        existing.chapterTitle = title; changed = true
                    }
                    if let chIdx = entry.chapter_index, existing.chapterIndex != chIdx {
                        existing.chapterIndex = chIdx; changed = true
                    }
                    if let total = entry.total_chapters, total > 0, existing.totalChapters != total {
                        existing.totalChapters = total; changed = true
                    }
                    if incomingUpdated > existing.updatedAt {
                        existing.updatedAt = incomingUpdated; changed = true
                    }
                }
                items[idx] = existing
            } else {
                let newItem = BookItem(
                    bookId: bookId,
                    bookName: incomingName.isEmpty ? "书籍 \(bookId)" : incomingName,
                    author: entry.author ?? "",
                    category: entry.category ?? "",
                    coverURL: entry.cover_url ?? "",
                    itemId: incomingItemId,
                    chapterTitle: entry.chapter_title ?? "",
                    chapterIndex: entry.chapter_index,
                    totalChapters: entry.total_chapters,
                    updatedAt: incomingUpdated,
                    inShelf: false,
                    pinned: false
                )
                items.append(newItem)
                changed = true
            }
        }
        if changed {
            trimAndSave()
        }
    }

    func toggleShelf(bookId: String) {
        guard let idx = items.firstIndex(where: { $0.bookId == bookId }) else { return }
        items[idx].inShelf.toggle()
        if !items[idx].inShelf {
            items[idx].pinned = false
        }
        let name = items[idx].bookName
        let added = items[idx].inShelf
        save()
        showToast(added ? "已加入书架：\(name)" : "已移出书架：\(name)")
    }

    func togglePin(bookId: String) {
        guard let idx = items.firstIndex(where: { $0.bookId == bookId }) else { return }
        if !items[idx].inShelf {
            items[idx].inShelf = true
        }
        items[idx].pinned.toggle()
        save()
    }

    func removeFromShelf(bookId: String) {
        guard let idx = items.firstIndex(where: { $0.bookId == bookId }) else { return }
        let name = items[idx].bookName
        items[idx].inShelf = false
        items[idx].pinned = false
        save()
        showToast("已移出书架：\(name)")
    }

    func deleteRecord(bookId: String) {
        items.removeAll { $0.bookId == bookId }
        save()
    }

    func quickBookmarkCurrentBook() {
        guard let bookId = currentRoute.bookId else { return }
        let liveItemId = currentRoute.itemId
        if let existing = items.first(where: { $0.bookId == bookId }), existing.inShelf {
            if let liveItemId, !liveItemId.isEmpty, existing.itemId != liveItemId {
                Task { await fetchAndMergeBookAndChapter(bookId: bookId, itemId: liveItemId, addToShelf: true, silent: false) }
            } else {
                removeFromShelf(bookId: bookId)
            }
        } else {
            toggleCurrentBookInShelf()
        }
    }

    func toggleCurrentBookInShelf() {
        guard let bookId = currentRoute.bookId else { return }
        let liveItemId = currentRoute.itemId
        if let idx = items.firstIndex(where: { $0.bookId == bookId }) {
            let currentlyInShelf = items[idx].inShelf
            if currentlyInShelf {
                removeFromShelf(bookId: bookId)
            } else {
                items[idx].inShelf = true
                save()
                if let liveItemId, !liveItemId.isEmpty {
                    Task { await fetchAndMergeBookAndChapter(bookId: bookId, itemId: liveItemId, addToShelf: true, silent: false) }
                } else if items[idx].bookName.hasPrefix("书籍 ") || items[idx].coverURL.isEmpty {
                    Task { await fetchAndMergeBookAndChapter(bookId: bookId, itemId: nil, addToShelf: true, silent: false) }
                } else {
                    showToast("已加入书架：\(items[idx].bookName)")
                }
            }
            return
        }
        Task { await fetchAndMergeBookAndChapter(bookId: bookId, itemId: liveItemId, addToShelf: true, silent: false) }
    }

    func syncCurrentBookToLiveChapter() {
        guard let bookId = currentRoute.bookId, let itemId = currentRoute.itemId, !itemId.isEmpty else { return }
        Task { await fetchAndMergeBookAndChapter(bookId: bookId, itemId: itemId, addToShelf: nil, silent: false) }
    }

    func open(url: URL?) {
        guard let url else { return }
        pendingNavigationURL = url
    }

    func fetchAndMergeBookAndChapter(bookId: String, itemId: String?, addToShelf: Bool?, silent: Bool) async {
        if !silent {
            isBusyFetchingBook = true
        }
        defer {
            if !silent {
                isBusyFetchingBook = false
            }
        }

        let encodedBook = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        let detailURL = URL(string: "https://api.fanqiecli.com/api/books/\(encodedBook)")
        let chapterURL: URL? = {
            guard let itemId, !itemId.isEmpty else { return nil }
            let encodedItem = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
            return URL(string: "https://api.fanqiecli.com/api/books/\(encodedBook)/chapters/\(encodedItem)")
        }()

        var bookName: String?
        var author: String?
        var category: String?
        var coverURL: String?
        var totalChapters: Int?
        var firstItemId: String?

        var chapterTitle: String?
        var chapterIndex: Int?

        if let detailURL,
           let (data, response) = try? await URLSession.shared.data(from: detailURL),
           let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let root = (json["book"] as? [String: Any]) ?? (json["data"] as? [String: Any]) ?? json
            if let v = (root["book_name"] ?? root["title"] ?? root["name"]) as? String, !v.isEmpty { bookName = v }
            if let v = root["author"] as? String, !v.isEmpty { author = v }
            if let v = (root["category"] ?? root["category_name"]) as? String, !v.isEmpty { category = v }
            if let v = (root["cover_url"] ?? root["thumb_url"] ?? root["cover"]) as? String, !v.isEmpty { coverURL = v }
            if let v = (root["chapter_count"] ?? root["total_chapters"]) as? Int, v > 0 { totalChapters = v }
            if let fid = root["first_chapter_item_id"] as? String, !fid.isEmpty { firstItemId = fid }
        }

        if let chapterURL,
           let (data, response) = try? await URLSession.shared.data(from: chapterURL),
           let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let v = json["title"] as? String, !v.isEmpty { chapterTitle = v }
            if let v = json["chapter_index"] as? Int { chapterIndex = v }
            if let v = json["total_chapters"] as? Int, v > 0 { totalChapters = v }
            if bookName == nil, let v = json["book_name"] as? String, !v.isEmpty { bookName = v }
        }

        let now = Date().timeIntervalSince1970
        let finalTitle: String
        if let idx = items.firstIndex(where: { $0.bookId == bookId }) {
            var existing = items[idx]
            if let bookName { existing.bookName = bookName }
            if let author { existing.author = author }
            if let category { existing.category = category }
            if let coverURL { existing.coverURL = coverURL }
            if let totalChapters, totalChapters > 0 { existing.totalChapters = totalChapters }

            if let itemId, !itemId.isEmpty {
                existing.itemId = itemId
                if let chapterTitle { existing.chapterTitle = chapterTitle }
                if let chapterIndex { existing.chapterIndex = chapterIndex }
                existing.updatedAt = now
            } else if existing.itemId.isEmpty, let firstItemId {
                existing.itemId = firstItemId
            }

            if let addToShelf {
                existing.inShelf = addToShelf
            }
            items[idx] = existing
            finalTitle = existing.bookName
        } else {
            let resolvedItemId = (itemId?.isEmpty == false ? itemId! : (firstItemId ?? ""))
            let resolvedName = bookName ?? "书籍 \(bookId)"
            let newItem = BookItem(
                bookId: bookId,
                bookName: resolvedName,
                author: author ?? "",
                category: category ?? "",
                coverURL: coverURL ?? "",
                itemId: resolvedItemId,
                chapterTitle: chapterTitle ?? "",
                chapterIndex: chapterIndex,
                totalChapters: totalChapters,
                updatedAt: now,
                inShelf: addToShelf ?? false,
                pinned: false
            )
            items.append(newItem)
            finalTitle = resolvedName
        }

        trimAndSave()
        if !silent {
            if addToShelf == true {
                if let chIdx = chapterIndex {
                    showToast("已保存：\(finalTitle)（第\(chIdx + 1)章）")
                } else {
                    showToast("已加入书架：\(finalTitle)")
                }
            } else if let chIdx = chapterIndex {
                showToast("已更新进度到第 \(chIdx + 1) 章")
            }
        }
    }

    // MARK: - Backup & Restore (survives re-signing / new Bundle ID / reinstall)

    func makeBackupFileURL() -> URL? {
        let backup = BookshelfBackup(
            version: 1,
            exportedAt: Date().timeIntervalSince1970,
            items: items,
            webHistoryJSON: lastWebHistoryJSON,
            webReaderSettingsJSON: lastWebReaderSettingsJSON.isEmpty ? nil : lastWebReaderSettingsJSON,
            webSiteTheme: lastWebSiteTheme.isEmpty ? nil : lastWebSiteTheme
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(backup) else { return nil }
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fanqie-bookshelf-\(df.string(from: Date())).json")
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            showToast("导出失败：\(error.localizedDescription)")
            return nil
        }
    }

    func importBackup(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let backup = try? JSONDecoder().decode(BookshelfBackup.self, from: data) else {
            showToast("导入失败：备份文件格式不正确")
            return
        }

        var mergedCount = 0
        for incoming in backup.items {
            if let idx = items.firstIndex(where: { $0.bookId == incoming.bookId }) {
                var existing = items[idx]
                if incoming.inShelf { existing.inShelf = true }
                if incoming.pinned { existing.pinned = true }
                if incoming.updatedAt > existing.updatedAt || existing.itemId.isEmpty {
                    if !incoming.itemId.isEmpty { existing.itemId = incoming.itemId }
                    if !incoming.chapterTitle.isEmpty { existing.chapterTitle = incoming.chapterTitle }
                    if incoming.chapterIndex != nil { existing.chapterIndex = incoming.chapterIndex }
                    if let t = incoming.totalChapters, t > 0 { existing.totalChapters = t }
                    existing.updatedAt = max(existing.updatedAt, incoming.updatedAt)
                }
                if existing.bookName.hasPrefix("书籍 ") && !incoming.bookName.isEmpty {
                    existing.bookName = incoming.bookName
                }
                if existing.author.isEmpty && !incoming.author.isEmpty { existing.author = incoming.author }
                if existing.category.isEmpty && !incoming.category.isEmpty { existing.category = incoming.category }
                if existing.coverURL.isEmpty && !incoming.coverURL.isEmpty { existing.coverURL = incoming.coverURL }
                items[idx] = existing
            } else {
                items.append(incoming)
            }
            mergedCount += 1
        }
        trimAndSave()

        pendingWebRestore = buildMergedWebRestore(from: backup)
        showToast("已导入 \(mergedCount) 本书籍及阅读进度")
    }

    private func buildMergedWebRestore(from backup: BookshelfBackup) -> BookshelfBackup {
        let top12 = items
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(12)
            .map { b -> [String: Any] in
                var dict: [String: Any] = [
                    "book_id": b.bookId,
                    "book_name": b.bookName,
                    "author": b.author,
                    "category": b.category,
                    "cover_url": b.coverURL,
                    "item_id": b.itemId,
                    "chapter_title": b.chapterTitle,
                    "total_chapters": b.totalChapters ?? 0,
                    "updated_at": Int64(b.updatedAt * 1000)
                ]
                if let ci = b.chapterIndex {
                    dict["chapter_index"] = ci
                }
                return dict
            }
        let historyData = try? JSONSerialization.data(withJSONObject: top12)
        let mergedHistoryJSON = historyData.flatMap { String(data: $0, encoding: .utf8) } ?? backup.webHistoryJSON
        return BookshelfBackup(
            version: 1,
            exportedAt: Date().timeIntervalSince1970,
            items: items,
            webHistoryJSON: mergedHistoryJSON,
            webReaderSettingsJSON: backup.webReaderSettingsJSON,
            webSiteTheme: backup.webSiteTheme
        )
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_100_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                self.toastMessage = nil
            }
        }
    }

    private func trimAndSave() {
        let shelf = items.filter { $0.inShelf }
        let others = items.filter { !$0.inShelf }.sorted { $0.updatedAt > $1.updatedAt }.prefix(200)
        items = shelf + others
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([BookItem].self, from: data) else {
            return
        }
        items = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
