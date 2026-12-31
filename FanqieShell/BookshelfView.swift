import SwiftUI
import UniformTypeIdentifiers
import UIKit

private struct ShareSheetItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ActivityShareView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct BookshelfView: View {
    @ObservedObject var store: BookshelfStore
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable {
        case shelf = "书架"
        case recent = "最近阅读"
    }

    @State private var selectedTab: Tab = .shelf
    @State private var query: String = ""
    @State private var shareItem: ShareSheetItem?
    @State private var showImporter = false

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
        NavigationView {
            List {
                if let bookId = store.currentRoute.bookId {
                    Section {
                        currentBookBanner(bookId: bookId)
                    }
                }

                Section {
                    Picker("分类", selection: $selectedTab) {
                        Text("书架 (\(store.shelfBooks.count))").tag(Tab.shelf)
                        Text("最近阅读 (\(store.recentBooks.count))").tag(Tab.recent)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                let activeList = selectedTab == .shelf ? filteredShelf : filteredRecent
                if activeList.isEmpty {
                    Section {
                        emptyStateView
                            .listRowBackground(Color.clear)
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
            .navigationTitle("我的书架")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索书名 / 作者 / 分类")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        if let home = URL(string: "https://fanqiecli.com") {
                            store.open(url: home)
                            dismiss()
                        }
                    } label: {
                        Label("首页", systemImage: "house")
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            if let fileURL = store.makeBackupFileURL() {
                                shareItem = ShareSheetItem(url: fileURL)
                            }
                        } label: {
                            Label("导出备份（换签迁移）", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            showImporter = true
                        } label: {
                            Label("导入备份恢复数据", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityShareView(url: item.url)
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    store.importBackup(from: url)
                }
            }
        }
        .preferredColorScheme(store.isDarkPage ? .dark : .light)
    }

    @ViewBuilder
    private func currentBookBanner(bookId: String) -> some View {
        let existing = store.currentBook
        let inShelf = existing?.inShelf == true
        let liveItemId = store.currentRoute.itemId
        let hasNewerChapter = inShelf && liveItemId != nil && !liveItemId!.isEmpty && existing?.itemId != liveItemId

        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: inShelf ? "bookmark.fill" : "bookmark")
                    .font(.title3)
                    .foregroundColor(inShelf ? .orange : .accentColor)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(existing?.bookName ?? "当前正在浏览的书籍")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if inShelf, let pt = existing?.progressText {
                        Text("已保存进度：\(pt)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else if inShelf {
                        Text("已在书架中，阅读进度自动同步")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else if liveItemId != nil {
                        Text("加入书架将同时保存当前章节进度")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("一键收藏到本地书架")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Button {
                    store.toggleCurrentBookInShelf()
                } label: {
                    if store.isBusyFetchingBook {
                        ProgressView()
                            .frame(width: 64)
                    } else {
                        Text(inShelf ? "移出" : "加入书架")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(inShelf ? Color.secondary.opacity(0.18) : Color.accentColor)
                            .foregroundColor(inShelf ? .primary : .white)
                            .clipShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .disabled(store.isBusyFetchingBook)
            }

            if hasNewerChapter {
                Button {
                    store.syncCurrentBookToLiveChapter()
                } label: {
                    Label("同步为当前正在阅读的章节", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.16))
                        .foregroundColor(.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(store.isBusyFetchingBook)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func bookRow(_ book: BookItem) -> some View {
        Button {
            store.open(url: book.readURL)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                coverView(book)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        if book.pinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundColor(.orange)
                        }
                        Text(book.bookName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    }

                    let meta = [book.author, book.category].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    if !book.chapterTitle.isEmpty {
                        Text(book.chapterTitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    if let progressText = book.progressText, let ratio = book.progressRatio {
                        HStack(spacing: 6) {
                            ProgressView(value: ratio)
                                .tint(.orange)
                                .frame(maxWidth: 96)
                            Text(progressText)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    } else if let progressText = book.progressText {
                        Text(progressText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer(minLength: 4)

                if selectedTab == .recent {
                    Button {
                        store.toggleShelf(bookId: book.bookId)
                    } label: {
                        Image(systemName: book.inShelf ? "bookmark.fill" : "plus.circle")
                            .font(.title3)
                            .foregroundColor(book.inShelf ? .orange : .accentColor)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if selectedTab == .shelf {
                Button(role: .destructive) {
                    store.removeFromShelf(bookId: book.bookId)
                } label: {
                    Label("移出", systemImage: "bookmark.slash")
                }
            } else {
                Button(role: .destructive) {
                    store.deleteRecord(bookId: book.bookId)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                store.togglePin(bookId: book.bookId)
            } label: {
                Label(book.pinned ? "取消置顶" : "置顶", systemImage: book.pinned ? "pin.slash" : "pin")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                store.open(url: book.readURL)
                dismiss()
            } label: {
                Label("继续阅读", systemImage: "book")
            }
            Button {
                store.open(url: book.detailURL)
                dismiss()
            } label: {
                Label("查看详情", systemImage: "info.circle")
            }
            Button {
                store.togglePin(bookId: book.bookId)
            } label: {
                Label(book.pinned ? "取消置顶" : "置顶到顶部", systemImage: book.pinned ? "pin.slash" : "pin")
            }
            Divider()
            if book.inShelf {
                Button(role: .destructive) {
                    store.removeFromShelf(bookId: book.bookId)
                } label: {
                    Label("移出书架", systemImage: "bookmark.slash")
                }
            } else {
                Button {
                    store.toggleShelf(bookId: book.bookId)
                } label: {
                    Label("加入书架", systemImage: "bookmark")
                }
            }
        }
    }

    @ViewBuilder
    private func coverView(_ book: BookItem) -> some View {
        if let url = book.resolvedCoverURL {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    placeholderCover
                }
            }
            .frame(width: 48, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            placeholderCover
        }
    }

    private var placeholderCover: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.secondary.opacity(0.15))
            .frame(width: 48, height: 64)
            .overlay(
                Image(systemName: "book.closed")
                    .foregroundColor(.secondary)
            )
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: selectedTab == .shelf ? "books.vertical" : "clock")
                .font(.largeTitle)
                .foregroundColor(.secondary.opacity(0.7))
            Text(selectedTab == .shelf ? "书架还是空的" : "还没有阅读记录")
                .font(.subheadline.weight(.medium))
            Text(selectedTab == .shelf
                 ? "打开任意书籍后点顶部「加入书架」，或在右上角「•••」导入旧版备份。"
                 : "在网页里打开任意章节后，阅读进度会自动记录在这里（突破网页 12 本限制）。")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}
