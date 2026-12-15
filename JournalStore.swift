import SwiftUI
import UIKit
import Photos
import ImageIO
import CryptoKit

// MARK: - Store

@MainActor
final class JournalStore: ObservableObject {
    // drafts[0] is the newest; at most 3 are kept (shown as vertical pages in IHOR)
    @Published var drafts: [JournalPage] = [JournalPage()] { didSet { guard !loading else { return }; persist() } }
    @Published var saved: [JournalPage] = [] { didSet { guard !loading else { return }; persist() } }
    @Published var trash: [TrashItem] = [] { didSet { guard !loading else { return }; persist() } }
    @Published var currentID: UUID? = nil   // session-only
    @Published var uiHidden = false         // session-only, not persisted
    @Published var undo: UndoAction? = nil  // session-only, 栈顶

    // 数据安全提示（不持久化）
    @Published var storageError: String? = nil   // 写盘失败
    @Published var loadNotice: String? = nil     // 存档读取失败、已备份
    @Published var droppedDraft: JournalPage? = nil  // 因超过 3 页被挤掉的草稿

    private let legacyKey = "artjournal-v3"
    private var loading = false
    private var saveTask: Task<Void, Never>? = nil
    private var undoTask: Task<Void, Never>? = nil
    private var undoHistory: [UndoAction] = []   // 最近若干步，最新在末尾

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

    var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var dataURL: URL { folder.appendingPathComponent("journal-data.json") }

    init() {
        load()
        currentID = drafts.first?.id
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.writeNow() }
        }
        cleanupOrphans()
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

    // MARK: Delete + undo (multi-step)

    /// 多次删除可以连续撤销；8 秒内有效，最多保留 10 步。
    func registerUndo(_ message: String, imageNames: [String], restore: @escaping () -> Void) {
        let a = UndoAction(message: message, imageNames: Set(imageNames), restore: restore)
        undoHistory.append(a)
        if undoHistory.count > 10 { undoHistory.removeFirst() }
        undo = a
        scheduleUndoExpiry()
    }

    private func scheduleUndoExpiry() {
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if Task.isCancelled { return }
            self?.undoHistory.removeAll()
            self?.undo = nil
            self?.cleanupOrphans()
        }
    }

    func performUndo() {
        undoTask?.cancel()
        guard let a = undoHistory.popLast() else {
            undo = nil
            cleanupOrphans()
            return
        }
        a.restore()
        undo = undoHistory.last
        if undo == nil {
            cleanupOrphans()
        } else {
            scheduleUndoExpiry()
        }
    }

    /// 删除只进回收站，超过 30 条时丢掉最旧的。
    private func pushTrash(_ page: JournalPage) {
        var list = trash
        list.removeAll { $0.page.id == page.id }
        list.insert(TrashItem(page: page, deletedAt: Date()), at: 0)
        if list.count > 30 { list = Array(list.prefix(30)) }
        trash = list
    }

    func deleteSaved(id: UUID) {
        guard let i = saved.firstIndex(where: { $0.id == id }) else { return }
        let page = saved[i]
        saved.remove(at: i)
        pushTrash(page)
        registerUndo("已删除", imageNames: page.allImageNames) { [weak self] in
            guard let self else { return }
            var list = self.saved
            list.insert(page, at: min(i, list.count))
            self.saved = list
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
        pushTrash(removed)
        registerUndo("已删除页面", imageNames: removed.allImageNames) { [weak self] in
            guard let self else { return }
            self.drafts = oldDrafts
            self.currentID = oldCurrent
        }
        return target
    }

    // MARK: Trash

    /// 从回收站恢复；已经在列表里的（比如刚撤销过）不会重复插入。
    func restoreFromTrash(id: UUID) {
        guard let i = trash.firstIndex(where: { $0.id == id }) else { return }
        let item = trash.remove(at: i)
        guard !saved.contains(where: { $0.id == item.page.id }) else { return }
        saved.insert(item.page, at: 0)
        Haptics.success()
    }

    /// 彻底删掉一条，随后清理只被它引用的图片。
    func deleteTrashItem(id: UUID) {
        trash.removeAll { $0.id == id }
        cleanupOrphans()
    }

    func emptyTrash() {
        trash.removeAll()
        cleanupOrphans()
    }

    // MARK: Render / album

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
        let payload = PersistedStore(
            draft: drafts[0],
            savedPages: saved,
            history: Array(drafts.dropFirst()),
            trash: trash
        )
        let url = dataURL
        ioQueue.async { [weak self] in
            do {
                let data = try JSONEncoder().encode(payload)
                try data.write(to: url, options: .atomic)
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
            trash = s.trash ?? []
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

    // MARK: Orphan image cleanup (background)

    private func referencedImageNames(includeUndo: Bool = true) -> Set<String> {
        var names = Set<String>()
        for p in drafts + saved { p.allImageNames.forEach { names.insert($0) } }
        for t in trash { t.page.allImageNames.forEach { names.insert($0) } }
        if includeUndo, let u = undo { names.formUnion(u.imageNames) }
        return names
    }

    /// 云恢复前的 JSON 备份仍引用原来的图片文件。清理孤儿图片时也必须保护这些备份，
    /// 否则用户虽然保留了旧 JSON，却可能无法完整恢复旧作品。
    private func backupReferencedImageNames() -> Set<String> {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var names = Set<String>()
        for url in files where url.lastPathComponent.hasPrefix("journal-data-before-cloud-restore-") && url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(PersistedStore.self, from: data) else { continue }
            let pages = [snapshot.draft] + (snapshot.history ?? []) + snapshot.savedPages
            for page in pages { names.formUnion(page.allImageNames) }
            for item in snapshot.trash ?? [] { names.formUnion(item.page.allImageNames) }
        }
        return names
    }

    func cleanupOrphans() {
        let used = referencedImageNames().union(backupReferencedImageNames())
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

    // MARK: Cloud backup bridge

    func cloudSnapshot() -> PersistedStore {
        PersistedStore(
            draft: drafts.first ?? JournalPage(),
            savedPages: saved,
            history: Array(drafts.dropFirst()),
            trash: trash
        )
    }

    func cloudImageNames(in snapshot: PersistedStore) -> [String] {
        var names = Set<String>()
        let pages = [snapshot.draft] + (snapshot.history ?? []) + snapshot.savedPages
        for page in pages { names.formUnion(page.allImageNames) }
        for item in snapshot.trash ?? [] { names.formUnion(item.page.allImageNames) }
        return names.sorted()
    }

    func cloudImageURL(named name: String) -> URL {
        folder.appendingPathComponent(name)
    }

    func restoreCloudSnapshot(_ snapshot: PersistedStore) throws {
        let backupURL = folder.appendingPathComponent(
            "journal-data-before-cloud-restore-\(UUID().uuidString).json"
        )
        if FileManager.default.fileExists(atPath: dataURL.path) {
            try FileManager.default.copyItem(at: dataURL, to: backupURL)
        }

        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: dataURL, options: .atomic)

        loading = true
        let allDrafts = [snapshot.draft] + (snapshot.history ?? [])
        drafts = Array(allDrafts.prefix(3))
        if drafts.isEmpty { drafts = [JournalPage()] }
        saved = snapshot.savedPages
        trash = snapshot.trash ?? []
        currentID = drafts.first?.id
        loading = false
        cleanupOrphans()
    }


}
