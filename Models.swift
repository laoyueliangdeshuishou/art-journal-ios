import SwiftUI
import UIKit
import CoreGraphics

// MARK: - Screen constants (read from the active window scene, not UIScreen.main)
var screenBounds: CGRect {
    (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds ?? UIScreen.main.bounds
}
var sw: CGFloat { screenBounds.width }
var sh: CGFloat { screenBounds.height }

// MARK: - Date formatter (time to minute)
let minuteFmt: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy年M月d日 HH:mm"
    return f
}()

let dayFmt: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy年M月d日"
    return f
}()

func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

// MARK: - Haptics

enum Haptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }
    static func select() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

// MARK: - Mask helper (weaker bottom gradient, adjustable strength)

func maskStops(_ strength: Double) -> [Gradient.Stop] {
    let k = max(0.0, min(1.4, strength))
    return [
        .init(color: .black.opacity(0.04 * k), location: 0),
        .init(color: .black.opacity(0.22 * k), location: 0.35),
        .init(color: .black.opacity(0.55 * k), location: 0.62),
        .init(color: .black.opacity(0.78 * k), location: 1.0)
    ]
}

/// 顶部 / 底部分别可调的遮罩：strength 仍是总强度，top / bottom 是两端的相对权重。
func maskStops(strength: Double, top: Double, bottom: Double) -> [Gradient.Stop] {
    let k = max(0.0, min(1.4, strength))
    let t = max(0.0, min(2.0, top))
    let b = max(0.0, min(2.0, bottom))
    func v(_ w: Double, _ pos: Double) -> Gradient.Stop {
        // pos 0 为顶部，1 为底部，权重在两端之间线性过渡
        let weight = t + (b - t) * pos
        return .init(color: .black.opacity(min(1.0, w * k * 0.98 * weight)), location: pos)
    }
    return [v(0.04, 0), v(0.22, 0.35), v(0.55, 0.62), v(0.80, 1.0)]
}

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
    var isFavorited: Bool = false

    // 排版与遮罩设置（旧数据缺失时用默认值）
    var overlayOpacity: Double = 1.0
    var overlayTopFactor: Double = 1.0     // 顶部权重
    var overlayBottomFactor: Double = 1.0  // 底部权重
    var quoteFontKey: String = "serif"      // serif / sans / rounded / mono
    var quoteSize: Double = 16
    var quoteWeightKey: String = "regular"  // light / regular / medium / semibold / bold
    var quoteLineSpacing: Double = 5
    var quoteAlignment: String = "leading"  // leading / center / trailing

    // 标签
    var tags: [String] = []

    // 记录这份存档来自哪个草稿，重复保存时用来去重
    var savedCopyOf: UUID? = nil

    init() {}

    enum CodingKeys: String, CodingKey {
        case id, backgroundImageName, title, openingQuote, entries, savedAt, isFavorited
        case overlayOpacity, overlayTopFactor, overlayBottomFactor
        case quoteFontKey, quoteSize, quoteWeightKey, quoteLineSpacing, quoteAlignment
        case savedCopyOf, tags
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        backgroundImageName = try c.decodeIfPresent(String.self, forKey: .backgroundImageName)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Even gods yield to destiny"
        openingQuote = try c.decodeIfPresent(String.self, forKey: .openingQuote) ?? "My soul should not remain silent here."
        entries = try c.decodeIfPresent([ArtworkEntry].self, forKey: .entries) ?? []
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
        isFavorited = try c.decodeIfPresent(Bool.self, forKey: .isFavorited) ?? false
        overlayOpacity = try c.decodeIfPresent(Double.self, forKey: .overlayOpacity) ?? 1.0
        overlayTopFactor = try c.decodeIfPresent(Double.self, forKey: .overlayTopFactor) ?? 1.0
        overlayBottomFactor = try c.decodeIfPresent(Double.self, forKey: .overlayBottomFactor) ?? 1.0
        quoteFontKey = try c.decodeIfPresent(String.self, forKey: .quoteFontKey) ?? "serif"
        quoteSize = try c.decodeIfPresent(Double.self, forKey: .quoteSize) ?? 16
        quoteWeightKey = try c.decodeIfPresent(String.self, forKey: .quoteWeightKey) ?? "regular"
        quoteLineSpacing = try c.decodeIfPresent(Double.self, forKey: .quoteLineSpacing) ?? 5
        quoteAlignment = try c.decodeIfPresent(String.self, forKey: .quoteAlignment) ?? "leading"
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        savedCopyOf = try c.decodeIfPresent(UUID.self, forKey: .savedCopyOf)
    }

    var allImageNames: [String] {
        var names: [String] = []
        if let b = backgroundImageName { names.append(b) }
        for e in entries { names.append(contentsOf: e.imageNames) }
        return names
    }

    /// 字数（按字符计，忽略空白），用于统计页
    var charCount: Int {
        var n = 0
        for s in [title, openingQuote] + entries.flatMap({ [$0.category, $0.quote] }) {
            n += s.filter { !$0.isWhitespace && !$0.isNewline }.count
        }
        return n
    }

    func matches(_ q: String) -> Bool {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        if title.localizedCaseInsensitiveContains(t) || openingQuote.localizedCaseInsensitiveContains(t) { return true }
        if tags.contains(where: { $0.localizedCaseInsensitiveContains(t) }) { return true }
        return entries.contains {
            $0.category.localizedCaseInsensitiveContains(t) || $0.quote.localizedCaseInsensitiveContains(t)
        }
    }
}

// MARK: - Quote style helpers

extension JournalPage {
    var quoteWeight: Font.Weight {
        switch quoteWeightKey {
        case "light": return .light
        case "medium": return .medium
        case "semibold": return .semibold
        case "bold": return .bold
        default: return .regular
        }
    }

    var quoteFont: Font {
        let s = CGFloat(quoteSize)
        switch quoteFontKey {
        case "serif": return .system(size: s, weight: quoteWeight, design: .serif).italic()
        case "rounded": return .system(size: s, weight: quoteWeight, design: .rounded)
        case "mono": return .system(size: s, weight: quoteWeight, design: .monospaced)
        default: return .system(size: s, weight: quoteWeight)
        }
    }

    var quoteTextAlignment: TextAlignment {
        switch quoteAlignment {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    var quoteFrameAlignment: Alignment {
        switch quoteAlignment {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    var hasQuoteBar: Bool { quoteAlignment != "center" }

    var quoteBarAlignment: Alignment { quoteAlignment == "trailing" ? .trailing : .leading }

    /// 这份页面当前生效的遮罩渐变
    var maskGradientStops: [Gradient.Stop] {
        maskStops(strength: overlayOpacity, top: overlayTopFactor, bottom: overlayBottomFactor)
    }
}

struct PersistedStore: Codable {
    var schemaVersion: Int? = 2
    var draft: JournalPage
    var savedPages: [JournalPage]
    var history: [JournalPage]? = nil
}

struct UndoAction: Identifiable {
    let id = UUID()
    let message: String
    let imageNames: Set<String>
    let restore: () -> Void
}

struct FullscreenImage: Identifiable {
    let id = UUID()
    let names: [String]
    let index: Int
}

struct ShareItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 分享一个文件（存档 JSON、PDF 等）
struct FileShare: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Ambient color from an image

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
