import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: BookshelfStore
    @State private var cacheText = ""
    @State private var showImporter = false
    @State private var exportURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                Section("外观") {
                    Toggle(isOn: $store.isDarkMode) {
                        Label(store.isDarkMode ? "夜晚模式" : "白天模式", systemImage: store.isDarkMode ? "moon.fill" : "sun.max.fill")
                    }
                }

                Section("阅读排版") {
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

                    Toggle("默认显示段评气泡", isOn: $store.showParagraphComments)
                    Toggle("阅读时保持屏幕常亮", isOn: $store.keepScreenAwake)
                }

                Section("书源配置") {
                    TextField("API 根地址", text: $store.sourceBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("恢复默认书源") {
                        store.sourceBaseURL = BookSourceClient.defaultBaseURL
                        store.showToast("已恢复默认书源")
                    }
                }

                Section("缓存与数据") {
                    HStack {
                        Text("离线章节缓存")
                        Spacer()
                        Text(cacheText).foregroundColor(.secondary).font(.caption)
                    }
                    Button(role: .destructive) {
                        BookSourceClient.shared.clearCache()
                        cacheText = BookSourceClient.shared.cacheSizeText()
                        store.showToast("已清空章节缓存")
                    } label: {
                        Text("清除缓存")
                    }
                    Button("导入旧版书架备份 (.json)") {
                        showImporter = true
                    }
                }

                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.2") (Build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "7"))").foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("我的")
            .onAppear {
                cacheText = BookSourceClient.shared.cacheSizeText()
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
}
