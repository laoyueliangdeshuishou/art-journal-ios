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

    init() { load() }

    func image(named name: String?) -> UIImage? {
        guard let name else { return nil }
        return UIImage(contentsOfFile: folder.appendingPathComponent(name).path)
    }

    func saveImageData(_ data: Data) -> String? {
        guard let img = UIImage(data: data),
              let jpeg = img.jpegData(compressionQuality: 0.88) else { return nil }
        let name = UUID().uuidString + ".jpg"
        do {
            try jpeg.write(to: folder.appendingPathComponent(name), options: .atomic)
            return name
        } catch { return nil }
    }

    func update(_ artwork: Artwork) {
        guard let i = artworks.firstIndex(where: { $0.id == artwork.id }) else { return }
        artworks[i] = artwork
    }

    func addArtwork() { artworks.insert(Artwork(), at: 0) }

    func deleteArtwork(_ id: UUID) { artworks.removeAll { $0.id == id } }

    private func save() {
        guard !isLoading else { return }
        let state = SavedState(title: title, quote: quote,
                               backgroundName: backgroundName, artworks: artworks)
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

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject private var store: JournalStore
    @State private var selectedTab = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if selectedTab == 0 { IHORView() }
                else { NAVIView() }
            }

            // Floating tab bar
            HStack(spacing: 8) {
                tabButton("IHOR", index: 0)
                tabButton("NAVI", index: 1)
            }
            .padding(7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
            .padding(.horizontal, 58)
            .padding(.bottom, 10)
            .padding(.bottom, 34) // home indicator clearance
        }
        // KEY: apply background as modifier so it fills under status bar + home indicator
        .background(backgroundColor.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var backgroundColor: Color {
        guard let img = store.image(named: store.backgroundName) else {
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        }
        return Color.ambient(from: img)
    }

    private func tabButton(_ label: String, index: Int) -> some View {
        Button { selectedTab = index } label: {
            Text(label)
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

// MARK: - IHORView

struct IHORView: View {
    @EnvironmentObject private var store: JournalStore
    @State private var isEditing = false
    @State private var selectedPhoto: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                HStack {
                    Text("作品")
                        .font(.caption.weight(.bold))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Button(isEditing ? "完成" : "编辑") { isEditing.toggle() }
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

                if store.artworks.isEmpty {
                    Text("点 \"+ 新增\" 添加第一件作品")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.4))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                }

                ForEach(store.artworks) { artwork in
                    ArtworkEditorCard(
                        artwork: artwork,
                        isEditing: isEditing,
                        onChange: store.update,
                        onDelete: { store.deleteArtwork(artwork.id) }
                    )
                }
            }
            .padding(.bottom, 120) // clear tab bar
        }
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let img = store.image(named: store.backgroundName) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Rectangle()
                        .fill(.white.opacity(0.07))
                        .overlay {
                            VStack(spacing: 10) {
                                Image(systemName: "photo")
                                    .font(.system(size: 40))
                                    .foregroundStyle(.white.opacity(0.3))
                                Text("点「编辑」更换背景图")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.3))
                            }
                        }
                }
            }
            .frame(height: 340)
            .clipped()

            LinearGradient(
                colors: [.clear, .clear, .black.opacity(0.9)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 10) {
                if isEditing {
                    TextField("标题", text: $store.title)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .tint(.white)

                    TextField("引言", text: $store.quote, axis: .vertical)
                        .font(.system(size: 15, design: .serif).italic())
                        .foregroundStyle(.white.opacity(0.85))
                        .tint(.white)

                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("更换背景图", systemImage: "photo")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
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
                } else {
                    Text(store.title)
                        .font(.system(size: 26, weight: .bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.white)

                    Text(store.quote)
                        .font(.system(size: 15, design: .serif).italic())
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(3)
                }
            }
            .padding(20)
        }
        .frame(height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 16)
        .padding(.top, 60) // below status bar
    }
}

// MARK: - ArtworkEditorCard

struct ArtworkEditorCard: View {
    @EnvironmentObject private var store: JournalStore
    @State var artwork: Artwork
    let isEditing: Bool
    let onChange: (Artwork) -> Void
    let onDelete: () -> Void
    @State private var selectedPhoto: PhotosPickerItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Image area
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let img = store.image(named: artwork.imageName) {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Rectangle()
                            .fill(.white.opacity(0.07))
                            .overlay {
                                Image(systemName: "photo")
                                    .font(.largeTitle)
                                    .foregroundStyle(.white.opacity(0.3))
                            }
                    }
                }
                .frame(height: 200)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 14))

                if isEditing {
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("选图", systemImage: "photo")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(10)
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

            // Text fields
            if isEditing {
                TextField("分类，例如 Nymph", text: $artwork.category)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: artwork.category) { _, _ in onChange(artwork) }

                TextField("标题", text: $artwork.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: artwork.title) { _, _ in onChange(artwork) }

                TextField("文字", text: $artwork.quote, axis: .vertical)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: artwork.quote) { _, _ in onChange(artwork) }

                Button(role: .destructive, action: onDelete) {
                    Label("删除作品", systemImage: "trash")
                        .font(.subheadline)
                }
                .padding(.top, 2)
            } else {
                if !artwork.category.isEmpty {
                    Text(artwork.category.uppercased())
                        .font(.caption.weight(.bold))
                        .tracking(1.5)
                        .foregroundStyle(.white.opacity(0.5))
                }
                if !artwork.title.isEmpty {
                    Text(artwork.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                }
                if !artwork.quote.isEmpty {
                    Text(artwork.quote)
                        .font(.subheadline.italic())
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(3)
                }
            }
        }
        .padding(16)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 16)
    }
}

// MARK: - NAVIView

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
                        .listRowBackground(Color.clear)
                }
                ForEach(categories, id: \.self) { cat in
                    Section(cat) {
                        ForEach(store.artworks.filter {
                            $0.category.trimmingCharacters(in: .whitespacesAndNewlines) == cat
                        }) { artwork in
                            HStack(spacing: 12) {
                                Group {
                                    if let img = store.image(named: artwork.imageName) {
                                        Image(uiImage: img)
                                            .resizable().scaledToFill()
                                    } else {
                                        Rectangle().fill(.white.opacity(0.08))
                                            .overlay { Image(systemName: "photo") }
                                    }
                                }
                                .frame(width: 68, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 10))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(artwork.title.isEmpty ? cat : artwork.title)
                                        .font(.headline)
                                    if !artwork.quote.isEmpty {
                                        Text(artwork.quote)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .listRowBackground(Color.white.opacity(0.06))
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(.clear)
            .navigationTitle("NAVI")
            .padding(.bottom, 80)
        }
    }
}

// MARK: - Color ambient sampling

extension Color {
    /// Derives a dark, muted ambient background color from an image.
    static func ambient(from image: UIImage) -> Color {
        guard let cgImage = image.cgImage else {
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        }
        // Draw image to 1×1 pixel to get average color
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixel, width: 1, height: 1,
            bitsPerComponent: 8, bytesPerRow: 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        let r = CGFloat(pixel[0]) / 255
        let g = CGFloat(pixel[1]) / 255
        let b = CGFloat(pixel[2]) / 255

        // Convert to HSB so we can cap brightness and saturation
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: r, green: g, blue: b, alpha: 1)
            .getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)

        // Keep hue, reduce saturation to 50%, cap brightness at 18%
        let adjusted = UIColor(
            hue: hue,
            saturation: sat * 0.5,
            brightness: min(bri, 1) * 0.18,
            alpha: 1
        )
        return Color(adjusted)
    }
}
