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
    @State private var readerLaunch: ReaderLaunchContext?

    var body: some View {
        ZStack {
            TabView {
                BookshelfView(store: store) { ctx in
                    readerLaunch = ctx
                }
                .tabItem {
                    Label("书架", systemImage: "books.vertical.fill")
                }

                DiscoverView(store: store) { ctx in
                    readerLaunch = ctx
                }
                .tabItem {
                    Label("书城", systemImage: "safari.fill")
                }

                SettingsView(store: store)
                    .tabItem {
                        Label("我的", systemImage: "person.fill")
                    }
            }
            .tint(ReaderTheme.accent)

            if let toast = store.toastMessage, readerLaunch == nil {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundColor(store.isDarkMode ? .black : .white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background((store.isDarkMode ? Color.white : Color.black).opacity(0.86))
                        .clipShape(Capsule())
                        .padding(.bottom, 76)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(store.isDarkMode ? .dark : .light)
        .overlay {
            if let ctx = readerLaunch {
                BookCoverReaderHost(launch: ctx, store: store) {
                    readerLaunch = nil
                }
                .id(ctx.id)
                .ignoresSafeArea()
            }
        }
        .onOpenURL { url in
            if url.isFileURL {
                store.importJSONSmartly(from: url)
            }
        }
    }
}
