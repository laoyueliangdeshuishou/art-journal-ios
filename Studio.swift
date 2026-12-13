import SwiftUI
import UIKit

// MARK: - 体积格式化

enum UsageFmt {
    static func bytes(_ b: Int) -> String {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useKB]
        f.countStyle = .file
        return f.string(fromByteCount: Int64(b))
    }
}

// MARK: - 设置页

struct SettingsView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss

    @State private var usageBytes = 0
    @State private var usageImages = 0
    @State private var share: FileShare? = nil
    @State private var toast: String? = nil
    @State private var confirmClean = false
    @State private var biometricOK = true
    @State private var busy = false

    private var page: Binding<JournalPage> {
        Binding(
            get: { store.currentPage },
            set: { n in
                if let i = store.drafts.firstIndex(where: { $0.id == n.id }) { store.drafts[i] = n }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("数据与存储") {
                    LabeledContent("占用空间", value: UsageFmt.bytes(usageBytes))
                    LabeledContent("图片", value: "\(usageImages) 张")

                    Button {
                        confirmClean = true
                    } label: {
                        Label("清理未使用图片", systemImage: "trash.slash")
                    }

                    Button {
                        exportArchive()
                    } label: {
                        Label("导出存档文件", systemImage: "square.and.arrow.up")
                    }

                    NavigationLink {
                        SnapshotListView()
                    } label: {
                        Label("存档快照", systemImage: "clock.arrow.circlepath")
                    }
                }

                Section("导出") {
                    Button {
                        exportPDF(pages: [store.currentPage], name: "当前页")
                    } label: {
                        Label("当前页导出 PDF", systemImage: "doc.richtext")
                    }

                    Button {
                        exportPDF(pages: store.saved, name: "全部页面")
                    } label: {
                        Label("全部页面导出 PDF（\(store.saved.count) 页）", systemImage: "doc.on.doc")
                    }
                    .disabled(store.saved.isEmpty)
                }

                Section("排版 · 当前页") {
                    sliderRow("遮罩强度", page.overlayOpacity, 0...1.4, percent: true)
                    sliderRow("顶部", page.overlayTopFactor, 0...2, percent: false)
                    sliderRow("底部", page.overlayBottomFactor, 0...2, percent: false)

                    Picker("字体", selection: page.quoteFontKey) {
                        Text("衬线").tag("serif")
                        Text("无衬线").tag("sans")
                        Text("圆体").tag("rounded")
                        Text("等宽").tag("mono")
                    }
                    .pickerStyle(.segmented)

                    Picker("字重", selection: page.quoteWeightKey) {
                        Text("细").tag("light")
                        Text("常规").tag("regular")
                        Text("中").tag("medium")
                        Text("粗").tag("semibold")
                    }
                    .pickerStyle(.segmented)

                    sliderRow("字号", page.quoteSize, 12...30, percent: false)
                    sliderRow("行距", page.quoteLineSpacing, 0...24, percent: false)

                    Picker("对齐", selection: page.quoteAlignment) {
                        Text("左").tag("leading")
                        Text("中").tag("center")
                        Text("右").tag("trailing")
                    }
                    .pickerStyle(.segmented)
                }

                Section("内容") {
                    NavigationLink {
                        TagManagerView()
                    } label: {
                        Label("标签管理", systemImage: "tag")
                    }

                    NavigationLink {
                        StatsView()
                    } label: {
                        Label("统计", systemImage: "chart.bar.xaxis")
                    }

                    Button {
                        if let id = store.currentID {
                            store.duplicatePage(id: id)
                            toast = "已复制当前页"
                        }
                    } label: {
                        Label("复制当前页", systemImage: "plus.square.on.square")
                    }
                }

                Section("隐私") {
                    Toggle("Face ID / 密码锁", isOn: Binding(
                        get: { store.biometricEnabled },
                        set: { store.setBiometric($0) }
                    ))
                    Text(biometricOK
                         ? "开启后，重新打开 App 需要先验证一次；创作过程不会被打断。"
                         : "这台设备没有可用的 Face ID 或设备密码。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("关于") {
                    LabeledContent("版本", value: "1.1")
                    LabeledContent("存档位置", value: "App 沙盒 Documents")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .preferredColorScheme(.dark)
            .overlay(alignment: .bottom) {
                if let t = toast {
                    Text(t)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 28)
                        .transition(.opacity)
                }
            }
            .alert("清理未使用的图片？", isPresented: $confirmClean) {
                Button("清理", role: .destructive) {
                    store.cleanupOrphans()
                    refreshUsage()
                    showToast("已清理")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除没有任何页面引用的图片文件，已保存的作品不受影响。")
            }
            .alert("导出失败", isPresented: Binding(get: { toast == "导出失败" }, set: { if !$0 { toast = nil } })) {
                Button("好", role: .cancel) { toast = nil }
            }
            .sheet(item: $share) { item in
                ActivityView(items: [item.url])
            }
            .onAppear {
                biometricOK = JournalStore.biometricsAvailable()
                refreshUsage()
            }
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { if toast == text { toast = nil } }
        }
    }

    private func refreshUsage() {
        let u = store.storageUsage()
        usageBytes = u.bytes
        usageImages = u.images
    }

    private func exportArchive() {
        guard let d = store.exportArchiveData() else {
            showToast("导出失败")
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArtJournal-存档.json")
        do {
            try d.write(to: url, options: .atomic)
            share = FileShare(url: url)
        } catch {
            showToast("导出失败")
        }
    }

    private func exportPDF(pages: [JournalPage], name: String) {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        guard let data = store.renderPDFData(pages) else {
            showToast("导出失败")
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArtJournal-\(name).pdf")
        do {
            try data.write(to: url, options: .atomic)
            share = FileShare(url: url)
        } catch {
            showToast("导出失败")
        }
    }

    private func sliderRow(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, percent: Bool) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline)
                .frame(width: 60, alignment: .leading)
            Slider(value: value, in: range)
                .accessibilityLabel(title)
            Text(percent ? "\(Int(value.wrappedValue * 100))%" : "\(Int(value.wrappedValue))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

// MARK: - 存档快照

struct SnapshotListView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss

    @State private var files: [URL] = []
    @State private var pending: URL? = nil
    @State private var failed = false

    var body: some View {
        List {
            if files.isEmpty {
                Text("还没有快照。使用一段时间后，每次存档都会自动留一份，最多保留最近 6 份。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(files, id: \.self) { url in
                Button {
                    pending = url
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dateText(url))
                            .foregroundStyle(.primary)
                        Text(sizeText(url))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("存档快照")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .onAppear { files = store.snapshotFiles() }
        .confirmationDialog("用这份快照覆盖当前内容？", isPresented: Binding(
            get: { pending != nil },
            set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible) {
            Button("恢复", role: .destructive) {
                if let u = pending, store.restoreSnapshot(u) {
                    Haptics.success()
                    dismiss()
                } else {
                    failed = true
                }
                pending = nil
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: {
            Text("恢复前会自动把当前内容另存一份。")
        }
        .alert("恢复失败", isPresented: $failed) {
            Button("好", role: .cancel) {}
        }
    }

    private func dateText(_ url: URL) -> String {
        let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        return minuteFmt.string(from: d)
    }

    private func sizeText(_ url: URL) -> String {
        let b = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return UsageFmt.bytes(b)
    }
}

// MARK: - 标签管理

struct TagManagerView: View {
    @EnvironmentObject var store: JournalStore

    @State private var renaming: String? = nil
    @State private var newName = ""

    var body: some View {
        List {
            if store.allTags.isEmpty {
                Text("还没有标签。在 IHOR 的编辑态下，引言下面可以添加标签。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(store.allTags, id: \.self) { t in
                HStack {
                    Text("#\(t)")
                    Spacer()
                    Text("\(store.count(forTag: t)) 篇")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    renaming = t
                    newName = t
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        store.deleteTag(t)
                        Haptics.tap()
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    Button {
                        renaming = t
                        newName = t
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    .tint(.blue)
                }
            }
        }
        .navigationTitle("标签")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .alert("重命名标签", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("新名称", text: $newName)
            Button("确定") {
                if let old = renaming {
                    store.renameTag(old, to: newName)
                    Haptics.success()
                }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        } message: {
            Text("改成已有标签的名字就会合并成一个。")
        }
    }
}

// MARK: - 统计

struct StatsView: View {
    @EnvironmentObject var store: JournalStore

    private var totalEntries: Int { store.saved.reduce(0) { $0 + $1.entries.count } }
    private var totalChars: Int { store.saved.reduce(0) { $0 + $1.charCount } }

    private var dayCounts: [Date: Int] {
        let cal = Calendar.current
        var m: [Date: Int] = [:]
        for p in store.saved {
            let d = cal.startOfDay(for: p.savedAt)
            m[d, default: 0] += 1
        }
        return m
    }

    private var activeDays: Int { dayCounts.count }

    private var streak: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var n = 0
        var cursor = today
        if dayCounts[cursor] == nil {
            guard let y = cal.date(byAdding: .day, value: -1, to: today) else { return 0 }
            cursor = y
        }
        while let c = dayCounts[cursor], c > 0 {
            n += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return n
    }

    private var cells: [(Date, Int)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var out: [(Date, Int)] = []
        for i in stride(from: 83, through: 0, by: -1) {
            let d = cal.date(byAdding: .day, value: -i, to: today) ?? today
            out.append((d, dayCounts[d] ?? 0))
        }
        return out
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    tile("\(store.saved.count)", "页面")
                    tile("\(totalEntries)", "条目")
                }
                HStack(spacing: 10) {
                    tile("\(totalChars)", "字数")
                    tile("\(streak) 天", "连续创作")
                }

                Text("活跃 \(activeDays) 天")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))

                VStack(alignment: .leading, spacing: 8) {
                    Text("近 12 周")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.5))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 12), spacing: 4) {
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, c in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(color(c.1))
                                .frame(height: 14)
                        }
                    }
                    Text("每格一天，颜色越亮当天保存的页面越多")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.35))
                }
                .padding(14)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("统计")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func color(_ n: Int) -> Color {
        switch n {
        case 0: return Color.white.opacity(0.06)
        case 1: return Color.white.opacity(0.25)
        case 2: return Color.white.opacity(0.45)
        default: return Color.white.opacity(0.8)
        }
    }
}

// MARK: - 锁屏

struct LockScreenView: View {
    @EnvironmentObject var store: JournalStore

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.white.opacity(0.65))
                Text("ArtJournal 已锁定")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                Button {
                    Haptics.tap()
                    store.unlock()
                } label: {
                    Text("解锁")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 24).padding(.vertical, 10)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { store.unlock() }
    }
}
