import SwiftUI
import PhotosUI
import UIKit

// MARK: - Liquid glass helper

extension View {
    @ViewBuilder
    func glassCapsule() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.fallbackGlass()
        }
        #else
        self.fallbackGlass()
        #endif
    }

    func fallbackGlass() -> some View {
        self
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }
}

// MARK: - Share sheet

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// 分享一个文件（比如单页导出的 PDF 文件）
struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Undo banner

struct UndoBanner: View {
    @EnvironmentObject var store: JournalStore
    var bottom: CGFloat = 110

    var body: some View {
        VStack {
            Spacer()
            if let u = store.undo {
                HStack(spacing: 14) {
                    Text(u.message).font(.caption.weight(.semibold))
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { store.performUndo() }
                    } label: {
                        Text("撤销").font(.caption.weight(.bold)).foregroundStyle(.yellow)
                    }
                    .accessibilityLabel("撤销上一步删除")
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, bottom)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.undo?.id)
    }
}

// MARK: - AdaptiveImageTile（圆角 + 按尺寸解码的缩略图）

struct AdaptiveImageTile: View {
    @EnvironmentObject var store: JournalStore
    let imageName: String
    let height: CGFloat
    let width: CGFloat
    var corner: CGFloat = 8

    var body: some View {
        Group {
            if let img = store.thumb(named: imageName, side: max(width, height)) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color.white.opacity(0.05))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityLabel("图片，轻点查看大图")
    }
}

// MARK: - FixedImageStrip（不限张数，每行最多 3 张；点开可全屏、可缩放、可左右翻；编辑态长按大图调整显示区域）

struct FixedImageStrip: View {
    @EnvironmentObject var store: JournalStore
    let names: [String]
    let stripHeight: CGFloat
    let containerWidth: CGFloat
    var onCrop: ((String) -> Void)? = nil
    var onMove: ((String, String) -> Void)? = nil
    var onMoveToEnd: ((String) -> Bool)? = nil
    @State private var fullscreen: FullscreenImage? = nil

    private func tileW(total: Int) -> CGFloat {
        switch total {
        case 1: return containerWidth
        case 2: return (containerWidth - 2) / 2
        default: return (containerWidth - 4) / 3
        }
    }

    private var rows: [[String]] {
        var out: [[String]] = []
        var i = 0
        while i < names.count {
            let end = min(i + 3, names.count)
            out.append(Array(names[i..<end]))
            i = end
        }
        return out
    }

    // 编辑态：长按大图直接打开「选择显示区域」；轻点仍然看大图
    private func tile(_ name: String, width: CGFloat) -> some View {
        AdaptiveImageTile(imageName: name, height: stripHeight, width: width)
            .onTapGesture {
                Haptics.tap()
                let globalIndex = names.firstIndex(of: name) ?? 0
                fullscreen = FullscreenImage(names: names, index: globalIndex)
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                guard let onCrop else { return }
                Haptics.tap()
                onCrop(name)
            }
            .draggable(onMove == nil ? "" : name)
            .dropDestination(for: String.self) { items, _ in
                guard let source = items.first, source != name, names.contains(source) else { return false }
                onMove?(source, name)
                return true
            }
            .accessibilityHint(onCrop != nil ? "长按调整显示区域；编辑时可拖动排序" : "轻点查看大图")
    }

    var body: some View {
        if !names.isEmpty {
            VStack(spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 2) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, name in
                            tile(name, width: tileW(total: row.count))
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: containerWidth, height: stripHeight, alignment: .leading)
                }
                if onMoveToEnd != nil {
                    Color.clear.frame(height: 10)
                        .dropDestination(for: String.self) { items, _ in
                            guard let source = items.first else { return false }
                            return onMoveToEnd?(source) ?? false
                        }
                }
            }
            .frame(width: containerWidth, alignment: .leading)
            .fullScreenCover(item: $fullscreen) { item in
                FullscreenImageViewer(names: item.names, startIndex: item.index)
            }
        }
    }
}

// MARK: - FullscreenImageViewer（双指缩放 + 双击放大 + 左右翻页）

struct FullscreenImageViewer: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    let names: [String]
    @State private var index: Int

    init(names: [String], startIndex: Int) {
        self.names = names
        _index = State(initialValue: min(max(0, startIndex), max(0, names.count - 1)))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $index) {
                ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                    ZoomableImage(image: store.uiImage(named: n))
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack {
                HStack {
                    if names.count > 1 {
                        Text("\(index + 1) / \(names.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭大图")
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct ZoomableImage: View {
    let image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { v in scale = min(4, max(1, lastScale * v)) }
                                .onEnded { _ in lastScale = scale }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                scale = scale > 1 ? 1 : 2.2
                                lastScale = scale
                            }
                        }
                } else {
                    Text("图片已失效").foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: - PageContent (shared by IHOR, NAVI detail and export)

struct PageContent: View {
    @Binding var page: JournalPage
    let editing: Bool
    let width: CGFloat
    let topInset: CGFloat
    var showDate: Bool = false
    @State private var kb: CGFloat = 0
    @State private var newTag = ""
    @State private var hoverEntry: UUID? = nil
    @State private var hoverEnd = false
    @Environment(\.pageLight) private var pageLight

    /// 作品页的文字颜色：浅色页用黑，深色页用白；导出永远深色
    private func ink(_ alpha: Double) -> Color {
        pageLight ? Color.black.opacity(alpha) : Color.white.opacity(alpha)
    }

    /// 条目本体拖动排序：把拖动的那一条移到目标条目位置
    private func moveEntry(dragged: String?, before target: UUID) -> Bool {
        guard let s = dragged, let from = UUID(uuidString: s),
              let f = page.entries.firstIndex(where: { $0.id == from }),
              let t = page.entries.firstIndex(where: { $0.id == target }), f != t else { return false }
        withAnimation(.easeInOut(duration: 0.2)) {
            page.entries.move(fromOffsets: IndexSet(integer: f), toOffset: t > f ? t + 1 : t)
        }
        Haptics.select()
        return true
    }

    /// 拖到页尾：放到所有条目之后
    private func moveEntryToEnd(dragged: String?) -> Bool {
        guard let s = dragged, let from = UUID(uuidString: s),
              let f = page.entries.firstIndex(where: { $0.id == from }) else { return false }
        guard f != page.entries.count - 1 else { return false }
        withAnimation(.easeInOut(duration: 0.2)) {
            let e = page.entries.remove(at: f)
            page.entries.append(e)
        }
        Haptics.select()
        return true
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                titleSection
                openingQuoteSection
                tagsSection
                ForEach(page.entries) { entry in
                    EntryBlock(page: $page, entryID: entry.id, editing: editing, width: width) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(entry.id, anchor: UnitPoint(x: 0.5, y: 0.25))
                        }
                    }
                    .id(entry.id)
                    .overlay(alignment: .top) {
                        if editing && hoverEntry == entry.id {
                            Capsule()
                                .fill(Color.yellow.opacity(0.9))
                                .frame(height: 2)
                                .padding(.horizontal, 20)
                                .allowsHitTesting(false)
                        }
                    }
                    .dropDestination(for: String.self) { items, _ in
                        moveEntry(dragged: items.first, before: entry.id)
                    } isTargeted: { targeted in
                        withAnimation(.easeInOut(duration: 0.12)) {
                            if targeted {
                                hoverEntry = entry.id
                            } else if hoverEntry == entry.id {
                                hoverEntry = nil
                            }
                        }
                    }
                }
                if editing {
                    Button {
                        Haptics.tap()
                        page.entries.append(ArtworkEntry())
                    } label: {
                        Label("新增条目", systemImage: "plus.circle")
                            .font(.subheadline)
                            .foregroundStyle(ink(0.45))
                            .padding(.horizontal, 20).padding(.top, 20)
                    }
                    .accessibilityLabel("新增条目")

                    // 拖到这里 = 移到最后一条之后
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .overlay {
                            Text(hoverEnd ? "松手移到最末" : "拖到这里移到最末")
                                .font(.caption2)
                                .foregroundStyle(ink(hoverEnd ? 0.75 : 0.28))
                        }
                        .overlay(alignment: .top) {
                            if hoverEnd {
                                Capsule()
                                    .fill(Color.yellow.opacity(0.9))
                                    .frame(height: 2)
                                    .padding(.horizontal, 20)
                            }
                        }
                        .contentShape(Rectangle())
                        .dropDestination(for: String.self) { items, _ in
                            moveEntryToEnd(dragged: items.first)
                        } isTargeted: { targeted in
                            withAnimation(.easeInOut(duration: 0.12)) { hoverEnd = targeted }
                        }
                        .accessibilityLabel("拖到这里移到最末")
                }
                if showDate {
                    Text(minuteFmt.string(from: page.savedAt))
                        .font(.caption2).foregroundStyle(ink(0.25))
                        .padding(.horizontal, 20).padding(.top, 24)
                }
                Color.clear.frame(height: 100 + kb)
            }
            .frame(width: width, alignment: .leading)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            let f = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let h: CGFloat = (f.minY >= sh) ? 0 : f.height
            withAnimation(.easeInOut(duration: 0.25)) { kb = h }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeInOut(duration: 0.25)) { kb = 0 }
        }
    }

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.frame(height: topInset)
            if editing {
                HStack {
                    Text("输入文字颜色").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    ColorPicker("选择颜色", selection: Binding(
                        get: { Color(hex: page.textColorHex) },
                        set: { page.textColorHex = $0.hexRGB }
                    ), supportsOpacity: false)
                    .labelsHidden()
                }
                .padding(.bottom, 8)
            }
            Group {
                if editing {
                    TextField("标题", text: $page.title, axis: .vertical)
                        .font(.system(size: 30, weight: .bold)).foregroundStyle(Color(hex: page.textColorHex)).tint(Color(hex: page.textColorHex))
                } else {
                    Text(page.title)
                        .font(.system(size: 30, weight: .bold)).foregroundStyle(Color(hex: page.textColorHex))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.bottom, 22)
    }

    // 竖线跟随文字高度（overlay 只包住文字本身），并按对齐方式放在左或右
    private var openingQuoteSection: some View {
        Group {
            if editing {
                TextField("引言", text: $page.openingQuote, axis: .vertical)
                    .font(page.quoteFont)
                    .multilineTextAlignment(page.quoteTextAlignment)
                    .foregroundStyle(Color(hex: page.textColorHex)).tint(Color(hex: page.textColorHex))
            } else {
                Text(page.openingQuote)
                    .font(page.quoteFont)
                    .multilineTextAlignment(page.quoteTextAlignment)
                    .foregroundStyle(Color(hex: page.textColorHex))
            }
        }
        .frame(maxWidth: .infinity, alignment: page.quoteFrameAlignment)
        .padding(.leading, page.hasQuoteBar && page.quoteAlignment == "leading" ? 14 : 0)
        .padding(.trailing, page.hasQuoteBar && page.quoteAlignment == "trailing" ? 14 : 0)
        .overlay(alignment: page.quoteBarAlignment) {
            if page.hasQuoteBar {
                Rectangle().fill(ink(0.3)).frame(width: 2)
            }
        }
        .padding(.horizontal, 20).padding(.top, 20)
    }

    // 标签：编辑态可增删，非编辑态可读
    @ViewBuilder
    private var tagsSection: some View {
        if editing {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(page.tags, id: \.self) { t in
                        HStack(spacing: 5) {
                            Text("#\(t)").font(.caption2.weight(.medium))
                            Button {
                                page.tags.removeAll { $0 == t }
                                Haptics.tap()
                            } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除标签 \(t)")
                        }
                        .foregroundStyle(ink(0.8))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(ink(0.12), in: Capsule())
                    }
                    TextField("添加标签", text: $newTag)
                        .font(.caption2)
                        .foregroundStyle(ink(1.0)).tint(ink(0.9))
                        .frame(width: 88)
                        .submitLabel(.done)
                        .onSubmit { addTag() }
                        .accessibilityLabel("添加标签")
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 12)
        } else if !page.tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(page.tags, id: \.self) { t in
                        Text("#\(t)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ink(0.55))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(ink(0.08), in: Capsule())
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 12)
        }
    }

    private func addTag() {
        let t = newTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        newTag = ""
        guard !t.isEmpty, !page.tags.contains(t), page.tags.count < 12 else { return }
        page.tags.append(t)
        Haptics.select()
    }
}

// MARK: - ExportView

struct ExportView: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage
    var topFactor: CGFloat = 0.38

    var body: some View {
        PageContent(page: .constant(page), editing: false, width: sw, topInset: sh * topFactor, showDate: false)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: sw, alignment: .topLeading)
            .frame(minHeight: sh, alignment: .top)
            .background(alignment: .top) {
                VStack(spacing: 0) {
                    ZStack {
                        if let img = store.uiImage(named: page.backgroundImageName) {
                            PageBackgroundImage(
                                image: img,
                                scale: page.backgroundScaleValue,
                                offset: page.backgroundOffsetValue
                            )
                            .frame(width: sw, height: sh)
                        } else {
                            Color(white: 0.08).frame(width: sw, height: sh)
                        }
                        LinearGradient(stops: page.maskGradientStops, startPoint: .top, endPoint: .bottom)
                            .frame(width: sw, height: sh)
                    }
                    .frame(width: sw, height: sh)
                    .clipped()
                    Color(red: 0.03, green: 0.03, blue: 0.03)
                }
                .frame(width: sw)
            }
            .environment(\.colorScheme, .dark)
            .environment(\.pageLight, false)
    }
}

// MARK: - IHORPage (one full-screen page)

struct IHORPage: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.pageLight) private var pageLight
    let pageID: UUID
    let editing: Bool

    private var binding: Binding<JournalPage> {
        Binding(
            get: { store.drafts.first(where: { $0.id == pageID }) ?? JournalPage() },
            set: { n in
                if let i = store.drafts.firstIndex(where: { $0.id == pageID }) { store.drafts[i] = n }
            }
        )
    }

    var body: some View {
        ZStack {
            Group {
                if let img = store.uiImage(named: binding.wrappedValue.backgroundImageName) {
                    PageBackgroundImage(
                        image: img,
                        scale: binding.wrappedValue.backgroundScaleValue,
                        offset: binding.wrappedValue.backgroundOffsetValue
                    )
                } else {
                    // 浅色作品页：没有背景图时用浅纸色，文字才看得见
                    (pageLight ? Color(white: 0.97) : Color(white: 0.08))
                }
            }
            .frame(width: sw, height: sh)
            .clipped()
            .allowsHitTesting(false)

            LinearGradient(
                stops: binding.wrappedValue.maskGradientStops(light: pageLight),
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: sw, height: sh)
            .allowsHitTesting(false)

            ScrollView(showsIndicators: false) {
                PageContent(page: binding, editing: editing, width: sw, topInset: sh * 0.38)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .frame(width: sw, height: sh)
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    if store.uiHidden {
                        withAnimation(.easeInOut(duration: 0.25)) { store.uiHidden = false }
                    }
                }
            )
        }
        .frame(width: sw, height: sh)
        .clipped()
    }
}

// MARK: - IHORView

struct IHORView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage("studio.appearance") private var appearance = "dark"
    @State private var editing = false
    @State private var pendingEdit = false
    @State private var bgPick: PhotosPickerItem?
    @State private var showToast = false
    @State private var toastText = ""
    @State private var toastToken = 0
    @State private var safeTop: CGFloat = 50
    @State private var pos: UUID? = nil
    @State private var confirmDelete = false
    @State private var showStyle = false
    @State private var showHiddenHint = false
    @State private var showBgAdjust = false

    private var pageLight: Bool {
        AppTheme.isLight(appearance: appearance, scheme: systemScheme)
    }

    private var curID: UUID { pos ?? store.currentID ?? store.drafts[0].id }

    private var currentPageBinding: Binding<JournalPage> {
        Binding(
            get: { store.drafts.first(where: { $0.id == curID }) ?? JournalPage() },
            set: { n in
                if let i = store.drafts.firstIndex(where: { $0.id == curID }) { store.drafts[i] = n }
            }
        )
    }

    // 连续触发时只有最后一次能收起 toast，前一条不会提前消失
    private func toast(_ text: String) {
        toastText = text
        toastToken += 1
        let token = toastToken
        withAnimation { showToast = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            guard token == toastToken else { return }
            withAnimation { showToast = false }
        }
    }

    private func hideUI() {
        dismissKeyboard()
        withAnimation(.easeInOut(duration: 0.25)) { store.uiHidden = true }
        if !UserDefaults.standard.bool(forKey: "hint-double-tap") {
            UserDefaults.standard.set(true, forKey: "hint-double-tap")
            withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = false }
            }
        }
    }

    var body: some View {
        ZStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(store.drafts) { p in
                        IHORPage(pageID: p.id, editing: editing && p.id == curID)
                            .frame(width: sw, height: sh)
                            .id(p.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $pos)
            .scrollDisabled(editing)
            .ignoresSafeArea()

            // Page dots (only when more than one page)
            if store.drafts.count > 1 && !store.uiHidden {
                HStack {
                    VStack(spacing: 6) {
                        ForEach(store.drafts) { p in
                            Circle()
                                .fill(Color.ink(p.id == curID ? 0.9 : 0.25))
                                .frame(width: 5, height: 5)
                        }
                    }
                    .padding(.leading, 6)
                    Spacer()
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            VStack {
                Spacer()
                Text(toastText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.ink(0.95))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 95)
            }
            .opacity(showToast ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: showToast)
            .allowsHitTesting(false)
            .accessibilityHidden(!showToast)

            if store.uiHidden && showHiddenHint {
                Text("双击屏幕恢复界面")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.ink(0.65))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.pageLight, pageLight)
        .overlay(alignment: .topTrailing) {
            if !store.uiHidden {
                toolbarButtons
                    .padding(.top, safeTop + 8)
                    .padding(.trailing, 16)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            if editing && !store.uiHidden {
                VStack(alignment: .leading, spacing: 8) {
                    PhotosPicker(selection: $bgPick, matching: .images) {
                        Label("换背景", systemImage: "photo.badge.plus")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(Color.ink(0.95))
                    }
                    .accessibilityLabel("更换背景图片")
                    .onChange(of: bgPick) { _, item in
                        Task {
                            let target = curID
                            guard let item,
                                  let data = try? await item.loadTransferable(type: Data.self),
                                  let name = store.saveImageData(data),
                                  let i = store.drafts.firstIndex(where: { $0.id == target }) else { return }
                            store.drafts[i].backgroundImageName = name
                            store.drafts[i].bgScale = 1
                            store.drafts[i].bgOffsetX = 0
                            store.drafts[i].bgOffsetY = 0
                            bgPick = nil
                            // 导入后直接打开定位面板，方便马上调位置
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                showBgAdjust = true
                            }
                        }
                    }

                    if currentPageBinding.wrappedValue.backgroundImageName != nil {
                        Button {
                            Haptics.tap()
                            dismissKeyboard()
                            showBgAdjust = true
                        } label: {
                            Label("调位置", systemImage: "crop")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                                .foregroundStyle(Color.ink(0.95))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("调整背景图位置")
                    }
                }
                .padding(.leading, 16).padding(.top, safeTop + 8)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.uiHidden)
        .sheet(isPresented: $showStyle) {
            StyleSheet(page: currentPageBinding)
                .environmentObject(store)
        }
        .sheet(isPresented: $showBgAdjust) {
            BackgroundAdjustSheet(page: currentPageBinding)
                .environmentObject(store)
        }
        .confirmationDialog("删除整个页面？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                dismissKeyboard()
                editing = false
                pendingEdit = false
                let next = store.deleteDraft(id: curID)
                withAnimation(.easeInOut(duration: 0.3)) { pos = next }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后 6 秒内可以撤销")
        }
        .onChange(of: pos) { old, p in
            if let p { store.currentID = p }
            if old != nil && old != p { Haptics.select() }
            editing = pendingEdit
            pendingEdit = false
        }
        .onChange(of: store.currentID) { _, id in
            // follows undo / import so the scroll position stays in sync
            if let id, id != pos { pos = id }
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeTop = insets?.top ?? 50
            if pos == nil { pos = store.currentID }
        }
    }

    private func circleIcon(_ name: String, weight: Font.Weight = .bold, dim: Bool = false, tint: Color? = nil) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: weight))
            .frame(width: 42, height: 42)
            .background(.ultraThinMaterial, in: Circle())
            .foregroundStyle(tint ?? Color.ink(dim ? 0.6 : 1.0))
    }

    // 按钮间距 24pt，每个 42pt 触控区，不再互相挤压
    private var toolbarButtons: some View {
        VStack(alignment: .trailing, spacing: 24) {
            // 新建：在最上方新增一页并直接进入编辑，最多保留最近 3 页
            Button {
                Haptics.tap()
                dismissKeyboard()
                editing = false
                pendingEdit = true
                let id = store.startNewDraft()
                if store.droppedDraft != nil {
                    store.droppedDraft = nil
                    toast("只保留最近 3 页，最早一页已移除")
                }
                withAnimation(.easeInOut(duration: 0.3)) { pos = id }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if pendingEdit { pendingEdit = false; editing = true }
                }
            } label: { circleIcon("plus") }
            .buttonStyle(.plain)
            .accessibilityLabel("新建页面")

            Button {
                Haptics.tap()
                hideUI()
            } label: { circleIcon("eye.slash", weight: .medium, dim: true) }
            .buttonStyle(.plain)
            .accessibilityLabel("隐藏界面")

            // 保存到相册（与隐藏UI后的画面一致，不含时间）
            Button {
                dismissKeyboard()
                guard let p = store.drafts.first(where: { $0.id == curID }) else { return }
                store.saveToAlbum(p, topFactor: 0.38) { ok in
                    if ok { Haptics.success() }
                    toast(ok ? "已保存到相册 ✓" : "保存失败，请允许添加照片权限")
                }
            } label: { circleIcon("square.and.arrow.down", weight: .medium) }
            .buttonStyle(.plain)
            .accessibilityLabel("保存到相册")

            // 删除整个页面
            Button {
                Haptics.tap()
                dismissKeyboard()
                confirmDelete = true
            } label: { circleIcon("trash", weight: .medium, tint: Color(red: 1.0, green: 0.4, blue: 0.4)) }
            .buttonStyle(.plain)
            .accessibilityLabel("删除页面")

            // 排版 / 遮罩强度
            Button {
                Haptics.tap()
                dismissKeyboard()
                showStyle = true
            } label: { circleIcon("slider.horizontal.3", weight: .medium, dim: true) }
            .buttonStyle(.plain)
            .accessibilityLabel("样式设置")

            if editing {
                Button {
                    Haptics.success()
                    dismissKeyboard()
                    store.saveToNavi(id: curID)
                    toast("已保存到 NAVI ✓")
                } label: {
                    Text("保存到NAVI")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.ink(0.9), in: Capsule())
                        .foregroundStyle(Color.paper)
                }
                .accessibilityLabel("保存到 NAVI")

                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    withAnimation(.easeInOut(duration: 0.2)) { editing = false }
                } label: {
                    Text("退出编辑")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(Color(red: 1.0, green: 0.4, blue: 0.4))
                }
                .accessibilityLabel("退出编辑")
            } else {
                Button {
                    Haptics.tap()
                    withAnimation(.easeInOut(duration: 0.2)) { editing = true }
                } label: {
                    Text("编辑")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(Color.ink(0.95))
                }
                .accessibilityLabel("进入编辑")
            }
        }
    }
}

// MARK: - StyleSheet

struct StyleSheet: View {
    @Binding var page: JournalPage
    @Environment(\.dismiss) private var dismiss
    @AppStorage("studio.appearance") private var appearance = "dark"
    @State private var showBgAdjust = false

    private var alignmentBinding: Binding<String> {
        Binding(
            get: { page.quoteAlignment },
            set: { page.quoteAlignment = $0; Haptics.select() }
        )
    }

    private func sliderRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, shown: (Double) -> String) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.subheadline)
            Slider(value: value, in: range)
                .accessibilityLabel(label)
            Text(shown(value.wrappedValue))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("背景图") {
                    Button {
                        Haptics.tap()
                        showBgAdjust = true
                    } label: {
                        Label("调整位置与缩放", systemImage: "crop")
                    }
                    .disabled(page.backgroundImageName == nil)

                    if page.backgroundImageName != nil {
                        sliderRow("缩放", value: $page.bgScale, range: 1 ... 4) { String(format: "%.2f×", max(1, $0)) }
                        Button("复位位置") {
                            page.bgScale = 1
                            page.bgOffsetX = 0
                            page.bgOffsetY = 0
                            Haptics.tap()
                        }
                        .font(.subheadline)
                    } else {
                        Text("先在编辑态用左上角的「换背景」导入一张图")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("背景遮罩") {
                    sliderRow("强度", value: $page.overlayOpacity, range: 0...1.4) { "\(Int($0 * 100))%" }
                    sliderRow("顶部", value: $page.maskTop, range: 0...2) { "\(Int($0 * 100))%" }
                    sliderRow("底部", value: $page.maskBottom, range: 0...2) { "\(Int($0 * 100))%" }
                }

                Section("引言排版") {
                    Picker("字体", selection: $page.quoteFontKey) {
                        Text("衬线").tag("serif")
                        Text("无衬线").tag("sans")
                        Text("圆体").tag("rounded")
                        Text("等宽").tag("mono")
                    }
                    .pickerStyle(.segmented)

                    sliderRow("字号", value: $page.quoteSize, range: 12...30) { "\(Int($0))" }

                    Picker("对齐", selection: alignmentBinding) {
                        Text("左").tag("leading")
                        Text("中").tag("center")
                        Text("右").tag("trailing")
                    }
                    .pickerStyle(.segmented)
                }

                Section("外观") {
                    Picker("模式", selection: $appearance) {
                        Text("深色").tag("dark")
                        Text("浅色").tag("light")
                        Text("跟随系统").tag("system")
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("外观模式")
                }

                Section("预览") {
                    Text(page.openingQuote)
                        .font(page.quoteFont)
                        .multilineTextAlignment(page.quoteTextAlignment)
                        .frame(maxWidth: .infinity, alignment: page.quoteFrameAlignment)
                        .padding(.vertical, 6)
                }
            }
            .navigationTitle("样式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $showBgAdjust) {
            BackgroundAdjustSheet(page: $page)
        }
    }
}

// MARK: - EntryBlock

struct EntryBlock: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.pageLight) private var pageLight
    @Binding var page: JournalPage
    let entryID: UUID
    let editing: Bool
    let width: CGFloat
    var onFocusQuote: () -> Void = {}
    @State private var newPics: [PhotosPickerItem] = []
    @State private var cropName: String? = nil
    @State private var hoverImageEnd = false
    @FocusState private var quoteFocused: Bool

    private func ink(_ alpha: Double) -> Color {
        pageLight ? Color.black.opacity(alpha) : Color.white.opacity(alpha)
    }

    private var idx: Int? { page.entries.firstIndex { $0.id == entryID } }

    /// 裁剪面板永远从原图开始，之前裁过的可以重新框
    private var cropSourceName: String {
        guard let n = cropName else { return "" }
        return store.rootImageName(of: n)
    }

    /// 页面上这块图的真实比例：虚线框按它显示，几行几张都算得出来
    private var displayAspect: Double {
        let n = max(1, page.entries.first(where: { $0.id == entryID })?.imageNames.count ?? 1)
        let tileW: CGFloat = n == 1 ? width : (n == 2 ? (width - 2) / 2 : (width - 4) / 3)
        return max(0.2, Double(tileW / 160))
    }

    private func field(_ kp: WritableKeyPath<ArtworkEntry, String>) -> Binding<String> {
        Binding(
            get: { page.entries.first(where: { $0.id == entryID })?[keyPath: kp] ?? "" },
            set: { v in
                if let c = page.entries.firstIndex(where: { $0.id == entryID }) {
                    page.entries[c][keyPath: kp] = v
                }
            }
        )
    }

    var body: some View {
        if let i = idx { entryContent(i: i) }
    }

    private func deleteEntry(at i: Int) {
        guard i < page.entries.count else { return }
        let removed = page.entries[i]
        page.entries.remove(at: i)
        let binding = $page
        store.registerUndo("已删除条目", imageNames: removed.imageNames) {
            var p = binding.wrappedValue
            p.entries.insert(removed, at: min(i, p.entries.count))
            binding.wrappedValue = p
        }
    }

    private func moveImage(_ src: String, to dst: String) {
        guard let i = page.entries.firstIndex(where: { $0.id == entryID }) else { return }
        var names = page.entries[i].imageNames
        guard let s = names.firstIndex(of: src), let d = names.firstIndex(of: dst), s != d else { return }
        let moved = names.remove(at: s)
        names.insert(moved, at: d)
        page.entries[i].imageNames = names
        Haptics.select()
    }

    /// 拖到这一条的末尾（最后一格之后）
    private func moveImageToEnd(_ src: String) -> Bool {
        guard let i = page.entries.firstIndex(where: { $0.id == entryID }) else { return false }
        var names = page.entries[i].imageNames
        guard let s = names.firstIndex(of: src), s != names.count - 1 else { return false }
        let moved = names.remove(at: s)
        names.append(moved)
        page.entries[i].imageNames = names
        Haptics.select()
        return true
    }

    private func removeImage(_ name: String) {
        guard let i = page.entries.firstIndex(where: { $0.id == entryID }) else { return }
        page.entries[i].imageNames.removeAll { $0 == name }
        Haptics.tap()
    }

    /// 裁剪后写成新图，替换原来的那张（原图仍保留，可再次回到原图重裁）
    private func applyCrop(_ img: UIImage, of name: String?) {
        defer { cropName = nil }
        guard let name,
              let data = img.jpegData(compressionQuality: 0.92),
              let newName = store.saveImageData(data),
              let i = page.entries.firstIndex(where: { $0.id == entryID }),
              let k = page.entries[i].imageNames.firstIndex(of: name) else { return }
        store.registerCrop(newName, from: name)
        page.entries[i].imageNames[k] = newName
        Haptics.success()
    }

    // 编辑态：缩略图可删除、可拖动排序、可拖到末尾、可继续添加（不限张数）
    private var editImageBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(page.entries.first(where: { $0.id == entryID })?.imageNames ?? [], id: \.self) { name in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let img = store.thumb(named: name, side: 66) {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Color.ink(0.06)
                            }
                        }
                        .frame(width: 66, height: 66)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        Button {
                            removeImage(name)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white, .black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .padding(3)
                        .accessibilityLabel("删除图片")
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contextMenu {
                        Button {
                            Haptics.tap()
                            cropName = name
                        } label: {
                            Label("选择显示区域", systemImage: "crop")
                        }
                        Button(role: .destructive) {
                            removeImage(name)
                        } label: {
                            Label("删除这张图", systemImage: "trash")
                        }
                    }
                    .draggable(name)
                    .dropDestination(for: String.self) { items, _ in
                        guard let src = items.first else { return false }
                        moveImage(src, to: name)
                        return true
                    }
                }

                // 拖到这里的图片会排到最后
                Color.clear
                    .frame(width: 24, height: 66)
                    .overlay(alignment: .leading) {
                        if hoverImageEnd {
                            Capsule()
                                .fill(Color.yellow.opacity(0.9))
                                .frame(width: 2, height: 66)
                        }
                    }
                    .dropDestination(for: String.self) { items, _ in
                        guard let src = items.first else { return false }
                        return moveImageToEnd(src)
                    } isTargeted: { targeted in
                        withAnimation(.easeInOut(duration: 0.12)) { hoverImageEnd = targeted }
                    }

                PhotosPicker(selection: $newPics, matching: .images) {
                    Label("添加", systemImage: "photo.badge.plus")
                        .font(.caption)
                        .foregroundStyle(ink(0.45))
                        .frame(width: 66, height: 66)
                        .background(ink(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .accessibilityLabel("添加图片")
            }
            .padding(.horizontal, 20)
        }
        .onChange(of: newPics) { _, items in
            Task {
                for item in items {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let name = store.saveImageData(data),
                          let cur = page.entries.firstIndex(where: { $0.id == entryID })
                    else { continue }
                    page.entries[cur].imageNames.append(name)
                }
                newPics = []
            }
        }
    }

    @ViewBuilder
    private func entryContent(i: Int) -> some View {
        let e = page.entries[i]
        VStack(alignment: .leading, spacing: 10) {
            // 编辑时长按大图：直接调整这张图的显示区域
            FixedImageStrip(
                names: e.imageNames,
                stripHeight: 160,
                containerWidth: width,
                onCrop: editing ? { name in cropName = name } : nil,
                onMove: editing ? { source, target in moveImage(source, to: target) } : nil,
                onMoveToEnd: editing ? { source in moveImageToEnd(source) } : nil
            )

            if editing {
                editImageBar
            }

            if !e.category.isEmpty || editing {
                Group {
                    if editing {
                        TextField("O_O", text: field(\.category))
                            .multilineTextAlignment(.center).foregroundStyle(Color(hex: page.textColorHex)).tint(Color(hex: page.textColorHex))
                    } else {
                        Text(e.category).foregroundStyle(Color(hex: page.textColorHex))
                    }
                }
                .font(.system(size: 14, weight: .light))
                .frame(width: width)
            }

            if !e.quote.isEmpty || editing {
                // 竖线贴在文字外框上，高度跟文字走，不随容器被拉长
                Group {
                    if editing {
                        TextField("条目引言", text: field(\.quote), axis: .vertical)
                            .focused($quoteFocused)
                            .font(page.quoteFont)
                            .multilineTextAlignment(page.quoteTextAlignment)
                            .foregroundStyle(Color(hex: page.textColorHex)).tint(Color(hex: page.textColorHex))
                    } else {
                        Text(e.quote)
                            .font(page.quoteFont)
                            .multilineTextAlignment(page.quoteTextAlignment)
                            .foregroundStyle(Color(hex: page.textColorHex))
                    }
                }
                .frame(maxWidth: .infinity, alignment: page.quoteFrameAlignment)
                .padding(.leading, page.hasQuoteBar && page.quoteAlignment == "leading" ? 14 : 0)
                .padding(.trailing, page.hasQuoteBar && page.quoteAlignment == "trailing" ? 14 : 0)
                .overlay(alignment: page.quoteBarAlignment) {
                    if page.hasQuoteBar {
                        Rectangle().fill(ink(0.3)).frame(width: 2)
                    }
                }
                .padding(.horizontal, 20)
            }

            if editing {
                Button(role: .destructive) {
                    deleteEntry(at: i)
                } label: {
                    Label("删除此条目", systemImage: "trash")
                        .font(.caption).foregroundStyle(.red.opacity(0.55))
                }
                .padding(.horizontal, 20)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.top, 18)
        .sheet(isPresented: Binding(
            get: { cropName != nil },
            set: { if !$0 { cropName = nil } }
        )) {
            ImageCropSheet(imageName: cropSourceName, displayAspect: displayAspect) { img in
                applyCrop(img, of: cropName)
            }
            .environmentObject(store)
        }
        .onChange(of: quoteFocused) { _, f in
            if f {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { onFocusQuote() }
            }
        }
        .onChange(of: e.quote) { _, _ in
            if quoteFocused { onFocusQuote() }
        }
    }
}

// MARK: - NAVIView

enum NaviSortMode {
    case date, favorites
}

struct NAVIView: View {
    @EnvironmentObject var store: JournalStore
    @State private var sortMode: NaviSortMode = .date
    @State private var dateAscending = false   // false = 降序（新→旧），true = 升序（旧→新）
    @State private var selectedPage: JournalPage? = nil
    @State private var shareItem: ShareItem? = nil
    @State private var safeTop: CGFloat = 50
    @State private var searchText = ""
    @State private var tagFilter: String? = nil
    @State private var showTags = false
    @ScaledMetric(relativeTo: .title) private var naviTitleSize: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var searchFontSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) private var chipFontSize: CGFloat = 11

    private var sortedPages: [JournalPage] {
        let base: [JournalPage]
        switch sortMode {
        case .date:
            base = store.saved.sorted {
                dateAscending ? $0.savedAt < $1.savedAt : $0.savedAt > $1.savedAt
            }
        case .favorites:
            base = store.saved.filter { $0.isFavorited }.sorted { $0.savedAt > $1.savedAt }
        }
        let searched = base.filter { $0.matches(searchText) }
        guard let tag = tagFilter else { return searched }
        return searched.filter { $0.tags.contains(tag) }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12)).foregroundStyle(Color.ink(0.4))
            TextField("搜索标题、引言、条目、标签", text: $searchText)
                .font(.system(size: searchFontSize))
                .foregroundStyle(Color.ink(0.9))
                .tint(Color.ink(0.9))
                .submitLabel(.search)
                .accessibilityLabel("搜索内容")
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14)).foregroundStyle(Color.ink(0.4))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.ink(0.08), in: Capsule())
        .padding(.horizontal, 16)
    }

    private func tagChip(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Text(label)
            .font(.system(size: chipFontSize, weight: .semibold))
            .foregroundStyle(active ? Color.paper : Color.ink(0.55))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background {
                if active {
                    Capsule().fill(Color.ink(0.85))
                } else {
                    Capsule().fill(Color.ink(0.08))
                }
            }
            .contentShape(Capsule())
            .onTapGesture {
                Haptics.select()
                withAnimation(.easeInOut(duration: 0.2)) { action() }
            }
    }

    @ViewBuilder
    private var tagFilterBar: some View {
        let tags = store.allTags
        if !tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    tagChip("全部", active: tagFilter == nil) { tagFilter = nil }
                    ForEach(tags, id: \.self) { t in
                        tagChip("#\(t)", active: tagFilter == t) {
                            tagFilter = (tagFilter == t) ? nil : t
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                // 懒加载：长列表不再一次性创建所有卡片
                LazyVStack(alignment: .leading, spacing: 18) {
                    Color.clear.frame(height: safeTop + 56)

                    searchField

                    tagFilterBar

                    if sortedPages.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: isSearching ? "magnifyingglass" : (sortMode == .favorites ? "star" : (tagFilter != nil ? "tag" : "bookmark")))
                                .font(.system(size: 26)).foregroundStyle(Color.ink(0.2))
                            Text(emptyHint)
                                .font(.caption).multilineTextAlignment(.center).foregroundStyle(Color.ink(0.3))
                        }
                        .frame(maxWidth: .infinity).padding(.top, 50)
                    } else {
                        ForEach(sortedPages) { page in
                            PageCard(page: page, onTap: { dismissKeyboard(); selectedPage = page }, onShare: { sharePage(page) })
                        }
                    }
                    Color.clear.frame(height: 100)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .ignoresSafeArea(edges: .top)

            HStack(alignment: .center, spacing: 10) {
                Text("NAVI")
                    .font(.system(size: naviTitleSize, weight: .bold)).foregroundStyle(Color.ink(0.9))
                Spacer()
                sortControl
            }
            .padding(.horizontal, 20)
            .padding(.top, safeTop + 8)
            .padding(.bottom, 10)
            .background(
                LinearGradient(
                    colors: [Color.paper.opacity(0.92), Color.paper.opacity(0)],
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
        .fullScreenCover(item: $selectedPage) { page in
            PageDetailView(pageID: page.id).environmentObject(store)
        }
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.image])
        }
        .sheet(isPresented: $showTags) {
            TagsBrowserView(initialTag: tagFilter).environmentObject(store)
        }
    }

    private var emptyHint: String {
        if isSearching { return "没有匹配的内容" }
        if let t = tagFilter { return "「#\(t)」下还没有内容" }
        if sortMode == .favorites { return "还没有星标内容" }
        return "在 IHOR 创作后，点「保存到NAVI」"
    }

    private func sharePage(_ page: JournalPage) {
        if let img = store.renderImage(page, topFactor: 0.36) {
            shareItem = ShareItem(image: img)
        }
    }

    private var sortControl: some View {
        HStack(spacing: 3) {
            dateBtn
            favBtn
            tagBrowseBtn
        }
        .padding(3)
        .background(Color.ink(0.08), in: Capsule())
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: sortMode)
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: showTags)
    }

    // 三个入口共用同一枚液态玻璃选中态，使用 matched geometry 平滑移动。
    @Namespace private var naviControlPill

    private func controlLabel(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.system(size: chipFontSize, weight: .semibold))
            .foregroundStyle(selected ? Color.ink(0.95) : Color.ink(0.5))
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.clear)
                        .glassCapsule()
                        .matchedGeometryEffect(id: "naviControlPill", in: naviControlPill)
                }
            }
            .contentShape(Capsule())
    }

    // 日期：选中时再点一次切换降序 / 升序
    private var dateBtn: some View {
        let on = sortMode == .date && !showTags
        return HStack(spacing: 3) {
            Text("日期")
                .font(.system(size: chipFontSize, weight: .semibold))
            if on {
                Image(systemName: dateAscending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 9, weight: .bold))
            }
        }
        .foregroundStyle(on ? Color.ink(0.95) : Color.ink(0.5))
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background {
            if on {
                Capsule().fill(Color.clear).glassCapsule()
                    .matchedGeometryEffect(id: "naviControlPill", in: naviControlPill)
            }
        }
        .contentShape(Capsule())
        .onTapGesture {
            Haptics.select()
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                showTags = false
                if sortMode == .date { dateAscending.toggle() } else { sortMode = .date }
            }
        }
        .accessibilityLabel("按日期排序")
    }

    private var favBtn: some View {
        let on = sortMode == .favorites && !showTags
        return Text("收藏")
            .font(.system(size: chipFontSize, weight: .semibold))
            .foregroundStyle(on ? Color.ink(0.95) : Color.ink(0.5))
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background {
                if on {
                    Capsule().fill(Color.clear).glassCapsule()
                        .matchedGeometryEffect(id: "naviControlPill", in: naviControlPill)
                }
            }
            .contentShape(Capsule())
            .onTapGesture {
                Haptics.select()
                withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                    showTags = false
                    sortMode = .favorites
                }
            }
            .accessibilityLabel("只看收藏")
    }

    private var tagBrowseBtn: some View {
        Text("标签")
            .font(.system(size: chipFontSize, weight: .semibold))
            .foregroundStyle(showTags ? Color.ink(0.95) : Color.ink(0.5))
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background {
                if showTags {
                    Capsule().fill(Color.clear).glassCapsule()
                        .matchedGeometryEffect(id: "naviControlPill", in: naviControlPill)
                }
            }
            .contentShape(Capsule())
            .onTapGesture {
                Haptics.tap()
                withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                    showTags = true
                }
            }
            .accessibilityLabel("按标签浏览")
    }
}

// MARK: - PageCard

struct PageCard: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage
    let onTap: () -> Void
    var onShare: () -> Void = {}
    @AppStorage("studio.navi.background") private var naviShowsBackground = true
    @ScaledMetric(relativeTo: .headline) private var cardTitleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var cardQuoteSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var cardSmallSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var cardTinySize: CGFloat = 9
    @State private var dx: CGFloat = 0
    @State private var showLongImage = false

    private var cardW: CGFloat { sw - 32 }

    var body: some View {
        ZStack {
            // 滑动时露出来的动作提示
            HStack(spacing: 0) {
                Image(systemName: page.isFavorited ? "star.slash" : "star.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.yellow.opacity(0.9))
                    .opacity(dx > 8 ? 1 : 0)
                Spacer()
                Image(systemName: "trash.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.red.opacity(0.8))
                    .opacity(dx < -8 ? 1 : 0)
            }
            .padding(.horizontal, 32)

            cardBody
                .offset(x: dx)
                .simultaneousGesture(swipeGesture)
                .contextMenu { cardMenu }
        }
        .padding(.horizontal, 16)
        .sheet(isPresented: $showLongImage) {
            LongImageSheet(page: page).environmentObject(store)
        }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                heroBlock
                openingQuoteBlock
                tagsRow
                ForEach(page.entries) { entry in
                    savedEntry(entry)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { onTap() }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(page.title)，\(minuteFmt.string(from: page.savedAt))")
            .accessibilityHint("打开详情")

            footerBlock
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(Color.paperElevated.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: 滑动手势：右滑收藏，左滑删除

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) * 1.2 else { return }
                dx = v.translation.width
            }
            .onEnded { v in
                let horizontal = abs(v.translation.width) > abs(v.translation.height) * 1.2
                if horizontal && v.translation.width > 78 {
                    Haptics.select()
                    withAnimation(.easeInOut(duration: 0.2)) { store.toggleFavorite(id: page.id) }
                } else if horizontal && v.translation.width < -78 {
                    Haptics.tap()
                    withAnimation(.easeInOut(duration: 0.25)) { store.deleteSaved(id: page.id) }
                }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { dx = 0 }
            }
    }

    // MARK: 长按菜单

    @ViewBuilder
    private var cardMenu: some View {
        Button {
            UIPasteboard.general.string = plainText
            Haptics.success()
        } label: {
            Label("复制文字", systemImage: "doc.on.doc")
        }
        Button {
            onShare()
        } label: {
            Label("分享这一页图片", systemImage: "square.and.arrow.up")
        }
        Button {
            showLongImage = true
        } label: {
            Label("导出长图", systemImage: "photo.on.rectangle")
        }
        Button {
            makeTemplate()
        } label: {
            Label("存为模板（IHOR 新页）", systemImage: "plus.square.on.square")
        }
        Button {
            Haptics.select()
            store.toggleFavorite(id: page.id)
        } label: {
            Label(page.isFavorited ? "取消收藏" : "收藏", systemImage: page.isFavorited ? "star.slash" : "star")
        }
        Button(role: .destructive) {
            Haptics.tap()
            store.deleteSaved(id: page.id)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private var plainText: String {
        var parts: [String] = []
        if !page.title.isEmpty { parts.append(page.title) }
        if !page.openingQuote.isEmpty { parts.append(page.openingQuote) }
        for e in page.entries {
            if !e.category.isEmpty { parts.append(e.category) }
            if !e.quote.isEmpty { parts.append(e.quote) }
        }
        if !page.tags.isEmpty { parts.append(page.tags.map { "#" + $0 }.joined(separator: " ")) }
        parts.append(minuteFmt.string(from: page.savedAt))
        return parts.joined(separator: "\n")
    }

    /// 用这一页的样式开一张新的 IHOR 空页（不透传正文和图片）
    private func makeTemplate() {
        Haptics.success()
        let id = store.startNewDraft()
        guard let i = store.drafts.firstIndex(where: { $0.id == id }) else { return }
        var blank = store.drafts[i]
        blank.quoteFontKey = page.quoteFontKey
        blank.quoteSize = page.quoteSize
        blank.quoteAlignment = page.quoteAlignment
        blank.hasQuoteBar = page.hasQuoteBar
        blank.overlayOpacity = page.overlayOpacity
        blank.maskTop = page.maskTop
        blank.maskBottom = page.maskBottom
        blank.entries = [ArtworkEntry()]
        store.drafts[i] = blank
    }

    /// 卡片顶图：开着开关就显示这一页的背景图；关掉就退回到这一页条目的第一张图
    private var heroImageName: String? {
        if naviShowsBackground, let n = page.backgroundImageName { return n }
        for e in page.entries {
            if let n = e.imageNames.first { return n }
        }
        return nil
    }

    private var isPageBackgroundImage: Bool {
        naviShowsBackground && page.backgroundImageName != nil && heroImageName == page.backgroundImageName
    }

    // 卡片顶部：有图就铺满图，标题压在下方渐变上；一张图都没有就退成文字头部
    @ViewBuilder
    private var heroBlock: some View {
        if let name = heroImageName,
           let img = store.thumb(named: name, side: 480) ?? store.uiImage(named: name) {
            ZStack(alignment: .bottomLeading) {
                PageBackgroundImage(
                    image: img,
                    scale: isPageBackgroundImage ? page.backgroundScaleValue : 1,
                    offset: isPageBackgroundImage ? page.backgroundOffsetValue : .zero
                )
                .frame(width: cardW, height: 156)
                .clipped()

                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.42),
                        .init(color: .black.opacity(0.5), location: 0.72),
                        .init(color: .black.opacity(0.88), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(width: cardW, height: 156)

                heroTitle
            }
            .frame(width: cardW, height: 156)
            .clipped()
        } else if page.backgroundImageName != nil && naviShowsBackground {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color(white: 0.24), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                    .frame(width: cardW, height: 156)
                heroTitle
            }
            .frame(width: cardW, height: 156)
            .clipped()
        } else {
            // 没有任何图：直接用标题当头部，卡片里不会再出现一块空的深色方块
            HStack(spacing: 6) {
                Text(page.title)
                    .font(.system(size: cardTitleSize, weight: .bold))
                    .foregroundStyle(Color.ink(0.9))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 2)
        }
    }

    private var heroTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(page.title)
                .font(.system(size: cardTitleSize, weight: .bold))
                .foregroundStyle(.white).lineLimit(1)
            Text("•").font(.caption2).foregroundStyle(.white.opacity(0.4))
        }
        .padding(12)
    }

    private var openingQuoteBlock: some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(Color.ink(0.25)).frame(width: 2)
            Text(page.openingQuote)
                .font(.system(size: cardQuoteSize, design: .serif).italic())
                .foregroundStyle(Color.ink(0.6)).lineLimit(2)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder
    private var tagsRow: some View {
        if !page.tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(page.tags, id: \.self) { t in
                        Text("#\(t)")
                            .font(.system(size: cardTinySize, weight: .medium))
                            .foregroundStyle(Color.ink(0.5))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color.ink(0.08), in: Capsule())
                    }
                }
                .padding(.horizontal, 12)
            }
            .allowsHitTesting(false)
            .padding(.bottom, 6)
        }
    }

    private var footerBlock: some View {
        HStack(spacing: 0) {
            Text(minuteFmt.string(from: page.savedAt))
                .font(.system(size: cardSmallSize)).foregroundStyle(Color.ink(0.3))
                .padding(.leading, 12)
            Spacer()
            Button {
                Haptics.tap()
                onShare()
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.ink(0.45))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("分享")

            Button {
                Haptics.select()
                store.toggleFavorite(id: page.id)
            } label: {
                Image(systemName: page.isFavorited ? "star.fill" : "star")
                    .font(.system(size: 15))
                    .foregroundStyle(page.isFavorited ? Color.yellow : Color.ink(0.35))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(page.isFavorited ? "取消收藏" : "收藏")

            Button {
                Haptics.tap()
                withAnimation { store.deleteSaved(id: page.id) }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundStyle(.red.opacity(0.4))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除")
        }
        .frame(height: 44)
    }

    // 卡片上不再显示条目的图片缩略图，只留文字；看图片请进详情
    @ViewBuilder
    private func savedEntry(_ entry: ArtworkEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !entry.category.isEmpty {
                Text(entry.category)
                    .font(.system(size: cardSmallSize, weight: .light))
                    .foregroundStyle(Color.ink(0.45))
                    .frame(maxWidth: .infinity)
            }
            if !entry.quote.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle().fill(Color.ink(0.25)).frame(width: 2)
                    Text(entry.quote)
                        .font(.system(size: cardQuoteSize, design: .serif).italic())
                        .foregroundStyle(Color.ink(0.6)).lineLimit(2)
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6)
    }
}

// MARK: - PageDetailView

struct PageDetailView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage("studio.appearance") private var appearance = "dark"
    let pageID: UUID
    @State private var editing = false
    @State private var hidden = false
    @State private var bgPick: PhotosPickerItem?
    @State private var safeTop: CGFloat = 50
    @State private var showToast = false
    @State private var toastText = ""
    @State private var toastToken = 0
    @State private var shareItem: ShareItem? = nil
    @State private var pdfFile: ShareFile? = nil
    @State private var showStyle = false
    @State private var showHiddenHint = false
    @State private var showBgAdjust = false
    @State private var showLongImage = false

    private var pageLight: Bool {
        AppTheme.isLight(appearance: appearance, scheme: systemScheme)
    }

    private var page: JournalPage? { store.saved.first { $0.id == pageID } }

    private var pageBinding: Binding<JournalPage> {
        Binding(
            get: { store.saved.first(where: { $0.id == pageID }) ?? JournalPage() },
            set: { n in
                if let i = store.saved.firstIndex(where: { $0.id == pageID }) { store.saved[i] = n }
            }
        )
    }

    private func toast(_ text: String) {
        toastText = text
        toastToken += 1
        let token = toastToken
        withAnimation { showToast = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            guard token == toastToken else { return }
            withAnimation { showToast = false }
        }
    }

    private func hideUI() {
        dismissKeyboard()
        editing = false
        withAnimation(.easeInOut(duration: 0.25)) { hidden = true }
        if !UserDefaults.standard.bool(forKey: "hint-double-tap") {
            UserDefaults.standard.set(true, forKey: "hint-double-tap")
            withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                withAnimation(.easeInOut(duration: 0.3)) { showHiddenHint = false }
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack(alignment: .topLeading) {
                background(w: w, h: h)

                LinearGradient(
                    stops: page?.maskGradientStops(light: pageLight) ?? maskStops(1.0, light: pageLight),
                    startPoint: .top, endPoint: .bottom
                )
                .frame(width: w, height: h)
                .allowsHitTesting(false)

                ScrollView(showsIndicators: false) {
                    PageContent(page: pageBinding, editing: editing, width: w, topInset: h * 0.36, showDate: true)
                        .contentShape(Rectangle())
                }
                .scrollDismissesKeyboard(.interactively)
                .frame(width: w, height: h)
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        if hidden { withAnimation(.easeInOut(duration: 0.25)) { hidden = false } }
                    }
                )

                // 左滑退出：从屏幕左边缘往右拖即可返回
                if !hidden && !editing {
                    HStack {
                        Rectangle()
                            .fill(Color.clear)
                            .frame(width: 26)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 12, coordinateSpace: .global)
                                    .onEnded { v in
                                        if v.translation.width > 70 && abs(v.translation.height) < 90 {
                                            Haptics.tap()
                                            dismiss()
                                        }
                                    }
                            )
                        Spacer()
                    }
                    .frame(width: w, height: h)
                }

                if !hidden {
                    topBar(w: w)
                        .transition(.opacity)
                }

                if hidden && showHiddenHint {
                    Text("双击屏幕恢复界面")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.ink(0.65))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .frame(width: w, height: h)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }

                VStack {
                    Spacer()
                    Text(toastText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.ink(0.95))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 60)
                }
                .frame(width: w, height: h)
                .opacity(showToast ? 1 : 0)
                .animation(.easeInOut(duration: 0.3), value: showToast)
                .allowsHitTesting(false)

                UndoBanner(bottom: 100)
                    .frame(width: w, height: h)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .environment(\.pageLight, pageLight)
        .background(pageLight ? Color.white : Color.black)
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.image])
        }
        .sheet(item: $pdfFile) { file in
            ActivityView(items: [file.url])
        }
        .sheet(isPresented: $showStyle) {
            StyleSheet(page: pageBinding)
                .environmentObject(store)
        }
        .sheet(isPresented: $showBgAdjust) {
            BackgroundAdjustSheet(page: pageBinding)
                .environmentObject(store)
        }
        .sheet(isPresented: $showLongImage) {
            if let p = page {
                LongImageSheet(page: p).environmentObject(store)
            }
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeTop = insets?.top ?? 50
        }
    }

    @ViewBuilder
    private func background(w: CGFloat, h: CGFloat) -> some View {
        if let img = store.uiImage(named: page?.backgroundImageName) {
            PageBackgroundImage(
                image: img,
                scale: page?.backgroundScaleValue ?? 1,
                offset: page?.backgroundOffsetValue ?? .zero
            )
            .frame(width: w, height: h)
            .allowsHitTesting(false)
        } else {
            (pageLight ? Color(white: 0.97) : Color(white: 0.08))
                .frame(width: w, height: h)
        }
    }

    private func circleIcon(_ name: String, dim: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .medium))
            .frame(width: 42, height: 42)
            .background(.ultraThinMaterial, in: Circle())
            .foregroundStyle(Color.ink(dim ? 0.6 : 1.0))
    }

    private func topBar(w: CGFloat) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 20) {
                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .background(.ultraThinMaterial, in: Circle())
                        .foregroundStyle(Color.ink(1.0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")

                if editing {
                    PhotosPicker(selection: $bgPick, matching: .images) {
                        Label("换背景", systemImage: "photo.badge.plus")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(Color.ink(0.95))
                    }
                    .accessibilityLabel("更换背景图片")
                    .onChange(of: bgPick) { _, item in
                        Task {
                            guard let item,
                                  let data = try? await item.loadTransferable(type: Data.self),
                                  let name = store.saveImageData(data) else { return }
                            var p = pageBinding.wrappedValue
                            p.backgroundImageName = name
                            p.bgScale = 1
                            p.bgOffsetX = 0
                            p.bgOffsetY = 0
                            pageBinding.wrappedValue = p
                            bgPick = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                showBgAdjust = true
                            }
                        }
                    }

                    if page?.backgroundImageName != nil {
                        Button {
                            Haptics.tap()
                            dismissKeyboard()
                            showBgAdjust = true
                        } label: {
                            Label("调位置", systemImage: "crop")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                                .foregroundStyle(Color.ink(0.95))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("调整背景图位置")
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 20) {
                Button {
                    Haptics.tap()
                    hideUI()
                } label: { circleIcon("eye.slash", dim: true) }
                .buttonStyle(.plain)
                .accessibilityLabel("隐藏界面")

                Button {
                    dismissKeyboard()
                    guard let p = page else { return }
                    store.saveToAlbum(p, topFactor: 0.36) { ok in
                        if ok { Haptics.success() }
                        toast(ok ? "已保存到相册 ✓" : "保存失败，请允许添加照片权限")
                    }
                } label: { circleIcon("square.and.arrow.down") }
                .buttonStyle(.plain)
                .accessibilityLabel("保存到相册")

                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    guard let p = page, let img = store.renderImage(p, topFactor: 0.36) else {
                        toast("生成分享图片失败")
                        return
                    }
                    shareItem = ShareItem(image: img)
                } label: { circleIcon("square.and.arrow.up") }
                .buttonStyle(.plain)
                .accessibilityLabel("分享")

                // 单页导出 PDF：只导出当前这一页
                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    guard let p = page, let u = store.studioExportPagePDF(p) else {
                        toast("导出 PDF 失败")
                        return
                    }
                    pdfFile = ShareFile(url: u)
                } label: { circleIcon("doc.richtext", dim: true) }
                .buttonStyle(.plain)
                .accessibilityLabel("导出这一页 PDF")

                // 长图：3:4 / 9:16 / 自由，可加署名水印
                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    showLongImage = true
                } label: { circleIcon("photo.on.rectangle", dim: true) }
                .buttonStyle(.plain)
                .accessibilityLabel("导出长图")

                Button {
                    Haptics.tap()
                    dismissKeyboard()
                    showStyle = true
                } label: { circleIcon("slider.horizontal.3", dim: true) }
                .buttonStyle(.plain)
                .accessibilityLabel("样式设置")

                if editing {
                    Button {
                        Haptics.tap()
                        dismissKeyboard()
                        withAnimation(.easeInOut(duration: 0.2)) { editing = false }
                    } label: {
                        Text("退出编辑")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(Color(red: 1.0, green: 0.4, blue: 0.4))
                    }
                    .accessibilityLabel("退出编辑")
                } else {
                    Button {
                        Haptics.tap()
                        withAnimation(.easeInOut(duration: 0.2)) { editing = true }
                    } label: {
                        Text("编辑")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(Color.ink(0.95))
                    }
                    .accessibilityLabel("进入编辑")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, safeTop + 8)
        .frame(width: w)
    }
}
