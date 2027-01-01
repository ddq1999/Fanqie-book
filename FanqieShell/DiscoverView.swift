import SwiftUI

struct CoverImageView: View {
    let rawURL: String
    var sourceKind: BookSourceKind? = nil

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.14)
            if let url = BookSourceClient.shared.resolveImageURL(rawURL, sourceKind: sourceKind) {
                CachedImageView(
                    url: url,
                    contentMode: .fill,
                    placeholder: {
                        Image(systemName: "book.closed")
                            .foregroundColor(.secondary.opacity(0.7))
                    },
                    failure: {
                        Image(systemName: "book.closed")
                            .foregroundColor(.secondary.opacity(0.7))
                    }
                )
            } else {
                Image(systemName: "book.closed")
                    .foregroundColor(.secondary.opacity(0.7))
            }
        }
        .clipped()
    }
}

struct DiscoverView: View {
    @ObservedObject var store: BookshelfStore
    let onOpenReader: (ReaderLaunchContext) -> Void

    @State private var query = ""
    @State private var homeBooks: [BookSummary] = []
    @State private var categories: [String] = []
    @State private var selectedCategory = "全部"
    @State private var hotWords: [HomeHotWord] = []

    // Search pagination state
    @State private var searchResults: [BookSummary] = []
    @State private var searchHasMore = false
    @State private var searchOffset = 0
    @State private var isSearching = false
    @State private var isLoadingMoreSearch = false
    @State private var isLoadingHome = false
    @State private var errorMsg: String?

    // Qimao ranking controls
    @State private var qimaoIsGirl = "0"
    @State private var qimaoRankType = "1"

    private let qimaoRankOptions: [(id: String, title: String)] = [
        ("1", "大热榜"),
        ("2", "新书榜"),
        ("3", "完结榜"),
        ("4", "收藏榜"),
        ("6", "更新榜"),
    ]

    private var isQimaoActive: Bool {
        store.activeSource.kind == .qimaoNative
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedBooks: [BookSummary] {
        if !trimmedQuery.isEmpty { return searchResults }
        if selectedCategory == "全部" { return homeBooks }
        return homeBooks.filter { $0.category == selectedCategory }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if trimmedQuery.isEmpty {
                        // Search history + hot words bar
                        if !store.searchHistory.isEmpty {
                            searchHistoryBar
                        }
                        if !hotWords.isEmpty {
                            hotWordsBar
                        }

                        // Qimao ranking filter bar (male/female + rank type)
                        if isQimaoActive {
                            qimaoRankingControls
                        }

                        // Category filter pills
                        if !categories.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(["全部"] + categories, id: \.self) { cat in
                                        Button {
                                            selectedCategory = cat
                                        } label: {
                                            Text(cat)
                                                .font(.caption.weight(.semibold))
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6)
                                                .background(selectedCategory == cat ? ReaderTheme.accent : Color.secondary.opacity(0.14))
                                                .foregroundColor(selectedCategory == cat ? .white : .primary)
                                                .clipShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }

                    if isLoadingHome && homeBooks.isEmpty {
                        ProgressView("加载书城中…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else if isSearching && searchResults.isEmpty {
                        ProgressView("搜索中…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else if let errorMsg, displayedBooks.isEmpty {
                        VStack(spacing: 12) {
                            Text(errorMsg).font(.footnote).foregroundColor(.secondary)
                            HStack(spacing: 10) {
                                Button("重试") {
                                    Task {
                                        if trimmedQuery.isEmpty {
                                            await loadHome()
                                        } else {
                                            await runSearch(reset: true)
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ReaderTheme.accent)

                                NavigationLink {
                                    BookSourcesView(store: store)
                                } label: {
                                    Text("管理书源")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(displayedBooks) { book in
                                NavigationLink {
                                    BookDetailView(book: book, store: store, onOpenReader: onOpenReader)
                                } label: {
                                    HStack(alignment: .top, spacing: 12) {
                                        CoverImageView(rawURL: book.coverURL, sourceKind: book.sourceKind)
                                            .frame(width: 64, height: 86)
                                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                                        VStack(alignment: .leading, spacing: 5) {
                                            HStack {
                                                Text(book.bookName)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundColor(.primary)
                                                    .lineLimit(1)
                                                Spacer()
                                                if !book.score.isEmpty {
                                                    Text(book.score)
                                                        .font(.caption.weight(.bold))
                                                        .foregroundColor(ReaderTheme.accent)
                                                }
                                            }

                                            let meta = [book.author, book.category, book.status, book.wordCountText]
                                                .filter { !$0.isEmpty }.joined(separator: " · ")
                                            if !meta.isEmpty {
                                                Text(meta)
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                                    .lineLimit(1)
                                            }

                                            if !book.abstract.isEmpty {
                                                Text(book.abstract.replacingOccurrences(of: "\n", with: " "))
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                                    .lineLimit(2)
                                            }
                                        }
                                    }
                                    .padding(12)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }

                            // Pagination footer for search results
                            if !trimmedQuery.isEmpty && searchHasMore {
                                Button {
                                    Task { await runSearch(reset: false) }
                                } label: {
                                    HStack(spacing: 8) {
                                        if isLoadingMoreSearch {
                                            ProgressView().scaleEffect(0.8)
                                        }
                                        Text(isLoadingMoreSearch ? "正在加载更多…" : "加载更多搜索结果")
                                            .font(.footnote.weight(.medium))
                                    }
                                    .foregroundColor(ReaderTheme.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(isLoadingMoreSearch)
                                .onAppear {
                                    if !isLoadingMoreSearch {
                                        Task { await runSearch(reset: false) }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 10)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("书城")
            .searchable(text: $query, prompt: isQimaoActive ? "搜索书名 / 作者 / 七猫书号或链接" : "搜索书名 / 作者 / 书籍 ID")
            .onSubmit(of: .search) {
                Task { await runSearch(reset: true) }
            }
            .onChange(of: query) { value in
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResults = []
                    searchHasMore = false
                    searchOffset = 0
                }
            }
            .refreshable {
                if trimmedQuery.isEmpty {
                    await loadHome()
                } else {
                    await runSearch(reset: true)
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        ForEach(store.enabledSources) { src in
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    store.activateSource(src.id)
                                }
                            } label: {
                                if src.id == store.activeSourceId {
                                    Label(src.name, systemImage: "checkmark")
                                } else {
                                    Text(src.name)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(isQimaoActive ? Color.purple : ReaderTheme.accent)
                                .frame(width: 6, height: 6)
                            Text(store.activeSource.kind.badgeText)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.primary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.14))
                        .clipShape(Capsule())
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            store.isDarkMode.toggle()
                        }
                    } label: {
                        Image(systemName: store.isDarkMode ? "sun.max.fill" : "moon.fill")
                    }
                }
            }
        }
        .task {
            if homeBooks.isEmpty { await loadHome() }
        }
        .onChange(of: store.sourceRevision) { _ in
            homeBooks = []
            categories = []
            hotWords = []
            searchResults = []
            searchHasMore = false
            searchOffset = 0
            selectedCategory = "全部"
            Task {
                if trimmedQuery.isEmpty {
                    await loadHome()
                } else {
                    await runSearch(reset: true)
                }
            }
        }
    }

    // MARK: - Search History / Hot Words / Qimao Ranking Bars

    private var searchHistoryBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("最近搜索")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Button("清空") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.clearSearchHistory()
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.searchHistory, id: \.self) { term in
                        Button {
                            query = term
                            Task { await runSearch(reset: true) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                Text(term)
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                store.removeSearchQuery(term)
                            } label: {
                                Label("删除该记录", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var hotWordsBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("大家都在搜")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(hotWords.prefix(12)) { hw in
                        Button {
                            query = hw.title
                            Task { await runSearch(reset: true) }
                        } label: {
                            HStack(spacing: 4) {
                                if hw.isHot {
                                    Image(systemName: "flame.fill")
                                        .font(.system(size: 10))
                                        .foregroundColor(ReaderTheme.accent)
                                }
                                Text(hw.title)
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(hw.isHot ? ReaderTheme.accent.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var qimaoRankingControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach([("0", "男频"), ("1", "女频")], id: \.0) { item in
                    Button {
                        guard qimaoIsGirl != item.0 else { return }
                        qimaoIsGirl = item.0
                        selectedCategory = "全部"
                        Task { await loadHome() }
                    } label: {
                        Text(item.1)
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(qimaoIsGirl == item.0 ? Color.purple : Color(uiColor: .secondarySystemGroupedBackground))
                            .foregroundColor(qimaoIsGirl == item.0 ? .white : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(qimaoRankOptions, id: \.id) { opt in
                        Button {
                            guard qimaoRankType != opt.id else { return }
                            qimaoRankType = opt.id
                            selectedCategory = "全部"
                            Task { await loadHome() }
                        } label: {
                            Text(opt.title)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(qimaoRankType == opt.id ? Color.purple.opacity(0.18) : Color(uiColor: .secondarySystemGroupedBackground))
                                .foregroundColor(qimaoRankType == opt.id ? .purple : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Networking

    private func loadHome() async {
        isLoadingHome = true
        errorMsg = nil
        do {
            let res: HomeResponse
            if isQimaoActive {
                res = try await BookSourceClient.shared.fetchQimaoRanking(isGirl: qimaoIsGirl, rankType: qimaoRankType)
            } else {
                res = try await BookSourceClient.shared.fetchHome()
            }
            homeBooks = res.books
            categories = res.categories
            hotWords = res.hotWords
        } catch {
            errorMsg = "加载书城失败，请检查网络或书源地址"
        }
        isLoadingHome = false
    }

    private func runSearch(reset: Bool) async {
        let q = trimmedQuery
        guard !q.isEmpty else { return }
        if reset {
            store.recordSearchQuery(q)
            isSearching = true
            errorMsg = nil
            searchOffset = 0
            searchHasMore = false
        } else {
            guard !isLoadingMoreSearch, searchHasMore else { return }
            isLoadingMoreSearch = true
        }

        do {
            let offsetToUse = reset ? 0 : searchOffset
            let res = try await BookSourceClient.shared.search(query: q, offset: offsetToUse)
            if reset {
                searchResults = res.items
                searchOffset = res.items.count
                searchHasMore = res.hasMore && !res.items.isEmpty
                if res.items.isEmpty { errorMsg = "未找到相关书籍" }
            } else {
                let existingIds = Set(searchResults.map(\.id))
                let fresh = res.items.filter { !existingIds.contains($0.id) }
                searchResults.append(contentsOf: fresh)
                searchOffset += max(res.items.count, 10)
                searchHasMore = res.hasMore && !fresh.isEmpty
            }
        } catch {
            if reset {
                errorMsg = "搜索失败，请稍后重试"
            }
        }

        if reset {
            isSearching = false
        } else {
            isLoadingMoreSearch = false
        }
    }
}

struct BookDetailView: View {
    let book: BookSummary
    @ObservedObject var store: BookshelfStore
    let onOpenReader: (ReaderLaunchContext) -> Void

    @State private var detail: BookSummary?
    @State private var chapters: [ChapterSummary] = []
    @State private var reviews: [CommentItem] = []
    @State private var reversed = false
    @State private var selectedPage = 0
    @State private var showAllCatalog = false
    @State private var isRefreshingQimao = false
    @State private var isExportingTXT = false
    @State private var shareItem: ShareSheetItem?
    private let pageSize = 100

    private var info: BookSummary { detail ?? book }

    private var orderedChapters: [ChapterSummary] {
        reversed ? Array(chapters.reversed()) : chapters
    }

    private var pageCount: Int {
        max(1, (orderedChapters.count + pageSize - 1) / pageSize)
    }

    private var currentPageChapters: [ChapterSummary] {
        guard !orderedChapters.isEmpty else { return [] }
        let safePage = min(max(selectedPage, 0), pageCount - 1)
        let start = safePage * pageSize
        let end = min(start + pageSize, orderedChapters.count)
        return Array(orderedChapters[start..<end])
    }

    private func pageLabel(_ page: Int) -> String {
        let start = page * pageSize
        let end = min(start + pageSize, orderedChapters.count)
        if !reversed {
            return "\(start + 1)-\(end)"
        }
        let firstNum = orderedChapters.count - start
        let lastNum = orderedChapters.count - end + 1
        return "\(firstNum)-\(lastNum)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    CoverImageView(rawURL: info.coverURL, sourceKind: info.sourceKind)
                        .frame(width: 96, height: 128)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(info.bookName)
                            .font(.headline)
                            .lineLimit(2)
                        if !info.author.isEmpty {
                            Text(info.author)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        let meta = [info.category, info.status, info.wordCountText].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !meta.isEmpty {
                            Text(meta).font(.caption).foregroundColor(.secondary)
                        }
                        if !info.score.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "star.fill").font(.caption2).foregroundColor(ReaderTheme.accent)
                                Text("\(info.score) 分").font(.caption.weight(.bold)).foregroundColor(ReaderTheme.accent)
                            }
                        }
                        if !info.subInfo.isEmpty {
                            Text(info.subInfo).font(.caption2).foregroundColor(.secondary)
                        }
                        if info.sourceKind == .qimaoNative {
                            Text("七猫原生 · 首次打开整本缓存")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.14))
                                .foregroundColor(.purple)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                }

                // Primary action buttons
                let inShelf = store.isInShelf(info.bookId, sourceKind: info.sourceKind)
                let saved = store.book(for: info.bookId, sourceKind: info.sourceKind)
                HStack(spacing: 12) {
                    Button {
                        store.addOrToggleShelf(from: info)
                    } label: {
                        Label(inShelf ? "已在书架" : "加入书架", systemImage: inShelf ? "bookmark.fill" : "bookmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.secondary.opacity(0.14))
                            .foregroundColor(inShelf ? ReaderTheme.accent : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        let startId = (saved?.itemId.isEmpty == false ? saved?.itemId : nil)
                            ?? (info.firstChapterItemId.isEmpty ? chapters.first?.itemId : info.firstChapterItemId)
                        onOpenReader(ReaderLaunchContext(
                            bookId: info.bookId,
                            bookName: info.bookName,
                            author: info.author,
                            category: info.category,
                            coverURL: info.coverURL,
                            itemId: startId,
                            sourceKind: info.sourceKind
                        ))
                    } label: {
                        Text(saved?.progressText != nil ? "继续阅读" : "开始阅读")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(ReaderTheme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                // Qimao-only utilities: refresh serialized cache & export full TXT
                if info.sourceKind == .qimaoNative {
                    HStack(spacing: 10) {
                        Button {
                            Task { await refreshQimaoBook() }
                        } label: {
                            HStack(spacing: 6) {
                                if isRefreshingQimao {
                                    ProgressView().scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(isRefreshingQimao ? "更新缓存中…" : "更新连载缓存")
                            }
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .foregroundColor(.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isRefreshingQimao)

                        Button {
                            Task { await exportQimaoTXT() }
                        } label: {
                            HStack(spacing: 6) {
                                if isExportingTXT {
                                    ProgressView().scaleEffect(0.75)
                                } else {
                                    Image(systemName: "doc.text")
                                }
                                Text(isExportingTXT ? "正在打包 TXT…" : "导出整本 TXT")
                            }
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .foregroundColor(.purple)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isExportingTXT)
                    }
                }

                if !info.abstract.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("简介").font(.subheadline.weight(.semibold))
                        Text(info.abstract)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .lineSpacing(4)
                    }
                }

                if !reviews.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("热门书评").font(.subheadline.weight(.semibold))
                        ForEach(reviews.prefix(3)) { r in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(r.author).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                                    Spacer()
                                    if !r.score.isEmpty {
                                        Text("\(r.score)分").font(.caption2).foregroundColor(ReaderTheme.accent)
                                    }
                                }
                                Text(r.cleanText).font(.footnote).lineLimit(3)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        Text("目录（\(chapters.count > 0 ? chapters.count : info.chapterCount) 章）")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if !chapters.isEmpty {
                            Button("全部搜索") { showAllCatalog = true }
                                .font(.caption)
                            Button(reversed ? "正序" : "倒序") {
                                reversed.toggle()
                                selectedPage = 0
                            }
                            .font(.caption)
                        }
                    }

                    if pageCount > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(0..<pageCount, id: \.self) { p in
                                    Button {
                                        selectedPage = p
                                    } label: {
                                        Text(pageLabel(p))
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 6)
                                            .background(selectedPage == p ? ReaderTheme.accent : Color.secondary.opacity(0.14))
                                            .foregroundColor(selectedPage == p ? .white : .primary)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    LazyVStack(spacing: 0) {
                        ForEach(currentPageChapters) { ch in
                            Button {
                                onOpenReader(ReaderLaunchContext(
                                    bookId: info.bookId,
                                    bookName: info.bookName,
                                    author: info.author,
                                    category: info.category,
                                    coverURL: info.coverURL,
                                    itemId: ch.itemId,
                                    sourceKind: info.sourceKind
                                ))
                            } label: {
                                HStack {
                                    Text(ch.title)
                                        .font(.footnote)
                                        .foregroundColor(saved?.itemId == ch.itemId ? ReaderTheme.accent : .primary)
                                        .lineLimit(1)
                                    Spacer()
                                    if saved?.itemId == ch.itemId {
                                        Text("当前").font(.caption2).foregroundColor(ReaderTheme.accent)
                                    }
                                }
                                .padding(.vertical, 11)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    if pageCount > 1 {
                        HStack(spacing: 12) {
                            Button {
                                if selectedPage > 0 { selectedPage -= 1 }
                            } label: {
                                Text("上一组")
                                    .font(.caption.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(selectedPage <= 0)
                            .opacity(selectedPage <= 0 ? 0.45 : 1)

                            Text("\(selectedPage + 1) / \(pageCount)")
                                .font(.caption2)
                                .foregroundColor(.secondary)

                            Button {
                                if selectedPage < pageCount - 1 { selectedPage += 1 }
                            } label: {
                                Text("下一组")
                                    .font(.caption.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(selectedPage >= pageCount - 1)
                            .opacity(selectedPage >= pageCount - 1 ? 0.45 : 1)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(info.bookName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            async let dTask = try? BookSourceClient.shared.fetchBookDetail(bookId: book.bookId, sourceKind: book.sourceKind)
            async let cTask = try? BookSourceClient.shared.fetchChapters(bookId: book.bookId, sourceKind: book.sourceKind)
            async let rTask = try? BookSourceClient.shared.fetchReviews(bookId: book.bookId, sourceKind: book.sourceKind)
            if let d = await dTask { detail = d }
            if let c = await cTask {
                chapters = c
                if let savedItemId = store.book(for: book.bookId, sourceKind: book.sourceKind)?.itemId,
                   let idx = c.firstIndex(where: { $0.itemId == savedItemId }) {
                    selectedPage = idx / pageSize
                }
            }
            if let r = await rTask { reviews = r.items }
        }
        .sheet(isPresented: $showAllCatalog) {
            DetailCatalogSheet(
                bookName: info.bookName,
                chapters: chapters,
                currentItemId: store.book(for: info.bookId, sourceKind: info.sourceKind)?.itemId ?? "",
                isDark: store.isDarkMode
            ) { ch in
                showAllCatalog = false
                onOpenReader(ReaderLaunchContext(
                    bookId: info.bookId,
                    bookName: info.bookName,
                    author: info.author,
                    category: info.category,
                    coverURL: info.coverURL,
                    itemId: ch.itemId,
                    sourceKind: info.sourceKind
                ))
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareView(url: item.url)
        }
    }

    private func refreshQimaoBook() async {
        isRefreshingQimao = true
        defer { isRefreshingQimao = false }
        do {
            let count = try await QimaoEngine.shared.refreshBookCache(bookId: info.bookId)
            if let freshChapters = try? await BookSourceClient.shared.fetchChapters(bookId: info.bookId, sourceKind: .qimaoNative) {
                chapters = freshChapters
            }
            store.showToast("已更新最新缓存（共 \(count) 章）")
        } catch {
            store.showToast("更新失败，请检查网络")
        }
    }

    private func exportQimaoTXT() async {
        isExportingTXT = true
        defer { isExportingTXT = false }
        do {
            let fileURL = try await QimaoEngine.shared.exportBookAsTXT(
                bookId: info.bookId,
                fallbackName: info.bookName,
                fallbackAuthor: info.author
            )
            shareItem = ShareSheetItem(url: fileURL)
        } catch {
            store.showToast("导出失败：\(error.localizedDescription)")
        }
    }
}

private struct DetailCatalogSheet: View {
    let bookName: String
    let chapters: [ChapterSummary]
    let currentItemId: String
    let isDark: Bool
    let onSelect: (ChapterSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reversed = false
    @State private var query = ""

    private var displayed: [ChapterSummary] {
        let base = reversed ? Array(chapters.reversed()) : chapters
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        NavigationView {
            ScrollViewReader { proxy in
                List(displayed) { ch in
                    Button {
                        onSelect(ch)
                    } label: {
                        HStack {
                            Text(ch.title)
                                .font(.subheadline)
                                .foregroundColor(ch.itemId == currentItemId ? ReaderTheme.accent : .primary)
                                .lineLimit(1)
                            Spacer()
                            if ch.itemId == currentItemId {
                                Text("当前")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(ReaderTheme.accent)
                            }
                        }
                    }
                    .id(ch.itemId)
                }
                .listStyle(.plain)
                .onAppear {
                    if !currentItemId.isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            proxy.scrollTo(currentItemId, anchor: .center)
                        }
                    }
                }
            }
            .navigationTitle("\(bookName)（\(chapters.count) 章）")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索章节名或章号")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(reversed ? "正序" : "倒序") { reversed.toggle() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(isDark ? .dark : .light)
    }
}
