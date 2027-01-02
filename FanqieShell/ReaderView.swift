import Combine
import SwiftUI
import UIKit

private struct RenderableBlock: Identifiable, Equatable {
    let offset: Int
    let block: ChapterBlock
    var id: Int { offset }
}

private struct LoadedChapter: Identifiable, Equatable {
    let content: ChapterContent
    let renderableBlocks: [RenderableBlock]
    let firstRenderableOffset: Int
    var stats: [Int: Int]
    var id: String { content.itemId }

    init(content: ChapterContent, stats: [Int: Int] = [:]) {
        self.content = content
        self.stats = stats
        let list: [RenderableBlock] = content.blocks.enumerated().compactMap { offset, block in
            let ok = block.isImage || !block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return ok ? RenderableBlock(offset: offset, block: block) : nil
        }
        self.renderableBlocks = list
        self.firstRenderableOffset = list.first?.offset ?? 0
    }
}

private struct CommentSheetTarget: Identifiable {
    var id: String { "\(itemId)|\(paraIndex)" }
    let bookId: String
    let itemId: String
    let paraIndex: Int
    let quote: String
    let totalHint: Int
}

private struct FullscreenImageItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Zero-overhead UIKit scroll spy:
/// - ZERO per-frame SwiftUI GeometryReaders, PreferenceKeys, or @State/@Published mutations during 120fps scrolling!
/// - Lightweight KVO on UIScrollView.contentOffset only schedules a 280ms idle debounce to read visible UITextViews.
/// - Also reads exact paragraph synchronously on exit / background.
private final class ReaderScrollTracker {
    weak var scrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var settleWorkItem: DispatchWorkItem?
    var onDragBegan: (() -> Void)?
    var onScrollSettled: (() -> Void)?
    var isSuppressed = false
    var lastSavedBlockOffset = 0

    func attach(to sv: UIScrollView) {
        if scrollView === sv { return }
        detach()
        scrollView = sv
        offsetObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            guard let self, !self.isSuppressed else { return }
            if sv.isDragging {
                self.onDragBegan?()
            }
            self.settleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isSuppressed else { return }
                self.onScrollSettled?()
            }
            self.settleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }
    }

    func detach() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        offsetObservation?.invalidate()
        offsetObservation = nil
        scrollView = nil
    }

    /// Walks currently mounted subviews inside UIScrollView (only ~15-25 views in LazyVStack -> <0.1ms)
    /// to find the exact paragraph crossing the top reading line.
    func resolveTopVisibleBlock() -> (itemId: String, offset: Int, minYInViewport: CGFloat)? {
        guard let sv = scrollView else { return nil }
        let contentOffsetY = sv.contentOffset.y
        let topInset = sv.adjustedContentInset.top
        let viewportTop = contentOffsetY + topInset
        let topAnchorY = viewportTop + 52

        var candidates: [(itemId: String, offset: Int, minY: CGFloat, maxY: CGFloat)] = []
        candidates.reserveCapacity(24)

        func scan(_ view: UIView) {
            if view.isHidden || view.alpha < 0.01 { return }
            if let aid = view.accessibilityIdentifier, aid.hasPrefix("fqblk|") {
                let parts = aid.split(separator: "|", maxSplits: 2)
                if parts.count == 3, let offset = Int(parts[2]) {
                    let rect = view.convert(view.bounds, to: sv)
                    if rect.height > 1 {
                        candidates.append((String(parts[1]), offset, rect.minY, rect.maxY))
                    }
                }
                return
            }
            for sub in view.subviews {
                scan(sub)
            }
        }
        scan(sv)
        guard !candidates.isEmpty else { return nil }

        // 1. Block spanning topAnchorY
        if let hit = candidates.first(where: { $0.minY <= topAnchorY && $0.maxY > topAnchorY }) {
            return (hit.itemId, hit.offset, hit.minY - viewportTop)
        }
        // 2. Topmost block still visible below viewport top
        if let hit = candidates.filter({ $0.maxY > viewportTop + 12 }).min(by: { $0.minY < $1.minY }) {
            return (hit.itemId, hit.offset, hit.minY - viewportTop)
        }
        // 3. Fallback closest to topAnchorY
        if let hit = candidates.min(by: { abs($0.minY - topAnchorY) < abs($1.minY - topAnchorY) }) {
            return (hit.itemId, hit.offset, hit.minY - viewportTop)
        }
        return nil
    }
}

private struct ReaderScrollSpy: UIViewRepresentable {
    let tracker: ReaderScrollTracker

    func makeUIView(context: Context) -> SpyView {
        let v = SpyView()
        v.tracker = tracker
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: SpyView, context: Context) {
        uiView.tracker = tracker
        uiView.tryAttach()
    }

    final class SpyView: UIView {
        weak var tracker: ReaderScrollTracker?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tryAttach()
            DispatchQueue.main.async { [weak self] in
                self?.tryAttach()
            }
        }

        func tryAttach() {
            guard let tracker else { return }
            var cur = superview
            while let v = cur {
                if let sv = v as? UIScrollView {
                    tracker.attach(to: sv)
                    return
                }
                cur = v.superview
            }
        }
    }
}

struct ReaderView: View {
    let launch: ReaderLaunchContext
    @ObservedObject var store: BookshelfStore
    var onRequestClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var chapters: [LoadedChapter] = []
    @State private var catalog: [ChapterSummary] = []
    @State private var bookMeta: BookSummary?
    @State private var activeItemId: String = ""
    @State private var scrollTracker = ReaderScrollTracker()
    @State private var pendingRestoreBlockID: String?
    @State private var isRestoringPosition = false
    @State private var isInitialLoading = true
    @State private var loadError: String?
    @State private var isLoadingPrev = false

    @State private var showChrome = false
    @State private var showCatalog = false
    @State private var showSettings = false
    @State private var commentTarget: CommentSheetTarget?
    @State private var zoomedImage: FullscreenImageItem?
    @State private var imageRetryTokens: [String: Int] = [:]
    @State private var inFlightNextIds: Set<String> = []
    @State private var inFlightStatsIds: Set<String> = []
    @State private var savedSystemBrightness: CGFloat?

    private var activeChapter: ChapterContent? {
        chapters.first(where: { $0.content.itemId == activeItemId })?.content ?? chapters.first?.content
    }

    private var theme: ReaderPaperTheme { store.paperTheme }
    private var bg: Color { theme.bg }
    private var fg: Color { theme.text }
    private var muted: Color { theme.muted }
    private var surface: Color { theme.surface }

    private func blockScrollID(itemId: String, offset: Int) -> String {
        "fqblk|\(itemId)|\(offset)"
    }

    private func closeReader() {
        persistCurrentPosition(immediate: true)
        scrollTracker.detach()
        if let onRequestClose {
            onRequestClose()
        } else {
            dismiss()
        }
    }

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()

            if isInitialLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(ReaderTheme.accent)
                    Text(launch.sourceKind == .qimaoNative ? "正在拉取七猫章节包…" : "正在加载正文…")
                        .font(.subheadline)
                        .foregroundColor(muted)
                    if launch.sourceKind == .qimaoNative {
                        Text("首次打开整本缓存，之后秒开离线可读")
                            .font(.caption2)
                            .foregroundColor(muted.opacity(0.8))
                    }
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
                        Button("返回") { closeReader() }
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

            // Minimalist bottom status bar (chapter progress + time + battery, like official Fanqie)
            if store.showReaderStatusBar && !showChrome && !isInitialLoading && !chapters.isEmpty {
                VStack {
                    Spacer()
                    ReaderFooterStatusBar(
                        chapter: activeChapter,
                        totalCatalogCount: catalog.count,
                        fg: muted,
                        bg: bg
                    )
                }
                .allowsHitTesting(false)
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
                        .foregroundColor(theme.isDark ? .black : .white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background((theme.isDark ? Color.white : Color.black).opacity(0.90))
                        .clipShape(Capsule())
                        .padding(.bottom, showChrome ? 92 : 46)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .onAppear {
            if store.keepScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = true
            }
            if savedSystemBrightness == nil {
                savedSystemBrightness = UIScreen.main.brightness
            }
            applyReaderBrightness()
            scrollTracker.onDragBegan = {
                if showChrome {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showChrome = false
                    }
                }
            }
            scrollTracker.onScrollSettled = {
                handleScrollSettled()
            }
            if chapters.isEmpty {
                Task { await loadInitial(targetItemId: launch.itemId) }
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if let orig = savedSystemBrightness, !store.followSystemBrightness {
                UIScreen.main.brightness = orig
            }
            persistCurrentPosition(immediate: true)
            scrollTracker.detach()
            if launch.sourceKind == .qimaoNative {
                QimaoEngine.shared.releaseActiveZipMemory()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                persistCurrentPosition(immediate: true)
            }
        }
        .onChange(of: store.keepScreenAwake) { awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onChange(of: store.followSystemBrightness) { _ in
            applyReaderBrightness()
        }
        .onChange(of: store.readerBrightness) { _ in
            if !store.followSystemBrightness {
                UIScreen.main.brightness = CGFloat(store.readerBrightness)
            }
        }
        .sheet(isPresented: $showCatalog) {
            CatalogSheet(
                bookName: bookMeta?.bookName ?? launch.bookName,
                catalog: catalog,
                currentItemId: activeItemId,
                isDark: theme.isDark
            ) { chosen in
                showCatalog = false
                Task { await jumpToChapter(itemId: chosen.itemId) }
            }
        }
        .sheet(isPresented: $showSettings) {
            ReaderSettingsSheet(store: store)
        }
        .sheet(item: $commentTarget) { target in
            ParagraphCommentsSheet(target: target, theme: theme)
        }
        .fullScreenCover(item: $zoomedImage) { item in
            FullscreenImageViewer(url: item.url) { msg in
                store.showToast(msg)
            }
        }
    }

    private func applyReaderBrightness() {
        if store.followSystemBrightness {
            if let orig = savedSystemBrightness {
                UIScreen.main.brightness = orig
            }
        } else {
            UIScreen.main.brightness = CGFloat(store.readerBrightness)
        }
    }

    // MARK: - Seamless Vertical Infinite Scrolling

    private var infiniteScrollReader: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ReaderScrollSpy(tracker: scrollTracker)
                        .frame(width: 1, height: 0.5)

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
                            .padding(.vertical, 14)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoadingPrev)
                    }

                    ForEach(Array(chapters.enumerated()), id: \.element.id) { idx, loaded in
                        chapterSection(loaded: loaded, isFirst: idx == 0)
                            .id(loaded.id)
                    }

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
                            .padding(.vertical, 38)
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
                .padding(.bottom, store.showReaderStatusBar ? 54 : 36)
            }
            .opacity(isRestoringPosition ? 0 : 1)
            .onAppear {
                performPendingRestoreIfNeeded(proxy: proxy)
            }
            .onChange(of: pendingRestoreBlockID) { _ in
                performPendingRestoreIfNeeded(proxy: proxy)
            }
        }
    }

    private func performPendingRestoreIfNeeded(proxy: ScrollViewProxy) {
        guard let targetID = pendingRestoreBlockID else { return }
        pendingRestoreBlockID = nil
        isRestoringPosition = true
        scrollTracker.isSuppressed = true
        DispatchQueue.main.async {
            var tx1 = Transaction()
            tx1.disablesAnimations = true
            withTransaction(tx1) {
                proxy.scrollTo(targetID, anchor: .top)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                var tx2 = Transaction()
                tx2.disablesAnimations = true
                withTransaction(tx2) {
                    proxy.scrollTo(targetID, anchor: .top)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    withAnimation(.easeOut(duration: 0.12)) {
                        isRestoringPosition = false
                    }
                    scrollTracker.isSuppressed = false
                }
            }
        }
    }

    /// Runs ONLY 280ms after scrolling settles (never during active 120fps scroll!).
    private func handleScrollSettled() {
        guard !isRestoringPosition, pendingRestoreBlockID == nil,
              let hit = scrollTracker.resolveTopVisibleBlock(),
              let loaded = chapters.first(where: { $0.id == hit.itemId }) else {
            return
        }
        let effectiveOffset = (hit.offset == loaded.firstRenderableOffset && hit.minYInViewport > 88) ? 0 : hit.offset
        scrollTracker.lastSavedBlockOffset = effectiveOffset

        if hit.itemId != activeItemId {
            // Chapter changed: update active chapter title/status bar and store
            markActiveChapter(loaded.content, blockOffset: effectiveOffset, immediate: false)
            ensureParagraphStats(for: loaded.content.itemId)
            if launch.sourceKind == .fanqieAPI, let nextId = loaded.content.nextItemId, !nextId.isEmpty {
                preloadChapter(nextId)
            }
        } else {
            // Same chapter: save exact paragraph offset SILENTLY (ZERO @State / @Published redraw!)
            store.recordLiveBlockOffset(
                bookId: launch.bookId,
                sourceKind: launch.sourceKind,
                itemId: hit.itemId,
                blockOffset: effectiveOffset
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
                    .padding(.horizontal, store.sidePadding)
                    .padding(.top, 26)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(ch.title)
                    .font(Font(store.fontOption.uiFont(size: CGFloat(store.fontSize + 5), weight: .bold)))
                    .foregroundColor(fg)
                    .lineSpacing(5)
                let sub = ch.totalChapters > 0
                    ? "第 \(ch.chapterIndex + 1) / \(ch.totalChapters) 章 · \(ch.wordCount) 字"
                    : "第 \(ch.chapterIndex + 1) 章 · \(ch.wordCount) 字"
                Text(sub)
                    .font(.caption2)
                    .foregroundColor(muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, store.sidePadding)
            .padding(.top, isFirst ? 20 : 28)
            .padding(.bottom, 22)
            .contentShape(Rectangle())
            .onTapGesture { toggleChrome() }
            .onAppear {
                ensureParagraphStats(for: ch.itemId)
                if launch.sourceKind == .fanqieAPI, let nextId = ch.nextItemId, !nextId.isEmpty {
                    preloadChapter(nextId)
                }
            }

            ForEach(loaded.renderableBlocks) { item in
                blockRow(chapter: ch, offset: item.offset, block: item.block, stats: loaded.stats)
                    .id(blockScrollID(itemId: ch.itemId, offset: item.offset))
                    .onAppear {
                        if item.offset >= max(0, ch.blocks.count - 5),
                           ch.itemId == chapters.last?.content.itemId,
                           let nextId = ch.nextItemId, !nextId.isEmpty {
                            Task { await appendNextChapter(nextId: nextId) }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func blockRow(chapter: ChapterContent, offset: Int, block: ChapterBlock, stats: [Int: Int]) -> some View {
        let trimmed = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let tagID = blockScrollID(itemId: chapter.itemId, offset: offset)
        if block.isImage {
            if let imgURL = BookSourceClient.shared.resolveImageURL(trimmed, sourceKind: launch.sourceKind) {
                let key = imgURL.absoluteString
                let retryToken = imageRetryTokens[key] ?? 0
                CachedImageView(
                    url: imgURL,
                    contentMode: .fit,
                    retryToken: retryToken,
                    placeholder: {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(surface)
                            .frame(maxWidth: .infinity)
                            .frame(height: 180)
                            .overlay(ProgressView().tint(ReaderTheme.accent))
                    },
                    failure: {
                        Button {
                            imageRetryTokens[key] = retryToken + 1
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.clockwise")
                                Text("图片加载失败，点此重试")
                            }
                            .font(.caption)
                            .foregroundColor(muted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .background(surface)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: 420)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onTapGesture {
                    if ImageCacheManager.shared.cachedImage(for: imgURL) != nil {
                        zoomedImage = FullscreenImageItem(url: imgURL)
                    }
                }
                .padding(.horizontal, store.sidePadding)
                .padding(.vertical, 10)
            }
        } else if !trimmed.isEmpty {
            let pIdx = block.paraIndex
            let count = pIdx.flatMap { stats[$0] } ?? 0
            FanqieParagraphView(
                text: trimmed,
                fontOption: store.fontOption,
                fontSize: CGFloat(store.fontSize),
                lineSpacing: CGFloat(store.lineSpacing),
                firstLineIndent: store.firstLineIndent,
                paperTheme: theme,
                commentCount: count,
                showCommentBubble: store.showParagraphComments && pIdx != nil && launch.sourceKind == .fanqieAPI,
                scrollTagID: tagID,
                onTapComment: {
                    guard let pIdx else { return }
                    commentTarget = CommentSheetTarget(
                        bookId: launch.bookId,
                        itemId: chapter.itemId,
                        paraIndex: pIdx,
                        quote: trimmed,
                        totalHint: count
                    )
                },
                onTapBody: { toggleChrome() }
            )
            .padding(.horizontal, store.sidePadding)
            .padding(.bottom, store.paragraphSpacing)
        }
    }

    private func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showChrome.toggle()
        }
    }

    // MARK: - Solid, Pixel-Aligned Top & Bottom Chrome Bars

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    closeReader()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(fg)
                        .frame(width: 36, height: 36)
                }

                VStack(alignment: .leading, spacing: 2) {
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

                let inShelf = store.isInShelf(launch.bookId, sourceKind: launch.sourceKind)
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
                            blockOffset: scrollTracker.lastSavedBlockOffset,
                            markInShelf: !inShelf,
                            immediate: true,
                            sourceKind: launch.sourceKind
                        )
                        store.showToast(!inShelf ? "已加入书架" : "已移出书架")
                    } else {
                        store.toggleShelf(bookId: launch.bookId, sourceKind: launch.sourceKind)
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
            .background(surface.ignoresSafeArea(edges: .top))
            .overlay(alignment: .bottom) {
                Rectangle().fill(muted.opacity(0.18)).frame(height: 0.5)
            }

            Spacer()

            HStack(spacing: 0) {
                bottomChromeButton(icon: "list.bullet", label: "目录") {
                    showCatalog = true
                }
                bottomChromeButton(
                    icon: store.isDarkMode ? "sun.max.fill" : "moon.fill",
                    label: store.isDarkMode ? "白天" : "夜晚"
                ) {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        store.isDarkMode.toggle()
                    }
                }
                if launch.sourceKind == .qimaoNative {
                    bottomChromeButton(
                        icon: "bubble.left.and.bubble.right",
                        label: "无段评",
                        tint: muted.opacity(0.65)
                    ) {
                        store.showToast("当前七猫原生源暂不支持段评")
                    }
                } else {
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
                }
                bottomChromeButton(icon: "textformat.size", label: "排版") {
                    showSettings = true
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(surface.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) {
                Rectangle().fill(muted.opacity(0.18)).frame(height: 0.5)
            }
        }
    }

    private func bottomChromeButton(icon: String, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 24, height: 22)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(tint ?? fg)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Networking & Seamless Chapter Loading

    private func loadInitial(targetItemId: String?) async {
        isInitialLoading = true
        loadError = nil
        do {
            async let metaTask = try? BookSourceClient.shared.fetchBookDetail(bookId: launch.bookId, sourceKind: launch.sourceKind)
            async let catalogTask = try? BookSourceClient.shared.fetchChapters(bookId: launch.bookId, sourceKind: launch.sourceKind)
            let meta = await metaTask
            let list = (await catalogTask) ?? []
            if let meta { bookMeta = meta }
            if !list.isEmpty { catalog = list }

            let savedRecord = store.book(for: launch.bookId, sourceKind: launch.sourceKind)
            let savedItemId = savedRecord?.itemId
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

            let firstCh = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: startId, sourceKind: launch.sourceKind)
            let loadedFirst = LoadedChapter(content: firstCh)

            // Restore exact paragraph offset when re-entering the same saved chapter!
            let rawRestoreOffset = store.savedBlockOffset(for: launch.bookId, sourceKind: launch.sourceKind, itemId: firstCh.itemId)
            let restoreOffset: Int
            if rawRestoreOffset > 0, !loadedFirst.renderableBlocks.isEmpty {
                restoreOffset = loadedFirst.renderableBlocks
                    .min(by: { abs($0.offset - rawRestoreOffset) < abs($1.offset - rawRestoreOffset) })?.offset ?? 0
            } else {
                restoreOffset = 0
            }

            chapters = [loadedFirst]
            activeItemId = firstCh.itemId
            scrollTracker.lastSavedBlockOffset = restoreOffset
            if restoreOffset > 0 {
                isRestoringPosition = true
                pendingRestoreBlockID = blockScrollID(itemId: firstCh.itemId, offset: restoreOffset)
            } else {
                isRestoringPosition = false
                pendingRestoreBlockID = nil
            }
            isInitialLoading = false
            markActiveChapter(firstCh, blockOffset: restoreOffset, immediate: false)
            ensureParagraphStats(for: firstCh.itemId)

            if launch.sourceKind == .fanqieAPI, let nextId = firstCh.nextItemId, !nextId.isEmpty {
                preloadChapter(nextId)
            }
        } catch {
            loadError = launch.sourceKind == .qimaoNative
                ? "七猫章节包拉取失败，请检查网络或重试"
                : "加载失败，请检查网络或书源地址"
            isInitialLoading = false
        }
    }

    private func jumpToChapter(itemId: String) async {
        isInitialLoading = true
        loadError = nil
        pendingRestoreBlockID = nil
        isRestoringPosition = false
        do {
            let ch = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: itemId, sourceKind: launch.sourceKind)
            chapters = [LoadedChapter(content: ch)]
            activeItemId = ch.itemId
            scrollTracker.lastSavedBlockOffset = 0
            isInitialLoading = false
            markActiveChapter(ch, blockOffset: 0, immediate: true)
            ensureParagraphStats(for: ch.itemId)
            if launch.sourceKind == .fanqieAPI, let nextId = ch.nextItemId, !nextId.isEmpty {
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
        defer { inFlightNextIds.remove(nextId) }
        do {
            let ch = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: nextId, sourceKind: launch.sourceKind)
            if !chapters.contains(where: { $0.id == ch.itemId }) {
                // Keep up to 60 chapters in LazyVStack (plain text is tiny; prevents mid-read scroll jump!)
                chapters.append(LoadedChapter(content: ch, stats: [:]))
                ensureParagraphStats(for: ch.itemId)
            }
        } catch {}
    }

    private func prependPreviousChapter(prevId: String, proxy: ScrollViewProxy, anchorId: String) async {
        guard !chapters.contains(where: { $0.id == prevId }), !isLoadingPrev else { return }
        isLoadingPrev = true
        defer { isLoadingPrev = false }
        do {
            let ch = try await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: prevId, sourceKind: launch.sourceKind)
            chapters.insert(LoadedChapter(content: ch, stats: [:]), at: 0)
            ensureParagraphStats(for: ch.itemId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                proxy.scrollTo(anchorId, anchor: .top)
            }
        } catch {}
    }

    private func preloadChapter(_ itemId: String) {
        let kind = launch.sourceKind
        guard kind == .fanqieAPI else { return }
        Task.detached(priority: .utility) {
            _ = try? await BookSourceClient.shared.fetchChapter(bookId: launch.bookId, itemId: itemId, sourceKind: kind)
        }
    }

    private func ensureParagraphStats(for itemId: String) {
        guard launch.sourceKind == .fanqieAPI,
              store.showParagraphComments,
              !inFlightStatsIds.contains(itemId),
              let idx = chapters.firstIndex(where: { $0.id == itemId }),
              chapters[idx].stats.isEmpty else { return }
        inFlightStatsIds.insert(itemId)
        Task {
            defer { inFlightStatsIds.remove(itemId) }
            if let map = try? await BookSourceClient.shared.fetchParagraphStats(bookId: launch.bookId, itemId: itemId, sourceKind: launch.sourceKind),
               let pos = chapters.firstIndex(where: { $0.id == itemId }) {
                chapters[pos].stats = map
            }
        }
    }

    private func markActiveChapter(_ ch: ChapterContent, blockOffset: Int, immediate: Bool = false) {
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
            totalChapters: max(ch.totalChapters, catalog.count),
            blockOffset: blockOffset,
            immediate: immediate,
            sourceKind: launch.sourceKind
        )
    }

    private func persistCurrentPosition(immediate: Bool) {
        if !isRestoringPosition,
           let hit = scrollTracker.resolveTopVisibleBlock(),
           let loaded = chapters.first(where: { $0.id == hit.itemId }) {
            let effectiveOffset = (hit.offset == loaded.firstRenderableOffset && hit.minYInViewport > 88) ? 0 : hit.offset
            scrollTracker.lastSavedBlockOffset = effectiveOffset
            markActiveChapter(loaded.content, blockOffset: effectiveOffset, immediate: immediate)
            if immediate { store.flushPendingSave() }
            return
        }
        if let ch = activeChapter {
            markActiveChapter(ch, blockOffset: scrollTracker.lastSavedBlockOffset, immediate: immediate)
        }
        if immediate {
            store.flushPendingSave()
        }
    }
}

// MARK: - Minimalist Reader Footer Status Bar (Progress + Time + Battery)

private struct ReaderFooterStatusBar: View {
    let chapter: ChapterContent?
    let totalCatalogCount: Int
    let fg: Color
    let bg: Color

    @State private var now = Date()
    @State private var batteryLevel: Float = UIDevice.current.batteryLevel
    @State private var batteryState: UIDevice.BatteryState = UIDevice.current.batteryState

    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var progressLabel: String {
        guard let ch = chapter else { return "" }
        let total = max(ch.totalChapters, totalCatalogCount)
        if total > 0 {
            let pct = min(100.0, max(0.0, Double(ch.chapterIndex + 1) / Double(total) * 100.0))
            return String(format: "%d/%d · %.1f%%", ch.chapterIndex + 1, total, pct)
        }
        return "第 \(ch.chapterIndex + 1) 章"
    }

    private var batteryIconName: String {
        if batteryState == .charging || batteryState == .full {
            return "battery.100.bolt"
        }
        if batteryLevel < 0 { return "battery.100" }
        if batteryLevel >= 0.85 { return "battery.100" }
        if batteryLevel >= 0.60 { return "battery.75" }
        if batteryLevel >= 0.35 { return "battery.50" }
        if batteryLevel >= 0.15 { return "battery.25" }
        return "battery.0"
    }

    var body: some View {
        HStack(spacing: 8) {
            if let title = chapter?.title, !title.isEmpty {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if !progressLabel.isEmpty {
                Text(progressLabel)
                    .monospacedDigit()
            }
            Text(Self.timeFormatter.string(from: now))
                .monospacedDigit()
            HStack(spacing: 2) {
                Image(systemName: batteryIconName)
                    .font(.system(size: 11))
                if batteryLevel >= 0 {
                    Text("\(Int((batteryLevel * 100).rounded()))%")
                        .monospacedDigit()
                }
            }
        }
        .font(.system(size: 10.5, weight: .regular))
        .foregroundColor(fg.opacity(0.78))
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 2)
        .background(bg.opacity(0.92).ignoresSafeArea(edges: .bottom))
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshStatus()
        }
        .onReceive(timer) { _ in
            refreshStatus()
        }
    }

    private func refreshStatus() {
        now = Date()
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
    }
}

// MARK: - Fullscreen Image Viewer (Pinch-to-Zoom + Double-Tap + Save to Photos)

private final class PhotoSaver: NSObject {
    private static var active: [ObjectIdentifier: PhotoSaver] = [:]
    private var completion: ((String) -> Void)?

    static func save(_ image: UIImage, completion: @escaping (String) -> Void) {
        let saver = PhotoSaver()
        saver.completion = completion
        active[ObjectIdentifier(saver)] = saver
        UIImageWriteToSavedPhotosAlbum(image, saver, #selector(didFinish(_:didFinishSavingWithError:contextInfo:)), nil)
    }

    @objc private func didFinish(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer?) {
        let cb = completion
        completion = nil
        Self.active.removeValue(forKey: ObjectIdentifier(self))
        if let error {
            cb?("保存失败：\(error.localizedDescription)")
        } else {
            cb?("已保存到系统相册")
        }
    }
}

private struct FullscreenImageViewer: View {
    let url: URL
    let onMessage: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var uiImage: UIImage?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1.0), 4.0)
                            }
                            .onEnded { _ in
                                if scale <= 1.02 {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                        scale = 1.0
                                        lastScale = 1.0
                                        offset = .zero
                                        lastOffset = .zero
                                    }
                                } else {
                                    lastScale = scale
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1.01 else { return }
                                offset = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                lastOffset = offset
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            if scale > 1.1 {
                                scale = 1.0
                                lastScale = 1.0
                                offset = .zero
                                lastOffset = .zero
                            } else {
                                scale = 2.2
                                lastScale = 2.2
                            }
                        }
                    }
                    .onTapGesture(count: 1) {
                        dismiss()
                    }
            } else {
                ProgressView().tint(.white)
            }

            VStack {
                HStack {
                    if let uiImage {
                        Button {
                            PhotoSaver.save(uiImage) { msg in
                                onMessage(msg)
                            }
                        } label: {
                            Label("保存图片", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.18))
                                .clipShape(Capsule())
                        }
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                Spacer()
            }
        }
        .task {
            uiImage = await ImageCacheManager.shared.loadImage(from: url)
        }
    }
}

// MARK: - Paragraph Comments Sheet (段评)

private struct ParagraphCommentsSheet: View {
    let target: CommentSheetTarget
    let theme: ReaderPaperTheme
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
                    .background(theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if isLoading {
                        ProgressView("加载段评中…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else if let errorMsg, comments.isEmpty {
                        VStack(spacing: 10) {
                            Text(errorMsg)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                            Button("重试") {
                                Task { await loadFirst() }
                            }
                            .buttonStyle(.bordered)
                        }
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
                                            .foregroundColor(theme.muted)
                                        Spacer()
                                        HStack(spacing: 3) {
                                            Image(systemName: "hand.thumbsup")
                                                .font(.caption2)
                                            Text("\(c.likes)")
                                                .font(.caption2)
                                        }
                                        .foregroundColor(theme.muted)
                                    }
                                    Text(c.cleanText)
                                        .font(.subheadline)
                                        .foregroundColor(theme.text)
                                        .lineSpacing(4)
                                    if !c.formattedDate.isEmpty {
                                        Text(c.formattedDate)
                                            .font(.caption2)
                                            .foregroundColor(theme.muted.opacity(0.8))
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.surface)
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
            .background(theme.bg.ignoresSafeArea())
            .navigationTitle("段评（\(ReaderTheme.formatCount(max(total, target.totalHint)))）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .preferredColorScheme(theme.isDark ? .dark : .light)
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
                Section("阅读纸张主题") {
                    HStack(spacing: 10) {
                        ForEach(ReaderPaperTheme.allCases) { opt in
                            let selected = store.paperTheme == opt
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    store.paperTheme = opt
                                }
                            } label: {
                                VStack(spacing: 5) {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(opt.bg)
                                        .frame(height: 32)
                                        .overlay(
                                            Text("Aa")
                                                .font(.caption.weight(.bold))
                                                .foregroundColor(opt.text)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(selected ? ReaderTheme.accent : Color.secondary.opacity(0.28), lineWidth: selected ? 2 : 0.8)
                                        )
                                    Text(opt.title)
                                        .font(.caption2.weight(selected ? .semibold : .regular))
                                        .foregroundColor(selected ? ReaderTheme.accent : .primary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("屏幕亮度") {
                    Toggle("跟随系统亮度", isOn: $store.followSystemBrightness)
                        .tint(ReaderTheme.accent)
                    if !store.followSystemBrightness {
                        HStack(spacing: 10) {
                            Image(systemName: "sun.min")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Slider(value: $store.readerBrightness, in: 0.05...1.0)
                                .tint(ReaderTheme.accent)
                            Image(systemName: "sun.max")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section("字体") {
                    HStack(spacing: 8) {
                        ForEach(ReaderFontOption.allCases) { opt in
                            Button {
                                store.fontOption = opt
                            } label: {
                                Text(opt.title)
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(store.fontOption == opt ? ReaderTheme.accent : Color.secondary.opacity(0.15))
                                    .foregroundColor(store.fontOption == opt ? .white : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("排版（对齐原版番茄小说）") {
                    sliderRow(title: "字号", value: $store.fontSize, range: 14...28, step: 0.5, unit: "pt")
                    sliderRow(title: "行距", value: $store.lineSpacing, range: 4...20, step: 1, unit: "pt")
                    sliderRow(title: "段距", value: $store.paragraphSpacing, range: 6...28, step: 1, unit: "pt")
                    sliderRow(title: "页边距", value: $store.sidePadding, range: 12...32, step: 1, unit: "pt")
                    Toggle("首行缩进（两格）", isOn: $store.firstLineIndent)
                }

                Section("阅读体验") {
                    Picker("返回动画", selection: Binding(
                        get: { store.readerCloseStyle },
                        set: { store.readerCloseStyle = $0 }
                    )) {
                        ForEach(ReaderCloseStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("显示底部时间与电量", isOn: $store.showReaderStatusBar)
                    Toggle("显示句尾段评气泡", isOn: $store.showParagraphComments)
                    Toggle("阅读时保持屏幕常亮", isOn: $store.keepScreenAwake)
                }
            }
            .navigationTitle("排版设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(store.isDarkMode ? .dark : .light)
        .presentationDetents([.medium, .large])
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        let v = value.wrappedValue
        let formatted = v == v.rounded() ? "\(Int(v)) \(unit)" : String(format: "%.1f %@", v, unit)
        return VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted).foregroundColor(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
                .tint(ReaderTheme.accent)
        }
    }
}
