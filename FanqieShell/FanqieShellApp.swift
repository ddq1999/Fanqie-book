import SwiftUI

@main
struct FanqieShellApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var store = BookshelfStore()
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var showBookshelf = false
    @State private var didSeedInitialTheme = false

    private let homeURL = URL(string: "https://fanqiecli.com")!

    var body: some View {
        ZStack {
            store.pageBackgroundColor
                .ignoresSafeArea()

            WebViewContainer(initialURL: homeURL, store: store)
                .ignoresSafeArea(.container, edges: .bottom)

            // Right-edge bookshelf controls:
            // - Non-reader pages: compact edge-docked pill always accessible on the right
            // - Reader pages: completely hidden by default; tap middle area to reveal [Bookmark + Bookshelf]
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    if store.currentRoute.isReading {
                        if store.readerOverlayVisible {
                            readerActionBar
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    } else {
                        compactBookshelfPill
                            .transition(.opacity)
                    }
                }
                .padding(.trailing, 12)
                .padding(.bottom, store.currentRoute.isReading ? 86 : 80)
            }

            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundColor(store.isDarkPage ? .black : .white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background((store.isDarkPage ? Color.white : Color.black).opacity(0.86))
                        .clipShape(Capsule())
                        .padding(.bottom, 136)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(store.isDarkPage ? .dark : .light)
        .onAppear {
            if !didSeedInitialTheme {
                didSeedInitialTheme = true
                if systemColorScheme == .dark {
                    store.applyTheme(red: 13 / 255, green: 13 / 255, blue: 15 / 255, isDark: true)
                } else {
                    store.applyTheme(red: 250 / 255, green: 248 / 255, blue: 245 / 255, isDark: false)
                }
            }
        }
        .sheet(isPresented: $showBookshelf) {
            BookshelfView(store: store)
        }
    }

    private var pillBackground: Color {
        store.isDarkPage ? Color(white: 0.16).opacity(0.90) : Color.white.opacity(0.90)
    }

    private var pillForeground: Color {
        store.isDarkPage ? .white : Color(red: 0.16, green: 0.14, blue: 0.12)
    }

    private var pillBorder: Color {
        store.isDarkPage ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }

    private var compactBookshelfPill: some View {
        let isBookInShelf = store.currentBook?.inShelf == true
        return Button {
            store.requestWebSnapshot()
            showBookshelf = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isBookInShelf ? "bookmark.fill" : "books.vertical.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(isBookInShelf ? .orange : pillForeground)
                Text("书架")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(pillForeground)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(pillBackground)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(pillBorder, lineWidth: 0.8))
            .shadow(color: .black.opacity(store.isDarkPage ? 0.35 : 0.10), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开书架")
    }

    private var readerActionBar: some View {
        let existing = store.currentBook
        let inShelf = existing?.inShelf == true
        let liveItemId = store.currentRoute.itemId
        let needsSync = inShelf && liveItemId != nil && !liveItemId!.isEmpty && existing?.itemId != liveItemId

        return VStack(spacing: 10) {
            Button {
                store.showReaderOverlay()
                store.requestWebSnapshot()
                store.quickBookmarkCurrentBook()
            } label: {
                VStack(spacing: 3) {
                    if store.isBusyFetchingBook {
                        ProgressView()
                            .scaleEffect(0.75)
                            .frame(width: 20, height: 20)
                    } else {
                        Image(systemName: needsSync ? "arrow.triangle.2.circlepath" : (inShelf ? "bookmark.fill" : "bookmark"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor((inShelf || needsSync) ? .orange : pillForeground)
                    }
                    Text(needsSync ? "更新" : (inShelf ? "已存" : "收藏"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor((inShelf || needsSync) ? .orange : pillForeground)
                }
                .frame(width: 44, height: 48)
            }
            .buttonStyle(.plain)
            .disabled(store.isBusyFetchingBook)

            Divider()
                .frame(width: 26)

            Button {
                store.hideReaderOverlay()
                store.requestWebSnapshot()
                showBookshelf = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(pillForeground)
                    Text("书架")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(pillForeground)
                }
                .frame(width: 44, height: 48)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .background(pillBackground)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(pillBorder, lineWidth: 0.8))
        .shadow(color: .black.opacity(store.isDarkPage ? 0.42 : 0.14), radius: 10, y: 3)
    }
}
