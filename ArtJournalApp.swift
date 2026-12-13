import SwiftUI
import PhotosUI
import Photos
import UIKit
import CoreGraphics

// MARK: - Screen constants (read from the active window scene, not UIScreen.main)
private var screenBounds: CGRect {
    (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds ?? UIScreen.main.bounds
}
private var sw: CGFloat { screenBounds.width }
private var sh: CGFloat { screenBounds.height }

// MARK: - Date formatter (time to minute)
private let minuteFmt: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy年M月d日 HH:mm"
    return f
}()

private func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

// MARK: - Haptics

enum Haptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }
    static func select() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// MARK: - Mask helper (weaker bottom gradient, adjustable strength)

private func maskStops(_ strength: Double) -> [Gradient.Stop] {
    let k = max(0.0, min(1.4, strength))
    return [
        .init(color: .black.opacity(0.04 * k), location: 0),
        .init(color: .black.opacity(0.22 * k), location: 0.35),
        .init(color: .black.opacity(0.55 * k), location: 0.62),
        .init(color: .black.opacity(0.78 * k), location: 1.0)
    ]
}

// MARK: - Models

struct ArtworkEntry: Identifiable, Codable {
    var id = UUID()
    var imageNames: [String] = []
    var category: String = ""
    var quote: String = ""
}

struct JournalPage: Identifiable, Codable {
    var id = UUID()
    var backgroundImageName: String? = nil
    var title: String = "Even gods yield to destiny"
    var openingQuote: String = "My soul should not remain silent here."
    var entries: [ArtworkEntry] = []
    var savedAt: Date = Date()
    var isFavorited: Bool = false

    // 新增：排版与遮罩设置（旧数据缺失时用默认值）
    var overlayOpacity: Double = 1.0
    var quoteFontKey: String = "serif"      // serif / sans / rounded / mono
    var quoteSize: Double = 16
    var quoteAlignment: String = "leading"  // leading / center / trailing

    // 新增：标签
    var tags: [String] = []

    // 新增：记录这份存档来自哪个草稿，重复保存时用来去重
    var savedCopyOf: UUID? = nil

    init() {}

    enum CodingKeys: String, CodingKey {
        case id, backgroundImageName, title, openingQuote, entries, savedAt, isFavorited
        case overlayOpacity, quoteFontKey, quoteSize, quoteAlignment, savedCopyOf, tags
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        backgroundImageName = try c.decodeIfPresent(String.self, forKey: .backgroundImageName)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Even gods yield to destiny"
        openingQuote = try c.decodeIfPresent(String.self, forKey: .openingQuote) ?? "My soul should not remain silent here."
        entries = try c.decodeIfPresent([ArtworkEntry].self, forKey: .entries) ?? []
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
        isFavorited = try c.decodeIfPresent(Bool.self, forKey: .isFavorited) ?? false
        overlayOpacity = try c.decodeIfPresent(Double.self, forKey: .overlayOpacity) ?? 1.0
        quoteFontKey = try c.decodeIfPresent(String.self, forKey: .quoteFontKey) ?? "serif"
        quoteSize = try c.decodeIfPresent(Double.self, forKey: .quoteSize) ?? 16
        quoteAlignment = try c.decodeIfPresent(String.self, forKey: .quoteAlignment) ?? "leading"
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        savedCopyOf = try c.decodeIfPresent(UUID.self, forKey: .savedCopyOf)
    }

    var allImageNames: [String] {
        var names: [String] = []
        if let b = backgroundImageName { names.append(b) }
        for e in entries { names.append(contentsOf: e.imageNames) }
        return names
    }

    func matches(_ q: String) -> Bool {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        if title.localizedCaseInsensitiveContains(t) || openingQuote.localizedCaseInsensitiveContains(t) { return true }
        if tags.contains(where: { $0.localizedCaseInsensitiveContains(t) }) { return true }
        return entries.contains {
            $0.category.localizedCaseInsensitiveContains(t) || $0.quote.localizedCaseInsensitiveContains(t)
        }
    }
}

// MARK: - Quote style helpers

extension JournalPage {
    var quoteFont: Font {
        let s = CGFloat(quoteSize)
        switch quoteFontKey {
        case "serif": return .system(size: s, design: .serif).italic()
        case "rounded": return .system(size: s, design: .rounded)
        case "mono": return .system(size: s, design: .monospaced)
        default: return .system(size: s)
        }
    }

    var quoteTextAlignment: TextAlignment {
        switch quoteAlignment {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    var quoteFrameAlignment: Alignment {
        switch quoteAlignment {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    var hasQuoteBar: Bool { quoteAlignment != "center" }

    var quoteBarAlignment: Alignment { quoteAlignment == "trailing" ? .trailing : .leading }
}

private struct PersistedStore: Codable {
    var schemaVersion: Int? = 2
    var draft: JournalPage
    var savedPages: [JournalPage]
    var history: [JournalPage]? = nil
}

struct UndoAction: Identifiable {
    let id = UUID()
    let message: String
    let imageNames: Set<String>
    let restore: () -> Void
}

struct FullscreenImage: Identifiable {
    let id = UUID()
    let name: String
}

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

    private let legacyKey = "artjournal-v3"
    private var loading = false
    private var saveTask: Task<Void, Never>? = nil
    private var undoTask: Task<Void, Never>? = nil
    private let imageCache = NSCache<NSString, UIImage>()

    var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var dataURL: URL { folder.appendingPathComponent("journal-data.json") }

    init() {
        imageCache.countLimit = 24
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

    func uiImage(named n: String?) -> UIImage? {
        guard let n else { return nil }
        let key = n as NSString
        if let hit = imageCache.object(forKey: key) { return hit }
        guard let img = UIImage(contentsOfFile: folder.appendingPathComponent(n).path) else { return nil }
        imageCache.setObject(img, forKey: key)
        return img
    }

    /// Downscales to a max long edge of 2000px, then stores as JPEG.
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
        let name = UUID().uuidString + ".jpg"
        try? jpeg.write(to: folder.appendingPathComponent(name), options: .atomic)
        return name
    }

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
        registerUndo("已删除页面", imageNames: removed.allImageNames) { [weak self] in
            guard let self else { return }
            self.drafts = oldDrafts
            self.currentID = oldCurrent
        }
        return target
    }

    /// Renders the page exactly as seen with the UI hidden (no date). Used by save-to-album and share.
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

    // MARK: Persistence (JSON file, debounced 0.5s)

    private func persist() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
            self?.writeNow()
            self?.cleanupOrphans()
        }
    }

    func writeNow() {
        saveTask?.cancel()
        if drafts.isEmpty { drafts = [JournalPage()] }
        let payload = PersistedStore(draft: drafts[0], savedPages: saved, history: Array(drafts.dropFirst()))
        do {
            let d = try JSONEncoder().encode(payload)
            try d.write(to: dataURL, options: .atomic)
            if storageError != nil { storageError = nil }
        } catch {
            // 存储满了或文件被锁等情况，不再静默失败
            storageError = "保存失败：\(error.localizedDescription)"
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

    // MARK: Orphan image cleanup

    private func referencedImageNames(includeUndo: Bool = true) -> Set<String> {
        var names = Set<String>()
        for p in drafts + saved { p.allImageNames.forEach { names.insert($0) } }
        if includeUndo, let u = undo { names.formUnion(u.imageNames) }
        return names
    }

    func cleanupOrphans() {
        let used = referencedImageNames()
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-60)
        for url in files where url.pathExtension.lowercased() == "jpg" {
            let name = url.lastPathComponent
            if used.contains(name) { continue }
            let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            guard mod < cutoff else { continue }
            try? fm.removeItem(at: url)
            imageCache.removeObject(forKey: name as NSString)
        }
    }
}

// MARK: - App

@main
struct ArtJournalApp: App {
    @StateObject private var store = JournalStore()
    var body: some Scene {
        WindowGroup { MainView().environmentObject(store) }
    }
}

// MARK: - Liquid glass helper

extension View {
    @ViewBuilder
    func glassCapsule() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.fallbackGlass()
        }
        #else
        self.fallbackGlass()
        #endif
    }

    func fallbackGlass() -> some View {
        self
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }
}

// MARK: - Share sheet

struct ShareItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Undo banner

struct UndoBanner: View {
    @EnvironmentObject var store: JournalStore
    var bottom: CGFloat = 110

    var body: some View {
        VStack {
            Spacer()
            if let u = store.undo {
                HStack(spacing: 14) {
                    Text(u.message).font(.caption.weight(.semibold))
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { store.performUndo() }
                    } label: {
                        Text("撤销").font(.caption.weight(.bold)).foregroundStyle(.yellow)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, bottom)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.undo?.id)
    }
}

// MARK: - AdaptiveImageTile

struct AdaptiveImageTile: View {
    @EnvironmentObject var store: JournalStore
    let imageName: String
    let height: CGFloat
    let width: CGFloat

    var body: some View {
        Group {
            if let img = store.uiImage(named: imageName) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color.white.opacity(0.04))
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }
}

// MARK: - FixedImageStrip (不限张数，按每行最多 3 张换行；点开可全屏)

struct FixedImageStrip: View {
    @EnvironmentObject var store: JournalStore
    let names: [String]
    let stripHeight: CGFloat
    let containerWidth: CGFloat
    @State private var fullscreen: FullscreenImage? = nil

    private func tileW(total: Int) -> CGFloat {
        switch total {
        case 1: return containerWidth
        case 2: return (containerWidth - 1) / 2
        default: return (containerWidth - 2) / 3
        }
    }

    private var rows: [[String]] {
        var out: [[String]] = []
        var i = 0
        while i < names.count {
            let end = min(i + 3, names.count)
            out.append(Array(names[i..<end]))
            i = end
        }
        return out
    }

    var body: some View {
        if !names.isEmpty {
            VStack(spacing: 1) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 1) {
                        ForEach(row, id: \.self) { name in
                            AdaptiveImageTile(imageName: name, height: stripHeight, width: tileW(total: row.count))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    Haptics.tap()
                                    fullscreen = FullscreenImage(name: name)
                                }
                        }
                    }
                    .frame(width: containerWidth, height: stripHeight, alignment: .leading)
                }
            }
            .frame(width: containerWidth, alignment: .leading)
            .fullScreenCover(item: $fullscreen) { item in
                FullscreenImageViewer(name: item.name)
            }
        }
    }
}

// MARK: - FullscreenImageViewer

struct FullscreenImageViewer: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    let name: String

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = store.uiImage(named: name) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .ignoresSafeArea()
            } else {
                Text("图片已失效").foregroundStyle(.white.opacity(0.5))
            }
            VStack {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
        .preferredColorScheme(.dark)
    }
}

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject var store: JournalStore
    @State private var tab = 0
    @State private var keyboardUp = false
    @State private var safeBottom: CGFloat = 34
    @State private var safeTop: CGFloat = 50
    @Namespace private var pill

    var body: some View {
        ZStack(alignment: .bottom) {
            ambientColor.ignoresSafeArea()
                .animation(.easeInOut(duration: 0.4), value: store.currentPage.backgroundImageName)

            ZStack {
                IHORView()
                    .opacity(tab == 0 ? 1 : 0)
                    .allowsHitTesting(tab == 0)
                NAVIView()
                    .opacity(tab == 1 ? 1 : 0)
                    .allowsHitTesting(tab == 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.3), value: tab)

            if !keyboardUp && !store.uiHidden {
                tabBar
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }

            UndoBanner(bottom: max(safeBottom, 20) + 70)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .overlay(alignment: .top) { storageBanner }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: keyboardUp)
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: store.uiHidden)
        .preferredColorScheme(.dark)
        .onChange(of: tab) { _, t in
            if t == 1 { store.uiHidden = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeBottom = insets?.bottom ?? 34
            safeTop = insets?.top ?? 50
        }
    }

    // 读取/写入存档出错时的可见提示，点一下关闭
    @ViewBuilder
    private var storageBanner: some View {
        if let msg = store.loadNotice ?? store.storageError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.yellow)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 2)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            )
            .padding(.horizontal, 16)
            .padding(.top, safeTop + 6)
            .onTapGesture {
                store.loadNotice = nil
                store.storageError = nil
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .animation(.easeInOut(duration: 0.25), value: store.loadNotice)
        }
    }

    private var ambientColor: Color {
        guard let img = store.uiImage(named: store.currentPage.backgroundImageName) else {
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        }
        return .ambient(from: img)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tabBtn("IHOR", 0)
            tabBtn("NAVI", 1)
        }
        .padding(4)
        .frame(width: 200, height: 48)
        .glassCapsule()
        .padding(.bottom, max(safeBottom, 20) + 2)
    }

    private func tabBtn(_ label: String, _ idx: Int) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .tracking(2)
            .foregroundStyle(tab == idx ? Color.white : Color.white.opacity(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if tab == idx {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .matchedGeometryEffect(id: "tabPill", in: pill)
                }
            }
            .contentShape(Capsule())
            .onTapGesture {
                guard tab != idx else { return }
                Haptics.tap()
                withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { tab = idx }
            }
    }
}

// MARK: - PageContent (shared by IHOR, NAVI detail and export)

struct PageContent: View {
    @Binding var page: JournalPage
    let editing: Bool
    let width: CGFloat
    let topInset: CGFloat
    var showDate: Bool = false
    @State private var kb: CGFloat = 0
    @State private var newTag = ""

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                titleSection
                openingQuoteSection
                tagsSection
                ForEach(page.entries) { entry in
                    EntryBlock(page: $page, entryID: entry.id, editing: editing, width: width) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(entry.id, anchor: UnitPoint(x: 0.5, y: 0.25))
                        }
                    }
                    .id(entry.id)
                }
                if editing {
                    Button {
                        Haptics.tap()
                        page.entries.append(ArtworkEntry())
                    } label: {
                        Label("新增条目", systemImage: "plus.circle")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.horizontal, 20).padding(.top, 20)
                    }
                }
                if showDate {
                    Text(minuteFmt.string(from: page.savedAt))
                        .font(.caption2).foregroundStyle(.white.opacity(0.25))
                        .padding(.horizontal, 20).padding(.top, 24)
                }
                Color.clear.frame(height: 100 + kb)
            }
            .frame(width: width, alignment: .leading)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            let f = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let h: CGFloat = (f.minY >= sh) ? 0 : f.height
            withAnimation(.easeInOut(duration: 0.25)) { kb = h }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeInOut(duration: 0.25)) { kb = 0 }
        }
    }

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.frame(height: topInset)
            Group {
                if editing {
                    TextField("标题", text: $page.title, axis: .vertical)
                        .font(.system(size: 30, weight: .bold)).foregroundStyle(.white).tint(.white)
                } else {
                    Text(page.title)
                        .font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
                }
            }
            Text("•").font(.title2).foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.bottom, 22)
    }

    // 竖线跟随文字高度（overlay 只包住文字本身），并按对齐方式放在左或右
    private var openingQuoteSection: some View {
        Group {
            if editing {
                TextField("引言", text: $page.openingQuote, axis: .vertical)
                    .font(page.quoteFont)
                    .multilineTextAlignment(page.quoteTextAlignment)
                    .foregroundStyle(.white.opacity(0.85)).tint(.white)
            } else {
                Text(page.openingQuote)
                    .font(page.quoteFont)
                    .multilineTextAlignment(page.quoteTextAlignment)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity, alignment: page.quoteFrameAlignment)
        .padding(.leading, page.hasQuoteBar && page.quoteAlignment == "leading" ? 14 : 0)
        .padding(.trailing, page.hasQuoteBar && page.quoteAlignment == "trailing" ? 14 : 0)
        .overlay(alignment: page.quoteBarAlignment) {
            if page.hasQuoteBar {
                Rectangle().fill(.white.opacity(0.3)).frame(width: 2)
            }
        }
        .padding(.horizontal, 20).padding(.top, 20)
    }

    // 标签：编辑态可增删，非编辑态可点一下去 NAVI 筛选
    @ViewBuilder
    private var tagsSection: some View {
        if editing {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(page.tags, id: \.self) { t in
                        HStack(spacing: 5) {
                            Text("#\(t)").font(.caption2.weight(.medium))
                            Button {
                                page.tags.removeAll { $0 == t }
                                Haptics.tap()
                            } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.white.opacity(0.12), in: Capsule())
                    }
                    TextField("添加标签", text: $newTag)
                        .font(.caption2)
                        .foregroundStyle(.white).tint(.white)
                        .frame(width: 88)
                        .submitLabel(.done)
                        .onSubmit { addTag() }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 12)
        } else if !page.tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(page.tags, id: \.self) { t in
                        Text("#\(t)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(.white.opacity(0.08), in: Capsule())
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 12)
        }
    }

    private func addTag() {
        let t = newTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        newTag = ""
        guard !t.isEmpty, !page.tags.contains(t), page.tags.count < 12 else { return }
        page.tags.append(t)
        Haptics.select()
    }
}

// MARK: - ExportView (same look as the UI-hidden screen, no date)

struct ExportView: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage
    var topFactor: CGFloat = 0.38

    var body: some View {
        PageContent(page: .constant(page), editing: false, width: sw, topInset: sh * topFactor, showDate: false)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: sw, alignment: .topLeading)
            .frame(minHeight: sh, alignment: .top)
            .background(alignment: .top) {
                VStack(spacing: 0) {
                    ZStack {
                        if let img = store.uiImage(named: page.backgroundImageName) {
                            Image(uiImage: img).resizable().scaledToFill()
                                .frame(width: sw, height: sh)
                                .clipped()
                        } else {
                            Color(white: 0.08).frame(width: sw, height: sh)
                        }
                        LinearGradient(stops: maskStops(page.overlayOpacity), startPoint: .top, endPoint: .bottom)
                            .frame(width: sw, height: sh)
                    }
                    .frame(width: sw, height: sh)
                    .clipped()
                    Color(red: 0.03, green: 0.03, blue: 0.03)
                }
                .frame(width: sw)
            }
            .environment(\.colorScheme, .dark)
    }
}

// MARK: - IHORPage (one full-screen page)

struct IHORPage: View {
    @EnvironmentObject var store: JournalStore
    let pageID: UUID
    let editing: Bool

    private var binding: Binding<JournalPage> {
        Binding(
            get: { store.drafts.first(where: { $0.id == pageID }) ?? JournalPage() },
            set: { n in
                if let i = store.drafts.firstIndex(where: { $0.id == pageID }) { store.drafts[i] = n }
            }
        )
    }

    var body: some View {
        ZStack {
            Group {
                if let img = store.uiImage(named: binding.wrappedValue.backgroundImageName) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color(white: 0.08)
                }
            }
            .frame(width: sw, height: sh)
            .clipped()
            .allowsHitTesting(false)

            LinearGradient(stops: maskStops(binding.wrappedValue.overlayOpacity), startPoint: .top, endPoint: .bottom)
                .frame(width: sw, height: sh)
                .allowsHitTesting(false)

            ScrollView(showsIndicators: false) {
                PageContent(page: binding, editing: editing, width: sw, topInset: sh * 0.38)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .frame(width: sw, height: sh)
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    if store.uiHidden {
                        withAnimation(.easeInOut(duration: 0.25)) { store.uiHidden = false }
                    }
                }
            )
        }
        .frame(width: sw, height: sh)
        .clipped()
    }
}

// MARK: - IHORView

struct IHORView: View {
    @EnvironmentObject var store: JournalStore
    @State private var editing = false
    @State private var pendingEdit = false
    @State private var bgPick: PhotosPickerItem?
    @State private var showToast = false
    @State private var toastText = ""
    @State private var safeTop: CGFloat = 50
    @State private var pos: UUID? = nil
    @State private var confirmDelete = false
    @State private var showStyle = false
    @State private var showHiddenHint = false

    private var curID: UUID { pos ?? store.currentID ?? store.drafts[0].id }

    private var currentPageBinding: Binding<JournalPage> {
        Binding(
            get: { store.drafts.first(where: { $0.id == curID }) ?? JournalPage() },
            set: { n in
                if let i = store.drafts.firstIndex(where: { $0.id == curID }) { store.drafts[i] = n }
            }
        )
    }

    private func toast(_ text: String) {
        toastText = text
        showToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation { showToast = false }
        }
    }

    private func hideUI() {
        dismissKeyboard()
        withAnimation(.easeInOut(duration: 0.25)) { store.uiHidden = true }
        if !UserDefaults.standard.bool(forKey: "hint-double-tap") {
            UserDefaults.standard.set(true, forKey: "hint-double-tap")
            withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = false }
            }
        }
    }

    var body: some View {
        ZStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(store.drafts) { p in
                        IHORPage(pageID: p.id, editing: editing && p.id == curID)
                            .frame(width: sw, height: sh)
                            .id(p.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $pos)
            .scrollDisabled(editing)
            .ignoresSafeArea()

            // Page dots (only when more than one page)
            if store.drafts.count > 1 && !store.uiHidden {
                HStack {
                    VStack(spacing: 6) {
                        ForEach(store.drafts) { p in
                            Circle()
                                .fill(Color.white.opacity(p.id == curID ? 0.9 : 0.25))
                                .frame(width: 5, height: 5)
                        }
                    }
                    .padding(.leading, 6)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            VStack {
                Spacer()
                Text(toastText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 95)
            }
            .opacity(showToast ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: showToast)
            .allowsHitTesting(false)

            if store.uiHidden && showHiddenHint {
                Text("双击屏幕恢复界面")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if !store.uiHidden {
                toolbarButtons
                    .padding(.top, safeTop + 8)
                    .padding(.trailing, 16)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            if editing && !store.uiHidden {
                PhotosPicker(selection: $bgPick, matching: .images) {
                    Label("换背景", systemImage: "photo.badge.plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(.white)
                }
                .padding(.leading, 16).padding(.top, safeTop + 8)
                .transition(.opacity)
                .onChange(of: bgPick) { _, item in
                    Task {
                        let target = curID
                        guard let item,
                              let data = try? await item.loadTransferable(type: Data.self),
                              let name = store.saveImageData(data),
                              let i = store.drafts.firstIndex(where: { $0.id == target }) else { return }
                        store.drafts[i].backgroundImageName = name
                        bgPick = nil
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.uiHidden)
        .sheet(isPresented: $showStyle) {
            StyleSheet(page: currentPageBinding)
                .environmentObject(store)
        }
        .confirmationDialog("删除整个页面？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                dismissKeyboard()
                editing = false
                pendingEdit = false
                let next = store.deleteDraft(id: curID)
                withAnimation(.easeInOut(duration: 0.3)) { pos = next }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后 6 秒内可以撤销")
        }
        .onChange(of: pos) { old, p in
            if let p { store.currentID = p }
            if old != nil && old != p { Haptics.select() }
            editing = pendingEdit
            pendingEdit = false
        }
        .onChange(of: store.currentID) { _, id in
            // follows undo / import so the scroll position stays in sync
            if let id, id != pos { pos = id }
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeTop = insets?.top ?? 50
            if pos == nil { pos = store.currentID }
        }
    }

    private func circleIcon(_ name: String, weight: Font.Weight = .bold, dim: Bool = false, tint: Color? = nil) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: weight))
            .frame(width: 42, height: 42)
            .background(.ultraThinMaterial, in: Circle())
            .foregroundStyle(tint ?? (dim ? Color.white.opacity(0.6) : Color.white))
    }

    // 按钮之间拉开间距（24pt），每个按钮 42pt 触控区，不再互相挤压
    private var toolbarButtons: some View {
        VStack(alignment: .trailing, spacing: 24) {
            // 新建：在最上方新增一页并直接进入编辑，最多保留最近 3 页
            Button {
                Haptics.tap()
                dismissKeyboard()
                editing = false
                pendingEdit = true
                let id = store.startNewDraft()
                if store.droppedDraft != nil {
                    store.droppedDraft = nil
                    toast("只保留最近 3 页，最早一页已移除")
                }
                withAnimation(.easeInOut(duration: 0.3)) { pos = id }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if pendingEdit { pendingEdit = false; editing = true }
                }
            } label: { circleIcon("plus") }
            .buttonStyle(.plain)

            Button {
                Haptics.tap()
                hideUI()
            } label: { circleIcon("eye.slash", weight: .medium, dim: true) }
            .buttonStyle(.plain)

            // 保存到相册（与隐藏UI后的画面一致，不含时间）
            Button {
                dismissKeyboard()
                guard let p = store.drafts.first(where: { $0.id == curID }) else { return }
                store.saveToAlbum(p, topFactor: 0.38) { ok in
                    if ok { Haptics.success() }
                    toast(ok ? "已保存到相册 ✓" : "保存失败，请允许添加照片权限")
                }
            } label: { circleIcon("square.and.arrow.down", weight: .medium) }
            .buttonStyle(.plain)

            // 删除整个页面
            Button {
                Haptics.tap()
                dismissKeyboard()
                confirmDelete = true
            } label: { circleIcon("trash", weight: .medium, tint: Color(red: 1.0, green: 0.4, blue: 0.4)) }
            .buttonStyle(.plain)

            // 排版 / 遮罩强度
            Button {
                Haptics.tap()
                dismissKeyboard()
                showStyle = true
            } label: { circleIcon("slider.horizontal.3", weight: .medium, dim: true) }
            .buttonStyle(.plain)

            if editing {
                Button {
                    Haptics.success()
                    dismissKeyboard()
                    store.saveToNavi(id: curID)
                    toast("已保存到 NAVI ✓")
                } label: {
                    Text("保存到NAVI")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }

                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    withAnimation(.easeInOut(duration: 0.2)) { editing = false }
                } label: {
                    Text("退出编辑")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(Color(red: 1.0, green: 0.4, blue: 0.4))
                }
            } else {
                Button {
                    Haptics.tap()
                    withAnimation(.easeInOut(duration: 0.2)) { editing = true }
                } label: {
                    Text("编辑")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(.white)
                }
            }
        }
    }
}

// MARK: - StyleSheet（遮罩强度、字体、字号、对齐）

struct StyleSheet: View {
    @Binding var page: JournalPage
    @Environment(\.dismiss) private var dismiss

    private var alignmentBinding: Binding<String> {
        Binding(
            get: { page.quoteAlignment },
            set: { page.quoteAlignment = $0; Haptics.select() }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("背景遮罩") {
                    HStack(spacing: 12) {
                        Text("强度").font(.subheadline)
                        Slider(value: $page.overlayOpacity, in: 0...1.4)
                        Text("\(Int(page.overlayOpacity * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                Section("引言排版") {
                    Picker("字体", selection: $page.quoteFontKey) {
                        Text("衬线").tag("serif")
                        Text("无衬线").tag("sans")
                        Text("圆体").tag("rounded")
                        Text("等宽").tag("mono")
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 12) {
                        Text("字号").font(.subheadline)
                        Slider(value: $page.quoteSize, in: 12...30, step: 1)
                        Text("\(Int(page.quoteSize))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 30, alignment: .trailing)
                    }

                    Picker("对齐", selection: alignmentBinding) {
                        Text("左").tag("leading")
                        Text("中").tag("center")
                        Text("右").tag("trailing")
                    }
                    .pickerStyle(.segmented)
                }

                Section("预览") {
                    Text(page.openingQuote)
                        .font(page.quoteFont)
                        .multilineTextAlignment(page.quoteTextAlignment)
                        .frame(maxWidth: .infinity, alignment: page.quoteFrameAlignment)
                        .padding(.vertical, 6)
                }
            }
            .navigationTitle("样式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .preferredColorScheme(.dark)
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - EntryBlock

struct EntryBlock: View {
    @EnvironmentObject var store: JournalStore
    @Binding var page: JournalPage
    let entryID: UUID
    let editing: Bool
    let width: CGFloat
    var onFocusQuote: () -> Void = {}
    @State private var newPics: [PhotosPickerItem] = []
    @FocusState private var quoteFocused: Bool

    private var idx: Int? { page.entries.firstIndex { $0.id == entryID } }

    private func field(_ kp: WritableKeyPath<ArtworkEntry, String>) -> Binding<String> {
        Binding(
            get: { page.entries.first(where: { $0.id == entryID })?[keyPath: kp] ?? "" },
            set: { v in
                if let c = page.entries.firstIndex(where: { $0.id == entryID }) {
                    page.entries[c][keyPath: kp] = v
                }
            }
        )
    }

    var body: some View {
        if let i = idx { entryContent(i: i) }
    }

    private func deleteEntry(at i: Int) {
        guard i < page.entries.count else { return }
        let removed = page.entries[i]
        page.entries.remove(at: i)
        let binding = $page
        store.registerUndo("已删除条目", imageNames: removed.imageNames) {
            var p = binding.wrappedValue
            p.entries.insert(removed, at: min(i, p.entries.count))
            binding.wrappedValue = p
        }
    }

    private func moveImage(_ src: String, to dst: String) {
        guard let i = page.entries.firstIndex(where: { $0.id == entryID }) else { return }
        var names = page.entries[i].imageNames
        guard let s = names.firstIndex(of: src), let d = names.firstIndex(of: dst), s != d else { return }
        let moved = names.remove(at: s)
        names.insert(moved, at: d)
        page.entries[i].imageNames = names
        Haptics.select()
    }

    private func removeImage(_ name: String) {
        guard let i = page.entries.firstIndex(where: { $0.id == entryID }) else { return }
        page.entries[i].imageNames.removeAll { $0 == name }
        Haptics.tap()
    }

    // 编辑态：缩略图可拖动排序、可删除、可继续添加（不限 3 张）
    private var editImageBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(page.entries.first(where: { $0.id == entryID })?.imageNames ?? [], id: \.self) { name in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let img = store.uiImage(named: name) {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Color.white.opacity(0.06)
                            }
                        }
                        .frame(width: 66, height: 66)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        Button {
                            removeImage(name)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white, .black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .padding(3)
                    }
                    .draggable(name)
                    .dropDestination(for: String.self) { items, _ in
                        guard let src = items.first else { return false }
                        moveImage(src, to: name)
                        return true
                    }
                }

                PhotosPicker(selection: $newPics, matching: .images) {
                    Label("添加", systemImage: "photo.badge.plus")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(width: 66, height: 66)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(.horizontal, 20)
        }
        .onChange(of: newPics) { _, items in
            Task {
                for item in items {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let name = store.saveImageData(data),
                          let cur = page.entries.firstIndex(where: { $0.id == entryID })
                    else { continue }
                    page.entries[cur].imageNames.append(name)
                }
                newPics = []
            }
        }
    }

    @ViewBuilder
    private func entryContent(i: Int) -> some View {
        let e = page.entries[i]
        VStack(alignment: .leading, spacing: 10) {
            FixedImageStrip(names: e.imageNames, stripHeight: 160, containerWidth: width)

            if editing {
                editImageBar
            }

            if !e.category.isEmpty || editing {
                Group {
                    if editing {
                        TextField("O_O", text: field(\.category))
                            .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.6)).tint(.white)
                    } else {
                        Text(e.category).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.system(size: 14, weight: .light))
                .frame(width: width)
            }

            if !e.quote.isEmpty || editing {
                // 竖线贴在文字外框上，高度跟文字走，不随容器被拉长
                Group {
                    if editing {
                        TextField("条目引言", text: field(\.quote), axis: .vertical)
                            .focused($quoteFocused)
                            .font(page.quoteFont)
                            .multilineTextAlignment(page.quoteTextAlignment)
                            .foregroundStyle(.white.opacity(0.85)).tint(.white)
                    } else {
                        Text(e.quote)
                            .font(page.quoteFont)
                            .multilineTextAlignment(page.quoteTextAlignment)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .frame(maxWidth: .infinity, alignment: page.quoteFrameAlignment)
                .padding(.leading, page.hasQuoteBar && page.quoteAlignment == "leading" ? 14 : 0)
                .padding(.trailing, page.hasQuoteBar && page.quoteAlignment == "trailing" ? 14 : 0)
                .overlay(alignment: page.quoteBarAlignment) {
                    if page.hasQuoteBar {
                        Rectangle().fill(.white.opacity(0.3)).frame(width: 2)
                    }
                }
                .padding(.horizontal, 20)
            }

            if editing {
                Button(role: .destructive) {
                    deleteEntry(at: i)
                } label: {
                    Label("删除此条目", systemImage: "trash")
                        .font(.caption).foregroundStyle(.red.opacity(0.55))
                }
                .padding(.horizontal, 20)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.top, 18)
        .onChange(of: quoteFocused) { _, f in
            if f {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { onFocusQuote() }
            }
        }
        .onChange(of: e.quote) { _, _ in
            if quoteFocused { onFocusQuote() }
        }
    }
}

// MARK: - NAVIView

enum NaviSortMode {
    case date, favorites
}

struct NAVIView: View {
    @EnvironmentObject var store: JournalStore
    @State private var sortMode: NaviSortMode = .date
    @State private var dateAscending = false   // false = 降序（新→旧），true = 升序（旧→新）
    @State private var selectedPage: JournalPage? = nil
    @State private var shareItem: ShareItem? = nil
    @State private var safeTop: CGFloat = 50
    @State private var searchText = ""
    @State private var tagFilter: String? = nil

    private var sortedPages: [JournalPage] {
        let base: [JournalPage]
        switch sortMode {
        case .date:
            base = store.saved.sorted {
                dateAscending ? $0.savedAt < $1.savedAt : $0.savedAt > $1.savedAt
            }
        case .favorites:
            // Only starred pages, newest first
            base = store.saved.filter { $0.isFavorited }.sorted { $0.savedAt > $1.savedAt }
        }
        let searched = base.filter { $0.matches(searchText) }
        guard let tag = tagFilter else { return searched }
        return searched.filter { $0.tags.contains(tag) }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
            TextField("搜索标题、引言、条目、标签", text: $searchText)
                .font(.system(size: 14)).foregroundStyle(.white).tint(.white)
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14)).foregroundStyle(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.white.opacity(0.08), in: Capsule())
        .padding(.horizontal, 16)
    }

    private func tagChip(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(active ? Color.black : Color.white.opacity(0.55))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background {
                if active {
                    Capsule().fill(.white)
                } else {
                    Capsule().fill(.white.opacity(0.08))
                }
            }
            .contentShape(Capsule())
            .onTapGesture {
                Haptics.select()
                withAnimation(.easeInOut(duration: 0.2)) { action() }
            }
    }

    @ViewBuilder
    private var tagFilterBar: some View {
        let tags = store.allTags
        if !tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    tagChip("全部", active: tagFilter == nil) { tagFilter = nil }
                    ForEach(tags, id: \.self) { t in
                        tagChip("#\(t)", active: tagFilter == t) {
                            tagFilter = (tagFilter == t) ? nil : t
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    Color.clear.frame(height: safeTop + 56)

                    searchField

                    tagFilterBar

                    if sortedPages.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: isSearching ? "magnifyingglass" : (sortMode == .favorites ? "star" : (tagFilter != nil ? "tag" : "bookmark")))
                                .font(.system(size: 26)).foregroundStyle(.white.opacity(0.2))
                            Text(emptyHint)
                                .font(.caption).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.3))
                        }
                        .frame(maxWidth: .infinity).padding(.top, 50)
                    } else {
                        ForEach(sortedPages) { page in
                            PageCard(page: page, onTap: { dismissKeyboard(); selectedPage = page }, onShare: { sharePage(page) })
                        }
                    }
                    Color.clear.frame(height: 100)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .ignoresSafeArea(edges: .top)

            HStack(alignment: .center, spacing: 10) {
                Text("NAVI")
                    .font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                Spacer()
                sortControl
            }
            .padding(.horizontal, 20)
            .padding(.top, safeTop + 8)
            .padding(.bottom, 10)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.65), .clear],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
            )
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeTop = insets?.top ?? 50
        }
        .fullScreenCover(item: $selectedPage) { page in
            PageDetailView(pageID: page.id).environmentObject(store)
        }
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.image])
        }
    }

    private var emptyHint: String {
        if isSearching { return "没有匹配的内容" }
        if let t = tagFilter { return "「#\(t)」下还没有内容" }
        if sortMode == .favorites { return "还没有星标内容" }
        return "在 IHOR 创作后，点「保存到NAVI」"
    }

    private func sharePage(_ page: JournalPage) {
        if let img = store.renderImage(page, topFactor: 0.36) {
            shareItem = ShareItem(image: img)
        }
    }

    private var sortControl: some View {
        HStack(spacing: 0) {
            dateBtn
            favBtn
        }
        .padding(3)
        .background(.white.opacity(0.08), in: Capsule())
    }

    // 日期：选中时再点一次切换 降序 / 升序
    private var dateBtn: some View {
        let on = sortMode == .date
        return HStack(spacing: 3) {
            Text("日期")
                .font(.system(size: 11, weight: .semibold))
            if on {
                Image(systemName: dateAscending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 9, weight: .bold))
            }
        }
        .foregroundStyle(on ? Color.black : Color.white.opacity(0.5))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background {
            if on { Capsule().fill(.white) }
        }
        .contentShape(Capsule())
        .onTapGesture {
            Haptics.select()
            withAnimation(.easeInOut(duration: 0.2)) {
                if sortMode == .date {
                    dateAscending.toggle()
                } else {
                    sortMode = .date
                }
            }
        }
    }

    private var favBtn: some View {
        Text("收藏")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(sortMode == .favorites ? Color.black : Color.white.opacity(0.5))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background {
                if sortMode == .favorites { Capsule().fill(.white) }
            }
            .contentShape(Capsule())
            .onTapGesture {
                Haptics.select()
                withAnimation(.easeInOut(duration: 0.2)) { sortMode = .favorites }
            }
    }
}

// MARK: - PageCard

struct PageCard: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage
    let onTap: () -> Void
    var onShare: () -> Void = {}

    private var cardW: CGFloat { sw - 32 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                heroBlock
                openingQuoteBlock
                tagsRow
                ForEach(page.entries) { entry in
                    savedEntry(entry)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onTap() }

            footerBlock
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    private var heroBlock: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let img = store.uiImage(named: page.backgroundImageName) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else { Rectangle().fill(Color(white: 0.14)) }
            }
            .frame(maxWidth: .infinity, minHeight: 100, maxHeight: 100)
            .clipped()
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .frame(maxWidth: .infinity, minHeight: 100, maxHeight: 100)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title).font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text("•").font(.caption2).foregroundStyle(.white.opacity(0.4))
            }.padding(12)
        }
    }

    private var openingQuoteBlock: some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(.white.opacity(0.25)).frame(width: 2)
            Text(page.openingQuote)
                .font(.system(size: 11, design: .serif).italic())
                .foregroundStyle(.white.opacity(0.6)).lineLimit(2)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder
    private var tagsRow: some View {
        if !page.tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(page.tags, id: \.self) { t in
                        Text("#\(t)")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.white.opacity(0.08), in: Capsule())
                    }
                }
                .padding(.horizontal, 12)
            }
            .allowsHitTesting(false)
            .padding(.bottom, 6)
        }
    }

    private var footerBlock: some View {
        HStack(spacing: 0) {
            Text(minuteFmt.string(from: page.savedAt))
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.2))
                .padding(.leading, 12)
            Spacer()
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture { Haptics.tap(); onShare() }
            Image(systemName: page.isFavorited ? "star.fill" : "star")
                .font(.system(size: 15))
                .foregroundStyle(page.isFavorited ? Color.yellow : Color.white.opacity(0.35))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture { Haptics.select(); store.toggleFavorite(id: page.id) }
            Image(systemName: "trash")
                .font(.system(size: 13))
                .foregroundStyle(.red.opacity(0.4))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture { Haptics.tap(); withAnimation { store.deleteSaved(id: page.id) } }
        }
        .frame(height: 44)
    }

    @ViewBuilder
    private func savedEntry(_ entry: ArtworkEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !entry.imageNames.isEmpty {
                FixedImageStrip(names: entry.imageNames, stripHeight: 90, containerWidth: cardW)
            }
            if !entry.category.isEmpty {
                Text(entry.category)
                    .font(.system(size: 10, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity)
            }
            if !entry.quote.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle().fill(.white.opacity(0.25)).frame(width: 2)
                    Text(entry.quote)
                        .font(.system(size: 11, design: .serif).italic())
                        .foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6)
    }
}

// MARK: - PageDetailView (editable, hide button, exit button, save to album, share, style)

struct PageDetailView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    let pageID: UUID
    @State private var editing = false
    @State private var hidden = false
    @State private var bgPick: PhotosPickerItem?
    @State private var safeTop: CGFloat = 50
    @State private var showToast = false
    @State private var toastText = ""
    @State private var shareItem: ShareItem? = nil
    @State private var showStyle = false
    @State private var showHiddenHint = false

    private var page: JournalPage? { store.saved.first { $0.id == pageID } }

    private var pageBinding: Binding<JournalPage> {
        Binding(
            get: { store.saved.first(where: { $0.id == pageID }) ?? JournalPage() },
            set: { n in
                if let i = store.saved.firstIndex(where: { $0.id == pageID }) { store.saved[i] = n }
            }
        )
    }

    private func toast(_ text: String) {
        toastText = text
        showToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation { showToast = false }
        }
    }

    private func hideUI() {
        dismissKeyboard()
        editing = false
        withAnimation(.easeInOut(duration: 0.25)) { hidden = true }
        if !UserDefaults.standard.bool(forKey: "hint-double-tap") {
            UserDefaults.standard.set(true, forKey: "hint-double-tap")
            withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = false }
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack(alignment: .topLeading) {
                background(w: w, h: h)

                LinearGradient(stops: maskStops(page?.overlayOpacity ?? 1.0), startPoint: .top, endPoint: .bottom)
                    .frame(width: w, height: h)
                    .allowsHitTesting(false)

                ScrollView(showsIndicators: false) {
                    PageContent(page: pageBinding, editing: editing, width: w, topInset: h * 0.36, showDate: true)
                        .contentShape(Rectangle())
                }
                .scrollDismissesKeyboard(.interactively)
                .frame(width: w, height: h)
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        if hidden { withAnimation(.easeInOut(duration: 0.25)) { hidden = false } }
                    }
                )

                if !hidden {
                    topBar(w: w)
                        .transition(.opacity)
                }

                if hidden && showHiddenHint {
                    Text("双击屏幕恢复界面")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .frame(width: w, height: h)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }

                VStack {
                    Spacer()
                    Text(toastText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 60)
                }
                .frame(width: w, height: h)
                .opacity(showToast ? 1 : 0)
                .animation(.easeInOut(duration: 0.3), value: showToast)
                .allowsHitTesting(false)

                UndoBanner(bottom: 100)
                    .frame(width: w, height: h)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .background(Color.black)
        .preferredColorScheme(.dark)
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.image])
        }
        .sheet(isPresented: $showStyle) {
            StyleSheet(page: pageBinding)
                .environmentObject(store)
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeTop = insets?.top ?? 50
        }
    }

    @ViewBuilder
    private func background(w: CGFloat, h: CGFloat) -> some View {
        if let img = store.uiImage(named: page?.backgroundImageName) {
            Image(uiImage: img)
                .resizable().scaledToFill()
                .frame(width: w, height: h)
                .clipped()
                .allowsHitTesting(false)
        } else {
            Color(white: 0.08).frame(width: w, height: h)
        }
    }

    private func circleIcon(_ name: String, dim: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .medium))
            .frame(width: 42, height: 42)
            .background(.ultraThinMaterial, in: Circle())
            .foregroundStyle(dim ? Color.white.opacity(0.6) : Color.white)
    }

    private func topBar(w: CGFloat) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 20) {
                // 退出按钮
                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .background(.ultraThinMaterial, in: Circle())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                if editing {
                    PhotosPicker(selection: $bgPick, matching: .images) {
                        Label("换背景", systemImage: "photo.badge.plus")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .onChange(of: bgPick) { _, item in
                        Task {
                            guard let item,
                                  let data = try? await item.loadTransferable(type: Data.self),
                                  let name = store.saveImageData(data) else { return }
                            var p = pageBinding.wrappedValue
                            p.backgroundImageName = name
                            pageBinding.wrappedValue = p
                            bgPick = nil
                        }
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 20) {
                // 隐藏界面按钮：双击屏幕恢复
                Button {
                    Haptics.tap()
                    hideUI()
                } label: { circleIcon("eye.slash", dim: true) }
                .buttonStyle(.plain)

                // 保存到相册（与隐藏UI后的画面一致，不含时间）
                Button {
                    dismissKeyboard()
                    guard let p = page else { return }
                    store.saveToAlbum(p, topFactor: 0.36) { ok in
                        if ok { Haptics.success() }
                        toast(ok ? "已保存到相册 ✓" : "保存失败，请允许添加照片权限")
                    }
                } label: { circleIcon("square.and.arrow.down") }
                .buttonStyle(.plain)

                // 分享（分享的图片与保存到相册的一致）
                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    guard let p = page, let img = store.renderImage(p, topFactor: 0.36) else {
                        toast("生成分享图片失败")
                        return
                    }
                    shareItem = ShareItem(image: img)
                } label: { circleIcon("square.and.arrow.up") }
                .buttonStyle(.plain)

                // 排版 / 遮罩强度
                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    showStyle = true
                } label: { circleIcon("slider.horizontal.3", dim: true) }
                .buttonStyle(.plain)

                if editing {
                    Button {
                        Haptics.tap()
                        dismissKeyboard()
                        withAnimation(.easeInOut(duration: 0.2)) { editing = false }
                    } label: {
                        Text("退出编辑")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(Color(red: 1.0, green: 0.4, blue: 0.4))
                    }
                } else {
                    Button {
                        Haptics.tap()
                        withAnimation(.easeInOut(duration: 0.2)) { editing = true }
                    } label: {
                        Text("编辑")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, safeTop + 8)
        .frame(width: w)
    }
}

// MARK: - Color ambient

extension Color {
    static func ambient(from image: UIImage) -> Color {
        guard let cg = image.cgImage else { return Color(white: 0.07) }
        var px = [UInt8](repeating: 0, count: 4)
        let sp = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &px, width: 1, height: 1,
            bitsPerComponent: 8, bytesPerRow: 4,
            space: sp,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return Color(white: 0.07) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = CGFloat(px[0]) / 255
        let g = CGFloat(px[1]) / 255
        let b = CGFloat(px[2]) / 255
        var h: CGFloat = 0, s: CGFloat = 0, bri: CGFloat = 0, a: CGFloat = 0
        UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &bri, alpha: &a)
        return Color(UIColor(hue: h, saturation: s * 0.4, brightness: min(bri, 1) * 0.15, alpha: 1))
    }
}
