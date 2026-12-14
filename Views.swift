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
            self.background(.ultraThinMaterial, in: Capsule())
        }
        #else
        self.background(.ultraThinMaterial, in: Capsule())
        #endif
    }
}

// MARK: - 缩略图（按需解码，滚出屏幕就释放）

struct Thumb: View {
    @EnvironmentObject var store: JournalStore
    let name: String?
    var side: CGFloat = 320
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let img = image {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                Rectangle().fill(Color(white: 0.16))
            }
        }
        .task(id: name) {
            let target = name
            let s = side
            let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let target else { return nil }
                return await MainActor.run { store.thumb(named: target, side: s) }
            }.value
            image = img
        }
    }
}

// MARK: - 固定尺寸图片（详情页背景、卡片大图）

struct FixedImage: View {
    @EnvironmentObject var store: JournalStore
    let name: String
    var side: CGFloat = 900
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let img = image {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Color(white: 0.16))
            }
        }
        .task(id: name + "-\(side)") {
            let target = name
            let s = side
            let mode = contentMode
            let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                _ = mode
                return await MainActor.run { store.thumb(named: target, side: s) }
            }.value
            image = img
        }
        .accessibilityHidden(true)
    }
}

// MARK: - NAVI 卡片

struct PageCard: View {
    @EnvironmentObject var store: JournalStore
    let page: JournalPage
    let onTap: () -> Void
    var onShare: () -> Void = {}

    private var cardW: CGFloat { sw - 32 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                titleBlock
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
        .background(alignment: .top) { cardBackground }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
    }

    /// 卡片整块铺上页面背景图加遮罩，和详情页看到的一致，没点进去也能看到背景
    private var cardBackground: some View {
        ZStack {
            if let name = page.backgroundImageName,
               let img = store.thumb(named: name, side: max(cardW, 320)) ?? store.uiImage(named: name) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(white: 0.12)
            }
            LinearGradient(stops: maskStops(page.overlayOpacity), startPoint: .top, endPoint: .bottom)
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(page.title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text("•")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
        )
    }

    private var openingQuoteBlock: some View {
        Group {
            if !page.openingQuote.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    Rectangle()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 1)
                    Text(page.openingQuote)
                        .font(.system(size: 11))
                        .italic()
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
    }

    private var tagsRow: some View {
        Group {
            if !page.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(page.tags, id: \.self) { t in
                        Text("#\(t)")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            }
        }
    }

    private func savedEntry(_ entry: JournalEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !entry.category.isEmpty {
                Text(entry.category)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
            if !entry.quote.isEmpty {
                Text(entry.quote)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(3)
            }
            if !entry.imageNames.isEmpty {
                ImageStrip(names: entry.imageNames, side: (cardW - 24 - 16) / 3)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footerBlock: some View {
        HStack(spacing: 14) {
            Text(minuteFmt.string(from: page.savedAt))
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.42))
            Spacer()
            Button { onShare() } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.55))
            .accessibilityLabel("分享这一页")

            Button { store.toggleFavorite(id: page.id) } label: {
                Image(systemName: page.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(page.isFavorite ? Color.yellow : Color.white.opacity(0.55))
            .accessibilityLabel(page.isFavorite ? "取消收藏" : "收藏")

            Button { store.moveToTrash(id: page.id) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.red.opacity(0.75))
            .accessibilityLabel("删除这一页")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.black.opacity(0.25))
    }
}

// MARK: - 卡片里的图片条

struct ImageStrip: View {
    @EnvironmentObject var store: JournalStore
    let names: [String]
    let side: CGFloat

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(names, id: \.self) { n in
                FixedImage(name: n, side: 240)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

// MARK: - 横排流式布局

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? sw
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineH: CGFloat = 0
        var maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width {
                x = 0
                y += lineH + lineSpacing
                lineH = 0
            }
            x += sz.width
            maxX = max(maxX, x)
            lineH = max(lineH, sz.height)
            x += spacing
        }
        return CGSize(width: width, height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.minX + bounds.width {
                x = bounds.minX
                y += lineH + lineSpacing
                lineH = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
        }
    }
}

// MARK: - 空状态

struct NAViewEmptyHint: View {
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.text.square")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.25))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.4))
                .multilineTextAlignment(.center)
        }
        .padding(.top, 60)
        .accessibilityElement(children: .combine)
    }
}
