import SwiftUI
import UIKit
import Photos
import ImageIO
import CryptoKit
import LocalAuthentication

// MARK: - Store

@MainActor
final class JournalStore: ObservableObject {
    // drafts[0] is the newest; at most 3 are kept (shown as vertical pages in IHOR)
    @Published var drafts: [JournalPage] = [JournalPage()] { didSet { guard !loading else { return }; persist() } }
    @Published var saved: [JournalPage] = [] { didSet { guard !loading else { return }; persist() } }
    @Published var currentID: UUID? = nil   // session-only
    @Published var uiHidden = false         // session-only, not persisted
    @Published var undo: UndoAction? = nil  // session-only

    // 数据安全提示（不持久化）
    @Published var storageError: String? = nil   // 写盘失败
    @Published var loadNotice: String? = nil     // 存档读取失败、已备份
    @Published var droppedDraft: JournalPage? = nil  // 因超过 3 页被挤掉的草稿

    // 隐私锁：开启后冷启动需要生物识别 / 设备密码
    @Published var locked = false
    static let biometricKey = "biometric-lock"

    private let legacyKey = "artjournal-v3"
    private var loading = false
    private var saveTask: Task<Void, Never>? = nil
    private var undoTask: Task<Void, Never>? = nil

    // 原图缓存（按像素成本计）+ 缩略图缓存，避免在滚动时重复解码 2000px 大图
    private let imageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 60
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()
    private let thumbCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 300
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    // 写盘放到后台串行队列，主线程不再整份 JSON 编码
    private let ioQueue = DispatchQueue(label: "artjournal.io", qos: .utility)

    // 非隔离常量：后台线程也能直接用来算体积、列快照
    nonisolated let folder: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    nonisolated var snapshotFolder: URL { folder.appendingPathComponent("snapshots", isDirectory: true) }
    nonisolated var dataURL: URL { folder.appendingPathComponent("journal-data.json") }

    init() {
        load()
        currentID = drafts.first?.id
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.writeNow() }
        }
        cleanupOrphans()
        if UserDefaults.standard.bool(forKey: Self.biometricKey) { locked = true }
    }

    var currentPage: JournalPage {
        drafts.first(where: { $0.id == currentID }) ?? drafts[0]
    }

    // MARK: Images

    func uiImage(named n: String?) -> UIImage? {
        guard let n else { return nil }
        let key = n as NSString
        if let hit = imageCache.object(forKey: key) { return hit }
        guard let img = UIImage(contentsOfFile: folder.appendingPathComponent(n).path) else { return nil }
        imageCache.setObject(img, forKey: key, cost: pixelCost(img))
        return img
    }

    /// 按需要的尺寸解码缩略图（ImageIO 直接解到目标大小，不展开原图）。用于列表、卡片和缩略图条。
    func thumb(named n: String?, side: CGFloat) -> UIImage? {
        guard let n else { return nil }
        let px = max(64, Int(side * UIScreen.main.scale))
        let key = "t\(px)-\(n)" as NSString
        if let hit = thumbCache.object(forKey: key) { return hit }
        let url = folder.appendingPathComponent(n)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: px
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = UIImage(cgImage: cg)
        thumbCache.setObject(img, forKey: key, cost: pixelCost(img))
        return img
    }

    private func pixelCost(_ img: UIImage) -> Int {
        Int(img.size.width * img.scale * img.size.height * img.scale * 4)
    }

    /// Downscales to a max long edge of 2000px, then stores as JPEG.
    /// 同一张图重复导入时按内容哈希复用已有文件，不再存两份。
    func saveImageData(_ data: Data) -> String? {
        guard let original = UIImage(data: data) else { return nil }
        let maxEdge: CGFloat = 2000
        let longest = max(original.size.width, original.size.height)
        var img = original
        if longest > maxEdge {
            let ratio = maxEdge / longest
            let target = CGSize(width: original.size.width * ratio, height: original.size.height * ratio)
            let fmt = UIGraphicsImageRendererFormat.default()
            fmt.scale = 1
            img = UIGraphicsImageRenderer(size: target, format: fmt).image { _ in
                original.draw(in: CGRect(origin: .zero, size: target))
            }
        }
        guard let jpeg = img.jpegData(compressionQuality: 0.85) else { return nil }
        let digest = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
        let name = "img-" + String(digest.prefix(32)) + ".jpg"
        let url = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            imageCache.setObject(img, forKey: name as NSString, cost: pixelCost(img))
            return name
        }
        do {
            try jpeg.write(to: url, options: .atomic)
            imageCache.setObject(img, forKey: name as NSString, cost: pixelCost(img))
            return name
        } catch {
            storageError = "图片保存失败：\(error.localizedDescription)"
            return nil
        }
    }

    // MARK: Drafts / NAVI

    /// 同一草稿再次保存时替换旧副本，不会产生重复条目。
    func saveToNavi(id: UUID) {
        guard var p = drafts.first(where: { $0.id == id }) else { return }
        p.savedAt = Date(); p.id = UUID(); p.isFavorited = false; p.savedCopyOf = id
        saved.removeAll { $0.savedCopyOf == id }
        saved.insert(p, at: 0)
    }

    func toggleFavorite(id: UUID) {
        if let idx = saved.firstIndex(where: { $0.id == id }) {
            saved[idx].isFavorited.toggle()
        }
    }

    /// 所有已保存内容的标签，按出现次数排序（NAVI 顶部筛选用）
    var allTags: [String] {
        var counts: [String: Int] = [:]
        for p in saved { for t in p.tags { counts[t, default: 0] += 1 } }
        return counts
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map(\.key)
    }

    func count(forTag tag: String) -> Int {
        saved.filter { $0.tags.contains(tag) }.count
    }

    /// 重命名标签：同名时会自动合并，不会留下重复项
    func renameTag(_ old: String, to new: String) {
        let t = new
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard !t.isEmpty, t != old else { return }
        func fix(_ p: inout JournalPage) {
            guard p.tags.contains(old) else { return }
            var list = p.tags.filter { $0 != old }
            if !list.contains(t) { list.append(t) }
            p.tags = list
        }
        for i in drafts.indices { fix(&drafts[i]) }
        for i in saved.indices { fix(&saved[i]) }
    }

    func deleteTag(_ name: String) {
        for i in drafts.indices { drafts[i].tags.removeAll { $0 == name } }
        for i in saved.indices { saved[i].tags.removeAll { $0 == name } }
    }

    /// Adds a blank page on top, keeps only the latest 3. Returns the new page id.
    /// 被挤掉的那一页放在 droppedDraft 里，交给界面提示，不静默丢弃。
    func startNewDraft() -> UUID {
        let n = JournalPage()
        var list = drafts
        list.insert(n, at: 0)
        if list.count > 3 {
            droppedDraft = list[3]
            list = Array(list.prefix(3))
        }
        drafts = list
        currentID = n.id
        return n.id
    }

    /// 复制一份页面当模板（图片按文件名复用，不额外占空间）
    @discardableResult
    func duplicatePage(id: UUID) -> UUID? {
        guard let p = drafts.first(where: { $0.id == id }) else { return nil }
        var copy = p
        copy.id = UUID()
        copy.savedCopyOf = nil
        copy.savedAt = Date()
        copy.entries = p.entries.map { e in
            var n = e
            n.id = UUID()
            return n
        }
        var list = drafts
        list.insert(copy, at: 0)
        if list.count > 3 {
            droppedDraft = list[3]
            list = Array(list.prefix(3))
        }
        drafts = list
        currentID = copy.id
        return copy.id
    }

    // MARK: Delete + undo

    func registerUndo(_ message: String, imageNames: [String], restore: @escaping () -> Void) {
        undoTask?.cancel()
        undo = UndoAction(message: message, imageNames: Set(imageNames), restore: restore)
        undoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if Task.isCancelled { return }
            self?.undo = nil
            self?.cleanupOrphans()
        }
    }

    func performUndo() {
        undoTask?.cancel()
        let a = undo
        undo = nil
        a?.restore()
    }

    func deleteSaved(id: UUID) {
        guard let i = saved.firstIndex(where: { $0.id == id }) else { return }
        let page = saved[i]
        saved.remove(at: i)
        registerUndo("已删除", imageNames: page.allImageNames) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                var list = self.saved
                list.insert(page, at: min(i, list.count))
                self.saved = list
            }
        }
    }

    /// Deletes a whole IHOR page. If it was the only page, a blank page replaces it. Returns the page id to show next.
    func deleteDraft(id: UUID) -> UUID {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return currentID ?? drafts[0].id }
        let oldDrafts = drafts
        let oldCurrent = currentID
        var list = drafts
        let removed = list.remove(at: i)
        if list.isEmpty { list = [JournalPage()] }
        drafts = list
        let target = list[min(i, list.count - 1)].id
        currentID = target
        registerUndo("已删除页面", imageNames: removed.allImageNames) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.drafts = oldDrafts
                self.currentID = oldCurrent
            }
        }
        return target
    }

    // MARK: Render / album / PDF

    /// Renders the page exactly as seen with the UI hidden (no date).
    func renderImage(_ page: JournalPage, topFactor: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: ExportView(page: page, topFactor: topFactor).environmentObject(self))
        renderer.scale = UIScreen.main.scale
        renderer.proposedSize = ProposedViewSize(width: sw, height: nil)
        return renderer.uiImage
    }

    /// Renders the page exactly as seen with the UI hidden (no date) and saves it to Photos.
    func saveToAlbum(_ page: JournalPage, topFactor: CGFloat = 0.38, completion: @escaping (Bool) -> Void) {
        guard let img = renderImage(page, topFactor: topFactor) else { completion(false); return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: img)
            }) { ok, _ in
                DispatchQueue.main.async { completion(ok) }
            }
        }
    }

    /// 把若干页面渲染成一份 PDF（每页一屏，方便打印或发给别人）
    func renderPDFData(_ pages: [JournalPage], topFactor: CGFloat = 0.36) -> Data? {
        guard !pages.isEmpty else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: sw, height: sh)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        return renderer.pdfData { ctx in
            for p in pages {
                ctx.beginPage()
                if let img = renderImage(p, topFactor: topFactor) {
                    img.draw(in: bounds)
                } else {
                    UIColor.black.setFill()
                    UIRectFill(bounds)
                }
            }
        }
    }

    /// 导出整份存档（JSON），用于换机或留底
    func exportArchiveData() -> Data? {
        let payload = PersistedStore(draft: drafts.first ?? JournalPage(), savedPages: saved, history: Array(drafts.dropFirst()))
        return try? JSONEncoder().encode(payload)
    }

    // MARK: Persistence (JSON file, debounced 0.5s, encoded off the main thread)

    private func persist() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
            self?.writeNow()
        }
    }

    func writeNow() {
        saveTask?.cancel()
        if drafts.isEmpty { drafts = [JournalPage()] }
        let payload = PersistedStore(draft: drafts[0], savedPages: saved, history: Array(drafts.dropFirst()))
        let url = dataURL
        let snapDir = snapshotFolder
        ioQueue.async { [weak self] in
            do {
                let data = try JSONEncoder().encode(payload)
                try data.write(to: url, options: .atomic)
                Self.rotateSnapshot(dataURL: url, folder: snapDir)
                Task { @MainActor [weak self] in
                    if self?.storageError != nil { self?.storageError = nil }
                }
            } catch {
                let msg = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.storageError = "保存失败：\(msg)"
                }
            }
        }
    }

    // MARK: 存档快照（每 6 小时最多一份，保留最近 6 份）

    nonisolated static func rotateSnapshot(dataURL: URL, folder: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        func files() -> [URL] {
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [])
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { a, b in
                    let da = (try? a.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                    return da > db
                }
        }
        let existing = files()
        if let newest = existing.first,
           let d = (try? newest.resourceValues(forKeys: keys))?.contentModificationDate,
           Date().timeIntervalSince(d) < 6 * 3600 {
            return
        }
        let name = "snap-\(Int(Date().timeIntervalSince1970)).json"
        try? fm.copyItem(at: dataURL, to: folder.appendingPathComponent(name))
        let all = files()
        if all.count > 6 {
            for old in all.dropFirst(6) { try? fm.removeItem(at: old) }
        }
    }

    nonisolated func snapshotFiles() -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let list = (try? fm.contentsOfDirectory(at: snapshotFolder, includingPropertiesForKeys: keys)) ?? []
        return list
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                return da > db
            }
    }

    /// 从快照恢复。恢复前会把当前的存档另存一份，避免点错就没了。
    @discardableResult
    func restoreSnapshot(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        guard let s = try? JSONDecoder().decode(PersistedStore.self, from: data) else { return false }
        writeNow()
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.copyItem(at: dataURL, to: folder.appendingPathComponent("before-restore-\(stamp).json"))
        loading = true
        let all = [s.draft] + (s.history ?? [])
        drafts = Array(all.prefix(3))
        saved = s.savedPages
        loading = false
        currentID = drafts.first?.id
        writeNow()
        return true
    }

    /// 存储占用（主线程外计算）
    nonisolated func storageUsage() -> (bytes: Int, images: Int) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey]
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return (0, 0) }
        var bytes = 0
        var images = 0
        for f in files {
            if f.pathExtension.lowercased() == "jpg" { images += 1 }
            bytes += (try? f.resourceValues(forKeys: keys))?.fileSize ?? 0
        }
        return (bytes, images)
    }

    private func load() {
        loading = true
        defer { loading = false }
        var data = try? Data(contentsOf: dataURL)
        var migrated = false
        if data == nil, let legacy = UserDefaults.standard.data(forKey: legacyKey) {
            data = legacy
            migrated = true
        }
        guard let d = data else { return }
        do {
            let s = try JSONDecoder().decode(PersistedStore.self, from: d)
            let all = [s.draft] + (s.history ?? [])
            drafts = Array(all.prefix(3))
            saved = s.savedPages
        } catch {
            // 解码失败：先把原文件另存一份，绝不覆盖，再以空白页继续
            let stamp = Int(Date().timeIntervalSince1970)
            let backupName = "journal-data-backup-\(stamp).json"
            try? FileManager.default.copyItem(at: dataURL, to: folder.appendingPathComponent(backupName))
            loadNotice = "读取存档失败，原数据已备份为 \(backupName)"
            return
        }
        if migrated {
            writeNow()
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
    }

    // MARK: 隐私锁

    nonisolated static func biometricsAvailable() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    var biometricEnabled: Bool { UserDefaults.standard.bool(forKey: Self.biometricKey) }

    func setBiometric(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.biometricKey)
        if !on { locked = false }
    }

    func unlock() {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            locked = false
            return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 ArtJournal") { ok, _ in
            Task { @MainActor [weak self] in
                if ok { self?.locked = false }
            }
        }
    }

    // MARK: Orphan image cleanup (background)

    private func referencedImageNames(includeUndo: Bool = true) -> Set<String> {
        var names = Set<String>()
        for p in drafts + saved { p.allImageNames.forEach { names.insert($0) } }
        if includeUndo, let u = undo { names.formUnion(u.imageNames) }
        return names
    }

    func cleanupOrphans() {
        let used = referencedImageNames()
        let dir = folder
        let cache = imageCache
        let tc = thumbCache
        ioQueue.async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { return }
            let cutoff = Date().addingTimeInterval(-60)
            for url in files where url.pathExtension.lowercased() == "jpg" {
                let name = url.lastPathComponent
                if used.contains(name) { continue }
                let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                guard mod < cutoff else { continue }
                try? fm.removeItem(at: url)
                cache.removeObject(forKey: name as NSString)
                tc.removeAllObjects()
            }
        }
    }
}
