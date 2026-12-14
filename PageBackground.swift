import SwiftUI
import UIKit

// MARK: - 按页面的缩放 / 位移绘制背景图
/// 1 = 铺满（scaledToFill），> 1 放大后可以上下左右移动。
/// offset 是容器宽高的比例（-0.5...0.5），这样在不同宽度里（全屏、卡片、导出）位置一致。
struct PageBackgroundImage: View {
    let image: UIImage
    var scale: CGFloat = 1
    var offset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(max(1, scale))
                .offset(x: offset.width * geo.size.width, y: offset.height * geo.size.height)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

// MARK: - 背景图手动裁剪 / 定位面板

struct BackgroundAdjustSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Binding var page: JournalPage

    @State private var dragBase: CGSize? = nil
    @State private var zoomBase: Double? = nil

    private var image: UIImage? {
        guard let n = page.backgroundImageName else { return nil }
        return store.uiImage(named: n) ?? store.thumb(named: n, side: 900)
    }

    private var previewHeight: CGFloat {
        max(280, min(sh * 0.56, 520))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    preview

                    if image == nil {
                        Text("这一页还没有背景图，先在页面顶部导入背景。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    } else {
                        VStack(spacing: 10) {
                            sliderRow(title: "缩放", value: scaleBinding, range: 1 ... 4, label: String(format: "%.2f×", page.backgroundScaleValue))
                            sliderRow(title: "左右", value: offsetXBinding, range: -0.5 ... 0.5, label: String(format: "%.0f%%", page.bgOffsetX * 100))
                            sliderRow(title: "上下", value: offsetYBinding, range: -0.5 ... 0.5, label: String(format: "%.0f%%", page.bgOffsetY * 100))
                        }
                        .padding(.horizontal, 4)

                        Text("双指放大后才能上下左右移动；位置会同时应用到 IHOR 页面、NAVI 卡片和导出。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Button(role: .destructive) {
                        page.bgScale = 1
                        page.bgOffsetX = 0
                        page.bgOffsetY = 0
                        Haptics.tap()
                    } label: {
                        Label("复位", systemImage: "arrow.counterclockwise")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(image == nil)
                }
                .padding(16)
            }
            .navigationTitle("调整背景")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: Preview

    private var preview: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)
            ZStack {
                if let image {
                    PageBackgroundImage(
                        image: image,
                        scale: page.backgroundScaleValue,
                        offset: page.backgroundOffsetValue
                    )
                } else {
                    Color(white: 0.12)
                }

                LinearGradient(stops: page.maskGradientStops, startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)

                VStack {
                    Spacer()
                    Text(image == nil ? "无背景图" : "双指缩放，单指拖动画面")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(10)
                }
                .allowsHitTesting(false)
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .gesture(dragGesture(w: w, h: h))
            .simultaneousGesture(zoomGesture(w: w, h: h))
        }
        .frame(height: previewHeight)
    }

    private func dragGesture(w: CGFloat, h: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                guard image != nil else { return }
                let base = dragBase ?? CGSize(width: page.bgOffsetX, height: page.bgOffsetY)
                if dragBase == nil { dragBase = base }
                let m = maxOffset(page.bgScale)
                page.bgOffsetX = min(max(base.width + Double(v.translation.width / w), -m), m)
                page.bgOffsetY = min(max(base.height + Double(v.translation.height / h), -m), m)
            }
            .onEnded { _ in dragBase = nil }
    }

    private func zoomGesture(w: CGFloat, h: CGFloat) -> some Gesture {
        MagnificationGesture()
            .onChanged { v in
                guard image != nil else { return }
                let base = zoomBase ?? page.bgScale
                if zoomBase == nil { zoomBase = base }
                applyScale(base * Double(v))
            }
            .onEnded { _ in zoomBase = nil }
    }

    // MARK: Bindings

    private var scaleBinding: Binding<Double> {
        Binding(get: { page.backgroundScaleValue == 0 ? 1 : page.bgScale },
                set: { applyScale($0) })
    }

    private var offsetXBinding: Binding<Double> {
        Binding(get: { page.bgOffsetX },
                set: { new in
                    let m = maxOffset(page.bgScale)
                    page.bgOffsetX = min(max(new, -m), m)
                })
    }

    private var offsetYBinding: Binding<Double> {
        Binding(get: { page.bgOffsetY },
                set: { new in
                    let m = maxOffset(page.bgScale)
                    page.bgOffsetY = min(max(new, -m), m)
                })
    }

    private func applyScale(_ v: Double) {
        let s = max(1, min(4, v))
        page.bgScale = s
        let m = maxOffset(s)
        page.bgOffsetX = min(max(page.bgOffsetX, -m), m)
        page.bgOffsetY = min(max(page.bgOffsetY, -m), m)
    }

    private func maxOffset(_ scale: Double) -> Double {
        max(0, (max(1, min(4, scale)) - 1) / 2)
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, label: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            Slider(value: value, in: range)
            Text(label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }
}
