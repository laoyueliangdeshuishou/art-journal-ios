import SwiftUI
import UIKit
import LocalAuthentication

// MARK: - 统计

struct StudioStats {
    var bytes = 0
    var images = 0
    var pages = 0
    var entries = 0
    var words = 0
    var streak = 0
}

func studioSizeText(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

func studioStampText(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.string(from: date)
}

func studioComputeStats(_ store: JournalStore) -> StudioStats {
    var s = StudioStats()
    let pages = store.savedPages + [store.draft]
    s.pages = store.savedPages.count
    s.entries = pages.reduce(0) { $0 + $1.entries.count }
    s.words = pages.reduce(0) { acc, page in
        let text = page.title + page.openingQuote + page.entries.map { $0.category + $0.quote }.joined()
        return acc + text.count
    }
    s.images = pages.reduce(0) { $0 + $1.allImageNames.count }
    s.bytes = store.storageBytes()
    var days = Set<DateComponents>()
    let cal = Calendar.current
    for page in store.savedPages {
        let c = cal.dateComponents([.year, .month, .day], from: page.savedAt)
        days.insert(c)
    }
    var streak = 0
    var cursor = cal.startOfDay(for: Date())
    while days.contains(cal.dateComponents([.year, .month, .day], from: cursor)) {
        streak += 1
        guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
        cursor = prev
    }
    s.streak = streak
    return s
}

// MARK: - 设置页

struct StudioSettingsView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("studio.faceid") private var useFaceID = false
    @AppStorage("studio.webdav.dir") private var webdavDir = ""
    @AppStorage("studio.appearance") private var appearance = "dark"
    @AppStorage("studio.navi.background") private var naviShowsBackground = true

    @State private var stats = StudioStats()
    @State private var showTrash = false
    @State private var showTagManager = false
    @State private var showShare: UIImage? = nil
    @State private var exportNote: String? = nil
    @State private var confirmClean = false

    var body: some View {
        NavigationStack {
            Form {
                Section("外观") {
                    Picker("模式", selection: $appearance) {
                        Text("深色").tag("dark")
                        Text("浅色").tag("light")
                        Text("跟随系统").tag("system")
                    }
                    .pickerStyle(.segmented)
                    Text("浅色模式作用于 NAVI、设置和工具栏；IHOR 里的作品页仍按原配色显示。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("NAVI") {
                    Toggle("卡片显示背景图", isOn: $naviShowsBackground)
                    Text("关掉后卡片就是纯色块加标题，不再预览背景图。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("排版") {
                    NavigationLink {
                        TagManagerView()
                            .environmentObject(store)
                    } label: {
                        Label("标签管理", systemImage: "tag")
                    }
                    NavigationLink {
                        StudioTrashView()
                            .environmentObject(store)
                    } label: {
                        HStack {
                            Label("回收站", systemImage: "trash")
                            Spacer()
                            Text("\(store.trash.count)").foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Face ID / 密码锁", isOn: $useFaceID)
                        .onChange(of: useFaceID) { _, on in
                            if on, !store.biometricsAvailable() {
                                exportNote = "这台设备没有设置密码或 Face ID，锁屏会直接放行。"
                            }
                        }
                }

                Section("存储") {
                    LabeledContent("占用空间", value: studioSizeText(stats.bytes))
                    LabeledContent("图片张数", value: "\(stats.images)")
                    Button {
                        confirmClean = true
                    } label: {
                        Label("清理未使用的图片", systemImage: "paperplane")
                    }
                    .confirmationDialog("删除没有被任何页面引用的图片？", isPresented: $confirmClean, titleVisibility: .visible) {
                        Button("清理", role: .destructive) {
                            let n = store.cleanupOrphanImages()
                            exportNote = "已清理 \(n) 张图片"
                            stats = studioComputeStats(store)
                        }
                    }
                }

                Section("数据") {
                    Button {
                        if let img = store.exportPDF(page: store.draft, allPages: false) {
                            showShare = img
                        } else {
                            exportNote = "导出失败，请稍后重试。"
                        }
                    } label: {
                        Label("导出当前页 PDF", systemImage: "doc.richtext")
                    }
                    Button {
                        if let img = store.exportPDF(page: store.draft, allPages: true) {
                            showShare = img
                        } else {
                            exportNote = "导出失败，请稍后重试。"
                        }
                    } label: {
                        Label("导出全部页面 PDF", systemImage: "doc.on.doc")
                    }
                    if let url = store.archiveURL() {
                        ShareLink(item: url) {
                            Label("导出 JSON 存档", systemImage: "arrow.down.doc")
                        }
                    }
                }

                Section("统计") {
                    LabeledContent("页面数", value: "\(stats.pages)")
                    LabeledContent("条目数", value: "\(stats.entries)")
                    LabeledContent("字数", value: "\(stats.words)")
                    LabeledContent("连续创作", value: "\(stats.streak) 天")
                    StudioHeatmap(days: store.heatmapDays())
                        .padding(.vertical, 4)
                }

                Section("关于") {
                    LabeledContent("版本", value: studioVersionText)
                    LabeledContent("存档位置", value: "App 沙盒 Documents")
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { stats = studioComputeStats(store) }
            .sheet(item: Binding(
                get: { showShare.map { StudioShareBox(image: $0) } },
                set: { if $0 == nil { showShare = nil } }
            )) { box in
                StudioShareSheet(image: box.image)
            }
            .alert("提示", isPresented: Binding(get: { exportNote != nil }, set: { if !$0 { exportNote = nil } })) {
                Button("好") { exportNote = nil }
            } message: {
                Text(exportNote ?? "")
            }
        }
    }
}

var studioVersionText: String {
    let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
    let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
    return "\(v) (\(b))"
}

struct StudioShareBox: Identifiable {
    let id = UUID()
    let image: UIImage
}

// MARK: - 分享

struct StudioShareSheet: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 热力图

struct StudioHeatmap: View {
    let days: [(date: Date, count: Int)]

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 12)
        LazyVGrid(columns: columns, spacing: 3) {
            ForEach(days.indices, id: \.self) { i in
                let d = days[i]
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(d.count == 0 ? Color.ink(0.08) : Color.ink(min(0.85, 0.25 + Double(d.count) * 0.2)))
                    .frame(height: 12)
            }
        }
    }
}

// MARK: - 标签管理

struct TagManagerView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss

    @State private var tags: [String] = []
    @State private var renaming: String? = nil
    @State private var newName = ""
    @State private var showRename = false

    var body: some View {
        List {
            ForEach(tags, id: \.self) { tag in
                HStack {
                    Text(tag)
                    Spacer()
                    Text("\(store.pagesWithTag(tag))").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    renaming = tag
                    newName = tag
                    showRename = true
                }
            }
            .onDelete { index in
                for i in index {
                    store.deleteTag(tags[i])
                }
                reload()
            }
        }
        .navigationTitle("标签")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    renaming = nil
                    newName = ""
                    showRename = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .alert("重命名标签", isPresented: $showRename) {
            TextField("标签名", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                store.renameTag(renaming, to: newName)
                reload()
            }
        } message: {
            Text("改成已经存在的标签会自动合并。")
        }
        .onAppear { reload() }
    }

    private func reload() {
        tags = store.allTags()
    }
}

// MARK: - 回收站

struct StudioTrashView: View {
    @EnvironmentObject var store: JournalStore

    var body: some View {
        List {
            if store.trash.isEmpty {
                Text("回收站是空的").foregroundStyle(.secondary)
            }
            ForEach(store.trash) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.page.title).lineLimit(1)
                    Text(studioStampText(item.deletedAt)).font(.caption).foregroundStyle(.secondary)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        store.deleteFromTrash(item)
                    } label: {
                        Label("彻底删除", systemImage: "trash.slash")
                    }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        store.restoreFromTrash(item)
                    } label: {
                        Label("恢复", systemImage: "arrow.uturn.backward")
                    }
                    .tint(.green)
                }
            }
        }
        .navigationTitle("回收站")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    store.emptyTrash()
                } label: {
                    Text("清空")
                }
                .disabled(store.trash.isEmpty)
            }
        }
    }
}

// MARK: - 锁屏

struct StudioLockView: View {
    @EnvironmentObject var store: JournalStore
    @State private var error: String? = nil

    var body: some View {
        ZStack {
            Color(white: 0.06).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.white.opacity(0.8))
                Text("ArtJournal 已锁定")
                    .font(.headline)
                    .foregroundStyle(.white)
                Button("解锁") { unlock() }
                    .buttonStyle(.borderedProminent)
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    private func unlock() {
        let ctx = LAContext()
        var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 ArtJournal") { ok, _ in
                DispatchQueue.main.async {
                    if ok { store.unlock() } else { error = "验证失败，请重试" }
                }
            }
        } else {
            error = "这台设备没有设置密码，无法锁定"
        }
    }
}

// MARK: - 小工具

struct StudioRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}
