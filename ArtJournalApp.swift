import SwiftUI
import PhotosUI
import UIKit
import CoreGraphics

@main
struct ArtJournalApp: App {
    @StateObject private var store = JournalStore()

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}

struct Artwork: Identifiable, Codable {
    var id = UUID()
    var title = ""
    var quote = ""
    var category = "Nymph"
    var imageName: String?
}

private struct SavedState: Codable {
    var title: String
    var quote: String
    var backgroundName: String?
    var artworks: [Artwork]
}

@MainActor
final class JournalStore: ObservableObject {
    @Published var title = "Even gods yield to destiny" { didSet { save() } }
    @Published var quote = "My soul should not remain silent here." { didSet { save() } }
    @Published var backgroundName: String? { didSet { save() } }
    @Published var artworks: [Artwork] = [] { didSet { save() } }

    private let key = "art-journal-v2"
    private var isLoading = false

    private var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        load()
    }

    func image(named name: String?) -> UIImage? {
        guard let name else { return nil }
        return UIImage(contentsOfFile: folder.appendingPathComponent(name).path)
    }

    func saveImageData(_ data: Data) -> String? {
        guard let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.88) else { return nil }
        let name = UUID().uuidString + ".jpg"
        do {
            try jpeg.write(to: folder.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    func update(_ artwork: Artwork) {
        guard let index = artworks.firstIndex(where: { $0.id == artwork.id }) else { return }
        artworks[index] = artwork
    }

    func addArtwork() {
        artworks.insert(Artwork(), at: 0)
    }

    func deleteArtwork(_ id: UUID) {
        artworks.removeAll { $0.id == id }
    }

    private func save() {
        guard !isLoading else { return }
        let state = SavedState(
            title: title,
            quote: quote,
            backgroundName: backgroundName,
            artworks: artworks
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    private func load() {
        defer { isLoading = false }
        guard let data = UserDefaults.standard.data(forKey: key),
              let state = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        isLoading = true
        title = state.title
        quote = state.quote
        backgroundName = state.backgroundName
        artworks = state.artworks
    }
}

struct MainView: View {
    @EnvironmentObject private var store: JournalStore
    @State private var selectedTab = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            backgroundColor.ignoresSafeArea()

            Group {
                if selectedTab == 0 {
                    IHORView()
                } else {
                    NAVIView()
                }
            }

            HStack(spacing: 8) {
                tabButton("IHOR", index: 0)
                tabButton("NAVI", index: 1)
            }
            .padding(7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.2), lineWidth: 1))
            .padding(.horizontal, 58)
            .padding(.bottom, 8)
        }
        .preferredColorScheme(.dark)
    }

    private var backgroundColor: Color {
        guard let image = store.image(named: store.backgroundName) else {
            return Color(red: 0.12, green: 0.12, blue: 0.12)
        }
        return Color.sampled(from: image)
    }

    private func tabButton(_ title: String, index: Int) -> some View {
        Button {
            selectedTab = index
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .tracking(1.4)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background {
                    if selectedTab == index {
                        Capsule().fill(.white.opacity(0.17))
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

struct IHORView: View {
    @EnvironmentObject private var store: JournalStore
    @State private var isEditing = false
    @State private var selectedPhoto: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                HStack {
                    Text("作品")
                        .font(.caption.weight(.bold))
                        .tracking(2)

                    Spacer()

                    Button(isEditing ? "完成" : "编辑") {
                        isEditing.toggle()
                    }
                    .buttonStyle(.bordered)

                    Button {
                        store.addArtwork()
                        isEditing = true
                    } label: {
                        Label("新增", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 20)

                ForEach(store.artworks) { artwork in
                    ArtworkEditorCard(
                        artwork: artwork,
                        isEditing: isEditing,
                        onChange: store.update,
                        onDelete: { store.deleteArtwork(artwork.id) }
                    )
                }
            }
            .padding(.bottom, 110)
        }
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image = store.image(named: store.backgroundName) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(.white.opacity(0.08))
                        .overlay {
                            Image(systemName: "photo")
                                .font(.largeTitle)
                                .foregroundStyle(.white.opacity(0.35))
                        }
                }
            }
            .frame(height: 360)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.82)],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 12) {
                if isEditing {
                    TextField("标题", text: $store.title)
                        .font(.system(size: 30, weight: .bold))

                    TextField("引言", text: $store.quote, axis: .vertical)
                        .font(.system(size: 17, design: .serif).italic())
                } else {
                    Text(store.title)
                        .font(.system(size: 30, weight: .bold))

                    Text(store.quote)
                        .font(.system(size: 17, design: .serif).italic())
                        .foregroundStyle(.white.opacity(0.75))
                }

                if isEditing {
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("更换顶部背景图", systemImage: "photo")
                            .font(.subheadline.weight(.medium))
                            .padding(10)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .onChange(of: selectedPhoto) { _, item in
                        Task {
                            guard let item,
                                  let data = try? await item.loadTransferable(type: Data.self),
                                  let name = store.saveImageData(data) else { return }
                            store.backgroundName = name
                        }
                    }
                }
            }
            .padding(22)
        }
        .frame(height: 360)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

struct ArtworkEditorCard: View {
    @EnvironmentObject private var store: JournalStore
    @State var artwork: Artwork
    let isEditing: Bool
    let onChange: (Artwork) -> Void
    let onDelete: () -> Void
    @State private var selectedPhoto: PhotosPickerItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let image = store.image(named: artwork.imageName) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(.white.opacity(0.08))
                            .overlay {
                                Image(systemName: "photo")
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                    }
                }
                .frame(height: 210)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 18))

                if isEditing {
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("选图", systemImage: "photo")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(12)
                    .onChange(of: selectedPhoto) { _, item in
                        Task {
                            guard let item,
                                  let data = try? await item.loadTransferable(type: Data.self),
                                  let name = store.saveImageData(data) else { return }
                            artwork.imageName = name
                            onChange(artwork)
                        }
                    }
                }
            }

            if isEditing {
                TextField("作品分类，例如 Nymph", text: $artwork.category)
                    .font(.caption.weight(.medium))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: artwork.category) { _, _ in onChange(artwork) }

                TextField("作品标题", text: $artwork.title)
                    .font(.headline)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: artwork.title) { _, _ in onChange(artwork) }

                TextField("作品文字", text: $artwork.quote, axis: .vertical)
                    .font(.subheadline.italic())
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: artwork.quote) { _, _ in onChange(artwork) }

                Button(role: .destructive, action: onDelete) {
                    Label("删除作品", systemImage: "trash")
                }
            } else {
                Text(artwork.category)
                    .frame(maxWidth: .infinity)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))

                if !artwork.title.isEmpty {
                    Text(artwork.title).font(.headline)
                }

                if !artwork.quote.isEmpty {
                    Text(artwork.quote)
                        .font(.subheadline.italic())
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
        }
        .padding(.horizontal, 18)
    }
}

struct NAVIView: View {
    @EnvironmentObject private var store: JournalStore

    private var categories: [String] {
        Array(Set(store.artworks.map {
            $0.category.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty })).sorted()
    }

    var body: some View {
        NavigationStack {
            List {
                if store.artworks.isEmpty {
                    Text("还没有收藏。到 IHOR 新增作品并填写分类。")
                        .foregroundStyle(.secondary)
                }

                ForEach(categories, id: \.self) { category in
                    Section(category) {
                        ForEach(store.artworks.filter {
                            $0.category.trimmingCharacters(in: .whitespacesAndNewlines) == category
                        }) { artwork in
                            HStack(spacing: 12) {
                                if let image = store.image(named: artwork.imageName) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 72, height: 60)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                } else {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(.white.opacity(0.08))
                                        .frame(width: 72, height: 60)
                                        .overlay {
                                            Image(systemName: "photo")
                                        }
                                }

                                VStack(alignment: .leading, spacing: 5) {
                                    Text(artwork.title.isEmpty ? artwork.category : artwork.title)
                                        .font(.headline)

                                    Text(artwork.quote)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .listRowBackground(Color.clear.background(.ultraThinMaterial))
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(.clear)
            .navigationTitle("NAVI")
        }
    }
}

extension Color {
    static func sampled(from image: UIImage) -> Color {
        guard let cgImage = image.cgImage else {
            return Color(red: 0.12, green: 0.12, blue: 0.12)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Color(red: 0.12, green: 0.12, blue: 0.12)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Color(
            red: Double(pixel[0]) / 255 * 0.28,
            green: Double(pixel[1]) / 255 * 0.28,
            blue: Double(pixel[2]) / 255 * 0.28
        )
    }
}
