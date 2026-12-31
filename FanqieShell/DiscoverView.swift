import SwiftUI

struct CoverImageView: View {
    let rawURL: String
    var body: some View {
        ZStack {
            Color.secondary.opacity(0.14)
            if let url = BookSourceClient.shared.resolveImageURL(rawURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Image(systemName: "book.closed")
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                Image(systemName: "book.closed")
                    .foregroundColor(.secondary)
            }
        }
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
    @State private var searchResults: [BookSummary] = []
    @State private var isSearching = false
    @State private var isLoadingHome = false
    @State private var errorMsg: String?

    private var displayedBooks: [BookSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { return searchResults }
        if selectedCategory == "全部" { return homeBooks }
        return homeBooks.filter { $0.category == selectedCategory }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !categories.isEmpty {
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

                    if isLoadingHome && homeBooks.isEmpty {
                        ProgressView("加载书城中…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else if isSearching {
                        ProgressView("搜索中…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else if let errorMsg, displayedBooks.isEmpty {
                        VStack(spacing: 12) {
                            Text(errorMsg).font(.footnote).foregroundColor(.secondary)
                            HStack(spacing: 10) {
                                Button("重试") {
                                    Task {
                                        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            await loadHome()
                                        } else {
                                            await runSearch()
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
                                        CoverImageView(rawURL: book.coverURL)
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
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 10)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("书城")
            .searchable(text: $query, prompt: "搜索书名 / 作者 / 书籍 ID")
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .onChange(of: query) { value in
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResults = []
                }
            }
            .refreshable {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await loadHome()
                } else {
                    await runSearch()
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
                                .fill(store.activeSource.kind == .qimaoNative ? Color.purple : ReaderTheme.accent)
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
            selectedCategory = "全部"
            Task {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await loadHome()
                } else {
                    await runSearch()
                }
            }
        }
    }

    private func loadHome() async {
        isLoadingHome = true
        errorMsg = nil
        do {
            let res = try await BookSourceClient.shared.fetchHome()
            homeBooks = res.books
            categories = res.categories
            hotWords = res.hotWords
        } catch {
            errorMsg = "加载书城失败，请检查网络或书源地址"
        }
        isLoadingHome = false
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        errorMsg = nil
        do {
            let res = try await BookSourceClient.shared.search(query: q)
            searchResults = res.items
            if res.items.isEmpty { errorMsg = "未找到相关书籍" }
        } catch {
            errorMsg = "搜索失败，请稍后重试"
        }
        isSearching = false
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
                    CoverImageView(rawURL: info.coverURL)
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

                // Action buttons
                let inShelf = store.isInShelf(info.bookId)
                let saved = store.book(for: info.bookId)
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

                if !info.abstract.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("简介").font(.subheadline.weight(.semibold))
                        Text(info.abstract)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .lineSpacing(4)
                    }
                }

                // Reviews preview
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

                // Chapter list (full catalog with 100-chapter range tabs + searchable full-list sheet)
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
                if let savedItemId = store.book(for: book.bookId)?.itemId,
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
                currentItemId: store.book(for: info.bookId)?.itemId ?? "",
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
