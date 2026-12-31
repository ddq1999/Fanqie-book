import Foundation
import SwiftUI

@MainActor
final class BookshelfStore: ObservableObject {
    @Published private(set) var items: [BookItem] = []
    @Published var toastMessage: String?

    // Global Reader Settings (tuned to match official Fanqie Novel defaults)
    @Published var isDarkMode: Bool {
        didSet { UserDefaults.standard.set(isDarkMode, forKey: "fanqieshell.theme.isDark") }
    }
    @Published var fontOptionRaw: String {
        didSet { UserDefaults.standard.set(fontOptionRaw, forKey: "fanqieshell.reader.fontOption") }
    }
    @Published var fontSize: Double {
        didSet { UserDefaults.standard.set(fontSize, forKey: "fanqieshell.reader.fontSize") }
    }
    @Published var lineSpacing: Double {
        didSet { UserDefaults.standard.set(lineSpacing, forKey: "fanqieshell.reader.lineSpacing") }
    }
    @Published var paragraphSpacing: Double {
        didSet { UserDefaults.standard.set(paragraphSpacing, forKey: "fanqieshell.reader.paraSpacing") }
    }
    @Published var sidePadding: Double {
        didSet { UserDefaults.standard.set(sidePadding, forKey: "fanqieshell.reader.sidePadding") }
    }
    @Published var firstLineIndent: Bool {
        didSet { UserDefaults.standard.set(firstLineIndent, forKey: "fanqieshell.reader.firstLineIndent") }
    }
    @Published var showParagraphComments: Bool {
        didSet { UserDefaults.standard.set(showParagraphComments, forKey: "fanqieshell.reader.showComments") }
    }
    @Published var keepScreenAwake: Bool {
        didSet { UserDefaults.standard.set(keepScreenAwake, forKey: "fanqieshell.reader.keepAwake") }
    }
    @Published var sourceBaseURL: String {
        didSet { UserDefaults.standard.set(sourceBaseURL, forKey: "fanqieshell.source.baseURL") }
    }

    var fontOption: ReaderFontOption {
        get { ReaderFontOption(rawValue: fontOptionRaw) ?? .pingFang }
        set { fontOptionRaw = newValue.rawValue }
    }

    private let storageKey = "fanqieshell.bookshelf.v1"
    private var toastTask: Task<Void, Never>?

    init() {
        let ud = UserDefaults.standard
        if ud.object(forKey: "fanqieshell.theme.isDark") != nil {
            isDarkMode = ud.bool(forKey: "fanqieshell.theme.isDark")
        } else {
            isDarkMode = UITraitCollection.current.userInterfaceStyle == .dark
        }
        fontOptionRaw = ud.string(forKey: "fanqieshell.reader.fontOption") ?? ReaderFontOption.pingFang.rawValue
        let savedFont = ud.double(forKey: "fanqieshell.reader.fontSize")
        fontSize = savedFont > 0 ? savedFont : 18.5
        let savedLine = ud.double(forKey: "fanqieshell.reader.lineSpacing")
        lineSpacing = savedLine > 0 ? savedLine : 8
        let savedPara = ud.double(forKey: "fanqieshell.reader.paraSpacing")
        paragraphSpacing = savedPara > 0 ? savedPara : 18
        let savedPad = ud.double(forKey: "fanqieshell.reader.sidePadding")
        sidePadding = savedPad > 0 ? savedPad : 18
        firstLineIndent = ud.object(forKey: "fanqieshell.reader.firstLineIndent") != nil
            ? ud.bool(forKey: "fanqieshell.reader.firstLineIndent") : true
        showParagraphComments = ud.object(forKey: "fanqieshell.reader.showComments") != nil
            ? ud.bool(forKey: "fanqieshell.reader.showComments") : true
        keepScreenAwake = ud.object(forKey: "fanqieshell.reader.keepAwake") != nil
            ? ud.bool(forKey: "fanqieshell.reader.keepAwake") : true
        let savedBase = ud.string(forKey: "fanqieshell.source.baseURL") ?? ""
        sourceBaseURL = savedBase.isEmpty ? BookSourceClient.defaultBaseURL : savedBase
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

    func book(for bookId: String) -> BookItem? {
        items.first { $0.bookId == bookId }
    }

    func isInShelf(_ bookId: String) -> Bool {
        book(for: bookId)?.inShelf == true
    }

    func updateProgress(
        bookId: String,
        bookName: String,
        author: String,
        category: String,
        coverURL: String,
        itemId: String,
        chapterTitle: String,
        chapterIndex: Int,
        totalChapters: Int,
        markInShelf: Bool? = nil
    ) {
        let now = Date().timeIntervalSince1970
        if let idx = items.firstIndex(where: { $0.bookId == bookId }) {
            var b = items[idx]
            if !bookName.isEmpty { b.bookName = bookName }
            if !author.isEmpty { b.author = author }
            if !category.isEmpty { b.category = category }
            if !coverURL.isEmpty { b.coverURL = coverURL }
            if !itemId.isEmpty { b.itemId = itemId }
            if !chapterTitle.isEmpty { b.chapterTitle = chapterTitle }
            b.chapterIndex = chapterIndex
            if totalChapters > 0 { b.totalChapters = totalChapters }
            b.updatedAt = now
            if let markInShelf { b.inShelf = markInShelf }
            items[idx] = b
        } else {
            items.append(BookItem(
                bookId: bookId,
                bookName: bookName.isEmpty ? "书籍 \(bookId)" : bookName,
                author: author,
                category: category,
                coverURL: coverURL,
                itemId: itemId,
                chapterTitle: chapterTitle,
                chapterIndex: chapterIndex,
                totalChapters: totalChapters > 0 ? totalChapters : nil,
                updatedAt: now,
                inShelf: markInShelf ?? false,
                pinned: false
            ))
        }
        trimAndSave()
    }

    func addOrToggleShelf(from detail: BookSummary) {
        if let idx = items.firstIndex(where: { $0.bookId == detail.bookId }) {
            items[idx].inShelf.toggle()
            if !items[idx].inShelf {
                items[idx].pinned = false
            }
            if !detail.bookName.isEmpty { items[idx].bookName = detail.bookName }
            if !detail.author.isEmpty { items[idx].author = detail.author }
            if !detail.category.isEmpty { items[idx].category = detail.category }
            if !detail.coverURL.isEmpty { items[idx].coverURL = detail.coverURL }
            if detail.chapterCount > 0 { items[idx].totalChapters = detail.chapterCount }
            if items[idx].itemId.isEmpty && !detail.firstChapterItemId.isEmpty {
                items[idx].itemId = detail.firstChapterItemId
            }
            let added = items[idx].inShelf
            save()
            showToast(added ? "已加入书架：\(detail.bookName)" : "已移出书架：\(detail.bookName)")
        } else {
            items.append(BookItem(
                bookId: detail.bookId,
                bookName: detail.bookName,
                author: detail.author,
                category: detail.category,
                coverURL: detail.coverURL,
                itemId: detail.firstChapterItemId,
                chapterTitle: "",
                chapterIndex: nil,
                totalChapters: detail.chapterCount > 0 ? detail.chapterCount : nil,
                updatedAt: Date().timeIntervalSince1970,
                inShelf: true,
                pinned: false
            ))
            trimAndSave()
            showToast("已加入书架：\(detail.bookName)")
        }
    }

    func toggleShelf(bookId: String) {
        guard let idx = items.firstIndex(where: { $0.bookId == bookId }) else { return }
        items[idx].inShelf.toggle()
        if !items[idx].inShelf { items[idx].pinned = false }
        let added = items[idx].inShelf
        let name = items[idx].bookName
        save()
        showToast(added ? "已加入书架：\(name)" : "已移出书架：\(name)")
    }

    func togglePin(bookId: String) {
        guard let idx = items.firstIndex(where: { $0.bookId == bookId }) else { return }
        if !items[idx].inShelf { items[idx].inShelf = true }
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

    func makeBackupFileURL() -> URL? {
        let backup = BookshelfBackup(version: 2, exportedAt: Date().timeIntervalSince1970, items: items)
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

        var rawData: Data?
        var readError: Error?

        // Direct read first (works immediately for asCopy: true URLs), fallback to NSFileCoordinator
        do {
            rawData = try Data(contentsOf: url)
        } catch {
            readError = error
            var coordErr: NSError?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr) { targetURL in
                do {
                    rawData = try Data(contentsOf: targetURL)
                } catch {
                    readError = error
                }
            }
            if let coordErr, rawData == nil {
                readError = coordErr
            }
        }

        guard let data = rawData else {
            showToast("读取失败：\(readError?.localizedDescription ?? "无法访问该文件")")
            return
        }

        // Accept either BookshelfBackup envelope OR plain [BookItem] array
        let decodedItems: [BookItem]?
        let decoder = JSONDecoder()
        if let backup = try? decoder.decode(BookshelfBackup.self, from: data) {
            decodedItems = backup.items
        } else if let direct = try? decoder.decode([BookItem].self, from: data) {
            decodedItems = direct
        } else {
            decodedItems = nil
        }

        guard let incomingList = decodedItems else {
            showToast("导入失败：备份文件格式不兼容")
            return
        }

        var count = 0
        for incoming in incomingList {
            if let idx = items.firstIndex(where: { $0.bookId == incoming.bookId }) {
                var e = items[idx]
                if incoming.inShelf { e.inShelf = true }
                if incoming.pinned { e.pinned = true }
                if incoming.updatedAt > e.updatedAt || e.itemId.isEmpty {
                    if !incoming.itemId.isEmpty { e.itemId = incoming.itemId }
                    if !incoming.chapterTitle.isEmpty { e.chapterTitle = incoming.chapterTitle }
                    if incoming.chapterIndex != nil { e.chapterIndex = incoming.chapterIndex }
                    if let t = incoming.totalChapters, t > 0 { e.totalChapters = t }
                    e.updatedAt = max(e.updatedAt, incoming.updatedAt)
                }
                if e.bookName.hasPrefix("书籍 ") && !incoming.bookName.isEmpty { e.bookName = incoming.bookName }
                if e.author.isEmpty && !incoming.author.isEmpty { e.author = incoming.author }
                if e.category.isEmpty && !incoming.category.isEmpty { e.category = incoming.category }
                if e.coverURL.isEmpty && !incoming.coverURL.isEmpty { e.coverURL = incoming.coverURL }
                items[idx] = e
            } else {
                items.append(incoming)
            }
            count += 1
        }
        trimAndSave()
        showToast("已导入 \(count) 本书籍及阅读进度")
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
