import SwiftUI
import UIKit

private struct LoadedChapter: Identifiable, Equatable {
    let content: ChapterContent
    var stats: [Int: Int]
    var id: String { content.itemId }
}

private struct CommentSheetTarget: Identifiable {
    var id: String { "\(itemId)|\(paraIndex)" }
    let bookId: String
    let itemId: String
    let paraIndex: Int
    let quote: String
    let totalHint: Int
}

struct ReaderView: View {
    let launch: ReaderLaunchContext
    @ObservedObject var store: BookshelfStore
    @Environment(\.dismiss) private var dismiss

    @State private var chapters: [LoadedChapter] = []
    @State private var catalog: [ChapterSummary] = []
    @State private var bookMeta: BookSummary?
    @State private var activeItemId: String = ""
    @State private var isInitialLoading = true
    @State private var loadError: String?
    @State private var isLoadingNext = false
    @State private var isLoadingPrev = false

    @State private var showChrome = false
    @State private var showCatalog = false
    @State private var showSettings = false
    @State private var commentTarget: CommentSheetTarget?
    @State private var inFlightNextIds: Set<String> = []
    @State private var inFlightStatsIds: Set<String> = []

    private var activeChapter: ChapterContent? {
        chapters.first(where: { $0.content.itemId == activeItemId })?.content ?? chapters.first?.content
    }

    private var bg: Color { ReaderTheme.bg(store.isDarkMode) }
    private var fg: Color { ReaderTheme.text(store.isDarkMode) }
    private var muted: Color { ReaderTheme.muted(store.isDarkMode) }
    private var surface: Color { ReaderTheme.surface(store.isDarkMode) }

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()

            if isInitialLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(ReaderTheme.accent)
                    Text("正在加载正文…")
                        .font(.subheadline)
                        .foregroundColor(muted)
                }
            } else if let error = loadError, chapters.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundColor(muted)
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    HStack(spacing: 12) {
                        Button("返回") { dismiss() }
                            .buttonStyle(.bordered)
                        Button("重试") {
                            Task { await loadInitial(targetItemId: launch.itemId) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ReaderTheme.accent)
                    }
                }
            } else {
                infiniteScrollReader
            }

            if showChrome {
                chromeOverlay
                    .transition(.opacity)
            }

            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundColor(store.isDarkMode ? .black : .white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background((store.isDarkMode ? Color.white : Color.black).opacity(0.86))
                        .clipShape(Capsule())
                        .padding(.bottom, showChrome ? 104 : 44)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(store.isDarkMode ? .dark : .light)
        .onAppear {
            if store.keepScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = true
            }
            if chapters.isEmpty {
                Task { await loadInitial(targetItemId: launch.itemId) }
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: store.keepScreenAwake) { awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .sheet(isPresented: $showCatalog) {
            CatalogSheet(
                bookName: bookMeta?.bookName ?? launch.bookName,
                catalog: catalog,
                currentItemId: activeItemId,
                isDark: store.isDarkMode
            ) { chosen in
                showCatalog = false
                Task { await jumpToChapter(itemId: chosen.itemId) }
            }
        }
        .sheet(isPresented: $showSettings) {
            ReaderSettingsSheet(store: store)
        }
        .sheet(item: $commentTarget) { target in
            ParagraphCommentsSheet(target: target, isDark: store.isDarkMode)
        }
    }

    // MARK: - Seamless Vertical Infinite Scrolling

    private var infiniteScrollReader: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let first = chapters.first?.content,
                       let prevId = first.prevItemId, !prevId.isEmpty {
                        Button {
                            Task { await prependPreviousChapter(prevId: prevId, proxy: proxy, anchorId: first.itemId) }
                        } label: {
                            HStack(spacing: 8) {
                                if isLoadingPrev {
                                    ProgressView().scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.up.circle")
                                }
                                Text(isLoadingPrev ? "正在加载上一章…" : "点击加载上一章")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundColor(muted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoadingPrev)
                    }

                    ForEach(Array(chapters.enumerated()), id: \.element.id) { idx, loaded in
                        chapterSection(loaded: loaded, isFirst: idx == 0)
                            .id(loaded.id)
                    }

                    // Bottom sentinel for seamless next-chapter loading
                    if let last = chapters.last?.content {
                        if let nextId = last.nextItemId, !nextId.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .scaleEffect(0.85)
                                    .tint(ReaderTheme.accent)
                                Text("正在无缝加载下一章…")
                                    .font(.caption)
                                    .foregroundColor(muted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                            .id("sentinel-\(nextId)")
                            .onAppear {
                                Task { await appendNextChapter(nextId: nextId) }
                            }
                        } else {
                            VStack(spacing: 6) {
                                Text("— 已读至最新章节 —")
                                    .font(.footnote.weight(.medium))
                                    .foregroundColor(muted)
                                if let s = bookMeta?.status, !s.isEmpty {
                                    Text(s)
                                        .font(.caption2)
                                        .foregroundColor(muted.opacity(0.8))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                        }
                    }
                }
                .padding(.bottom, 32)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showChrome.toggle()
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12).onChanged { _ in
                    if showChrome {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showChrome = false
                        }
                    }
                }
            )
        }
    }

    @ViewBuilder
    private func chapterSection(loaded: LoadedChapter, isFirst: Bool) -> some View {
        let ch = loaded.content
        VStack(alignment: .leading, spacing: 0) {
            if !isFirst {
                Rectangle()
                    .fill(muted.opacity(0.18))
                    .frame(height: 0.6)
                    .padding(.horizontal, 22)
                    .padding(.top, 24)
            }

            // Chapter header
            VStack(alignment: .leading, spacing: 6) {
                Text(ch.title)
                    .font(.system(size: store.fontSize + 5, weight: .bold))
                    .foregroundColor(fg)
                    .lineSpacing(4)
                let sub = ch.totalChapters > 0
                    ? "第 \(ch.chapterIndex + 1) / \(ch.totalChapters) 章 · \(ch.wordCount) 字"
                    : "第 \(ch.chapterIndex + 1) 章 · \(ch.wordCount) 字"
                Text(sub)
                    .font(.caption2)
                    .foregroundColor(muted)
            }
            .padding(.horizontal, 22)
            .padding(.top, isFirst ? 20 : 28)
            .padding(.bottom, 22)
            .onAppear {
                markActiveChapter(ch)
                if let nextId = ch.nextItemId, !nextId.isEmpty {
                    preloadChapter(nextId)
                }
                ensureParagraphStats(for: ch.itemId)
            }

            // Chapter body paragraphs
            ForEach(ch.blocks) { block in
                paragraphRow(chapter: ch, block: block, commentCount: loaded.stats[block.paraIndex] ?? 0)
                    .onAppear {
                        // Trigger seamless preload when approaching last 5 paragraphs
                        if block.paraIndex >= max(0, ch.blocks.count - 5),
                           ch.itemId == chapters.last?.content.itemId,
                           let nextId = ch.nextItemId, !nextId.isEmpty {
                            Task { await appendNextChapter(nextId: nextId) }
                        }
                    }
            }
        }
        .onAppear {
            markActiveChapter(ch)
        }
    }

    @ViewBuilder
    private func paragraphRow(chapter: ChapterContent, block: ChapterBlock, commentCount: Int) -> some View {
        let trimmed = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if store.showParagraphComments && commentCount > 0 {
                    // Use inline Text + Button bubble right below/beside end of paragraph for clean native wrapping
                    let label = "  \(ReaderTheme.formatCount(commentCount))"
                    HStack(alignment: .bottom, spacing: 0) {
                        Text(trimmed)
                            .font(.system(size: store.fontSize))
                            .foregroundColor(fg)
                            .lineSpacing(store.lineSpacing)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .bottomTrailing) {
                                Button {
                                    commentTarget = CommentSheetTarget(
                                        bookId: launch.bookId,
                                        itemId: chapter.itemId,
                                        paraIndex: block.paraIndex,
                                        quote: trimmed,
                                        totalHint: commentCount
                                    )
                                } label: {
                                    HStack(spacing: 2) {
                                        Image(systemName: "bubble.right.fill")
                                            .font(.system(size: 8.5))
                                        Text(label.trimmingCharacters(in: .whitespaces))
                                            .font(.system(size: 10.5, weight: .medium))
                                    }
                                    .foregroundColor(muted)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(surface)
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .offset(y: 4)
                            }
                    }
                } else {
                    Text(trimmed)
                        .font(.system(size: store.fontSize))
                        .foregroundColor(fg)
                        .lineSpacing(store.lineSpacing)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, max(12, store.lineSpacing + 4))
        }
    }

    // MARK: - Top & Bottom Chrome Overlay

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(fg)
                        .frame(width: 36, height: 36)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(bookMeta?.bookName ?? launch.bookName)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(muted)
                        .lineLimit(1)
                    Text(activeChapter?.title ?? "")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(fg)
                        .lineLimit(1)
                }

                Spacer()

                let inShelf = store.isInShelf(launch.bookId)
                Button {
                    if let ch = activeChapter {
                        store.updateProgress(
                            bookId: launch.bookId,
                            bookName: bookMeta?.bookName ?? launch.bookName,
                            author: bookMeta?.author ?? launch.author,
                            category: bookMeta?.category ?? launch.category,
                            coverURL: bookMeta?.coverURL ?? launch.coverURL,
                            itemId: ch.itemId,
                            chapterTitle: ch.title,
                            chapterIndex: ch.chapterIndex,
                            totalChapters: ch.totalChapters,
                            markInShelf: !inShelf
                        )
                        store.showToast(!inShelf ? "已加入书架" : "已移出书架")
                    } else {
                        store.toggleShelf(bookId: launch.bookId)
                    }
                } label: {
                    Image(systemName: inShelf ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(inShelf ? ReaderTheme.accent : fg)
                        .frame(width: 36, height: 36)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(surface.opacity(0.96).ignoresSafeArea(edges: .top))
            .overlay(alignment: .bottom) {
                Rectangle().fill(muted.opacity(0.16)).frame(height: 0.5)
            }

            Spacer()

            // Bottom bar
            HStack {
                bottomChromeButton(icon: "list.bullet", label: "目录") {
                    showCatalog = true
                }
                Spacer()
                bottomChromeButton(
                    icon: store.isDarkMode ? "sun.max.fill" : "moon.fill",
                    label: store.isDarkMode ? "白天" : "夜晚"
                ) {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        store.isDarkMode.toggle()
                    }
                }
                Spacer()
                bottomChromeButton(
                    icon: store.showParagraphComments ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right",
                    label: store.showParagraphComments ? "段评开" : "段评关",
                    tint: store.showParagraphComments ? ReaderTheme.accent : fg
                ) {
                    store.showParagraphComments.toggle()
                    if store.showParagraphComments, let ch = activeChapter {
                        ensureParagraphStats(for: ch.itemId)
                    }
                }
                Spacer()
                bottomChromeButton(icon: "textformat.size", label: "排版") {
                    showSettings = true
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(surface.opacity(0.96).ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) {
                Rectangle().fill(muted.opacity(0.16)).frame(height: 0.5)
            }
        }
    }

    private func bottomChromeButton(icon: String, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundColor(tint ?? fg)
            .frame(minWidth: 54)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Networking & Seamless Chapter Loading

    private func loadInitial(targetItemId: String?) async {
        isInitialLoading = true
        loadError = nil
        do {
            async let metaTask = try? BookSourceClient.shared.fetchBookDetail(bookId: launch.bookId)
            async let catalogTask = try? BookSourceClient.shared.fetchChapters(bookId: launch.bookId)
            let meta = await metaTask
            let list = (await catalogTask) ?? []
            if let meta { bookMeta = meta }
            if !list.isEmpty { catalog = list }

            let savedItemId = store.book(for: launch.bookId)?.itemId
            let chosenId: String? = {
                if let t = targetItemId, !t.isEmpty { return t }
                if let s = savedItemId, !s.isEmpty { return s }
                if let f = meta?.firstChapterItemId, !f.isEmpty { return f }
                return list.first?.itemId
            }()

            guard let startId = chosenId, !startId.isEmpty else {
                loadError = "未找到可阅读的章节"
                isInitialLoading = false
                return
            }

            let firstCh = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: startId)
            chapters = [LoadedChapter(content: firstCh, stats: [:])]
            activeItemId = firstCh.itemId
            isInitialLoading = false
            markActiveChapter(firstCh)
            ensureParagraphStats(for: firstCh.itemId)

            // Silently preload next chapter for truly seamless scrolling
            if let nextId = firstCh.nextItemId, !nextId.isEmpty {
                preloadChapter(nextId)
            }
        } catch {
            loadError = "加载失败，请检查网络或书源地址"
            isInitialLoading = false
        }
    }

    private func jumpToChapter(itemId: String) async {
        isInitialLoading = true
        loadError = nil
        do {
            let ch = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: itemId)
            chapters = [LoadedChapter(content: ch, stats: [:])]
            activeItemId = ch.itemId
            isInitialLoading = false
            markActiveChapter(ch)
            ensureParagraphStats(for: ch.itemId)
            if let nextId = ch.nextItemId, !nextId.isEmpty {
                preloadChapter(nextId)
            }
        } catch {
            loadError = "切换章节失败"
            isInitialLoading = false
        }
    }

    private func appendNextChapter(nextId: String) async {
        guard !chapters.contains(where: { $0.id == nextId }),
              !inFlightNextIds.contains(nextId) else { return }
        inFlightNextIds.insert(nextId)
        isLoadingNext = true
        defer {
            inFlightNextIds.remove(nextId)
            isLoadingNext = false
        }
        do {
            let ch = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: nextId)
            if !chapters.contains(where: { $0.id == ch.itemId }) {
                chapters.append(LoadedChapter(content: ch, stats: [:]))
                ensureParagraphStats(for: ch.itemId)
            }
            // Keep memory tidy for huge marathon sessions (max 8 chapters mounted)
            if chapters.count > 8 {
                chapters.removeFirst(chapters.count - 8)
            }
        } catch {
            // Silent retry on next scroll appearance
        }
    }

    private func prependPreviousChapter(prevId: String, proxy: ScrollViewProxy, anchorId: String) async {
        guard !chapters.contains(where: { $0.id == prevId }), !isLoadingPrev else { return }
        isLoadingPrev = true
        defer { isLoadingPrev = false }
        do {
            let ch = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: prevId)
            chapters.insert(LoadedChapter(content: ch, stats: [:]), at: 0)
            ensureParagraphStats(for: ch.itemId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                proxy.scrollTo(anchorId, anchor: .top)
            }
        } catch {}
    }

    private func preloadChapter(_ itemId: String) {
        Task.detached(priority: .utility) {
            _ = try? await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: itemId)
        }
    }

    private func ensureParagraphStats(for itemId: String) {
        guard store.showParagraphComments,
              !inFlightStatsIds.contains(itemId),
              let idx = chapters.firstIndex(where: { $0.id == itemId }),
              chapters[idx].stats.isEmpty else { return }
        inFlightStatsIds.insert(itemId)
        Task {
            defer { inFlightStatsIds.remove(itemId) }
            if let map = try? await BookSourceClient.shared.fetchParagraphStats(bookId: launch.bookId, itemId: itemId),
               let pos = chapters.firstIndex(where: { $0.id == itemId }) {
                chapters[pos].stats = map
            }
        }
    }

    private func markActiveChapter(_ ch: ChapterContent) {
        if activeItemId != ch.itemId {
            activeItemId = ch.itemId
        }
        store.updateProgress(
            bookId: launch.bookId,
            bookName: bookMeta?.bookName ?? (ch.bookName.isEmpty ? launch.bookName : ch.bookName),
            author: bookMeta?.author ?? launch.author,
            category: bookMeta?.category ?? launch.category,
            coverURL: bookMeta?.coverURL ?? launch.coverURL,
            itemId: ch.itemId,
            chapterTitle: ch.title,
            chapterIndex: ch.chapterIndex,
            totalChapters: max(ch.totalChapters, catalog.count)
        )
    }
}

// MARK: - Paragraph Comments Sheet (段评)

private struct ParagraphCommentsSheet: View {
    let target: CommentSheetTarget
    let isDark: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var comments: [CommentItem] = []
    @State private var cursor: String = "0"
    @State private var hasMore: Bool = false
    @State private var total: Int = 0
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Original paragraph quote
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(ReaderTheme.accent)
                            .frame(width: 3)
                        Text(target.quote)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .lineSpacing(4)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReaderTheme.surface(isDark))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if isLoading {
                        ProgressView("加载段评中…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else if let errorMsg, comments.isEmpty {
                        Text(errorMsg)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    } else if comments.isEmpty {
                        Text("暂无段评")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(comments) { c in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(c.author)
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(ReaderTheme.muted(isDark))
                                        Spacer()
                                        HStack(spacing: 3) {
                                            Image(systemName: "hand.thumbsup")
                                                .font(.caption2)
                                            Text("\(c.likes)")
                                                .font(.caption2)
                                        }
                                        .foregroundColor(ReaderTheme.muted(isDark))
                                    }
                                    Text(c.cleanText)
                                        .font(.subheadline)
                                        .foregroundColor(ReaderTheme.text(isDark))
                                        .lineSpacing(4)
                                    if !c.formattedDate.isEmpty {
                                        Text(c.formattedDate)
                                            .font(.caption2)
                                            .foregroundColor(ReaderTheme.muted(isDark).opacity(0.8))
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(ReaderTheme.surface(isDark))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }

                        if hasMore {
                            Button {
                                Task { await loadMore() }
                            } label: {
                                HStack {
                                    if isLoadingMore { ProgressView().scaleEffect(0.8) }
                                    Text(isLoadingMore ? "加载中…" : "加载更多段评")
                                        .font(.footnote.weight(.medium))
                                }
                                .foregroundColor(ReaderTheme.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                            }
                            .buttonStyle(.plain)
                            .disabled(isLoadingMore)
                        }
                    }
                }
                .padding(16)
            }
            .background(ReaderTheme.bg(isDark).ignoresSafeArea())
            .navigationTitle("段评（\(ReaderTheme.formatCount(max(total, target.totalHint)))）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(isDark ? .dark : .light)
        .presentationDetents([.medium, .large])
        .task {
            await loadFirst()
        }
    }

    private func loadFirst() async {
        isLoading = true
        errorMsg = nil
        do {
            let res = try await BookSourceClient.shared.fetchParagraphComments(
                bookId: target.bookId,
                itemId: target.itemId,
                paraIndex: target.paraIndex,
                cursor: "0"
            )
            comments = res.items
            cursor = res.cursor
            hasMore = res.hasMore
            total = res.total
        } catch {
            errorMsg = "段评加载失败，请稍后重试"
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoadingMore, hasMore, !cursor.isEmpty else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        if let res = try? await BookSourceClient.shared.fetchParagraphComments(
            bookId: target.bookId,
            itemId: target.itemId,
            paraIndex: target.paraIndex,
            cursor: cursor
        ) {
            let existingIds = Set(comments.map(\.id))
            comments.append(contentsOf: res.items.filter { !existingIds.contains($0.id) })
            cursor = res.cursor
            hasMore = res.hasMore
        }
    }
}

// MARK: - Catalog & Settings Sheets

private struct CatalogSheet: View {
    let bookName: String
    let catalog: [ChapterSummary]
    let currentItemId: String
    let isDark: Bool
    let onSelect: (ChapterSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reversed = false
    @State private var query = ""

    private var displayed: [ChapterSummary] {
        let base = reversed ? Array(catalog.reversed()) : catalog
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
            .navigationTitle(bookName.isEmpty ? "目录" : bookName)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索章节名")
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

private struct ReaderSettingsSheet: View {
    @ObservedObject var store: BookshelfStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section("显示模式") {
                    HStack(spacing: 12) {
                        modeButton(title: "白天", icon: "sun.max.fill", isSelected: !store.isDarkMode) {
                            store.isDarkMode = false
                        }
                        modeButton(title: "夜晚", icon: "moon.fill", isSelected: store.isDarkMode) {
                            store.isDarkMode = true
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("排版") {
                    HStack {
                        Text("字号")
                        Spacer()
                        Text("\(Int(store.fontSize)) pt").foregroundColor(.secondary)
                    }
                    Slider(value: $store.fontSize, in: 14...28, step: 1)
                        .tint(ReaderTheme.accent)

                    HStack {
                        Text("行距")
                        Spacer()
                        Text("\(Int(store.lineSpacing)) pt").foregroundColor(.secondary)
                    }
                    Slider(value: $store.lineSpacing, in: 4...20, step: 1)
                        .tint(ReaderTheme.accent)
                }

                Section("阅读体验") {
                    Toggle("显示段评气泡", isOn: $store.showParagraphComments)
                    Toggle("阅读时保持屏幕常亮", isOn: $store.keepScreenAwake)
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(store.isDarkMode ? .dark : .light)
        .presentationDetents([.medium])
    }

    private func modeButton(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(isSelected ? ReaderTheme.accent : Color.secondary.opacity(0.15))
            .foregroundColor(isSelected ? .white : .primary)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
