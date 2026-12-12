import SwiftUI
import PhotosUI
import UIKit
import CoreGraphics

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
        var p = draft
        p.savedAt = Date()
        p.id = UUID()
        saved.insert(p, at: 0)
    }

    func deleteSaved(id: UUID) { saved.removeAll { $0.id == id } }

    private func persist() {
        guard let d = try? JSONEncoder().encode(PersistedStore(draft: draft, savedPages: saved)) else { return }
        UserDefaults.standard.set(d, forKey: key)
    }

    private func load() {
        defer { loading = false }
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(PersistedStore.self, from: d) else { return }
        loading = true
        draft = s.draft
        saved = s.savedPages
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

// MARK: - ImageTile  (extracted to avoid 'let' inside @ViewBuilder closures)

struct ImageTile: View {
    @EnvironmentObject var store: JournalStore
    let imageName: String
    let height: CGFloat

    var body: some View {
        if let img = store.uiImage(named: imageName) {
            let ratio = img.size.width / max(img.size.height, 1)
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: max(ratio * height, 80), height: height)
                .clipped()
        }
    }
}

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject var store: JournalStore
    @State private var tab = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            ambientColor.ignoresSafeArea()
            Group {
                if tab == 0 { IHORView() }
                else { NAVIView() }
            }
            HStack(spacing: 0) {
                tabBtn("IHOR", 0)
                tabBtn("NAVI", 1)
            }
            .frame(height: 34)
            .background(.black.opacity(0.55), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.1)))
            .padding(.horizontal, 100)
            .padding(.bottom, 42)
        }
        .preferredColorScheme(.dark)
    }

    private var ambientColor: Color {
        guard let img = store.uiImage(named: store.draft.backgroundImageName) else {
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        }
        return .ambient(from: img)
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
    @State private var savedAlert = false

    var body: some View {
        GeometryReader { geo in
            let top = geo.safeAreaInsets.top
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    heroSection(safeTop: top)
                    openingQuoteBlock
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
                                .padding(.horizontal, 20)
                                .padding(.top, 20)
                        }
                    }
                    Spacer().frame(height: 110)
                }
            }
            .ignoresSafeArea(edges: .top)
            .overlay(alignment: .topTrailing) { toolbar(safeTop: top) }
        }
        .alert("已保存到 NAVI", isPresented: $savedAlert) { Button("好") {} }
    }

    @ViewBuilder
    private func heroSection(safeTop: CGFloat) -> some View {
        let h = UIScreen.main.bounds.height * 0.52 + safeTop
        ZStack(alignment: .bottomLeading) {
            Group {
                if let img = store.uiImage(named: store.draft.backgroundImageName) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Rectangle().fill(Color(white: 0.1))
                        .overlay {
                            if editing {
                                VStack(spacing: 8) {
                                    Image(systemName: "photo").font(.system(size: 32))
                                    Text("点左上角按钮选择背景图").font(.caption)
                                }.foregroundStyle(.white.opacity(0.25))
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: h)
            .clipped()

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.45),
                    .init(color: .black.opacity(0.92), location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: h)

            VStack(alignment: .leading, spacing: 4) {
                if editing {
                    TextField("标题", text: Binding(
                        get: { store.draft.title },
                        set: { store.draft.title = $0 }
                    ))
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .tint(.white)
                } else {
                    Text(store.draft.title)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text("•").font(.title2).foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 22)
        }
        .overlay(alignment: .topLeading) {
            if editing {
                PhotosPicker(selection: $bgPick, matching: .images) {
                    Label("换背景图", systemImage: "photo.badge.plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(.white)
                }
                .padding(.leading, 16)
                .padding(.top, safeTop + 8)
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
    }

    private var openingQuoteBlock: some View {
        HStack(alignment: .top, spacing: 12) {
            Rectangle().fill(.white.opacity(0.3)).frame(width: 2).padding(.vertical, 2)
            if editing {
                TextField("引言", text: Binding(
                    get: { store.draft.openingQuote },
                    set: { store.draft.openingQuote = $0 }
                ), axis: .vertical)
                .font(.system(size: 16, design: .serif).italic())
                .foregroundStyle(.white.opacity(0.85))
                .tint(.white)
            } else {
                Text(store.draft.openingQuote)
                    .font(.system(size: 16, design: .serif).italic())
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
    }

    @ViewBuilder
    private func toolbar(safeTop: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            if editing {
                Button {
                    store.saveToNavi()
                    savedAlert = true
                } label: {
                    Text("保存到NAVI")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
            }
            Button(editing ? "完成" : "编辑") { editing.toggle() }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .foregroundStyle(.white)
        }
        .padding(.top, safeTop + 8)
        .padding(.trailing, 16)
    }
}

// MARK: - EntryBlock

struct EntryBlock: View {
    @EnvironmentObject var store: JournalStore
    let entryID: UUID
    let editing: Bool
    @State private var newPics: [PhotosPickerItem] = []

    private var idx: Int? { store.draft.entries.firstIndex { $0.id == entryID } }

    // FIX: use if let, no AnyView / no explicit return in @ViewBuilder body
    var body: some View {
        if let i = idx {
            entryContent(i: i)
        }
    }

    @ViewBuilder
    private func entryContent(i: Int) -> some View {
        let e = store.draft.entries[i]
        VStack(alignment: .leading, spacing: 10) {
            imageStrip(names: e.imageNames, entryIdx: i)

            if !e.category.isEmpty || editing {
                Group {
                    if editing {
                        TextField("分类，例如 Nymph", text: Binding(
                            get: { store.draft.entries[i].category },
                            set: { store.draft.entries[i].category = $0 }
                        ))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.6))
                        .tint(.white)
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
                        .font(.system(size: 16, design: .serif).italic())
                        .foregroundStyle(.white.opacity(0.85))
                        .tint(.white)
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
                    store.draft.entries.removeAll { $0.id == entryID }
                } label: {
                    Label("删除此条目", systemImage: "trash")
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.55))
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.top, 18)
    }

    // FIX: use ImageTile instead of 'let w = ...' inside @ViewBuilder closure
    @ViewBuilder
    private func imageStrip(names: [String], entryIdx: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 1) {
                ForEach(names, id: \.self) { name in
                    ImageTile(imageName: name, height: 240)
                }
                if editing {
                    PhotosPicker(selection: $newPics, maxSelectionCount: 10, matching: .images) {
                        Rectangle().fill(.white.opacity(0.07))
                            .frame(width: 72, height: 240)
                            .overlay {
                                VStack(spacing: 6) {
                                    Image(systemName: "plus").font(.title3)
                                    Text("图片").font(.caption2)
                                }.foregroundStyle(.white.opacity(0.35))
                            }
                    }
                    .onChange(of: newPics) { _, items in
                        Task {
                            for item in items {
                                guard let data = try? await item.loadTransferable(type: Data.self),
                                      let name = store.saveImageData(data) else { continue }
                                store.draft.entries[entryIdx].imageNames.append(name)
                            }
                            newPics = []
                        }
                    }
                }
            }
        }
        .frame(height: 240)
    }
}

// MARK: - NAVIView

struct NAVIView: View {
    @EnvironmentObject var store: JournalStore

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                Text("NAVI")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.top, 70)

                if store.saved.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 36))
                            .foregroundStyle(.white.opacity(0.2))
                        Text("在 IHOR 创作后，点「保存到NAVI」")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.3))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    ForEach(store.saved) { page in
                        PageCard(page: page)
                    }
                }
                Spacer().frame(height: 100)
            }
        }
    }
}

// MARK: - PageCard

struct PageCard: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heroBlock
            openingQuoteBlock
            ForEach(page.entries) { entry in
                savedEntryBlock(entry)
            }
            footerBlock
        }
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
    }

    private var heroBlock: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let img = store.uiImage(named: page.backgroundImageName) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Rectangle().fill(Color(white: 0.14))
                }
            }
            .frame(height: 190)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.88)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 190)

            VStack(alignment: .leading, spacing: 4) {
                Text(page.title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                Text("•").foregroundStyle(.white.opacity(0.4))
            }
            .padding(16)
        }
    }

    private var openingQuoteBlock: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle().fill(.white.opacity(0.3)).frame(width: 2)
            Text(page.openingQuote)
                .font(.system(size: 14, design: .serif).italic())
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(3)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footerBlock: some View {
        HStack {
            Text(page.savedAt, style: .date)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.25))
            Spacer()
            Button(role: .destructive) {
                store.deleteSaved(id: page.id)
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.red.opacity(0.4))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // FIX: use ImageTile instead of 'let w = ...' inside @ViewBuilder closure
    @ViewBuilder
    private func savedEntryBlock(_ entry: ArtworkEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !entry.imageNames.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 1) {
                        ForEach(entry.imageNames, id: \.self) { name in
                            ImageTile(imageName: name, height: 160)
                        }
                    }
                }
                .frame(height: 160)
            }
            if !entry.category.isEmpty {
                Text(entry.category)
                    .font(.system(size: 12, weight: .light))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
            }
            if !entry.quote.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Rectangle().fill(.white.opacity(0.3)).frame(width: 2)
                    Text(entry.quote)
                        .font(.system(size: 14, design: .serif).italic())
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(3)
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 8)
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
