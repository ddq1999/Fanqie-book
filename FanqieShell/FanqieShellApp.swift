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

    // Floating bookshelf button position (persisted)
    @AppStorage("fanqieshell.fab.x") private var fabX: Double = -1
    @AppStorage("fanqieshell.fab.y") private var fabY: Double = -1
    @GestureState private var dragOffset: CGSize = .zero

    private let homeURL = URL(string: "https://fanqiecli.com")!

    var body: some View {
        GeometryReader { geo in
            let safeW = geo.size.width
            let safeH = geo.size.height
            let defaultX = safeW - 36
            let defaultY = safeH - 118
            let baseX = fabX < 0 ? defaultX : min(max(fabX, 30), safeW - 30)
            let baseY = fabY < 0 ? defaultY : min(max(fabY, 56), safeH - 72)

            ZStack {
                store.pageBackgroundColor
                    .ignoresSafeArea()

                WebViewContainer(initialURL: homeURL, store: store)
                    .ignoresSafeArea(.container, edges: .bottom)

                floatingBookshelfButton
                    .position(
                        x: min(max(baseX + dragOffset.width, 30), safeW - 30),
                        y: min(max(baseY + dragOffset.height, 56), safeH - 72)
                    )
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .updating($dragOffset) { value, state, _ in
                                state = value.translation
                            }
                            .onEnded { value in
                                let rawX = baseX + value.translation.width
                                let rawY = baseY + value.translation.height
                                // Snap gently to nearest side edge so text stays unobstructed
                                let snappedX = rawX < safeW / 2 ? 32 : safeW - 32
                                let clampedY = min(max(rawY, 64), safeH - 80)
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    fabX = snappedX
                                    fabY = clampedY
                                }
                            }
                    )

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
                            .padding(.bottom, 88)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
                }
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

    private var floatingBookshelfButton: some View {
        let isBookInShelf = store.currentBook?.inShelf == true
        return Button {
            showBookshelf = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(store.isDarkPage ? .white : Color(red: 0.16, green: 0.14, blue: 0.12))
                    .frame(width: 44, height: 44)
                    .background(
                        Circle()
                            .fill(store.isDarkPage ? Color(white: 0.16).opacity(0.88) : Color.white.opacity(0.88))
                            .shadow(color: .black.opacity(store.isDarkPage ? 0.35 : 0.12), radius: 8, y: 2)
                    )
                    .overlay(
                        Circle()
                            .stroke(store.isDarkPage ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 0.8)
                    )

                if isBookInShelf {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 9, height: 9)
                        .offset(x: -1, y: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开书架")
    }
}
