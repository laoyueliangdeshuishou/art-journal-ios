import SwiftUI
import UIKit

// MARK: - 单张图片的显示区域选择（裁剪后另存为新图）

struct ImageCropSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    let imageName: String
    var onDone: (UIImage) -> Void

    @State private var aspect: Double = 0.8      // 0 表示原图比例
    @State private var scale: Double = 1
    @State private var offset: CGSize = .zero
    @State private var dragBase: CGSize? = nil
    @State private var zoomBase: Double? = nil

    private var image: UIImage? {
        store.uiImage(named: imageName) ?? store.thumb(named: imageName, side: 1400)
    }

    private var effectiveAspect: Double {
        if aspect > 0.01 { return aspect }
        guard let i = image, i.size.height > 0 else { return 1 }
        return Double(i.size.width / i.size.height)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                GeometryReader { geo in
                    let w = max(geo.size.width, 1)
                    let h = min(w / CGFloat(max(0.25, effectiveAspect)), geo.size.height)
                    ZStack {
                        if let image {
                            PageBackgroundImage(image: image, scale: CGFloat(scale), offset: offset)
                        } else {
                            Color(white: 0.15)
                        }
                    }
                    .frame(width: w, height: h)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
                    )
                    .gesture(dragGesture(w: w, h: h))
                    .simultaneousGesture(zoomGesture)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(height: 330)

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

                Text("双指放大，单指拖动，框里的部分就是卡片和页面上显示的区域。")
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

                Button("复原") {
                    scale = 1
                    offset = .zero
                    Haptics.tap()
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(16)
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

    // MARK: 手势

    private func dragGesture(w: CGFloat, h: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                guard image != nil else { return }
                let base = dragBase ?? offset
                if dragBase == nil { dragBase = base }
                let m = maxOffset
                offset = CGSize(
                    width: min(max(base.width + v.translation.width / w, -m), m),
                    height: min(max(base.height + v.translation.height / h, -m), m)
                )
            }
            .onEnded { _ in dragBase = nil }
    }

    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { v in
                guard image != nil else { return }
                let base = zoomBase ?? scale
                if zoomBase == nil { zoomBase = base }
                let s = min(4, max(1, base * Double(v)))
                scale = s
                let m = maxOffset
                offset = CGSize(
                    width: min(max(offset.width, -m), m),
                    height: min(max(offset.height, -m), m)
                )
            }
            .onEnded { _ in zoomBase = nil }
    }

    private var maxOffset: CGFloat {
        CGFloat(max(0, (scale - 1) / 2))
    }

    // MARK: 输出

    @MainActor
    private func renderCrop() -> UIImage? {
        guard let image else { return nil }
        let w: CGFloat = 1000
        let h = w / CGFloat(max(0.25, effectiveAspect))
        let content = ZStack {
            PageBackgroundImage(image: image, scale: CGFloat(scale), offset: offset)
        }
        .frame(width: w, height: h)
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
