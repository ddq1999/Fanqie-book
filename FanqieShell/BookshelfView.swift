import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct BookshelfView: View {
    @ObservedObject var store: BookshelfStore
    let onOpenReader: (ReaderLaunchContext) -> Void

    enum Tab: String, CaseIterable {
        case shelf = "书架"
        case recent = "最近阅读"
    }

    @State private var selectedTab: Tab = .shelf
    @State private var query: String = ""
    @State private var shareItem: ShareSheetItem?
    @State private var showImporter = false
    @AppStorage("fanqieshell.shelf.gridMode") private var isGridMode: Bool = true

    private let gridColumns = [
        GridItem(.flexible(), spacing: 18),
        GridItem(.flexible(), spacing: 18),
        GridItem(.flexible(), spacing: 18)
    ]

    private var filteredShelf: [BookItem] { filter(store.shelfBooks) }
    private var filteredRecent: [BookItem] { filter(store.recentBooks) }

    private func filter(_ list: [BookItem]) -> [BookItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.bookName.lowercased().contains(q)
            || $0.author.lowercased().contains(q)
            || $0.category.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isGridMode {
                    gridScrollContent
                } else {
                    listContent
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("书架")
            .onAppear { store.isShelfTabVisible = true }
            .onDisappear { store.isShelfTabVisible = false }
            .searchable(text: $query, prompt: "搜索书名 / 作者 / 分类")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            store.isDarkMode.toggle()
                        }
                    } label: {
                        Image(systemName: store.isDarkMode ? "sun.max.fill" : "moon.fill")
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isGridMode.toggle()
                        }
                    } label: {
                        Image(systemName: isGridMode ? "list.bullet" : "square.grid.2x2")
                    }

                    Menu {
                        Button {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                if let fileURL = store.makeBackupFileURL() {
                                    shareItem = ShareSheetItem(url: fileURL)
                                }
                            }
                        } label: {
                            Label("导出备份（换签迁移）", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                showImporter = true
                            }
                        } label: {
                            Label("导入备份恢复数据", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityShareView(url: item.url)
            }
            .sheet(isPresented: $showImporter) {
                JSONDocumentPicker(
                    onPick: { url in
                        showImporter = false
                        store.importBackup(from: url)
                    },
                    onError: { msg in
                        showImporter = false
                        store.showToast(msg)
                    }
                )
            }
        }
    }

    private var gridScrollContent: some View {
        let activeList = selectedTab == .shelf ? filteredShelf : filteredRecent
        return ScrollView {
            VStack(spacing: 16) {
                Picker("分类", selection: $selectedTab) {
                    Text("书架 (\(store.shelfBooks.count))").tag(Tab.shelf)
                    Text("最近阅读 (\(store.recentBooks.count))").tag(Tab.recent)
                }
                .pickerStyle(.segmented)

                if activeList.isEmpty {
                    emptyStateView
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    LazyVGrid(columns: gridColumns, alignment: .center, spacing: 20) {
                        ForEach(activeList) { book in
                            gridCard(book)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var listContent: some View {
        let activeList = selectedTab == .shelf ? filteredShelf : filteredRecent
        return List {
            Section {
                Picker("分类", selection: $selectedTab) {
                    Text("书架 (\(store.shelfBooks.count))").tag(Tab.shelf)
                    Text("最近阅读 (\(store.recentBooks.count))").tag(Tab.recent)
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }

            if activeList.isEmpty {
                Section {
                    emptyStateView.listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(activeList) { book in
                        bookRow(book)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func openBook(_ book: BookItem) {
        onOpenReader(ReaderLaunchContext(
            bookId: book.bookId,
            bookName: book.bookName,
            author: book.author,
            category: book.category,
            coverURL: book.coverURL,
            itemId: book.itemId.isEmpty ? nil : book.itemId,
            sourceKind: book.effectiveSourceKind
        ))
    }

    @ViewBuilder
    private func gridCard(_ book: BookItem) -> some View {
        Button { openBook(book) } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverImageView(rawURL: book.coverURL, sourceKind: book.effectiveSourceKind)
                    .aspectRatio(0.75, contentMode: .fit)
                    .overlay(alignment: .topLeading) {
                        if book.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .padding(5)
                                .background(ReaderTheme.accent)
                                .clipShape(Circle())
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if selectedTab == .recent {
                            Button {
                                store.toggleShelf(bookId: book.bookId, sourceKind: book.effectiveSourceKind)
                            } label: {
                                Image(systemName: book.inShelf ? "bookmark.fill" : "plus")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 24, height: 24)
                                    .background(book.inShelf ? ReaderTheme.accent : Color.black.opacity(0.62))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .padding(5)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if book.effectiveSourceKind == .qimaoNative {
                            Text("七猫")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.84))
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .padding(.leading, 5)
                                .padding(.bottom, 6)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let ratio = book.progressRatio {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.black.opacity(0.32))
                                    Rectangle().fill(ReaderTheme.accent).frame(width: g.size.width * ratio)
                                }
                            }
                            .frame(height: 3)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .background(
                        GeometryReader { g in
                            Color.clear
                                .onAppear {
                                    store.shelfCoverFrames[book.compositeKey] = g.frame(in: .global)
                                }
                                .onChange(of: g.frame(in: .global)) { rect in
                                    store.shelfCoverFrames[book.compositeKey] = rect
                                }
                        }
                    )
                    .shadow(color: .black.opacity(store.isDarkMode ? 0.35 : 0.10), radius: 4, y: 2)

                Text(book.bookName)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let compact = book.compactProgressText {
                    Text(compact).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                } else if !book.author.isEmpty {
                    Text(book.author).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: 100)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .buttonStyle(.plain)
        .contextMenu { bookContextMenu(book) }
    }

    @ViewBuilder
    private func bookRow(_ book: BookItem) -> some View {
        Button { openBook(book) } label: {
            HStack(spacing: 12) {
                CoverImageView(rawURL: book.coverURL, sourceKind: book.effectiveSourceKind)
                    .frame(width: 48, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .background(
                        GeometryReader { g in
                            Color.clear
                                .onAppear {
                                    store.shelfCoverFrames[book.compositeKey] = g.frame(in: .global)
                                }
                                .onChange(of: g.frame(in: .global)) { rect in
                                    store.shelfCoverFrames[book.compositeKey] = rect
                                }
                        }
                    )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        if book.pinned {
                            Image(systemName: "pin.fill").font(.caption2).foregroundColor(ReaderTheme.accent)
                        }
                        Text(book.bookName).font(.subheadline.weight(.semibold)).foregroundColor(.primary).lineLimit(1)
                        if book.effectiveSourceKind == .qimaoNative {
                            Text("七猫")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.purple.opacity(0.14))
                                .foregroundColor(.purple)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    let meta = [book.author, book.category].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !meta.isEmpty { Text(meta).font(.caption).foregroundColor(.secondary).lineLimit(1) }
                    if !book.chapterTitle.isEmpty { Text(book.chapterTitle).font(.caption).foregroundColor(.secondary).lineLimit(1) }
                    if let progressText = book.progressText, let ratio = book.progressRatio {
                        HStack(spacing: 6) {
                            ProgressView(value: ratio).tint(ReaderTheme.accent).frame(maxWidth: 96)
                            Text(progressText).font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if selectedTab == .shelf {
                Button(role: .destructive) {
                    store.removeFromShelf(bookId: book.bookId, sourceKind: book.effectiveSourceKind)
                } label: {
                    Label("移出", systemImage: "bookmark.slash")
                }
            } else {
                Button(role: .destructive) {
                    store.deleteRecord(bookId: book.bookId, sourceKind: book.effectiveSourceKind)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button { store.togglePin(bookId: book.bookId, sourceKind: book.effectiveSourceKind) } label: {
                Label(book.pinned ? "取消置顶" : "置顶", systemImage: book.pinned ? "pin.slash" : "pin")
            }
            .tint(ReaderTheme.accent)
        }
        .contextMenu { bookContextMenu(book) }
    }

    @ViewBuilder
    private func bookContextMenu(_ book: BookItem) -> some View {
        Button { openBook(book) } label: { Label("继续阅读", systemImage: "book") }
        Button { store.togglePin(bookId: book.bookId, sourceKind: book.effectiveSourceKind) } label: {
            Label(book.pinned ? "取消置顶" : "置顶", systemImage: book.pinned ? "pin.slash" : "pin")
        }
        if book.effectiveSourceKind == .qimaoNative {
            Divider()
            Button {
                Task {
                    store.showToast("正在更新《\(book.bookName)》缓存…")
                    do {
                        let count = try await QimaoEngine.shared.refreshBookCache(bookId: book.bookId)
                        store.showToast("已更新最新缓存（共 \(count) 章）")
                    } catch {
                        store.showToast("更新缓存失败，请检查网络")
                    }
                }
            } label: {
                Label("更新连载缓存", systemImage: "arrow.clockwise")
            }
            Button {
                Task {
                    store.showToast("正在导出《\(book.bookName)》TXT…")
                    do {
                        let url = try await QimaoEngine.shared.exportBookAsTXT(
                            bookId: book.bookId,
                            fallbackName: book.bookName,
                            fallbackAuthor: book.author
                        )
                        shareItem = ShareSheetItem(url: url)
                    } catch {
                        store.showToast("导出失败：\(error.localizedDescription)")
                    }
                }
            } label: {
                Label("导出整本 TXT", systemImage: "doc.text")
            }
        }
        Divider()
        if book.inShelf {
            Button(role: .destructive) {
                store.removeFromShelf(bookId: book.bookId, sourceKind: book.effectiveSourceKind)
            } label: {
                Label("移出书架", systemImage: "bookmark.slash")
            }
        } else {
            Button { store.toggleShelf(bookId: book.bookId, sourceKind: book.effectiveSourceKind) } label: {
                Label("加入书架", systemImage: "bookmark")
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: selectedTab == .shelf ? "books.vertical" : "clock")
                .font(.largeTitle)
                .foregroundColor(.secondary.opacity(0.7))
            Text(selectedTab == .shelf ? "书架还是空的" : "还没有阅读记录")
                .font(.subheadline.weight(.medium))
            Text(selectedTab == .shelf
                 ? "前往「书城」搜书加入书架，或在右上角「•••」导入备份。"
                 : "开始阅读后，阅读进度会自动记录在这里。")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
    }
}
