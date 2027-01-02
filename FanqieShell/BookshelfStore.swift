import Foundation
import SwiftUI

@MainActor
final class BookshelfStore: ObservableObject {
    @Published private(set) var items: [BookItem] = []
    @Published private(set) var sources: [BookSourceItem] = []
    @Published private(set) var activeSourceId: String = BookSourceItem.builtInId
    @Published private(set) var checkingSourceIds: Set<String> = []
    @Published private(set) var isCheckingAllSources: Bool = false
    @Published private(set) var sourceRevision: Int = 0
    @Published private(set) var searchHistory: [String] = []
    @Published var toastMessage: String?

    private var isSyncingTheme = false

    // Global Reader Settings (tuned to match official Fanqie Novel defaults)
    @Published var isDarkMode: Bool {
        didSet {
            UserDefaults.standard.set(isDarkMode, forKey: "fanqieshell.theme.isDark")
            guard !isSyncingTheme else { return }
            isSyncingTheme = true
            if isDarkMode {
                paperThemeRaw = ReaderPaperTheme.night.rawValue
            } else if paperTheme == .night {
                paperThemeRaw = lastLightPaperThemeRaw
            }
            isSyncingTheme = false
        }
    }
    @Published var paperThemeRaw: String {
        didSet {
            UserDefaults.standard.set(paperThemeRaw, forKey: "fanqieshell.reader.paperTheme")
            let theme = ReaderPaperTheme(rawValue: paperThemeRaw) ?? .day
            if !theme.isDark {
                lastLightPaperThemeRaw = theme.rawValue
                UserDefaults.standard.set(lastLightPaperThemeRaw, forKey: "fanqieshell.reader.lastLightTheme")
            }
            guard !isSyncingTheme else { return }
            isSyncingTheme = true
            if isDarkMode != theme.isDark {
                isDarkMode = theme.isDark
            }
            isSyncingTheme = false
        }
    }
    private var lastLightPaperThemeRaw: String = ReaderPaperTheme.day.rawValue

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
    @Published var showReaderStatusBar: Bool {
        didSet { UserDefaults.standard.set(showReaderStatusBar, forKey: "fanqieshell.reader.showStatusBar") }
    }
    @Published var readerCloseStyleRaw: String {
        didSet { UserDefaults.standard.set(readerCloseStyleRaw, forKey: "fanqieshell.reader.closeStyle") }
    }
    @Published var followSystemBrightness: Bool {
        didSet { UserDefaults.standard.set(followSystemBrightness, forKey: "fanqieshell.reader.followBrightness") }
    }
    @Published var readerBrightness: Double {
        didSet { UserDefaults.standard.set(readerBrightness, forKey: "fanqieshell.reader.brightness") }
    }
    @Published var sourceBaseURL: String {
        didSet { UserDefaults.standard.set(sourceBaseURL, forKey: "fanqieshell.source.baseURL") }
    }

    var paperTheme: ReaderPaperTheme {
        get { ReaderPaperTheme(rawValue: paperThemeRaw) ?? (isDarkMode ? .night : .day) }
        set { paperThemeRaw = newValue.rawValue }
    }

    var readerCloseStyle: ReaderCloseStyle {
        get { ReaderCloseStyle(rawValue: readerCloseStyleRaw) ?? .book3D }
        set { readerCloseStyleRaw = newValue.rawValue }
    }

    var fontOption: ReaderFontOption {
        get { ReaderFontOption(rawValue: fontOptionRaw) ?? .pingFang }
        set { fontOptionRaw = newValue.rawValue }
    }

    var activeSource: BookSourceItem {
        if let found = sources.first(where: { $0.id == activeSourceId && $0.isEnabled }) {
            return found
        }
        if let firstEnabled = sources.first(where: { $0.isEnabled }) {
            return firstEnabled
        }
        return sources.first ?? .builtInDefault()
    }

    private let storageKey = "fanqieshell.bookshelf.v1"
    private let sourcesStorageKey = "fanqieshell.sources.v1"
    private let activeSourceIdKey = "fanqieshell.sources.activeId"
    private let searchHistoryKey = "fanqieshell.search.history.v1"
    private var toastTask: Task<Void, Never>?
    private var saveDebounceTask: Task<Void, Never>?
    /// Non-published live intra-chapter offsets so reading scroll triggers ZERO SwiftUI redraws!
    private var liveBlockOffsets: [String: (itemId: String, offset: Int)] = [:]
    /// Non-published global screen rects of visible bookshelf covers keyed by `BookItem.compositeKey`.
    var shelfCoverFrames: [String: CGRect] = [:]
    var isShelfTabVisible: Bool = true

    init() {
        let ud = UserDefaults.standard
        let initialDark: Bool
        if ud.object(forKey: "fanqieshell.theme.isDark") != nil {
            initialDark = ud.bool(forKey: "fanqieshell.theme.isDark")
        } else {
            initialDark = UITraitCollection.current.userInterfaceStyle == .dark
        }
        isDarkMode = initialDark

        let savedLight = ud.string(forKey: "fanqieshell.reader.lastLightTheme")
        if let savedLight, let t = ReaderPaperTheme(rawValue: savedLight), !t.isDark {
            lastLightPaperThemeRaw = t.rawValue
        } else {
            lastLightPaperThemeRaw = ReaderPaperTheme.day.rawValue
        }

        if let savedPaper = ud.string(forKey: "fanqieshell.reader.paperTheme"),
           let parsedPaper = ReaderPaperTheme(rawValue: savedPaper) {
            if initialDark {
                paperThemeRaw = ReaderPaperTheme.night.rawValue
            } else {
                paperThemeRaw = parsedPaper.isDark ? lastLightPaperThemeRaw : parsedPaper.rawValue
            }
        } else {
            paperThemeRaw = initialDark ? ReaderPaperTheme.night.rawValue : lastLightPaperThemeRaw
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
        showReaderStatusBar = ud.object(forKey: "fanqieshell.reader.showStatusBar") != nil
            ? ud.bool(forKey: "fanqieshell.reader.showStatusBar") : true
        readerCloseStyleRaw = ud.string(forKey: "fanqieshell.reader.closeStyle") ?? ReaderCloseStyle.book3D.rawValue
        followSystemBrightness = ud.object(forKey: "fanqieshell.reader.followBrightness") != nil
            ? ud.bool(forKey: "fanqieshell.reader.followBrightness") : true
        let savedBrightness = ud.double(forKey: "fanqieshell.reader.brightness")
        readerBrightness = savedBrightness > 0 ? min(max(savedBrightness, 0.05), 1.0) : 0.5
        let savedBase = ud.string(forKey: "fanqieshell.source.baseURL") ?? ""
        sourceBaseURL = savedBase.isEmpty ? BookSourceClient.defaultBaseURL : savedBase
        searchHistory = ud.stringArray(forKey: searchHistoryKey) ?? []
        load()
        loadSources(legacyBaseURL: savedBase)
    }

    // MARK: - Search History

    func recordSearchQuery(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchHistory.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        searchHistory.insert(q, at: 0)
        if searchHistory.count > 12 {
            searchHistory = Array(searchHistory.prefix(12))
        }
        UserDefaults.standard.set(searchHistory, forKey: searchHistoryKey)
    }

    func removeSearchQuery(_ q: String) {
        searchHistory.removeAll { $0 == q }
        UserDefaults.standard.set(searchHistory, forKey: searchHistoryKey)
    }

    func clearSearchHistory() {
        searchHistory.removeAll()
        UserDefaults.standard.removeObject(forKey: searchHistoryKey)
    }

    // MARK: - Bookshelf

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

    private func indexOfBook(bookId: String, sourceKind: BookSourceKind?) -> Int? {
        if let kind = sourceKind {
            return items.firstIndex { $0.bookId == bookId && $0.effectiveSourceKind == kind }
        }
        return items.firstIndex { $0.bookId == bookId }
    }

    func book(for bookId: String, sourceKind: BookSourceKind? = nil) -> BookItem? {
        guard let idx = indexOfBook(bookId: bookId, sourceKind: sourceKind) else { return nil }
        return items[idx]
    }

    func isInShelf(_ bookId: String, sourceKind: BookSourceKind? = nil) -> Bool {
        book(for: bookId, sourceKind: sourceKind)?.inShelf == true
    }

    func savedBlockOffset(for bookId: String, sourceKind: BookSourceKind, itemId: String) -> Int {
        let key = BookItem.makeCompositeKey(bookId: bookId, sourceKind: sourceKind)
        if let live = liveBlockOffsets[key], live.itemId == itemId {
            return live.offset
        }
        if let b = book(for: bookId, sourceKind: sourceKind), b.itemId == itemId {
            return b.blockOffset ?? 0
        }
        return 0
    }

    /// Updates intra-chapter paragraph offset WITHOUT firing `@Published` / `objectWillChange` while reading!
    func recordLiveBlockOffset(bookId: String, sourceKind: BookSourceKind, itemId: String, blockOffset: Int) {
        let key = BookItem.makeCompositeKey(bookId: bookId, sourceKind: sourceKind)
        let clamped = max(0, blockOffset)
        if let prev = liveBlockOffsets[key], prev.itemId == itemId, prev.offset == clamped {
            return
        }
        liveBlockOffsets[key] = (itemId, clamped)
        scheduleDebouncedSave()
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
        blockOffset: Int? = nil,
        markInShelf: Bool? = nil,
        immediate: Bool = false,
        sourceKind: BookSourceKind = .fanqieAPI
    ) {
        let now = Date().timeIntervalSince1970
        if let idx = indexOfBook(bookId: bookId, sourceKind: sourceKind) {
            var b = items[idx]
            let chapterChanged = !itemId.isEmpty && b.itemId != itemId
            if !bookName.isEmpty { b.bookName = bookName }
            if !author.isEmpty { b.author = author }
            if !category.isEmpty { b.category = category }
            if !coverURL.isEmpty { b.coverURL = coverURL }
            if !itemId.isEmpty { b.itemId = itemId }
            if !chapterTitle.isEmpty { b.chapterTitle = chapterTitle }
            b.chapterIndex = chapterIndex
            if totalChapters > 0 { b.totalChapters = totalChapters }
            if let blockOffset {
                b.blockOffset = max(0, blockOffset)
                liveBlockOffsets[b.compositeKey] = (b.itemId, max(0, blockOffset))
            } else if chapterChanged {
                b.blockOffset = 0
                liveBlockOffsets[b.compositeKey] = (b.itemId, 0)
            }
            b.updatedAt = now
            b.sourceKind = sourceKind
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
                blockOffset: blockOffset.map { max(0, $0) },
                updatedAt: now,
                inShelf: markInShelf ?? false,
                pinned: false,
                sourceKind: sourceKind
            ))
        }
        if immediate || markInShelf != nil {
            trimAndSave(immediate: true)
        } else {
            trimAndSave(immediate: false)
        }
    }

    func addOrToggleShelf(from detail: BookSummary) {
        if let idx = indexOfBook(bookId: detail.bookId, sourceKind: detail.sourceKind) {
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
            items[idx].sourceKind = detail.sourceKind
            let added = items[idx].inShelf
            saveImmediate()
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
                pinned: false,
                sourceKind: detail.sourceKind
            ))
            trimAndSave(immediate: true)
            showToast("已加入书架：\(detail.bookName)")
        }
    }

    func toggleShelf(bookId: String, sourceKind: BookSourceKind? = nil) {
        guard let idx = indexOfBook(bookId: bookId, sourceKind: sourceKind) else { return }
        items[idx].inShelf.toggle()
        if !items[idx].inShelf { items[idx].pinned = false }
        let added = items[idx].inShelf
        let name = items[idx].bookName
        saveImmediate()
        showToast(added ? "已加入书架：\(name)" : "已移出书架：\(name)")
    }

    func togglePin(bookId: String, sourceKind: BookSourceKind? = nil) {
        guard let idx = indexOfBook(bookId: bookId, sourceKind: sourceKind) else { return }
        if !items[idx].inShelf { items[idx].inShelf = true }
        items[idx].pinned.toggle()
        saveImmediate()
    }

    func removeFromShelf(bookId: String, sourceKind: BookSourceKind? = nil) {
        guard let idx = indexOfBook(bookId: bookId, sourceKind: sourceKind) else { return }
        let name = items[idx].bookName
        items[idx].inShelf = false
        items[idx].pinned = false
        saveImmediate()
        showToast("已移出书架：\(name)")
    }

    func deleteRecord(bookId: String, sourceKind: BookSourceKind? = nil) {
        if let kind = sourceKind {
            items.removeAll { $0.bookId == bookId && $0.effectiveSourceKind == kind }
        } else {
            items.removeAll { $0.bookId == bookId }
        }
        saveImmediate()
    }

    // MARK: - Book Source Management

    var enabledSources: [BookSourceItem] {
        sources.filter { $0.isEnabled }
    }

    var disabledSources: [BookSourceItem] {
        sources.filter { !$0.isEnabled }
    }

    func source(withId id: String) -> BookSourceItem? {
        sources.first { $0.id == id }
    }

    func hasDuplicateBaseURL(_ raw: String, excludingId: String? = nil) -> BookSourceItem? {
        let target = BookSourceItem.normalizeURL(raw).lowercased()
        guard !target.isEmpty else { return nil }
        return sources.first {
            $0.id != excludingId && $0.normalizedBaseURL.lowercased() == target
        }
    }

    func activateSource(_ id: String, silent: Bool = false) {
        guard let target = sources.first(where: { $0.id == id }) else { return }
        guard target.isEnabled else {
            if !silent {
                showToast("请先启用「\(target.name)」后再切换")
            }
            return
        }
        guard activeSourceId != target.id else { return }
        activeSourceId = target.id
        syncActiveSourceToClient(bumpRevision: true)
        saveSources()
        if !silent {
            showToast("已切换书源：\(target.name)")
        }
    }

    @discardableResult
    func addSource(
        name: String,
        baseURL: String,
        note: String,
        customHeaders: [String: String]?,
        activateImmediately: Bool,
        checkResult: SourceCheckResult? = nil
    ) -> BookSourceItem? {
        let normalized = BookSourceItem.normalizeURL(baseURL)
        guard BookSourceItem.isValidBaseURL(normalized) else {
            showToast("请输入有效的书源地址")
            return nil
        }

        let cleanHeaders = BookSourceClient.sanitizeHeaders(customHeaders)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName: String
        if trimmedName.isEmpty {
            finalName = URL(string: normalized)?.host ?? "自定义书源"
        } else {
            finalName = trimmedName
        }

        let item = BookSourceItem(
            id: UUID().uuidString,
            name: finalName,
            baseURL: normalized,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            isEnabled: true,
            isBuiltIn: false,
            customHeaders: cleanHeaders.isEmpty ? nil : cleanHeaders,
            lastCheckOK: checkResult?.ok,
            lastLatencyMs: checkResult?.latencyMs,
            lastCheckMessage: checkResult?.message,
            lastCheckedAt: checkResult?.checkedAt,
            createdAt: Date().timeIntervalSince1970
        )

        sources.append(item)
        if activateImmediately {
            activeSourceId = item.id
            syncActiveSourceToClient(bumpRevision: true)
            showToast("已添加并切换至：\(item.name)")
        } else {
            showToast("已添加书源：\(item.name)")
        }
        saveSources()
        return item
    }

    func updateSource(
        id: String,
        name: String,
        baseURL: String,
        note: String,
        customHeaders: [String: String]?,
        activateAfterSave: Bool = false,
        checkResult: SourceCheckResult? = nil
    ) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        let normalized = BookSourceItem.normalizeURL(baseURL)
        guard BookSourceItem.isValidBaseURL(normalized) else {
            showToast("请输入有效的书源地址")
            return
        }

        let urlChanged = sources[idx].normalizedBaseURL != normalized
        let cleanHeaders = BookSourceClient.sanitizeHeaders(customHeaders)
        let headersChanged = BookSourceClient.sanitizeHeaders(sources[idx].customHeaders) != cleanHeaders

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        sources[idx].name = trimmedName.isEmpty ? (URL(string: normalized)?.host ?? sources[idx].name) : trimmedName
        sources[idx].baseURL = normalized
        sources[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        sources[idx].customHeaders = cleanHeaders.isEmpty ? nil : cleanHeaders

        if let checkResult {
            sources[idx].lastCheckOK = checkResult.ok
            sources[idx].lastLatencyMs = checkResult.latencyMs
            sources[idx].lastCheckMessage = checkResult.message
            sources[idx].lastCheckedAt = checkResult.checkedAt
        } else if urlChanged || headersChanged {
            sources[idx].lastCheckOK = nil
            sources[idx].lastLatencyMs = nil
            sources[idx].lastCheckMessage = nil
            sources[idx].lastCheckedAt = nil
        }

        var switched = false
        if activateAfterSave && sources[idx].isEnabled && activeSourceId != id {
            activeSourceId = id
            switched = true
        }

        if activeSourceId == id || switched {
            syncActiveSourceToClient(bumpRevision: urlChanged || headersChanged || switched)
        }
        saveSources()
        showToast(switched ? "已保存并切换至：\(sources[idx].name)" : "已保存书源配置")
    }

    func toggleSourceEnabled(_ id: String) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        let currentlyEnabled = sources[idx].isEnabled
        if currentlyEnabled {
            let enabledCount = sources.filter { $0.isEnabled }.count
            guard enabledCount > 1 else {
                showToast("至少需要保留一个启用中的书源")
                return
            }
            sources[idx].isEnabled = false
            let disabledName = sources[idx].name
            if activeSourceId == id, let fallback = sources.first(where: { $0.isEnabled }) {
                activeSourceId = fallback.id
                syncActiveSourceToClient(bumpRevision: true)
                showToast("已禁用「\(disabledName)」，已切换至「\(fallback.name)」")
            } else {
                showToast("已禁用书源：\(disabledName)")
            }
        } else {
            sources[idx].isEnabled = true
            showToast("已启用书源：\(sources[idx].name)")
        }
        saveSources()
    }

    func deleteSource(_ id: String) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        let target = sources[idx]
        guard !target.isBuiltIn else {
            showToast("内置书源不支持删除，可禁用或恢复默认")
            return
        }
        sources.remove(at: idx)
        if activeSourceId == id {
            ensureValidActiveSource(bumpRevision: true)
            showToast("已删除「\(target.name)」，已切换至「\(activeSource.name)」")
        } else {
            showToast("已删除书源：\(target.name)")
        }
        saveSources()
    }

    func duplicateSource(_ id: String) {
        guard let target = sources.first(where: { $0.id == id }) else { return }
        var copy = target
        copy.id = UUID().uuidString
        copy.name = "\(target.name) 副本"
        copy.isBuiltIn = false
        copy.isEnabled = true
        copy.createdAt = Date().timeIntervalSince1970
        if let idx = sources.firstIndex(where: { $0.id == id }) {
            sources.insert(copy, at: idx + 1)
        } else {
            sources.append(copy)
        }
        saveSources()
        showToast("已复制副本：\(copy.name)")
    }

    func pinSourceToTop(_ id: String) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        let item = sources.remove(at: idx)
        sources.insert(item, at: 0)
        saveSources()
        showToast("已置顶：\(item.name)")
    }

    func moveEnabledSources(from offsets: IndexSet, to destination: Int) {
        var enabled = enabledSources
        let disabled = disabledSources
        enabled.move(fromOffsets: offsets, toOffset: destination)
        sources = enabled + disabled
        saveSources()
    }

    func resetBuiltInSource() {
        let fqDef = BookSourceItem.builtInDefault()
        if let idx = sources.firstIndex(where: { $0.id == BookSourceItem.builtInId }) {
            sources[idx] = fqDef
        } else {
            sources.insert(fqDef, at: 0)
        }
        let qmDef = BookSourceItem.qimaoBuiltInDefault()
        if let idx = sources.firstIndex(where: { $0.id == BookSourceItem.qimaoBuiltInId }) {
            sources[idx] = qmDef
        } else {
            sources.insert(qmDef, at: min(1, sources.count))
        }
        activeSourceId = fqDef.id
        syncActiveSourceToClient(bumpRevision: true)
        saveSources()
        showToast("已恢复内置番茄与七猫默认书源")
    }

    func checkSource(_ id: String) async {
        guard let target = sources.first(where: { $0.id == id }) else { return }
        guard !checkingSourceIds.contains(id) else { return }
        checkingSourceIds.insert(id)
        defer { checkingSourceIds.remove(id) }

        let result = await BookSourceClient.shared.testSource(
            baseURL: target.normalizedBaseURL,
            customHeaders: target.customHeaders,
            kind: target.kind
        )
        if let idx = sources.firstIndex(where: { $0.id == id }) {
            sources[idx].lastCheckOK = result.ok
            sources[idx].lastLatencyMs = result.latencyMs
            sources[idx].lastCheckMessage = result.message
            sources[idx].lastCheckedAt = result.checkedAt
            saveSources()
        }
        if result.ok, let ms = result.latencyMs {
            showToast("\(target.name)：正常（\(ms) ms）")
        } else {
            showToast("\(target.name)：\(result.message)")
        }
    }

    func checkAllEnabledSources() async {
        let targets = enabledSources
        guard !targets.isEmpty, !isCheckingAllSources else { return }
        isCheckingAllSources = true
        for t in targets { checkingSourceIds.insert(t.id) }
        defer {
            isCheckingAllSources = false
            for t in targets { checkingSourceIds.remove(t.id) }
        }

        var okCount = 0
        await withTaskGroup(of: (String, SourceCheckResult).self) { group in
            for t in targets {
                let id = t.id
                let base = t.normalizedBaseURL
                let headers = t.customHeaders
                let kind = t.kind
                group.addTask {
                    let res = await BookSourceClient.shared.testSource(baseURL: base, customHeaders: headers, kind: kind)
                    return (id, res)
                }
            }
            for await (id, res) in group {
                checkingSourceIds.remove(id)
                if let idx = sources.firstIndex(where: { $0.id == id }) {
                    sources[idx].lastCheckOK = res.ok
                    sources[idx].lastLatencyMs = res.latencyMs
                    sources[idx].lastCheckMessage = res.message
                    sources[idx].lastCheckedAt = res.checkedAt
                }
                if res.ok { okCount += 1 }
            }
        }
        saveSources()
        showToast("测速完成：\(okCount)/\(targets.count) 个书源可用")
    }

    // MARK: - Backup / Export / Import

    func makeBackupFileURL() -> URL? {
        let backup = BookshelfBackup(
            version: 3,
            exportedAt: Date().timeIntervalSince1970,
            items: items,
            sources: sources,
            activeSourceId: activeSourceId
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

    func makeSourcesBackupFileURL() -> URL? {
        let payload = BookSourceExportFile(
            version: 1,
            exportedAt: Date().timeIntervalSince1970,
            sources: sources
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fanqie-sources-\(df.string(from: Date())).json")
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            showToast("导出失败：\(error.localizedDescription)")
            return nil
        }
    }

    func importJSONSmartly(from url: URL) {
        let (rawData, err) = readFileDataWithError(from: url)
        guard let data = rawData else {
            showToast("读取失败：\(err ?? "无法访问该文件")")
            return
        }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if obj["sources"] != nil && obj["items"] == nil {
                importSources(data: data)
                return
            }
        } else if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let first = arr.first,
                  first["baseURL"] != nil && first["bookId"] == nil {
            importSources(data: data)
            return
        }
        importBackup(data: data)
    }

    func importSources(from url: URL) {
        let (rawData, err) = readFileDataWithError(from: url)
        guard let data = rawData else {
            showToast("读取失败：\(err ?? "无法访问该文件")")
            return
        }
        importSources(data: data)
    }

    private func importSources(data: Data) {
        let decoder = JSONDecoder()
        let incoming: [BookSourceItem]?
        if let file = try? decoder.decode(BookSourceExportFile.self, from: data) {
            incoming = file.sources
        } else if let backup = try? decoder.decode(BookshelfBackup.self, from: data), let list = backup.sources {
            incoming = list
        } else if let direct = try? decoder.decode([BookSourceItem].self, from: data) {
            incoming = direct
        } else {
            incoming = nil
        }

        guard let list = incoming else {
            showToast("导入失败：书源 JSON 格式不兼容")
            return
        }

        let (added, updated) = mergeSources(list)
        ensureValidActiveSource(bumpRevision: false)
        saveSources()
        if added == 0 && updated == 0 {
            showToast("未发现有效的新书源")
        } else {
            showToast("已导入：新增 \(added) 个，更新 \(updated) 个")
        }
    }

    func importBackup(from url: URL) {
        let (rawData, err) = readFileDataWithError(from: url)
        guard let data = rawData else {
            showToast("读取失败：\(err ?? "无法访问该文件")")
            return
        }
        importBackup(data: data)
    }

    private func importBackup(data: Data) {
        let decodedItems: [BookItem]?
        var importedSourcesCount = 0
        let decoder = JSONDecoder()
        if let backup = try? decoder.decode(BookshelfBackup.self, from: data) {
            decodedItems = backup.items
            if let bundledSources = backup.sources, !bundledSources.isEmpty {
                let (added, updated) = mergeSources(bundledSources)
                importedSourcesCount = added + updated
                if importedSourcesCount > 0 {
                    ensureValidActiveSource(bumpRevision: false)
                    saveSources()
                }
            }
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
            if let idx = indexOfBook(bookId: incoming.bookId, sourceKind: incoming.effectiveSourceKind) {
                var e = items[idx]
                if incoming.inShelf { e.inShelf = true }
                if incoming.pinned { e.pinned = true }
                if incoming.updatedAt > e.updatedAt || e.itemId.isEmpty {
                    if !incoming.itemId.isEmpty { e.itemId = incoming.itemId }
                    if !incoming.chapterTitle.isEmpty { e.chapterTitle = incoming.chapterTitle }
                    if incoming.chapterIndex != nil { e.chapterIndex = incoming.chapterIndex }
                    if let t = incoming.totalChapters, t > 0 { e.totalChapters = t }
                    if let bo = incoming.blockOffset { e.blockOffset = bo }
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
        trimAndSave(immediate: true)
        if importedSourcesCount > 0 {
            showToast("已导入 \(count) 本书籍及 \(importedSourcesCount) 个书源")
        } else {
            showToast("已导入 \(count) 本书籍及阅读进度")
        }
    }

    private func mergeSources(_ list: [BookSourceItem]) -> (added: Int, updated: Int) {
        var added = 0
        var updated = 0
        for raw in list {
            let normalized = BookSourceItem.normalizeURL(raw.baseURL)
            guard BookSourceItem.isValidBaseURL(normalized) else { continue }
            var item = raw
            item.baseURL = normalized
            item.customHeaders = BookSourceClient.sanitizeHeaders(raw.customHeaders).isEmpty
                ? nil : BookSourceClient.sanitizeHeaders(raw.customHeaders)

            if let idx = sources.firstIndex(where: {
                $0.id == item.id || $0.normalizedBaseURL.lowercased() == normalized.lowercased()
            }) {
                var existing = sources[idx]
                if !existing.isBuiltIn {
                    existing.name = item.name.isEmpty ? existing.name : item.name
                    existing.baseURL = normalized
                }
                if !item.note.isEmpty { existing.note = item.note }
                if let h = item.customHeaders { existing.customHeaders = h }
                sources[idx] = existing
                updated += 1
            } else {
                if item.id.isEmpty || sources.contains(where: { $0.id == item.id }) {
                    item.id = UUID().uuidString
                }
                item.isBuiltIn = false
                sources.append(item)
                added += 1
            }
        }
        return (added, updated)
    }

    private func readFileDataWithError(from url: URL) -> (Data?, String?) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var rawData: Data?
        var readError: Error?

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

        if let data = rawData {
            return (data, nil)
        }
        return (nil, readError?.localizedDescription ?? "无法访问该文件")
    }

    // MARK: - Toast & Persistence

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                self.toastMessage = nil
            }
        }
    }

    private func itemsWithLiveOffsets() -> [BookItem] {
        guard !liveBlockOffsets.isEmpty else { return items }
        return items.map { item in
            if let live = liveBlockOffsets[item.compositeKey], live.itemId == item.itemId {
                var copy = item
                copy.blockOffset = live.offset
                return copy
            }
            return item
        }
    }

    func flushPendingSave() {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        // Sync any live offsets back into `items` once on exit/background
        if !liveBlockOffsets.isEmpty {
            var changed = false
            for idx in items.indices {
                let key = items[idx].compositeKey
                if let live = liveBlockOffsets[key], live.itemId == items[idx].itemId, items[idx].blockOffset != live.offset {
                    items[idx].blockOffset = live.offset
                    changed = true
                }
            }
            if !changed {
                saveImmediate()
                return
            }
        }
        saveImmediate()
    }

    private func trimAndSave(immediate: Bool = true) {
        let shelf = items.filter { $0.inShelf }
        let others = items.filter { !$0.inShelf }.sorted { $0.updatedAt > $1.updatedAt }.prefix(200)
        items = shelf + others
        if immediate {
            saveImmediate()
        } else {
            scheduleDebouncedSave()
        }
    }

    private func scheduleDebouncedSave() {
        saveDebounceTask?.cancel()
        let snapshot = itemsWithLiveOffsets()
        let key = storageKey
        saveDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            let data = await Task.detached(priority: .utility) {
                try? JSONEncoder().encode(snapshot)
            }.value
            if let data {
                UserDefaults.standard.set(data, forKey: key)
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

    private func saveImmediate() {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        let snapshot = itemsWithLiveOffsets()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private func loadSources(legacyBaseURL: String) {
        let ud = UserDefaults.standard
        if let data = ud.data(forKey: sourcesStorageKey),
           let decoded = try? JSONDecoder().decode([BookSourceItem].self, from: data),
           !decoded.isEmpty {
            sources = decoded
        } else {
            var initial: [BookSourceItem] = [.builtInDefault(), .qimaoBuiltInDefault()]
            let normalizedLegacy = BookSourceItem.normalizeURL(legacyBaseURL)
            if !normalizedLegacy.isEmpty,
               normalizedLegacy.lowercased() != BookSourceClient.defaultBaseURL.lowercased(),
               BookSourceItem.isValidBaseURL(normalizedLegacy) {
                let migrated = BookSourceItem(
                    id: UUID().uuidString,
                    name: "原自定义书源",
                    baseURL: normalizedLegacy,
                    note: "从旧版配置自动迁移",
                    isEnabled: true,
                    isBuiltIn: false,
                    kind: .fanqieAPI,
                    customHeaders: nil,
                    lastCheckOK: nil,
                    lastLatencyMs: nil,
                    lastCheckMessage: nil,
                    lastCheckedAt: nil,
                    createdAt: Date().timeIntervalSince1970
                )
                initial.append(migrated)
                activeSourceId = migrated.id
            } else {
                activeSourceId = BookSourceItem.builtInId
            }
            sources = initial
            saveSources()
        }

        // Auto-seed built-in Qimao native source for users upgrading from v2.7/v2.8
        if !sources.contains(where: { $0.id == BookSourceItem.qimaoBuiltInId }) {
            let insertAt = min(1, sources.count)
            sources.insert(.qimaoBuiltInDefault(), at: insertAt)
        }

        if let savedActive = ud.string(forKey: activeSourceIdKey), !savedActive.isEmpty {
            activeSourceId = savedActive
        }
        ensureValidActiveSource(bumpRevision: false)
        saveSources()
    }

    private func ensureValidActiveSource(bumpRevision: Bool) {
        if sources.isEmpty {
            sources = [.builtInDefault(), .qimaoBuiltInDefault()]
        }
        if !sources.contains(where: { $0.isEnabled }) {
            sources[0].isEnabled = true
        }
        if !sources.contains(where: { $0.id == activeSourceId && $0.isEnabled }),
           let fallback = sources.first(where: { $0.isEnabled }) {
            activeSourceId = fallback.id
        }
        syncActiveSourceToClient(bumpRevision: bumpRevision)
    }

    private func syncActiveSourceToClient(bumpRevision: Bool) {
        let active = activeSource
        // Always supply a valid Fanqie API fallback so Fanqie books & covers work even while Qimao is active!
        let fanqieFallback = sources.first(where: { $0.kind == .fanqieAPI && $0.isEnabled })
            ?? sources.first(where: { $0.kind == .fanqieAPI })
            ?? .builtInDefault()
        sourceBaseURL = active.normalizedBaseURL
        BookSourceClient.shared.applyActiveSource(
            baseURL: active.normalizedBaseURL,
            customHeaders: active.customHeaders,
            kind: active.kind,
            fallbackFanqieBaseURL: fanqieFallback.normalizedBaseURL,
            fallbackFanqieHeaders: fanqieFallback.customHeaders
        )
        if bumpRevision {
            sourceRevision &+= 1
        }
    }

    private func saveSources() {
        let ud = UserDefaults.standard
        if let data = try? JSONEncoder().encode(sources) {
            ud.set(data, forKey: sourcesStorageKey)
        }
        ud.set(activeSourceId, forKey: activeSourceIdKey)
    }
}
