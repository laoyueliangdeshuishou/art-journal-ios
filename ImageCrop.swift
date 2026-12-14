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
    var onDone: (UIImage) -> Void

    @State private var aspect: Double = 0        // 0 表示原图比例
    @State private var scale: Double = 1
    @State private var offset: CGSize = .zero    // 以预览框宽高的比例表示
    @State private var dragBase: CGSize? = nil
    @State private var zoomBase: Double? = nil

    private var image: UIImage? {
        store.uiImage(named: imageName) ?? store.thumb(named: imageName, side: 1600)
    }

    private var imageAspect: Double {
        guard let i = image, i.size.height > 0 else { return 1 }
        return Double(i.size.width / i.size.height)
    }

    private var targetAspect: Double {
        aspect > 0.01 ? aspect : imageAspect
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    canvas
                    controls

                    Text("整张图都在这里，虚线框起来的部分就是卡片和页面上会显示的范围。单指拖动、双指缩放来调整。")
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

                    Button("复原（回到整张原图）") {
                        aspect = 0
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
            let availW = max(geo.size.width, 1)
            let availH = max(geo.size.height, 1)
            let imgAspect = CGFloat(max(0.2, imageAspect))
            let boxH = min(availH, availW / imgAspect)
            let boxW = boxH * imgAspect
            let box = CGSize(width: max(1, boxW), height: max(1, boxH))
            let region = regionSize(in: box)

            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: box.width, height: box.height)
                        .scaleEffect(CGFloat(scale))
                        .offset(x: offset.width * box.width, y: offset.height * box.height)
                        .frame(width: box.width, height: box.height)
                        .clipped()
                } else {
                    Color(white: 0.15)
                }

                dimOutside(box: box, region: region)

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.92), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .frame(width: region.width, height: region.height)
                    .allowsHitTesting(false)
            }
            .frame(width: box.width, height: box.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .gesture(dragGesture(box: box, region: region))
            .simultaneousGesture(zoomGesture(box: box, region: region))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 330)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("比例")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .leading)
                Picker("比例", selection: $aspect) {
                    Text("方形").tag(1.0)
                    Text("4:5").tag(0.8)
                    Text("3:2").tag(1.5)
                    Text("原图").tag(0.0)
                }
                .pickerStyle(.segmented)
            }
            HStack(spacing: 10) {
                Text("缩放")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .leading)
                Slider(value: $scale, in: 1 ... 4)
                Text(String(format: "%.1f×", scale))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .trailing)
            }
        }
        .padding(.horizontal, 4)
        .onChange(of: aspect) { _, _ in
            scale = 1
            offset = .zero
        }
    }

    // MARK: 尺寸计算

    /// 虚线框的尺寸：按目标比例，在整图预览框里取最大的那一块，居中
    private func regionSize(in box: CGSize) -> CGSize {
        let a = CGFloat(max(0.2, targetAspect))
        var w = box.width
        var h = w / a
        if h > box.height {
            h = box.height
            w = h * a
        }
        return CGSize(width: max(1, w), height: max(1, h))
    }

    private func maxOffset(box: CGSize, region: CGSize) -> CGSize {
        let s = CGFloat(max(1, min(4, scale)))
        let mx = max(0, (box.width * s - region.width) / 2 / max(box.width, 1))
        let my = max(0, (box.height * s - region.height) / 2 / max(box.height, 1))
        return CGSize(width: mx, height: my)
    }

    private func dimOutside(box: CGSize, region: CGSize) -> some View {
        Path { p in
            p.addRect(CGRect(origin: .zero, size: box))
            p.addRoundedRect(
                in: CGRect(
                    x: (box.width - region.width) / 2,
                    y: (box.height - region.height) / 2,
                    width: region.width,
                    height: region.height
                ),
                cornerSize: CGSize(width: 10, height: 10)
            )
        }
        .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    // MARK: 手势

    private func dragGesture(box: CGSize, region: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                guard image != nil else { return }
                let base = dragBase ?? offset
                if dragBase == nil { dragBase = base }
                let m = maxOffset(box: box, region: region)
                offset = CGSize(
                    width: min(max(base.width + v.translation.width / max(box.width, 1), -m.width), m.width),
                    height: min(max(base.height + v.translation.height / max(box.height, 1), -m.height), m.height)
                )
            }
            .onEnded { _ in dragBase = nil }
    }

    private func zoomGesture(box: CGSize, region: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { v in
                guard image != nil else { return }
                let base = zoomBase ?? scale
                if zoomBase == nil { zoomBase = base }
                scale = min(4, max(1, base * Double(v)))
                let m = maxOffset(box: box, region: region)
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
        let imgAspect = CGFloat(max(0.2, imageAspect))
        let boxW: CGFloat = max(600, 1200)
        let boxH = boxW / imgAspect
        let box = CGSize(width: boxW, height: boxH)
        let region = regionSize(in: box)

        let content = Image(uiImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: box.width, height: box.height)
            .scaleEffect(CGFloat(scale))
            .offset(x: offset.width * box.width, y: offset.height * box.height)
            .frame(width: box.width, height: box.height)
            .clipped()
            .frame(width: region.width, height: region.height)
            .clipped()

        let renderer = ImageRenderer(content: content)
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
