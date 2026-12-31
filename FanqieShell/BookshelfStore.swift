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

    var progressText: String? {
        if let idx = chapterIndex, let total = totalChapters, total > 0 {
            return "第 \(idx + 1) / \(total) 章"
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
    @Published var isBusyFetchingBook = false
    @Published var toastMessage: String?

    // Theme synced directly from fanqiecli.com
    @Published var pageBackgroundColor: Color = Color(red: 250 / 255, green: 248 / 255, blue: 245 / 255)
    @Published var isDarkPage: Bool = false

    private let storageKey = "fanqieshell.bookshelf.v1"
    private var toastTask: Task<Void, Never>?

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

    func syncFromWebHistoryJSON(_ jsonString: String) {
        guard let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([WebHistoryEntry].self, from: data) else {
            return
        }
        var changed = false
        for entry in decoded {
            guard let bookId = entry.book_id, !bookId.isEmpty else { continue }
            let incomingUpdated = (entry.updated_at ?? 0) > 10_000_000_000
                ? (entry.updated_at ?? 0) / 1000.0
                : (entry.updated_at ?? Date().timeIntervalSince1970)
            let incomingName = (entry.book_name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            if let idx = items.firstIndex(where: { $0.bookId == bookId }) {
                var existing = items[idx]
                let shouldUpdateProgress = incomingUpdated >= existing.updatedAt
                    || (existing.itemId.isEmpty && !(entry.item_id ?? "").isEmpty)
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
                if shouldUpdateProgress {
                    if let itemId = entry.item_id, !itemId.isEmpty, existing.itemId != itemId {
                        existing.itemId = itemId; changed = true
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
                    itemId: entry.item_id ?? "",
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
            // Keep up to 200 recent records (shelf books are never evicted)
            let shelf = items.filter { $0.inShelf }
            let others = items.filter { !$0.inShelf }.sorted { $0.updatedAt > $1.updatedAt }.prefix(200)
            items = shelf + others
            save()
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

    func toggleCurrentBookInShelf() {
        guard let bookId = currentRoute.bookId else { return }
        if let idx = items.firstIndex(where: { $0.bookId == bookId }) {
            toggleShelf(bookId: bookId)
            if items[idx].inShelf && items[idx].bookName.hasPrefix("书籍 ") {
                Task { await fetchAndMergeBookDetail(bookId: bookId, addToShelf: true) }
            }
            return
        }
        Task { await fetchAndMergeBookDetail(bookId: bookId, addToShelf: true) }
    }

    func open(url: URL?) {
        guard let url else { return }
        pendingNavigationURL = url
    }

    func fetchAndMergeBookDetail(bookId: String, addToShelf: Bool) async {
        guard !isBusyFetchingBook else { return }
        isBusyFetchingBook = true
        defer { isBusyFetchingBook = false }

        let encoded = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        guard let url = URL(string: "https://api.fanqiecli.com/api/books/\(encoded)") else { return }

        var title = "书籍 \(bookId)"
        var author = ""
        var category = ""
        var cover = ""
        var totalChapters: Int?
        var firstItemId = ""

        if let (data, response) = try? await URLSession.shared.data(from: url),
           let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let root = (json["book"] as? [String: Any]) ?? (json["data"] as? [String: Any]) ?? json
            if let v = (root["book_name"] ?? root["title"] ?? root["name"]) as? String, !v.isEmpty {
                title = v
            }
            if let v = root["author"] as? String { author = v }
            if let v = (root["category"] ?? root["category_name"]) as? String { category = v }
            if let v = (root["cover_url"] ?? root["thumb_url"] ?? root["cover"]) as? String { cover = v }
            if let v = (root["chapter_count"] ?? root["total_chapters"]) as? Int, v > 0 { totalChapters = v }
            if let chapters = (json["chapters"] as? [[String: Any]]) ?? (root["chapters"] as? [[String: Any]]) {
                if totalChapters == nil && !chapters.isEmpty { totalChapters = chapters.count }
                if let first = chapters.first, let fid = first["item_id"] as? String { firstItemId = fid }
            }
            if firstItemId.isEmpty, let fid = root["first_chapter_item_id"] as? String {
                firstItemId = fid
            }
        }

        if let idx = items.firstIndex(where: { $0.bookId == bookId }) {
            var existing = items[idx]
            if !title.hasPrefix("书籍 ") { existing.bookName = title }
            if !author.isEmpty { existing.author = author }
            if !category.isEmpty { existing.category = category }
            if !cover.isEmpty { existing.coverURL = cover }
            if let total = totalChapters { existing.totalChapters = total }
            if existing.itemId.isEmpty && !firstItemId.isEmpty { existing.itemId = firstItemId }
            if addToShelf { existing.inShelf = true }
            existing.updatedAt = max(existing.updatedAt, Date().timeIntervalSince1970)
            items[idx] = existing
        } else {
            let item = BookItem(
                bookId: bookId,
                bookName: title,
                author: author,
                category: category,
                coverURL: cover,
                itemId: currentRoute.itemId ?? firstItemId,
                chapterTitle: "",
                chapterIndex: nil,
                totalChapters: totalChapters,
                updatedAt: Date().timeIntervalSince1970,
                inShelf: addToShelf,
                pinned: false
            )
            items.append(item)
        }
        save()
        if addToShelf {
            showToast("已加入书架：\(title)")
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                self.toastMessage = nil
            }
        }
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
