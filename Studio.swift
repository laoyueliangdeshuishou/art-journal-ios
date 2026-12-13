import SwiftUI
import UIKit
import LocalAuthentication

// MARK: - 统计

struct StudioStats {
    var bytes = 0
    var images = 0
    var snapshots = 0
    var pages = 0
    var entries = 0
    var words = 0
    var streak = 0
}

func studioSizeText(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

func studioStamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f.string(from: Date())
}

func studioStampText(_ name: String) -> String {
    // snapshot-20261213-231500.json -> 2026-12-13 23:15
    let s = name.replacingOccurrences(of: "snapshot-", with: "").replacingOccurrences(of: ".json", with: "")
    guard s.count >= 13 else { return s }
    let y = s.prefix(4)
    let m = s.dropFirst(4).prefix(2)
    let dd = s.dropFirst(6).prefix(2)
    let hh = s.dropFirst(9).prefix(2)
    let mm = s.dropFirst(11).prefix(2)
    return "\(y)-\(m)-\(dd) \(hh):\(mm)"
}

/// 把图片按「填满」方式画进矩形并裁掉溢出部分，用于 PDF 里的背景和条目图片。
private func studioDrawImage(_ img: UIImage, in rect: CGRect) {
    guard let cg = UIGraphicsGetCurrentContext() else { return }
    let iw = max(img.size.width, 1)
    let ih = max(img.size.height, 1)
    let scale = max(rect.width / iw, rect.height / ih)
    let dw = iw * scale
    let dh = ih * scale
    cg.saveGState()
    cg.clip(to: rect)
    img.draw(in: CGRect(x: rect.midX - dw / 2, y: rect.midY - dh / 2, width: dw, height: dh))
    cg.restoreGState()
}

// MARK: - 解锁（Face ID / 设备密码）

enum StudioAuth {
    static func available() -> Bool {
        var err: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &err)
    }

    static func authenticate(_ done: @escaping (Bool) -> Void) {
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "使用密码"
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            done(false)
            return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 ArtJournal") { ok, _ in
            DispatchQueue.main.async { done(ok) }
        }
    }
}

// MARK: - Store 扩展：快照 / 统计 / 导出 / 标签

extension JournalStore {
    private var studioDataURL: URL { folder.appendingPathComponent("journal-data.json") }
    private var studioSnapshotDir: URL { folder.appendingPathComponent("snapshots", isDirectory: true) }

    // 快照
    func studioSnapshots() -> [URL] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: studioSnapshotDir, includingPropertiesForKeys: nil) else { return [] }
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func studioMakeSnapshotIfNeeded() {
        let fm = FileManager.default
        let list = studioSnapshots()
        if let newest = list.first,
           let attrs = try? fm.attributesOfItem(atPath: newest.path),
           let mod = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(mod) < 6 * 3600 {
            return
        }
        studioMakeSnapshot()
    }

    func studioMakeSnapshot() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: studioDataURL.path) else { return }
        try? fm.createDirectory(at: studioSnapshotDir, withIntermediateDirectories: true)
        let dest = studioSnapshotDir.appendingPathComponent("snapshot-\(studioStamp()).json")
        try? fm.copyItem(at: studioDataURL, to: dest)
        // 只保留最近 6 份
        for old in studioSnapshots().dropFirst(6) {
            try? fm.removeItem(at: old)
        }
    }

    /// 恢复前先把当前内容另存一份，恢复本身可回退。
    func studioRestoreSnapshot(_ url: URL) -> Bool {
        guard let d = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(PersistedStore.self, from: d) else { return false }
        studioMakeSnapshot()
        let all = [s.draft] + (s.history ?? [])
        drafts = Array(all.prefix(3))
        saved = s.savedPages
        trash = s.trash ?? []
        currentID = drafts.first?.id
        writeNow()
        return true
    }

    // 统计
    func studioStats() -> StudioStats {
        var st = StudioStats()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]) {
            for u in files {
                if u.hasDirectoryPath { continue }
                st.bytes += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if u.pathExtension.lowercased() == "jpg" { st.images += 1 }
            }
        }
        st.snapshots = studioSnapshots().count
        st.pages = saved.count
        var chars = 0
        for p in saved {
            st.entries += p.entries.count
            chars += p.title.count + p.openingQuote.count
            for e in p.entries { chars += e.category.count + e.quote.count }
        }
        st.words = chars
        // 连续创作天数
        let cal = Calendar.current
        let days = Set(saved.map { cal.startOfDay(for: $0.savedAt) })
        var streak = 0
        var day = cal.startOfDay(for: Date())
        while days.contains(day) {
            streak += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        st.streak = streak
        return st
    }

    // 清理没被任何页面引用的图片
    func studioPurgeUnusedImages() -> Int {
        cleanupOrphans()
        return 0
    }

    // 标签
    func studioRenameTag(_ old: String, to new: String) {
        let n = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != old else { return }
        var list = saved
        for i in list.indices {
            var tags = list[i].tags.filter { $0 != n }
            if let j = tags.firstIndex(of: old) { tags[j] = n }
            list[i].tags = tags
        }
        saved = list
    }

    func studioDeleteTag(_ t: String) {
        var list = saved
        for i in list.indices { list[i].tags.removeAll { $0 == t } }
        saved = list
    }

    func studioTagCount(_ t: String) -> Int {
        saved.reduce(0) { $1.tags.contains(t) ? $0 + 1 : $0 }
    }

    // 导出
    func studioExportJSON() -> URL? {
        guard let d = try? Data(contentsOf: studioDataURL) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArtJournal-\(studioStamp()).json")
        do {
            try d.write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }

    /// 全部页面导出 PDF：背景图、标签、条目图片都按原样画进去，跨页时自动翻页。
    func studioExportPDF() -> URL? {
        let pages = saved.isEmpty ? drafts : saved
        guard !pages.isEmpty else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArtJournal-\(studioStamp()).pdf")
        let titleFont = UIFont.systemFont(ofSize: 24, weight: .semibold)
        let bodyFont = UIFont.systemFont(ofSize: 13)
        let smallFont = UIFont.systemFont(ofSize: 12)
        let inset: CGFloat = 48
        let w = bounds.width - inset * 2
        let pageBottom = bounds.height - inset
        do {
            try renderer.writePDF(to: url) { ctx in
                for p in pages {
                    ctx.beginPage()
                    var y = inset

                    // 顶部通栏背景图
                    if let bg = uiImage(named: p.backgroundImageName) {
                        let h: CGFloat = 200
                        if y + h > pageBottom { ctx.beginPage(); y = inset }
                        studioDrawImage(bg, in: CGRect(x: inset, y: y, width: w, height: h))
                        y += h + 18
                    }

                    func draw(_ text: String, _ font: UIFont, _ color: UIColor, _ gap: CGFloat) {
                        guard !text.isEmpty else { return }
                        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                        let ns = text as NSString
                        let box = ns.boundingRect(with: CGSize(width: w, height: 100000),
                                                  options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                  attributes: attrs, context: nil)
                        if y + box.height > pageBottom { ctx.beginPage(); y = inset }
                        ns.draw(with: CGRect(x: inset, y: y, width: w, height: box.height + 2),
                                options: [.usesLineFragmentOrigin, .usesFontLeading],
                                attributes: attrs, context: nil)
                        y += box.height + gap
                    }

                    draw(p.title, titleFont, .black, 14)
                    draw(p.openingQuote, bodyFont, .darkGray, 16)
                    if !p.tags.isEmpty {
                        draw(p.tags.map { "#" + $0 }.joined(separator: "   "), smallFont, .systemBlue, 16)
                    }

                    for e in p.entries {
                        if !e.category.isEmpty {
                            draw(e.category, UIFont.systemFont(ofSize: 14, weight: .medium), .black, 4)
                        }
                        if !e.quote.isEmpty {
                            draw(e.quote, smallFont, .darkGray, 4)
                        }

                        let imgs = e.imageNames.compactMap { uiImage(named: $0) }
                        if !imgs.isEmpty {
                            let side: CGFloat = 96
                            let gap: CGFloat = 8
                            if y + side > pageBottom { ctx.beginPage(); y = inset }
                            var rowTop = y
                            var x = inset
                            for img in imgs {
                                if x + side > inset + w + 0.5 {
                                    x = inset
                                    rowTop += side + gap
                                    if rowTop + side > pageBottom { ctx.beginPage(); rowTop = inset }
                                }
                                studioDrawImage(img, in: CGRect(x: x, y: rowTop, width: side, height: side))
                                x += side + gap
                            }
                            y = rowTop + side + gap
                        } else if !e.imageNames.isEmpty {
                            draw("\(e.imageNames.count) 张图（文件缺失）", smallFont, .lightGray, 14)
                        }
                        y += 6
                    }

                    draw(minuteFmt.string(from: p.savedAt), smallFont, .lightGray, 0)
                }
            }
            return url
        } catch {
            return nil
        }
    }
}

// MARK: - 锁屏

struct StudioLockView: View {
    @Binding var unlocked: Bool
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.white.opacity(0.8))
                Text("ArtJournal")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .tracking(3)
                    .foregroundStyle(.white.opacity(0.7))
                if failed {
                    Text("解锁失败，可以再试一次")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                }
                Button {
                    StudioAuth.authenticate { ok in
                        if ok { unlocked = true } else { failed = true }
                    }
                } label: {
                    Text("解锁")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 28).padding(.vertical, 11)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
        }
        .onAppear {
            StudioAuth.authenticate { ok in if ok { unlocked = true } }
        }
    }
}

// MARK: - 标签管理

struct StudioTagsView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: String? = nil
    @State private var renameText = ""

    private var tags: [String] { store.allTags }

    var body: some View {
        NavigationStack {
            List {
                if tags.isEmpty {
                    Text("还没有标签，先在某个页面上添加")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tags, id: \.self) { tag in
                        HStack {
                            Text(tag)
                            Spacer()
                            Text("\(store.studioTagCount(tag))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            renameText = tag
                            renaming = tag
                        }
                    }
                    .onDelete { idx in
                        for i in idx { store.studioDeleteTag(tags[i]) }
                    }
                }
            }
            .navigationTitle("标签管理")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重命名标签", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("标签名", text: $renameText)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    if let old = renaming { store.studioRenameTag(old, to: renameText) }
                    renaming = nil
                }
            } message: {
                Text("改成已有的标签会自动合并")
            }
        }
    }
}

// MARK: - 设置面板

struct StudioSettingsView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("studio.lock.enabled") private var lockEnabled = false
    @State private var stats = StudioStats()
    @State private var snaps: [URL] = []
    @State private var pdfURL: URL? = nil
    @State private var jsonURL: URL? = nil
    @State private var showTags = false
    @State private var toast: String? = nil

    var body: some View {
        NavigationStack {
            List {
                Section("概况") {
                    row("页面", "\(stats.pages)")
                    row("条目", "\(stats.entries)")
                    row("字数", "\(stats.words)")
                    row("连续创作", "\(stats.streak) 天")
                }

                Section("存储") {
                    row("占用空间", studioSizeText(stats.bytes))
                    row("图片", "\(stats.images) 张")
                    Button("清理没被引用的图片") {
                        store.cleanupOrphans()
                        toast = "已清理"
                        refresh()
                    }
                }

                Section("回收站") {
                    if store.trash.isEmpty {
                        Text("空的").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(store.trash) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.page.title).lineLimit(1)
                                    Text("\(minuteFmt.string(from: item.deletedAt)) 删除")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复") {
                                    store.restoreFromTrash(id: item.id)
                                    toast = "已恢复"
                                    refresh()
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .onDelete { idx in
                            let ids = idx.map { store.trash[$0].id }
                            for id in ids { store.deleteTrashItem(id: id) }
                            refresh()
                        }
                        Button("清空回收站", role: .destructive) {
                            store.emptyTrash()
                            toast = "已清空"
                            refresh()
                        }
                    }
                }

                Section("快照") {
                    Button("立即备份一份") {
                        store.studioMakeSnapshot()
                        toast = "已备份"
                        refresh()
                    }
                    if snaps.isEmpty {
                        Text("还没有快照").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(snaps, id: \.self) { url in
                            Button {
                                if store.studioRestoreSnapshot(url) {
                                    toast = "已恢复"
                                    refresh()
                                } else {
                                    toast = "恢复失败"
                                }
                            } label: {
                                HStack {
                                    Text(studioStampText(url.lastPathComponent))
                                    Spacer()
                                    Text("恢复").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("导出") {
                    Button("全部页面导出 PDF") {
                        pdfURL = store.studioExportPDF()
                        if pdfURL == nil { toast = "没有可导出的页面" }
                    }
                    if let u = pdfURL {
                        ShareLink(item: u) { Text("分享 PDF 文件") }
                    }
                    Button("导出存档 JSON") {
                        jsonURL = store.studioExportJSON()
                        if jsonURL == nil { toast = "导出失败" }
                    }
                    if let u = jsonURL {
                        ShareLink(item: u) { Text("分享存档文件") }
                    }
                }

                Section("标签") {
                    Button("管理标签（\(store.allTags.count)）") { showTags = true }
                }

                Section("隐私") {
                    Toggle("启动时解锁", isOn: $lockEnabled)
                    Text(StudioAuth.available() ? "使用 Face ID 或设备密码" : "设备未设置密码，暂时无法启用")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let t = toast {
                    Section {
                        Text(t).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear { refresh() }
        .sheet(isPresented: $showTags) {
            StudioTagsView().environmentObject(store)
        }
    }

    private func refresh() {
        stats = store.studioStats()
        snaps = store.studioSnapshots()
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}
