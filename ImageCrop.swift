import SwiftUI
import UIKit

// MARK: - 裁剪基准（记录裁出来的图来自哪张原图，再次编辑时能回到原图）

extension JournalStore {
    private static let cropBaseDefaultsKey = "artjournal.crop-bases"

    private var cropBases: [String: String] {
        guard let d = UserDefaults.standard.data(forKey: Self.cropBaseDefaultsKey),
              let m = try? JSONDecoder().decode([String: String].self, from: d) else { return [:] }
        return m
    }

    /// 沿裁剪链一直回到最原始那张图。
    func rootImageName(of name: String) -> String {
        let m = cropBases
        var cur = name
        var steps = 0
        while let base = m[cur], steps < 16 {
            cur = base
            steps += 1
        }
        return cur
    }

    /// 记录新裁出来的图来自哪张，重新编辑时就能回到原图。
    func registerCrop(_ newName: String, from baseName: String) {
        var m = cropBases
        m[newName] = rootImageName(of: baseName)
        if let d = try? JSONEncoder().encode(m) {
            UserDefaults.standard.set(d, forKey: Self.cropBaseDefaultsKey)
        }
    }
}

// MARK: - 单张图片的显示区域选择

struct ImageCropSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    let imageName: String          // 传进来的是原图，不是上一次裁出来的结果
    /// 卡片 / 页面上这块图的实际比例；虚线框永远是这个形状，不随图片变
    var displayAspect: Double = 1.5
    var onDone: (UIImage) -> Void

    @State private var scale: Double = 1
    @State private var offset: CGSize = .zero    // 以虚线框宽高的比例表示
    @State private var dragBase: CGSize? = nil
    @State private var zoomBase: Double? = nil

    private var image: UIImage? {
        store.uiImage(named: imageName) ?? store.thumb(named: imageName, side: 1600)
    }

    private var imageAspect: Double {
        guard let i = image, i.size.height > 0 else { return 1 }
        return Double(i.size.width / i.size.height)
    }

    private var boxAspect: Double { max(0.2, displayAspect) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    canvas
                    zoomRow

                    Text("虚线框就是页面上显示的范围，形状不变。放大后拖动图片选位置；点「复原」就回到没裁过的整张原图。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        apply()
                    } label: {
                        Text("使用这个区域")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.ink(0.9), in: Capsule())
                            .foregroundStyle(Color.paper)
                    }
                    .buttonStyle(.plain)
                    .disabled(image == nil)

                    Button("复原（看整张原图）") {
                        scale = 1
                        offset = .zero
                        Haptics.tap()
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .navigationTitle("选择显示区域")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: 画布

    private var canvas: some View {
        GeometryReader { geo in
            let box = boxSize(in: CGSize(width: max(geo.size.width, 1), height: max(geo.size.height, 1)))
            let content = containSize(in: box)

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black)

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: content.width, height: content.height)
                        .scaleEffect(CGFloat(scale))
                        .offset(x: offset.width * box.width, y: offset.height * box.height)
                        .frame(width: box.width, height: box.height)
                        .clipped()
                }

                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .allowsHitTesting(false)
            }
            .frame(width: box.width, height: box.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .gesture(dragGesture(box: box, content: content))
            .simultaneousGesture(zoomGesture(box: box, content: content))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 300)
    }

    private var zoomRow: some View {
        HStack(spacing: 10) {
            Text("缩放")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            Slider(value: $scale, in: 1 ... 4)
                .onChange(of: scale) { _, _ in
                    offset = .zero
                }
            Text(String(format: "%.1f×", scale))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 4)
    }

    // MARK: 尺寸计算

    /// 虚线框：按页面上实际显示的比例，占满可用宽度
    private func boxSize(in avail: CGSize) -> CGSize {
        let a = CGFloat(boxAspect)
        var w = avail.width
        var h = w / a
        if h > avail.height {
            h = avail.height
            w = h * a
        }
        return CGSize(width: max(40, w), height: max(40, h))
    }

    /// 整张图按比例放进框里时的大小
    private func containSize(in box: CGSize) -> CGSize {
        let a = CGFloat(max(0.05, imageAspect))
        var w = box.width
        var h = w / a
        if h > box.height {
            h = box.height
            w = h * a
        }
        return CGSize(width: max(1, w), height: max(1, h))
    }

    private func maxOffset(box: CGSize, content: CGSize) -> CGSize {
        let s = CGFloat(max(1, min(4, scale)))
        let ox = max(0, content.width * s - box.width) / 2 / max(box.width, 1)
        let oy = max(0, content.height * s - box.height) / 2 / max(box.height, 1)
        return CGSize(width: ox, height: oy)
    }

    // MARK: 手势

    private func dragGesture(box: CGSize, content: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                guard image != nil else { return }
                let base = dragBase ?? offset
                if dragBase == nil { dragBase = base }
                let m = maxOffset(box: box, content: content)
                offset = CGSize(
                    width: min(max(base.width + v.translation.width / max(box.width, 1), -m.width), m.width),
                    height: min(max(base.height + v.translation.height / max(box.height, 1), -m.height), m.height)
                )
            }
            .onEnded { _ in dragBase = nil }
    }

    private func zoomGesture(box: CGSize, content: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { v in
                guard image != nil else { return }
                let base = zoomBase ?? scale
                if zoomBase == nil { zoomBase = base }
                scale = min(4, max(1, base * Double(v)))
                let m = maxOffset(box: box, content: content)
                offset = CGSize(
                    width: min(max(offset.width, -m.width), m.width),
                    height: min(max(offset.height, -m.height), m.height)
                )
            }
            .onEnded { _ in zoomBase = nil }
    }

    // MARK: 输出

    @MainActor
    private func renderCrop() -> UIImage? {
        guard let image else { return nil }
        let box = boxSize(in: CGSize(width: 1200, height: 1200 / CGFloat(boxAspect)))
        let content = containSize(in: box)
        let s = CGFloat(max(1, min(4, scale)))
        let m = maxOffset(box: box, content: content)
        let ox = min(max(offset.width, -m.width), m.width)
        let oy = min(max(offset.height, -m.height), m.height)

        let view = ZStack {
            Color.black
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: content.width, height: content.height)
                .scaleEffect(s)
                .offset(x: ox * box.width, y: oy * box.height)
        }
        .frame(width: box.width, height: box.height)
        .clipped()

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return renderer.uiImage
    }

    private func apply() {
        guard let img = renderCrop() else { dismiss(); return }
        Haptics.success()
        onDone(img)
        dismiss()
    }
}
