import SwiftUI
import PhotosUI
import UIKit
import CoreGraphics

// MARK: - Screen constants
private let sw = UIScreen.main.bounds.width
private let sh = UIScreen.main.bounds.height

// MARK: - Date formatter (time to minute)
private let minuteFmt: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy年M月d日 HH:mm"
    return f
}()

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
    var recentDrafts: [JournalPage]?
}

// MARK: - Store

@MainActor
final class JournalStore: ObservableObject {
    @Published var draft = JournalPage() { didSet { guard !loading else { return }; persist() } }
    @Published var saved: [JournalPage] = [] { didSet { guard !loading else { return }; persist() } }
    @Published var recentDrafts: [JournalPage] = [] { didSet { guard !loading else { return }; persist() } }
    @Published var uiHidden = false   // session-only, not persisted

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

    func updateSaved(id: UUID, _ change: (inout JournalPage) -> Void) {
        guard let i = saved.firstIndex(where: { $0.id == id }) else { return }
        change(&saved[i])
    }

    // MARK: Recent drafts (keep last 3)

    private func hasContent(_ p: JournalPage) -> Bool {
        let d = JournalPage()
        return !p.entries.isEmpty || p.backgroundImageName != nil
            || p.title != d.title || p.openingQuote != d.openingQuote
    }

    func startNewDraft() {
        var list = recentDrafts
        if hasContent(draft) { list.insert(draft, at: 0) }
        recentDrafts = Array(list.prefix(3))
        draft = JournalPage()
    }

    func restoreDraft(id: UUID) {
        guard let i = recentDrafts.firstIndex(where: { $0.id == id }) else { return }
        let target = recentDrafts[i]
        var list = recentDrafts
        list.remove(at: i)
        if hasContent(draft) { list.insert(draft, at: 0) }
        recentDrafts = Array(list.prefix(3))
        draft = target
    }

    private func persist() {
        guard let d = try? JSONEncoder().encode(PersistedStore(draft: draft, savedPages: saved, recentDrafts: recentDrafts)) else { return }
        UserDefaults.standard.set(d, forKey: key)
    }

    private func load() {
        defer { loading = false }
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(PersistedStore.self, from: d) else { return }
        loading = true; draft = s.draft; saved = s.savedPages; recentDrafts = s.recentDrafts ?? []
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

// MARK: - FixedImageStrip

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
            .frame(width: containerWidth, height: stripHeight)
        }
    }
}

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject var store: JournalStore
    @State private var tab = 0
    @State private var keyboardUp = false
    @State private var safeBottom: CGFloat = 34
    @Namespace private var tabNS

    var body: some View {
        ZStack(alignment: .bottom) {
            ambientColor.ignoresSafeArea()

            // Both pages stay alive; cross-fade for a smooth switch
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

            // Tab bar hides with keyboard or when UI is hidden
            if !keyboardUp && !store.uiHidden {
                tabBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: store.uiHidden)
        .onChange(of: tab) { _, t in
            if t == 1 { store.uiHidden = false }
        }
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

    // Liquid-glass tab bar: translucent material, specular edge, sliding pill
    private var tabBar: some View {
        HStack(spacing: 0) {
            tabBtn("IHOR", 0)
            tabBtn("NAVI", 1)
        }
        .padding(4)
        .frame(width: 190, height: 44)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Capsule().fill(Color.black.opacity(0.22)))
        .overlay(
            Capsule().strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.5), .white.opacity(0.06), .white.opacity(0.22)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ),
                lineWidth: 0.8
            )
        )
        .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 8)
        .padding(.bottom, max(safeBottom + 4, 24))
        .sensoryFeedback(.selection, trigger: tab)
    }

    private func tabBtn(_ label: String, _ idx: Int) -> some View {
        Button {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { tab = idx }
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .tracking(2)
                .foregroundStyle(tab == idx ? Color.white : Color.white.opacity(0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if tab == idx {
                        Capsule()
                            .fill(.white.opacity(0.16))
                            .overlay(Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 0.6))
                            .matchedGeometryEffect(id: "tabPill", in: tabNS)
                    }
                }
                .contentShape(Capsule())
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
    @State private var safeTop: CGFloat = 50

    var body: some View {
        ZStack {
            // 1. Background image
            Group {
                if let img = store.uiImage(named: store.draft.backgroundImageName) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color(white: 0.08)
                }
            }
            .frame(width: sw, height: sh)
            .clipped()

            // 2. Gradient overlay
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

            // 3. Scrollable content — double-tap anywhere to restore UI
            scrollContent
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        if store.uiHidden {
                            withAnimation(.easeInOut(duration: 0.25)) { store.uiHidden = false }
                        }
                    }
                )

            // 4. Toast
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
        // 5. Toolbar — hidden when uiHidden
        .overlay(alignment: .topTrailing) {
            if !store.uiHidden {
                toolbarButtons
                    .padding(.top, safeTop + 8)
                    .padding(.trailing, 16)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.25), value: store.uiHidden)
            }
        }
        // 6. Background picker — hidden when uiHidden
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
                .animation(.easeInOut(duration: 0.25), value: store.uiHidden)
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
            // 新建：当前草稿存入最近 3 次，再换空白页
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.startNewDraft()
                    editing = false
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .padding(9)
                    .background(.ultraThinMaterial, in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            // 最近 3 次制作
            Menu {
                if store.recentDrafts.isEmpty {
                    Text("暂无最近制作")
                } else {
                    ForEach(store.recentDrafts) { d in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                store.restoreDraft(id: d.id)
                                editing = false
                            }
                        } label: {
                            Text(d.title + " · " + minuteFmt.string(from: d.savedAt))
                        }
                    }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .medium))
                    .padding(9)
                    .background(.ultraThinMaterial, in: Circle())
                    .foregroundStyle(.white.opacity(0.85))
            }

            // 隐藏 UI：点击隐藏，双击屏幕恢复
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { store.uiHidden = true }
            } label: {
                Image(systemName: "eye.slash")
                    .font(.system(size: 12, weight: .medium))
                    .padding(9)
                    .background(.ultraThinMaterial, in: Circle())
                    .foregroundStyle(.white.opacity(0.6))
            }
            .buttonStyle(.plain)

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

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { editing.toggle() }
                if !editing {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            } label: {
                Text(editing ? "退出编辑" : "编辑")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .foregroundStyle(editing ? Color.red.opacity(0.9) : Color.white)
            }
            .buttonStyle(.plain)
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
            FixedImageStrip(names: e.imageNames, stripHeight: 160, containerWidth: sw)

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
    @State private var selectedPage: JournalPage? = nil
    @State private var safeTop: CGFloat = 50

    private var sortedPages: [JournalPage] {
        switch sortMode {
        case .date:
            return store.saved
        case .favorites:
            return store.saved.sorted { a, b in
                if a.isFavorited != b.isFavorited { return a.isFavorited }
                return a.savedAt > b.savedAt
            }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Scrollable content
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    // Space for the fixed header
                    Color.clear.frame(height: safeTop + 56)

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
                            PageCard(page: page) { selectedPage = page }
                        }
                    }
                    Color.clear.frame(height: 100)
                }
            }
            .ignoresSafeArea(edges: .top)

            // Fixed header — outside ScrollView, no gesture conflicts
            HStack(alignment: .center) {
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
        .sheet(item: $selectedPage) { page in
            PageDetailView(pageID: page.id).environmentObject(store)
        }
    }

    private var sortControl: some View {
        HStack(spacing: 0) {
            sortBtn("日期", mode: .date)
            sortBtn("收藏", mode: .favorites)
        }
        .padding(3)
        .background(.white.opacity(0.08), in: Capsule())
    }

    // Use onTapGesture instead of Button to avoid ScrollView gesture delay
    private func sortBtn(_ label: String, mode: NaviSortMode) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(sortMode == mode ? .black : .white.opacity(0.5))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background {
                if sortMode == mode { Capsule().fill(.white) }
            }
            .contentShape(Capsule())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) { sortMode = mode }
            }
    }
}

// MARK: - PageCard

struct PageCard: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage
    let onTap: () -> Void

    private let cardW = sw - 32

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Upper section — tap to open detail
            VStack(alignment: .leading, spacing: 0) {
                heroBlock
                openingQuoteBlock
                ForEach(page.entries) { entry in
                    savedEntry(entry)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onTap() }

            // Footer with action buttons — independent of card tap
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
        HStack(spacing: 0) {
            Text(minuteFmt.string(from: page.savedAt))
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.2))
                .padding(.leading, 12)
            Spacer()
            // Favorite — 44 × 44 tap target
            Image(systemName: page.isFavorited ? "star.fill" : "star")
                .font(.system(size: 15))
                .foregroundStyle(page.isFavorited ? .yellow : .white.opacity(0.35))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture { store.toggleFavorite(id: page.id) }
            // Delete — 44 × 44 tap target
            Image(systemName: "trash")
                .font(.system(size: 13))
                .foregroundStyle(.red.opacity(0.4))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .onTapGesture { store.deleteSaved(id: page.id) }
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

// MARK: - PageDetailView (editable, width-locked)

struct PageDetailView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    let pageID: UUID
    @State private var editing = false
    @State private var bgPick: PhotosPickerItem?

    private var page: JournalPage? { store.saved.first { $0.id == pageID } }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            if let page {
                ZStack(alignment: .topLeading) {
                    // Background — fixed to container size so it can never widen the layout
                    Group {
                        if let img = store.uiImage(named: page.backgroundImageName) {
                            Image(uiImage: img).resizable().scaledToFill()
                        } else { Color(white: 0.08) }
                    }
                    .frame(width: w, height: h)
                    .clipped()

                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.1), location: 0),
                            .init(color: .black.opacity(0.5), location: 0.3),
                            .init(color: .black.opacity(0.92), location: 0.6),
                            .init(color: .black.opacity(0.98), location: 1.0)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(width: w, height: h)

                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: h * 0.34)

                            VStack(alignment: .leading, spacing: 4) {
                                if editing {
                                    TextField("标题", text: Binding(
                                        get: { page.title },
                                        set: { v in store.updateSaved(id: pageID) { $0.title = v } }
                                    ), axis: .vertical)
                                    .font(.system(size: 30, weight: .bold)).foregroundStyle(.white).tint(.white)
                                } else {
                                    Text(page.title)
                                        .font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
                                }
                                Text("•").font(.title2).foregroundStyle(.white.opacity(0.45))
                            }
                            .padding(.horizontal, 20).padding(.bottom, 22)

                            HStack(alignment: .top, spacing: 12) {
                                Rectangle().fill(.white.opacity(0.3)).frame(width: 2).padding(.vertical, 2)
                                if editing {
                                    TextField("引言", text: Binding(
                                        get: { page.openingQuote },
                                        set: { v in store.updateSaved(id: pageID) { $0.openingQuote = v } }
                                    ), axis: .vertical)
                                    .font(.system(size: 16, design: .serif).italic()).foregroundStyle(.white.opacity(0.85)).tint(.white)
                                } else {
                                    Text(page.openingQuote)
                                        .font(.system(size: 16, design: .serif).italic())
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                            }
                            .padding(.horizontal, 20).padding(.top, 20)

                            ForEach(page.entries) { entry in
                                DetailEntryBlock(pageID: pageID, entryID: entry.id, editing: editing, width: w)
                            }

                            if editing {
                                Button {
                                    store.updateSaved(id: pageID) { $0.entries.append(ArtworkEntry()) }
                                } label: {
                                    Label("新增条目", systemImage: "plus.circle")
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.45))
                                        .padding(.horizontal, 20).padding(.top, 20)
                                }
                            }

                            Text(minuteFmt.string(from: page.savedAt))
                                .font(.caption2).foregroundStyle(.white.opacity(0.25))
                                .padding(.horizontal, 20).padding(.top, 24)

                            Color.clear.frame(height: 80)
                        }
                        .frame(width: w, alignment: .leading)
                    }
                    .frame(width: w, height: h)

                    // Top bar
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { editing.toggle() }
                            if !editing {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            }
                        } label: {
                            Text(editing ? "退出编辑" : "编辑")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                                .foregroundStyle(editing ? Color.red.opacity(0.9) : Color.white)
                        }
                        .buttonStyle(.plain)

                        if editing {
                            PhotosPicker(selection: $bgPick, matching: .images) {
                                Label("换背景", systemImage: "photo.badge.plus")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .foregroundStyle(.white)
                            }
                            .onChange(of: bgPick) { _, item in
                                Task {
                                    guard let item,
                                          let data = try? await item.loadTransferable(type: Data.self),
                                          let name = store.saveImageData(data) else { return }
                                    store.updateSaved(id: pageID) { $0.backgroundImageName = name }
                                }
                            }
                        }

                        Spacer()

                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .padding(10)
                                .background(.ultraThinMaterial, in: Circle())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .frame(width: w)
                }
                .frame(width: w, height: h)
                .clipped()
            } else {
                Color(white: 0.08).frame(width: w, height: h)
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }
}

// MARK: - DetailEntryBlock (editable entry in saved page)

struct DetailEntryBlock: View {
    @EnvironmentObject var store: JournalStore
    let pageID: UUID
    let entryID: UUID
    let editing: Bool
    let width: CGFloat
    @State private var newPics: [PhotosPickerItem] = []

    private var entry: ArtworkEntry? {
        store.saved.first { $0.id == pageID }?.entries.first { $0.id == entryID }
    }

    var body: some View {
        if let e = entry { content(e) }
    }

    private func update(_ change: @escaping (inout ArtworkEntry) -> Void) {
        store.updateSaved(id: pageID) { p in
            if let i = p.entries.firstIndex(where: { $0.id == entryID }) { change(&p.entries[i]) }
        }
    }

    @ViewBuilder
    private func content(_ e: ArtworkEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !e.imageNames.isEmpty {
                FixedImageStrip(names: e.imageNames, stripHeight: 200, containerWidth: width)
            }

            if editing {
                HStack(spacing: 16) {
                    if e.imageNames.count < 3 {
                        PhotosPicker(
                            selection: $newPics,
                            maxSelectionCount: 3 - e.imageNames.count,
                            matching: .images
                        ) {
                            Label("添加图片", systemImage: "photo.badge.plus")
                                .font(.caption).foregroundStyle(.white.opacity(0.55))
                        }
                        .onChange(of: newPics) { _, items in
                            Task {
                                for item in items {
                                    guard let data = try? await item.loadTransferable(type: Data.self),
                                          let name = store.saveImageData(data) else { continue }
                                    update { $0.imageNames.append(name) }
                                }
                                newPics = []
                            }
                        }
                    }
                    if !e.imageNames.isEmpty {
                        Button { update { $0.imageNames.removeAll() } } label: {
                            Label("清空图片", systemImage: "photo.on.rectangle.angled")
                                .font(.caption).foregroundStyle(.white.opacity(0.4))
                        }
                    }
                }
                .padding(.horizontal, 20)
            }

            if !e.category.isEmpty || editing {
                Group {
                    if editing {
                        TextField("O_O", text: Binding(
                            get: { e.category },
                            set: { v in update { $0.category = v } }
                        ))
                        .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.6)).tint(.white)
                    } else {
                        Text(e.category).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.system(size: 14, weight: .light))
                .frame(maxWidth: .infinity)
            }

            if !e.quote.isEmpty || editing {
                HStack(alignment: .top, spacing: 12) {
                    Rectangle().fill(.white.opacity(0.3)).frame(width: 2).padding(.vertical, 2)
                    if editing {
                        TextField("条目引言", text: Binding(
                            get: { e.quote },
                            set: { v in update { $0.quote = v } }
                        ), axis: .vertical)
                        .font(.system(size: 16, design: .serif).italic()).foregroundStyle(.white.opacity(0.85)).tint(.white)
                    } else {
                        Text(e.quote)
                            .font(.system(size: 16, design: .serif).italic())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 20)
            }

            if editing {
                Button(role: .destructive) {
                    store.updateSaved(id: pageID) { p in p.entries.removeAll { $0.id == entryID } }
                } label: {
                    Label("删除此条目", systemImage: "trash")
                        .font(.caption).foregroundStyle(.red.opacity(0.55))
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.top, 24)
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
