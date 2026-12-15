import SwiftUI
import UIKit
import LocalAuthentication
import PhotosUI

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

func studioStamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f.string(from: Date())
}

/// 显示用版本号：短版本 + 构建号
func studioVersionText() -> String {
    let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    return "\(v) (\(b))"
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

// MARK: - Store 扩展：统计 / 导出 / 标签

extension JournalStore {
    private var studioSnapshotDir: URL { folder.appendingPathComponent("snapshots", isDirectory: true) }

    /// 快照功能已移除：顺手清掉旧版本留下的快照文件
    func studioRemoveSnapshots() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: studioSnapshotDir.path) else { return }
        if let files = try? fm.contentsOfDirectory(at: studioSnapshotDir, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
        try? fm.removeItem(at: studioSnapshotDir)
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
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let candidates = files
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { a, b in
                let sa = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let sb = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return sa > sb
            }
        guard let src = candidates.first, let d = try? Data(contentsOf: src) else { return nil }
        let url = fm.temporaryDirectory.appendingPathComponent("ArtJournal-\(studioStamp()).json")
        do {
            try d.write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }

    /// 全部页面导出 PDF
    func studioExportPDF() -> URL? {
        let pages = saved.isEmpty ? drafts : saved
        guard !pages.isEmpty else { return nil }
        return studioWritePDF(pages: pages, name: "ArtJournal-\(studioStamp()).pdf")
    }

    /// 只导出当前这一页（文件名带上标题）
    func studioExportPagePDF(_ page: JournalPage) -> URL? {
        let slug = page.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let base = slug.isEmpty ? "ArtJournal-页面" : "ArtJournal-" + String(slug.prefix(20))
        return studioWritePDF(pages: [page], name: "\(base)-\(studioStamp()).pdf")
    }

    /// 把若干页画进一个 PDF：背景图、标签、条目图片都按原样画进去，跨页时自动翻页。
    private func studioWritePDF(pages: [JournalPage], name: String) -> URL? {
        guard !pages.isEmpty else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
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
    @EnvironmentObject var cloudSync: CloudSyncManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage("studio.lock.enabled") private var lockEnabled = false
    @AppStorage("studio.appearance") private var appearance = "dark"
    @AppStorage("studio.systemTextColor") private var systemTextColor = "AUTO"

    private var preferredScheme: ColorScheme? {
        switch appearance { case "light": return .light; case "system": return nil; default: return .dark }
    }
    private var effectiveSystemTextColor: Color {
        if systemTextColor == "AUTO" {
            switch appearance { case "light": return .black; case "system": return systemScheme == .light ? .black : .white; default: return .white }
        }
        return Color(hex: systemTextColor)
    }
    @AppStorage("studio.navi.background") private var naviShowsBackground = true
    @AppStorage("studio.export.aspect") private var exportAspect = "free"
    @AppStorage("studio.export.watermark") private var watermarkOn = false
    @AppStorage("studio.export.watermarkText") private var watermarkText = ""
    @State private var stats = StudioStats()
    @State private var pdfURL: URL? = nil
    @State private var jsonURL: URL? = nil
    @State private var showTags = false
    @State private var showTagBrowser = false
    @State private var toast: String? = nil
    @State private var confirmCloudRestore = false

    @AppStorage("studio.logo.selected") private var selectedLogoID = "logo-one"
    @AppStorage("studio.logo.customFiles") private var customLogoFilesJSON = "[]"
    @State private var logoPickerItem: PhotosPickerItem? = nil
    @State private var customLogoFiles: [String] = []
    @State private var logoNotice: String? = nil
    private var customLogoDirectory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CustomLogos", isDirectory: true) }
    private func logoImage(for id: String) -> UIImage? {
        if id == "logo-one" { return UIImage(named: "LogoOne") }
        if id == "logo-two" { return UIImage(named: "LogoTwo") }
        guard id.hasPrefix("custom-") else { return nil }
        return UIImage(contentsOfFile: customLogoDirectory.appendingPathComponent(String(id.dropFirst(7))).path)
    }
    private func loadCustomLogoFiles() {
        customLogoFiles = (try? JSONDecoder().decode([String].self, from: Data(customLogoFilesJSON.utf8))) ?? []
    }
    private func importCustomLogo(_ item: PhotosPickerItem) {
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) else {
                await MainActor.run { logoNotice = "无法读取这张图片，请重新选择。" }; return
            }
            do {
                try FileManager.default.createDirectory(at: customLogoDirectory, withIntermediateDirectories: true)
                let filename = UUID().uuidString.lowercased() + ".jpg"
                try jpeg.write(to: customLogoDirectory.appendingPathComponent(filename), options: .atomic)
                await MainActor.run {
                    let id = "custom-" + filename
                    customLogoFiles.append(id)
                    customLogoFilesJSON = (try? String(data: JSONEncoder().encode(customLogoFiles), encoding: .utf8)) ?? "[]"
                    selectedLogoID = id; logoNotice = "已添加并启用这款 Logo。"; logoPickerItem = nil
                }
            } catch { await MainActor.run { logoNotice = "保存失败：" + error.localizedDescription } }
        }
    }
    private func deleteCustomLogo(_ id: String) {
        guard id.hasPrefix("custom-") else { return }
        try? FileManager.default.removeItem(at: customLogoDirectory.appendingPathComponent(String(id.dropFirst(7))))
        customLogoFiles.removeAll { $0 == id }
        customLogoFilesJSON = (try? String(data: JSONEncoder().encode(customLogoFiles), encoding: .utf8)) ?? "[]"
        if selectedLogoID == id { selectedLogoID = "logo-one" }
    }
    @ViewBuilder private func logoChoice(_ id: String, title: String) -> some View {
        Button { selectedLogoID = id; logoNotice = "已切换 Logo。" } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    if let image = logoImage(for: id) {
                        Image(uiImage: image).resizable().scaledToFill().frame(maxWidth: .infinity).frame(height: 88).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
                    } else { RoundedRectangle(cornerRadius: 12).fill(.secondary.opacity(0.15)).frame(height: 88) }
                    if selectedLogoID == id { Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green).padding(5) }
                }
                Text(title).font(.caption).foregroundStyle(.primary).lineLimit(1)
            }.padding(5).background(selectedLogoID == id ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).contextMenu {
            if id.hasPrefix("custom-") { Button("删除这款 Logo", role: .destructive) { deleteCustomLogo(id) } }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("外观") {
                    Picker("模式", selection: $appearance) {
                        Text("深色").tag("dark")
                        Text("浅色").tag("light")
                        Text("跟随系统").tag("system")
                    }
                    .pickerStyle(.segmented)
                    ColorPicker("系统界面文字颜色", selection: Binding(
                        get: { effectiveSystemTextColor },
                        set: { systemTextColor = $0.hexRGB }
                    ), supportsOpacity: false)
                }


                Section("应用 Logo") {
                    HStack(spacing: 12) {
                        if let image = logoImage(for: selectedLogoID) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前使用").font(.headline)
                            Text(selectedLogoID == "logo-one" ? "默认款 · 第一张" : selectedLogoID == "logo-two" ? "第二张" : "自定义 Logo").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        logoChoice("logo-one", title: "默认款")
                        logoChoice("logo-two", title: "第二款")
                        ForEach(customLogoFiles, id: \.self) { id in logoChoice(id, title: "自定义") }
                    }
                    PhotosPicker(selection: $logoPickerItem, matching: .images) { Label("单张添加 Logo", systemImage: "photo") }
                    .onChange(of: logoPickerItem) { _, item in if let item { importCustomLogo(item) } }
                    if let logoNotice { Text(logoNotice).font(.footnote).foregroundStyle(.secondary) }
                    Text("默认使用第一张。每次只能从相册添加一张；自定义图片保存在本机。长按自定义 Logo 可删除。").font(.footnote).foregroundStyle(.secondary)
                }

                Section("NAVI") {
                    Toggle("卡片显示背景图", isOn: $naviShowsBackground)
                }

                Section("关于") {
                    row("版本号", studioVersionText())
                }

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
                    Text("单页导出：打开某一页，点右上角 doc 图标")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("长图导出") {
                    Picker("默认比例", selection: $exportAspect) {
                        Text("3:4").tag("3:4")
                        Text("9:16").tag("9:16")
                        Text("自由").tag("free")
                    }
                    .pickerStyle(.segmented)
                    Toggle("加上署名水印", isOn: $watermarkOn)
                    if watermarkOn {
                        TextField("署名，比如 @你的名字", text: $watermarkText)
                    }
                }

                Section("标签") {
                    Button("按标签浏览") { showTagBrowser = true }
                    Button("管理标签（\(store.allTags.count)）") { showTags = true }
                }

                Section("云同步账号") {
                    if let email = cloudSync.accountEmail {
                        Label(email, systemImage: "checkmark.icloud.fill")
                            .font(.footnote)
                        Text("可备份完整作品、草稿、回收站和图片。首次备份或恢复后，可自动上传本机修改。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Toggle("自动云同步（本机修改自动上传）", isOn: Binding(
                            get: { cloudSync.autoSyncEnabled },
                            set: { enabled in
                                if enabled { cloudSync.enableAutoSync(for: store) }
                                else { cloudSync.disableAutoSync() }
                            }
                        ))
                        if cloudSync.hasSyncConflict {
                            Label("检测到其他设备更新，自动上传已暂停", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        Button("立即备份本机到云端") {
                            Task { await cloudSync.uploadLocalBackup(from: store) }
                        }
                        .disabled(cloudSync.isLoading)
                        Button("从云端恢复到本机") {
                            confirmCloudRestore = true
                        }
                        .disabled(cloudSync.isLoading)
                        Button("退出云端账号", role: .destructive) {
                            Task { await cloudSync.signOut() }
                        }
                        .disabled(cloudSync.isLoading)
                    } else {
                        TextField("邮箱地址", text: $cloudSync.emailInput)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button(cloudSync.hasPendingCode ? "重新发送验证码" : "发送邮箱验证码") {
                            Task { await cloudSync.sendVerificationCode() }
                        }
                        .disabled(cloudSync.isLoading)
                        if cloudSync.hasPendingCode {
                            TextField("输入邮箱收到的验证码", text: $cloudSync.verificationCode)
                                .keyboardType(.numberPad)
                            Button("验证并连接账号") {
                                Task { await cloudSync.verifyCode() }
                            }
                            .disabled(cloudSync.isLoading || cloudSync.verificationCode.isEmpty)
                        }
                    }
                    if cloudSync.isLoading {
                        ProgressView()
                    }
                    if let message = cloudSync.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let error = cloudSync.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    Text("云端登录不会覆盖或删除本机存档。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
            .tint(effectiveSystemTextColor)
            .foregroundStyle(effectiveSystemTextColor)
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(preferredScheme)
        .onAppear { refresh(); loadCustomLogoFiles() }
        .task { await cloudSync.restoreSession(); cloudSync.startAutoSync(for: store) }
        .onChange(of: cloudSync.accountEmail) { _, email in
            if email != nil { cloudSync.startAutoSync(for: store) }
        }
        .confirmationDialog("恢复云端存档将替换当前本机内容", isPresented: $confirmCloudRestore, titleVisibility: .visible) {
            Button("确认恢复云端存档", role: .destructive) {
                Task { await cloudSync.restoreCloudBackup(to: store) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("恢复前会自动保存本机 JSON 存档；云端图片会先下载完成，才会替换本机数据。")
        }
        .sheet(isPresented: $showTags) {
            StudioTagsView().environmentObject(store)
        }
        .sheet(isPresented: $showTagBrowser) {
            TagsBrowserView().environmentObject(store)
        }
    }

    private func refresh() {
        stats = store.studioStats()
        store.studioRemoveSnapshots()
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}
