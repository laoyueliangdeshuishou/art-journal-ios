import SwiftUI
import UIKit

// MARK: - 长图导出（3:4 / 9:16 / 自由 + 署名水印）

struct LongImageSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    let page: JournalPage

    @AppStorage("studio.export.aspect") private var aspectKey = "free"
    @AppStorage("studio.export.watermark") private var watermarkOn = false
    @AppStorage("studio.export.watermarkText") private var watermarkText = ""

    @State private var preview: UIImage? = nil
    @State private var fileURL: URL? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Group {
                        if let preview {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 380)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(white: 0.12))
                                .frame(height: 220)
                                .overlay(Text("生成中…").font(.footnote).foregroundStyle(.white.opacity(0.6)))
                        }
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 12) {
                        Picker("比例", selection: $aspectKey) {
                            Text("3:4").tag("3:4")
                            Text("9:16").tag("9:16")
                            Text("自由").tag("free")
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: aspectKey) { _, _ in refresh() }

                        Toggle("加上署名水印", isOn: $watermarkOn)
                            .onChange(of: watermarkOn) { _, _ in refresh() }

                        if watermarkOn {
                            TextField("署名，比如 @你的名字", text: $watermarkText)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { refresh() }
                        }
                    }

                    Text("比例只是画布：整页会等比缩放放进去，不会被裁掉，多出来的地方用页面的底色补。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    if let fileURL {
                        ShareLink(item: fileURL) {
                            Label("分享这张长图", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color.ink(0.9), in: Capsule())
                                .foregroundStyle(Color.paper)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("导出长图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        preview = build()
        fileURL = writeFile(preview)
    }

    @MainActor
    private func build() -> UIImage? {
        guard let base = store.renderImage(page, topFactor: 0.36) else { return nil }

        let targetW: CGFloat = 1170
        var targetH: CGFloat
        switch aspectKey {
        case "3:4": targetH = targetW * 4 / 3
        case "9:16": targetH = targetW * 16 / 9
        default:
            let ratio = base.size.height / max(base.size.width, 1)
            targetH = max(targetW * ratio, targetW)
        }

        let size = CGSize(width: targetW, height: targetH)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            UIColor(white: 0.055, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            let s = min(targetW / max(base.size.width, 1), targetH / max(base.size.height, 1))
            let dw = base.size.width * s
            let dh = base.size.height * s
            base.draw(in: CGRect(x: (targetW - dw) / 2, y: (targetH - dh) / 2, width: dw, height: dh))

            if watermarkOn {
                let text = watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
                let shown = text.isEmpty ? "ArtJournal" : text
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: max(16, targetW * 0.022), weight: .semibold),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.78)
                ]
                let ns = shown as NSString
                let box = ns.size(withAttributes: attrs)
                let pad = targetW * 0.035
                ns.draw(at: CGPoint(x: targetW - box.width - pad, y: targetH - box.height - pad),
                        withAttributes: attrs)
            }
        }
    }

    private func writeFile(_ image: UIImage?) -> URL? {
        guard let image, let data = image.jpegData(compressionQuality: 0.95) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtJournal-长图-\(studioStamp()).jpg")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }
}
