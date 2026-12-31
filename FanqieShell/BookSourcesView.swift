import SwiftUI
import UIKit

struct BookSourcesView: View {
    @ObservedObject var store: BookshelfStore

    @State private var editorContext: SourceEditorContext?
    @State private var editMode: EditMode = .inactive
    @State private var searchQuery = ""
    @State private var showImporter = false
    @State private var shareItem: ShareSheetItem?
    @State private var pendingDeleteSource: BookSourceItem?
    @State private var showResetAlert = false

    private var filteredEnabled: [BookSourceItem] {
        filter(store.enabledSources)
    }

    private var filteredDisabled: [BookSourceItem] {
        filter(store.disabledSources)
    }

    private var healthyCount: Int {
        store.enabledSources.filter { $0.lastCheckOK == true }.count
    }

    private func filter(_ list: [BookSourceItem]) -> [BookSourceItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.name.lowercased().contains(q)
            || $0.normalizedBaseURL.lowercased().contains(q)
            || $0.note.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            summarySection

            if editMode == .active {
                Section {
                    ForEach(store.enabledSources) { src in
                        sourceRow(src, showReorderHint: true)
                    }
                    .onMove(perform: store.moveEnabledSources)
                } header: {
                    Text("拖动右侧手柄调整优先级")
                }
            } else {
                Section {
                    if filteredEnabled.isEmpty {
                        Text(searchQuery.isEmpty ? "暂无启用中的书源" : "没有匹配的启用书源")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(filteredEnabled) { src in
                            sourceRow(src, showReorderHint: false)
                        }
                    }
                } header: {
                    HStack {
                        Text("已启用（\(filteredEnabled.count)）")
                        Spacer()
                        if store.enabledSources.count > 1 {
                            Text("点按切换 · 长按更多")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                if !filteredDisabled.isEmpty {
                    Section {
                        ForEach(filteredDisabled) { src in
                            sourceRow(src, showReorderHint: false)
                        }
                    } header: {
                        Text("已禁用（\(filteredDisabled.count)）")
                    }
                }

                Section {
                    Text("支持兼容 FanqieCLI API 规范的自建或第三方书源（如 /api/home、/api/search、/api/books、/api/health）。切换后书城列表会自动刷新。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        .navigationTitle("书源管理")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(OptionalSearchableModifier(enabled: store.sources.count >= 4, text: $searchQuery))
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if editMode == .active {
                    Button("完成") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            editMode = .inactive
                        }
                    }
                    .fontWeight(.semibold)
                } else {
                    Button {
                        editorContext = .add
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加书源")

                    Menu {
                        Button {
                            Task { await store.checkAllEnabledSources() }
                        } label: {
                            Label("全部测速检测", systemImage: "speedometer")
                        }
                        .disabled(store.isCheckingAllSources)

                        if store.enabledSources.count > 1 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    editMode = .active
                                }
                            } label: {
                                Label("排序管理", systemImage: "arrow.up.arrow.down")
                            }
                        }

                        Divider()

                        Button {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                if let url = store.makeSourcesBackupFileURL() {
                                    shareItem = ShareSheetItem(url: url)
                                }
                            }
                        } label: {
                            Label("导出书源配置 (.json)", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                showImporter = true
                            }
                        } label: {
                            Label("导入书源配置 (.json)", systemImage: "square.and.arrow.down")
                        }

                        Divider()

                        Button {
                            showResetAlert = true
                        } label: {
                            Label("恢复默认书源", systemImage: "arrow.counterclockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(item: $editorContext) { ctx in
            BookSourceEditorSheet(store: store, context: ctx)
        }
        .sheet(item: $shareItem) { item in
            ActivityShareView(url: item.url)
        }
        .sheet(isPresented: $showImporter) {
            JSONDocumentPicker(
                onPick: { url in
                    showImporter = false
                    store.importSources(from: url)
                },
                onError: { msg in
                    showImporter = false
                    store.showToast(msg)
                }
            )
        }
        .alert("删除书源", isPresented: Binding(
            get: { pendingDeleteSource != nil },
            set: { if !$0 { pendingDeleteSource = nil } }
        ), presenting: pendingDeleteSource) { src in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.deleteSource(src.id)
                }
            }
        } message: { src in
            Text("确定删除「\(src.name)」吗？删除后无法恢复。")
        }
        .alert("恢复默认书源", isPresented: $showResetAlert) {
            Button("取消", role: .cancel) {}
            Button("恢复并切换") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.resetBuiltInSource()
                }
            }
        } message: {
            Text("将重置内置书源为官方默认地址（\(BookSourceClient.defaultBaseURL)）并切换为当前使用，不会删除你添加的自定义书源。")
        }
    }

    // MARK: - Summary Header

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(ReaderTheme.accent.opacity(0.14))
                            .frame(width: 42, height: 42)
                        Image(systemName: "server.rack")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(ReaderTheme.accent)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(store.activeSource.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            statusDot(for: store.activeSource)
                        }
                        Text(store.activeSource.hostLabel)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Text("共 \(store.sources.count) 个书源 · 启用 \(store.enabledSources.count) 个" + (healthyCount > 0 ? " · \(healthyCount) 个可用" : ""))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    Button {
                        editorContext = .add
                    } label: {
                        Label("添加书源", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(ReaderTheme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await store.checkAllEnabledSources() }
                    } label: {
                        HStack(spacing: 6) {
                            if store.isCheckingAllSources {
                                ProgressView()
                                    .scaleEffect(0.75)
                                Text("检测中…")
                            } else {
                                Image(systemName: "speedometer")
                                Text("全部测速")
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.secondary.opacity(0.14))
                        .foregroundColor(.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isCheckingAllSources)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Source Row

    @ViewBuilder
    private func sourceRow(_ src: BookSourceItem, showReorderHint: Bool) -> some View {
        let isActive = src.id == store.activeSourceId && src.isEnabled
        let isChecking = store.checkingSourceIds.contains(src.id)

        HStack(spacing: 12) {
            if !showReorderHint {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.activateSource(src.id)
                    }
                } label: {
                    Image(systemName: isActive ? "checkmark.circle.fill" : (src.isEnabled ? "circle" : "slash.circle"))
                        .font(.system(size: 21))
                        .foregroundColor(isActive ? ReaderTheme.accent : (src.isEnabled ? .secondary.opacity(0.55) : .secondary.opacity(0.4)))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(src.name)
                        .font(.subheadline.weight(isActive ? .semibold : .medium))
                        .foregroundColor(src.isEnabled ? .primary : .secondary)
                        .lineLimit(1)

                    if src.kind == .qimaoNative {
                        compactBadge("原生", color: .purple)
                    }
                    if src.isBuiltIn {
                        compactBadge("内置", color: .secondary)
                    }
                    if src.validHeaderCount > 0 {
                        compactBadge("Header×\(src.validHeaderCount)", color: .blue)
                    }
                }

                Text(src.normalizedBaseURL)
                    .font(.caption2.monospaced())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let ok = src.lastCheckOK, !ok, let msg = src.lastCheckMessage, !msg.isEmpty {
                    Text(msg)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .lineLimit(1)
                } else if !src.note.isEmpty {
                    Text(src.note)
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !showReorderHint else { return }
                if isActive {
                    editorContext = .edit(src)
                } else {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.activateSource(src.id)
                    }
                }
            }

            if !showReorderHint {
                HStack(spacing: 8) {
                    latencyBadge(src: src, isChecking: isChecking)

                    Button {
                        editorContext = .edit(src)
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 17))
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑书源")
                }
            }
        }
        .padding(.vertical, 3)
        .opacity(src.isEnabled ? 1 : 0.72)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !src.isBuiltIn {
                Button(role: .destructive) {
                    pendingDeleteSource = src
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
            Button {
                Task { await store.checkSource(src.id) }
            } label: {
                Label("测速", systemImage: "speedometer")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.toggleSourceEnabled(src.id)
                }
            } label: {
                Label(src.isEnabled ? "禁用" : "启用", systemImage: src.isEnabled ? "pause.circle" : "play.circle")
            }
            .tint(src.isEnabled ? .orange : .green)

            Button {
                editorContext = .edit(src)
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.indigo)
        }
        .contextMenu {
            if src.isEnabled && !isActive {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.activateSource(src.id)
                    }
                } label: {
                    Label("设为当前书源", systemImage: "checkmark.circle")
                }
            }

            Button {
                Task { await store.checkSource(src.id) }
            } label: {
                Label("测试连通性", systemImage: "speedometer")
            }

            Button {
                editorContext = .edit(src)
            } label: {
                Label("编辑书源", systemImage: "pencil")
            }

            if store.sources.first?.id != src.id && src.isEnabled {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.pinSourceToTop(src.id)
                    }
                } label: {
                    Label("置顶显示", systemImage: "arrow.up.to.line")
                }
            }

            Divider()

            Button {
                UIPasteboard.general.string = src.normalizedBaseURL
                store.showToast("已复制书源地址")
            } label: {
                Label("复制地址", systemImage: "doc.on.doc")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.duplicateSource(src.id)
                }
            } label: {
                Label("复制为新书源", systemImage: "plus.square.on.square")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.toggleSourceEnabled(src.id)
                }
            } label: {
                Label(src.isEnabled ? "禁用书源" : "启用书源", systemImage: src.isEnabled ? "slash.circle" : "checkmark.circle")
            }

            Divider()

            if src.isBuiltIn {
                Button {
                    showResetAlert = true
                } label: {
                    Label("恢复默认配置", systemImage: "arrow.counterclockwise")
                }
            } else {
                Button(role: .destructive) {
                    pendingDeleteSource = src
                } label: {
                    Label("删除书源", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Subviews

    private func compactBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .foregroundColor(color)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private func statusDot(for src: BookSourceItem) -> some View {
        let color: Color
        if src.lastCheckOK == true {
            color = .green
        } else if src.lastCheckOK == false {
            color = .red
        } else {
            color = .secondary.opacity(0.45)
        }
        return Circle()
            .fill(color)
            .frame(width: 7, height: 7)
    }

    @ViewBuilder
    private func latencyBadge(src: BookSourceItem, isChecking: Bool) -> some View {
        if isChecking {
            ProgressView()
                .scaleEffect(0.75)
                .frame(minWidth: 46)
        } else if let ok = src.lastCheckOK {
            if ok, let ms = src.lastLatencyMs {
                let tint: Color = ms < 400 ? .green : (ms < 1000 ? .orange : .red)
                Text("\(ms) ms")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.13))
                    .clipShape(Capsule())
            } else {
                Text("失败")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.red)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(0.13))
                    .clipShape(Capsule())
            }
        } else {
            Text("未测")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
        }
    }
}

private struct OptionalSearchableModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: "搜索书源名称 / 地址 / 备注")
        } else {
            content
        }
    }
}

// MARK: - Source Editor Sheet

enum SourceEditorContext: Identifiable {
    case add
    case edit(BookSourceItem)

    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let item): return "edit-\(item.id)"
        }
    }
}

struct HeaderDraft: Identifiable, Equatable {
    let id = UUID()
    var key: String
    var value: String
}

struct BookSourceEditorSheet: View {
    @ObservedObject var store: BookshelfStore
    let context: SourceEditorContext

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var note: String = ""
    @State private var headersExpanded: Bool = false
    @State private var headerDrafts: [HeaderDraft] = []
    @State private var activateImmediately: Bool = true

    @State private var isTesting = false
    @State private var testResult: SourceCheckResult?
    @State private var clipboardCandidate: String?
    @State private var initialized = false

    private var editingItem: BookSourceItem? {
        if case .edit(let item) = context { return item }
        return nil
    }

    private var isBuiltInEditing: Bool {
        editingItem?.isBuiltIn == true
    }

    private var normalizedPreview: String {
        BookSourceItem.normalizeURL(baseURL)
    }

    private var isValidURL: Bool {
        BookSourceItem.isValidBaseURL(baseURL)
    }

    private var duplicateSource: BookSourceItem? {
        store.hasDuplicateBaseURL(baseURL, excludingId: editingItem?.id)
    }

    private var canSave: Bool {
        isValidURL
    }

    private var draftHeadersDict: [String: String]? {
        var out: [String: String] = [:]
        for row in headerDrafts {
            let k = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty {
                out[k] = v
            }
        }
        return out.isEmpty ? nil : out
    }

    var body: some View {
        NavigationView {
            Form {
                if let candidate = clipboardCandidate, editingItem == nil, baseURL.isEmpty {
                    Section {
                        Button {
                            baseURL = candidate
                            clipboardCandidate = nil
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.on.clipboard")
                                    .foregroundColor(ReaderTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("检测到剪贴板地址，点此填入")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.primary)
                                    Text(candidate)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                    }
                }

                Section {
                    HStack {
                        Text("名称")
                            .frame(width: 56, alignment: .leading)
                        TextField("例如：自建节点（留空自动取域名）", text: $name)
                            .autocorrectionDisabled()
                        if !name.isEmpty {
                            Button { name = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack {
                        Text("地址")
                            .frame(width: 56, alignment: .leading)
                        TextField("https://api.example.com", text: $baseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .disabled(isBuiltInEditing)
                            .foregroundColor(isBuiltInEditing ? .secondary : .primary)
                        if !baseURL.isEmpty && !isBuiltInEditing {
                            Button {
                                baseURL = ""
                                testResult = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if !isValidURL {
                            Label("地址格式无效，请输入有效的域名或 IP（如 https://api.example.com）", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundColor(.red)
                        } else if normalizedPreview != baseURL.trimmingCharacters(in: .whitespacesAndNewlines) {
                            Text("将规范化保存为：\(normalizedPreview)")
                                .font(.caption2.monospaced())
                                .foregroundColor(.secondary)
                        }
                    }

                    if let dup = duplicateSource {
                        Label("与已有书源「\(dup.name)」地址相同", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    HStack {
                        Text("备注")
                            .frame(width: 56, alignment: .leading)
                        TextField("可选备注说明", text: $note)
                    }
                } header: {
                    Text("基本信息")
                } footer: {
                    if isBuiltInEditing {
                        Text("内置书源地址固定为官方服务；如需测试其他地址，请新建自定义书源。")
                    } else {
                        Text("兼容 FanqieCLI API 规范：自动忽略末尾斜杠，缺少协议时默认补全 https://。")
                    }
                }

                // Connectivity test directly inside the editor
                Section("连通性测试") {
                    Button {
                        Task { await runEditorTest() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView().scaleEffect(0.85)
                                Text("正在测试连接…")
                                    .foregroundColor(.secondary)
                            } else {
                                Image(systemName: "speedometer")
                                    .foregroundColor(isValidURL ? ReaderTheme.accent : .secondary)
                                Text("测试当前书源连通性")
                                    .foregroundColor(isValidURL ? .primary : .secondary)
                            }
                            Spacer()
                        }
                    }
                    .disabled(!isValidURL || isTesting)

                    if let res = testResult {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: res.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(res.ok ? .green : .red)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(res.ok ? "连接成功" : "连接失败")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(res.ok ? .green : .red)
                                let detail = res.latencyMs != nil
                                    ? "\(res.latencyMs!) ms · \(res.message)"
                                    : res.message
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // Optional custom headers (collapsed by default for clean UX)
                Section {
                    DisclosureGroup(isExpanded: $headersExpanded) {
                        if headerDrafts.isEmpty {
                            Text("暂未添加自定义请求头，一般公开书源无需配置。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            ForEach($headerDrafts) { $draft in
                                VStack(spacing: 6) {
                                    HStack {
                                        TextField("Header 名称（如 Authorization）", text: $draft.key)
                                            .font(.caption.monospaced())
                                            .textInputAutocapitalization(.never)
                                            .autocorrectionDisabled()
                                        Button {
                                            headerDrafts.removeAll { $0.id == draft.id }
                                        } label: {
                                            Image(systemName: "minus.circle.fill")
                                                .foregroundColor(.red.opacity(0.85))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    TextField("Header 值（如 Bearer xxx）", text: $draft.value)
                                        .font(.caption.monospaced())
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                }
                                .padding(.vertical, 3)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(["Authorization", "X-API-Key", "Cookie", "Referer"], id: \.self) { preset in
                                    Button("+ \(preset)") {
                                        headerDrafts.append(HeaderDraft(key: preset, value: ""))
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Color.secondary.opacity(0.14))
                                    .foregroundColor(.primary)
                                    .clipShape(Capsule())
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        Button {
                            headerDrafts.append(HeaderDraft(key: "", value: ""))
                        } label: {
                            Label("新增一行请求头", systemImage: "plus")
                                .font(.caption.weight(.medium))
                        }
                    } label: {
                        HStack {
                            Label("自定义请求头（可选）", systemImage: "key")
                            Spacer()
                            let count = headerDrafts.filter { !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }.count
                            if count > 0 {
                                Text("\(count) 项")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }

                if editingItem == nil || (editingItem?.isEnabled == true && editingItem?.id != store.activeSourceId) {
                    Section {
                        Toggle(editingItem == nil ? "添加后立即切换使用" : "保存后切换为当前书源", isOn: $activateImmediately)
                            .tint(ReaderTheme.accent)
                    }
                }

                if let item = editingItem {
                    Section("记录信息") {
                        HStack {
                            Text("状态")
                            Spacer()
                            Text(item.isEnabled ? (item.id == store.activeSourceId ? "当前使用中" : "已启用") : "已禁用")
                                .foregroundColor(item.id == store.activeSourceId ? ReaderTheme.accent : .secondary)
                        }
                        if let checked = item.lastCheckedText {
                            HStack {
                                Text("上次检测")
                                Spacer()
                                Text(checked).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(editingItem == nil ? "添加书源" : "编辑书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        saveSource()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                if let item = editingItem {
                    name = item.name
                    baseURL = item.normalizedBaseURL
                    note = item.note
                    if let h = item.customHeaders, !h.isEmpty {
                        headerDrafts = h.sorted(by: { $0.key < $1.key }).map { HeaderDraft(key: $0.key, value: $0.value) }
                    }
                    if let ok = item.lastCheckOK, let msg = item.lastCheckMessage, let ts = item.lastCheckedAt {
                        testResult = SourceCheckResult(ok: ok, latencyMs: item.lastLatencyMs, message: msg, checkedAt: ts)
                    }
                    activateImmediately = false
                } else {
                    activateImmediately = true
                    detectClipboardURL()
                }
            }
            .onChange(of: baseURL) { _ in
                testResult = nil
            }
            .onChange(of: headerDrafts) { _ in
                testResult = nil
            }
        }
        .preferredColorScheme(store.isDarkMode ? .dark : .light)
    }

    private func detectClipboardURL() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.count < 240,
              !raw.contains("\n"),
              (raw.hasPrefix("http://") || raw.hasPrefix("https://")),
              BookSourceItem.isValidBaseURL(raw) else {
            return
        }
        let normalized = BookSourceItem.normalizeURL(raw)
        if store.hasDuplicateBaseURL(normalized) == nil {
            clipboardCandidate = normalized
        }
    }

    private func runEditorTest() async {
        isTesting = true
        testResult = nil
        let res = await BookSourceClient.shared.testSource(
            baseURL: baseURL,
            customHeaders: draftHeadersDict,
            kind: editingItem?.kind ?? .fanqieAPI
        )
        testResult = res
        isTesting = false
    }

    private func saveSource() {
        if let item = editingItem {
            store.updateSource(
                id: item.id,
                name: name,
                baseURL: item.isBuiltIn ? item.baseURL : baseURL,
                note: note,
                customHeaders: draftHeadersDict,
                activateAfterSave: activateImmediately,
                checkResult: testResult
            )
        } else {
            store.addSource(
                name: name,
                baseURL: baseURL,
                note: note,
                customHeaders: draftHeadersDict,
                activateImmediately: activateImmediately,
                checkResult: testResult
            )
        }
        dismiss()
    }
}
