import SwiftUI
import PhotosUI
import UIKit
import CoreGraphics

// MARK: - Screen constants
private let sw = UIScreen.main.bounds.width
private let sh = UIScreen.main.bounds.height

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
}

private struct PersistedStore: Codable {
    var draft: JournalPage
    var savedPages: [JournalPage]
}

// MARK: - Store

@MainActor
final class JournalStore: ObservableObject {
    @Published var draft = JournalPage() { didSet { guard !loading else { return }; persist() } }
    @Published var saved: [JournalPage] = [] { didSet { guard !loading else { return }; persist() } }

    private let key = "artjournal-v3"
    private var loading = false
    var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init() { load() }

    func uiImage(named n: String?) -> UIImage? {
        guard let n else { return nil }
        return UIImage(contentsOfFile: folder.appendingPathComponent(n).path)
    }

    func saveImageData(_ data: Data) -> String? {
        guard let img = UIImage(data: data),
              let jpeg = img.jpegData(compressionQuality: 0.88) else { return nil }
        let name = UUID().uuidString + ".jpg"
        try? jpeg.write(to: folder.appendingPathComponent(name), options: .atomic)
        return name
    }

    func saveToNavi() {
        var p = draft; p.savedAt = Date(); p.id = UUID()
        saved.insert(p, at: 0)
    }

    func deleteSaved(id: UUID) { saved.removeAll { $0.id == id } }

    func toggleFavorite(id: UUID) {
        if let idx = saved.firstIndex(where: { $0.id == id }) {
            saved[idx].isFavorited.toggle()
        }
    }

    private func persist() {
        guard let d = try? JSONEncoder().encode(PersistedStore(draft: draft, savedPages: saved)) else { return }
        UserDefaults.standard.set(d, forKey: key)
    }

    private func load() {
        defer { loading = false }
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(PersistedStore.self, from: d) else { return }
        loading = true; draft = s.draft; saved = s.savedPages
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

// MARK: - FixedImageStrip  (1 img fills width; 2–3 imgs share width equally; no H scroll)

struct FixedImageStrip: View {
    @EnvironmentObject var store: JournalStore
    let names: [String]
    let stripHeight: CGFloat
    let containerWidth: CGFloat

    private func tileW(total: Int) -> CGFloat {
        switch total {
        case 1: return containerWidth
        case 2: return (containerWidth - 1) / 2
        default: return (containerWidth - 2) / 3
        }
    }

    var body: some View {
        let display = Array(names.prefix(3))
        if !display.isEmpty {
            HStack(spacing: 1) {
                ForEach(display, id: \.self) { name in
                    AdaptiveImageTile(imageName: name, height: stripHeight, width: tileW(total: display.count))
                }
            }
            .frame(height: stripHeight)
        }
    }
}

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject var store: JournalStore
    @State private var tab = 0
    @State private var keyboardUp = false
    @State private var safeBottom: CGFloat = 34

    var body: some View {
        ZStack(alignment: .bottom) {
            // Ambient background fills full screen including safe areas
            ambientColor.ignoresSafeArea()

            // Content fills full screen
            Group {
                if tab == 0 { IHORView() }
                else { NAVIView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()

            // Tab bar hides when keyboard is up
            if !keyboardUp {
                tabBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.easeIn(duration: 0.2)) { keyboardUp = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.25)) { keyboardUp = false }
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeBottom = insets?.bottom ?? 34
        }
    }

    private var ambientColor: Color {
        guard let img = store.uiImage(named: store.draft.backgroundImageName) else {
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        }
        return .ambient(from: img)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tabBtn("IHOR", 0)
            tabBtn("NAVI", 1)
        }
        .frame(height: 34)
        .background(.black.opacity(0.55), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.1)))
        .padding(.horizontal, 100)
        .padding(.bottom, max(safeBottom + 4, 24))
    }

    private func tabBtn(_ label: String, _ idx: Int) -> some View {
        Button { tab = idx } label: {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(2)
                .foregroundStyle(tab == idx ? .white : .white.opacity(0.3))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if tab == idx { Capsule().fill(.white.opacity(0.14)).padding(2) }
                }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - IHORView

struct IHORView: View {
    @EnvironmentObject var store: JournalStore
    @State private var editing = false
    @State private var bgPick: PhotosPickerItem?
    @State private var showToast = false
    // Read from UIKit on appear so toolbar clears the status bar correctly
    @State private var safeTop: CGFloat = 50

    var body: some View {
        ZStack {
            // 1. Background image covers full screen
            Group {
                if let img = store.uiImage(named: store.draft.backgroundImageName) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color(white: 0.08)
                }
            }
            .frame(width: sw, height: sh)
            .clipped()

            // 2. Gradient: fades image into dark background from ~35% down
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.08), location: 0),
                    .init(color: .black.opacity(0.45), location: 0.33),
                    .init(color: .black.opacity(0.88), location: 0.56),
                    .init(color: .black.opacity(0.97), location: 1.0)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(width: sw, height: sh)

            // 3. Scrollable content on top
            scrollContent

            // 4. Toast (non-interactive, fades in/out)
            VStack {
                Spacer()
                Text("已保存到 NAVI  ✓")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 95)
            }
            .opacity(showToast ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: showToast)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 5. Toolbar (top right)
        .overlay(alignment: .topTrailing) {
            toolbarButtons
                .padding(.top, safeTop + 8)
                .padding(.trailing, 16)
        }
        // 6. Background picker (top left, only when editing)
        .overlay(alignment: .topLeading) {
            if editing {
                PhotosPicker(selection: $bgPick, matching: .images) {
                    Label("换背景", systemImage: "photo.badge.plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(.white)
                }
                .padding(.leading, 16).padding(.top, safeTop + 8)
                .onChange(of: bgPick) { _, item in
                    Task {
                        guard let item,
                              let data = try? await item.loadTransferable(type: Data.self),
                              let name = store.saveImageData(data) else { return }
                        store.draft.backgroundImageName = name
                    }
                }
            }
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeTop = insets?.top ?? 50
        }
    }

    // MARK: Scroll content

    private var scrollContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                titleSection
                openingQuoteSection
                ForEach(store.draft.entries) { entry in
                    EntryBlock(entryID: entry.id, editing: editing)
                }
                if editing {
                    Button {
                        store.draft.entries.append(ArtworkEntry())
                    } label: {
                        Label("新增条目", systemImage: "plus.circle")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.horizontal, 20).padding(.top, 20)
                    }
                }
                Color.clear.frame(height: 100)
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    // Title at ~38% down the screen (image visible above it)
    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.frame(height: sh * 0.38)
            Group {
                if editing {
                    TextField("标题", text: Binding(
                        get: { store.draft.title },
                        set: { store.draft.title = $0 }
                    ))
                    .font(.system(size: 30, weight: .bold)).foregroundStyle(.white).tint(.white)
                } else {
                    Text(store.draft.title)
                        .font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
                }
            }
            Text("•").font(.title2).foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.bottom, 22)
    }

    private var openingQuoteSection: some View {
        HStack(alignment: .top, spacing: 12) {
            Rectangle().fill(.white.opacity(0.3)).frame(width: 2).padding(.vertical, 2)
            Group {
                if editing {
                    TextField("引言", text: Binding(
                        get: { store.draft.openingQuote },
                        set: { store.draft.openingQuote = $0 }
                    ), axis: .vertical)
                    .font(.system(size: 16, design: .serif).italic()).foregroundStyle(.white.opacity(0.85)).tint(.white)
                } else {
                    Text(store.draft.openingQuote)
                        .font(.system(size: 16, design: .serif).italic()).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 20)
    }

    private var toolbarButtons: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if editing {
                Button {
                    store.saveToNavi()
                    showToast = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                        withAnimation { showToast = false }
                    }
                } label: {
                    Text("保存到NAVI")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
            }
            Button(editing ? "完成" : "编辑") { editing.toggle() }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .foregroundStyle(.white)
        }
    }
}

// MARK: - EntryBlock

struct EntryBlock: View {
    @EnvironmentObject var store: JournalStore
    let entryID: UUID
    let editing: Bool
    @State private var newPics: [PhotosPickerItem] = []

    private var idx: Int? { store.draft.entries.firstIndex { $0.id == entryID } }

    var body: some View {
        if let i = idx { entryContent(i: i) }
    }

    @ViewBuilder
    private func entryContent(i: Int) -> some View {
        let e = store.draft.entries[i]
        VStack(alignment: .leading, spacing: 10) {

            // Adaptive image strip (no horizontal scroll, max 3)
            FixedImageStrip(names: e.imageNames, stripHeight: 160, containerWidth: sw)

            // Add-image button (below strip, only when < 3 images and editing)
            if editing && e.imageNames.count < 3 {
                PhotosPicker(
                    selection: $newPics,
                    maxSelectionCount: 3 - e.imageNames.count,
                    matching: .images
                ) {
                    Label("添加图片", systemImage: "photo.badge.plus")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 20)
                .onChange(of: newPics) { _, items in
                    Task {
                        for item in items {
                            guard let data = try? await item.loadTransferable(type: Data.self),
                                  let name = store.saveImageData(data),
                                  let cur = store.draft.entries.firstIndex(where: { $0.id == entryID })
                            else { continue }
                            store.draft.entries[cur].imageNames.append(name)
                        }
                        newPics = []
                    }
                }
            }

            // Category
            if !e.category.isEmpty || editing {
                Group {
                    if editing {
                        TextField("O_O", text: Binding(
                            get: { store.draft.entries[i].category },
                            set: { store.draft.entries[i].category = $0 }
                        ))
                        .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.6)).tint(.white)
                    } else {
                        Text(e.category).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.system(size: 14, weight: .light))
                .frame(maxWidth: .infinity)
            }

            // Quote
            if !e.quote.isEmpty || editing {
                HStack(alignment: .top, spacing: 12) {
                    Rectangle().fill(.white.opacity(0.3)).frame(width: 2).padding(.vertical, 2)
                    if editing {
                        TextField("条目引言", text: Binding(
                            get: { store.draft.entries[i].quote },
                            set: { store.draft.entries[i].quote = $0 }
                        ), axis: .vertical)
                        .font(.system(size: 16, design: .serif).italic()).foregroundStyle(.white.opacity(0.85)).tint(.white)
                    } else {
                        Text(e.quote)
                            .font(.system(size: 16, design: .serif).italic()).foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 20)
            }

            // Delete
            if editing {
                Button(role: .destructive) {
                    store.draft.entries.removeAll { $0.id == entryID }
                } label: {
                    Label("删除此条目", systemImage: "trash")
                        .font(.caption).foregroundStyle(.red.opacity(0.55))
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.top, 18)
    }
}

// MARK: - NAVIView

enum NaviSortMode {
    case date, favorites
}

struct NAVIView: View {
    @EnvironmentObject var store: JournalStore
    @State private var sortMode: NaviSortMode = .date

    private var sortedPages: [JournalPage] {
        switch sortMode {
        case .date:
            return store.saved  // newest first (inserted at index 0)
        case .favorites:
            return store.saved.sorted { a, b in
                if a.isFavorited != b.isFavorited { return a.isFavorited }
                return a.savedAt > b.savedAt
            }
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                // Header with sort control
                HStack(alignment: .center) {
                    Text("NAVI")
                        .font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                    Spacer()
                    sortControl
                }
                .padding(.horizontal, 20).padding(.top, 68)

                if store.saved.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 26)).foregroundStyle(.white.opacity(0.2))
                        Text("在 IHOR 创作后，点「保存到NAVI」")
                            .font(.caption).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.3))
                    }
                    .frame(maxWidth: .infinity).padding(.top, 50)
                } else {
                    ForEach(sortedPages) { page in
                        PageCard(page: page)
                    }
                }
                Color.clear.frame(height: 100)
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    private var sortControl: some View {
        HStack(spacing: 4) {
            sortBtn("日期", mode: .date)
            sortBtn("收藏", mode: .favorites)
        }
        .padding(3)
        .background(.white.opacity(0.08), in: Capsule())
    }

    private func sortBtn(_ label: String, mode: NaviSortMode) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { sortMode = mode } } label: {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(sortMode == mode ? .black : .white.opacity(0.5))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background {
                    if sortMode == mode { Capsule().fill(.white) }
                }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - PageCard (compact)

struct PageCard: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage

    private let cardW = sw - 32   // 16pt padding each side

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heroBlock
            openingQuoteBlock
            ForEach(page.entries) { entry in
                savedEntry(entry)
            }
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

    private var footerBlock: some View {
        HStack {
            Text(page.savedAt, style: .date)
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.2))
            Spacer()
            // Favorite button
            Button {
                store.toggleFavorite(id: page.id)
            } label: {
                Image(systemName: page.isFavorited ? "star.fill" : "star")
                    .font(.system(size: 13))
                    .foregroundStyle(page.isFavorited ? .yellow : .white.opacity(0.3))
            }
            .buttonStyle(.plain)
            .padding(.trailing, 6)
            // Delete button
            Button(role: .destructive) { store.deleteSaved(id: page.id) } label: {
                Image(systemName: "trash").font(.system(size: 10)).foregroundStyle(.red.opacity(0.35))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder
    private func savedEntry(_ entry: ArtworkEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !entry.imageNames.isEmpty {
                FixedImageStrip(
                    names: entry.imageNames,
                    stripHeight: 90,
                    containerWidth: cardW
                )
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
