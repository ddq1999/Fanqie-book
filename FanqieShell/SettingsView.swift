import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: BookshelfStore
    @State private var cacheText = ""
    @State private var showImporter = false
    @State private var showAddSource = false

    private var activeStatusColor: Color {
        switch store.activeSource.lastCheckOK {
        case .some(true): return .green
        case .some(false): return .red
        case .none: return .secondary.opacity(0.45)
        }
    }

    private var formattedFontSize: String {
        let v = store.fontSize
        return v == v.rounded() ? "\(Int(v)) pt" : String(format: "%.1f pt", v)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("外观与纸张") {
                    Toggle(isOn: $store.isDarkMode) {
                        Label(store.isDarkMode ? "夜晚模式" : "白天模式", systemImage: store.isDarkMode ? "moon.fill" : "sun.max.fill")
                    }

                    HStack(spacing: 10) {
                        ForEach(ReaderPaperTheme.allCases) { opt in
                            let selected = store.paperTheme == opt
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    store.paperTheme = opt
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(opt.bg)
                                        .frame(height: 28)
                                        .overlay(
                                            Text("Aa")
                                                .font(.caption2.weight(.bold))
                                                .foregroundColor(opt.text)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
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
                    .padding(.vertical, 3)
                }

                Section("阅读排版与交互") {
                    HStack {
                        Text("字号")
                        Spacer()
                        Text(formattedFontSize).foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $store.fontSize, in: 14...28, step: 0.5)
                        .tint(ReaderTheme.accent)

                    HStack {
                        Text("行距")
                        Spacer()
                        Text("\(Int(store.lineSpacing)) pt").foregroundColor(.secondary).monospacedDigit()
                    }
                    Slider(value: $store.lineSpacing, in: 4...20, step: 1)
                        .tint(ReaderTheme.accent)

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
                    Toggle("默认显示段评气泡", isOn: $store.showParagraphComments)
                    Toggle("阅读时保持屏幕常亮", isOn: $store.keepScreenAwake)
                }

                Section {
                    NavigationLink {
                        BookSourcesView(store: store)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(ReaderTheme.accent.opacity(0.14))
                                    .frame(width: 34, height: 34)
                                Image(systemName: "server.rack")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(ReaderTheme.accent)
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(store.activeSource.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Circle()
                                        .fill(activeStatusColor)
                                        .frame(width: 6, height: 6)
                                }
                                Text(store.activeSource.hostLabel)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            VStack(alignment: .trailing, spacing: 2) {
                                if let ok = store.activeSource.lastCheckOK {
                                    if ok, let ms = store.activeSource.lastLatencyMs {
                                        Text("\(ms) ms")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                            .foregroundColor(ms < 400 ? .green : (ms < 1000 ? .orange : .red))
                                    } else {
                                        Text("异常")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundColor(.red)
                                    }
                                }
                                Text("\(store.enabledSources.count)/\(store.sources.count) 启用")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    Button {
                        showAddSource = true
                    } label: {
                        Label("添加书源", systemImage: "plus.circle.fill")
                            .foregroundColor(ReaderTheme.accent)
                    }
                } header: {
                    Text("书源配置")
                } footer: {
                    Text("点击上方当前书源进入「书源管理」，支持切换、测速、编辑、排序及导入导出。")
                }

                Section("缓存与数据") {
                    HStack {
                        Text("离线章节与封面缓存")
                        Spacer()
                        Text(cacheText).foregroundColor(.secondary).font(.caption)
                    }
                    Button(role: .destructive) {
                        BookSourceClient.shared.clearCache()
                        cacheText = BookSourceClient.shared.cacheSizeText()
                        store.showToast("已清空章节与图片缓存")
                    } label: {
                        Text("清除全部缓存")
                    }
                    Button("导入旧版书架备份 (.json)") {
                        showImporter = true
                    }
                }

                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.16") (Build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "21"))").foregroundColor(.secondary)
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
            .sheet(isPresented: $showAddSource) {
                BookSourceEditorSheet(store: store, context: .add)
            }
        }
    }
}
