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
}

// MARK: - 外观判定（深色 / 浅色 / 跟随系统只有这一个判断入口）

enum AppTheme {
    /// 当前实际是否浅色：显式浅色，或跟随系统且系统是浅色
    static func isLight(appearance: String, scheme: ColorScheme) -> Bool {
        switch appearance {
        case "light": return true
        case "system": return scheme == .light
        default: return false
        }
    }
}

/// 作品页（IHOR / 详情）是否按浅色绘制。导出、分享图始终按深色，保证成品配色不变。
private struct PageLightKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var pageLight: Bool {
        get { self[PageLightKey.self] }
        set { self[PageLightKey.self] = newValue }
    }
}

// MARK: - Mask helper（强度 + 顶部 / 底部可分别调节）

/// light = true 时用白色 scrim（浅色作品页上压暗反而看不清）
func maskStops(strength: Double, top: Double, bottom: Double, light: Bool = false) -> [Gradient.Stop] {
    let k = max(0.0, min(1.4, strength))
    let t = max(0.0, min(2.0, top))
    let b = max(0.0, min(2.0, bottom))
    func scrim(_ a: Double) -> Color {
        light ? Color.white.opacity(a) : Color.black.opacity(a)
    }
    return [
        .init(color: scrim(0.04 * k * t), location: 0),
        .init(color: scrim(0.22 * k * t), location: 0.35),
        .init(color: scrim(0.55 * k * b), location: 0.62),
        .init(color: scrim(0.78 * k * b), location: 1.0)
    ]
}

/// 只有整体强度时的旧入口（PDF、分享图等仍然用这一个，始终深色）
func maskStops(_ strength: Double) -> [Gradient.Stop] {
    maskStops(strength: strength, top: 1, bottom: 1, light: false)
}

/// 强度 + 明暗，顶底默认同倍率（详情页在还取不到页面数据时的兜底）
func maskStops(_ strength: Double, light: Bool) -> [Gradient.Stop] {
    maskStops(strength: strength, top: 1, bottom: 1, light: light)
}

// MARK: - 叠在图片上的文字

extension View {
    /// 白字压在图片上时加一层柔和投影，照片再亮标题也读得清
    func on(_ tone: String) -> some View {
        shadow(color: .black.opacity(tone == "white" ? 0.4 : 0.2), radius: 8, y: 2)
    }
}

// MARK: - Adaptive colors（浅色模式下自动反相）

extension Color {
    init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: raw).scanHexInt64(&value)
        let r, g, b: Double
        if raw.count == 6 {
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        } else {
            r = 1; g = 1; b = 1
        }
        self.init(red: r, green: g, blue: b)
    }

    var hexRGB: String {
        let c = UIColor(self).cgColor.components ?? [1, 1, 1]
        let r = Int((c.count > 0 ? c[0] : 1) * 255)
        let g = Int((c.count > 1 ? c[1] : 1) * 255)
        let b = Int((c.count > 2 ? c[2] : 1) * 255)
        return String(format: "%02X%02X%02X", r, g, b)
    }

    /// 正文颜色：深色模式是白色，浅色模式是黑色，alpha 由调用方给。
    static func ink(_ alpha: Double) -> Color {
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(alpha)
                : UIColor.black.withAlphaComponent(alpha)
        })
    }

    /// 页面底色
    static var paper: Color {
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.08, alpha: 1)
                : UIColor(white: 0.97, alpha: 1)
        })
    }

    /// 卡片 / 分组底色
    static var paperElevated: Color {
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.14, alpha: 1)
                : UIColor(white: 0.91, alpha: 1)
        })
    }
}

extension Font {
    /// 跟随系统字号的固定尺寸字体（用 UIFontMetrics 换算，调大字号时会一起变大）
    static func scaled(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: UIFontMetrics(forTextStyle: .body).scaledValue(for: size), weight: weight, design: design)
    }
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
    var textColorHex: String = "FFFFFF"

    // 排版与遮罩设置（旧数据缺失时用默认值）
    var overlayOpacity: Double = 1.0
    var maskTop: Double = 1.0        // 顶部遮罩倍率
    var maskBottom: Double = 1.0     // 底部遮罩倍率
    var quoteFontKey: String = "serif"      // serif / sans / rounded / mono
    var quoteSize: Double = 16
    var quoteAlignment: String = "leading"  // leading / center / trailing

    // 背景图位置与缩放（1 = 铺满；>1 放大后可以上下左右移动）
    var bgScale: Double = 1.0
    var bgOffsetX: Double = 0.0      // 相对容器宽度的比例
    var bgOffsetY: Double = 0.0      // 相对容器高度的比例

    // 标签
    var tags: [String] = []

    // 记录这份存档来自哪个草稿，重复保存时用来去重
    var savedCopyOf: UUID? = nil

    init() {}

    enum CodingKeys: String, CodingKey {
        case id, backgroundImageName, title, openingQuote, entries, savedAt, isFavorited, textColorHex
        case overlayOpacity, maskTop, maskBottom, quoteFontKey, quoteSize, quoteAlignment, savedCopyOf, tags
        case bgScale, bgOffsetX, bgOffsetY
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
        textColorHex = try c.decodeIfPresent(String.self, forKey: .textColorHex) ?? "FFFFFF"
        overlayOpacity = try c.decodeIfPresent(Double.self, forKey: .overlayOpacity) ?? 1.0
        maskTop = try c.decodeIfPresent(Double.self, forKey: .maskTop) ?? 1.0
        maskBottom = try c.decodeIfPresent(Double.self, forKey: .maskBottom) ?? 1.0
        quoteFontKey = try c.decodeIfPresent(String.self, forKey: .quoteFontKey) ?? "serif"
        quoteSize = try c.decodeIfPresent(Double.self, forKey: .quoteSize) ?? 16
        quoteAlignment = try c.decodeIfPresent(String.self, forKey: .quoteAlignment) ?? "leading"
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        savedCopyOf = try c.decodeIfPresent(UUID.self, forKey: .savedCopyOf)
        bgScale = try c.decodeIfPresent(Double.self, forKey: .bgScale) ?? 1.0
        bgOffsetX = try c.decodeIfPresent(Double.self, forKey: .bgOffsetX) ?? 0.0
        bgOffsetY = try c.decodeIfPresent(Double.self, forKey: .bgOffsetY) ?? 0.0
    }

    var allImageNames: [String] {
        var names: [String] = []
        if let b = backgroundImageName { names.append(b) }
        for e in entries { names.append(contentsOf: e.imageNames) }
        return names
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
    /// 按这一页的设置生成遮罩渐变（顶部、底部分别生效）；导出用深色
    var maskGradientStops: [Gradient.Stop] {
        maskGradientStops(light: false)
    }

    /// 浅色作品页用白色 scrim
    func maskGradientStops(light: Bool) -> [Gradient.Stop] {
        maskStops(strength: overlayOpacity, top: maskTop, bottom: maskBottom, light: light)
    }

    /// 背景图缩放（限制在 1...4，避免露出边缘）
    var backgroundScaleValue: CGFloat {
        CGFloat(max(1.0, min(4.0, bgScale)))
    }

    /// 背景图偏移（单位是容器宽高的比例，已按当前缩放限制在不会露边的范围）
    var backgroundOffsetValue: CGSize {
        let m = max(0.0, (max(1.0, min(4.0, bgScale)) - 1) / 2)
        let x = max(-m, min(m, bgOffsetX))
        let y = max(-m, min(m, bgOffsetY))
        return CGSize(width: x, height: y)
    }

    var quoteFont: Font {
        let s = CGFloat(quoteSize)
        switch quoteFontKey {
        case "serif": return .system(size: s, design: .serif).italic()
        case "rounded": return .system(size: s, design: .rounded)
        case "mono": return .system(size: s, design: .monospaced)
        default: return .system(size: s)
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

    /// 竖线开关：关掉等于把引言居中（居中时本来就不画竖线）。
    /// 界面用 $page.hasQuoteBar 直接绑定，所以这里必须可写。
    var hasQuoteBar: Bool {
        get { quoteAlignment != "center" }
        set {
            if !newValue {
                quoteAlignment = "center"
            } else if quoteAlignment == "center" {
                quoteAlignment = "leading"
            }
        }
    }

    var quoteBarAlignment: Alignment { quoteAlignment == "trailing" ? .trailing : .leading }
}

struct PersistedStore: Codable {
    var schemaVersion: Int? = 3
    var draft: JournalPage
    var savedPages: [JournalPage]
    var history: [JournalPage]? = nil
    // 回收站（旧存档没有这个字段，解码时为 nil）
    var trash: [TrashItem]? = nil
}

struct UndoAction: Identifiable {
    let id = UUID()
    let message: String
    let imageNames: Set<String>
    let restore: () -> Void
}

/// 删除的内容先进回收站，可随时恢复；图片在被彻底删除前不会被孤儿清理掉。
struct TrashItem: Identifiable, Codable {
    var id = UUID()
    var page: JournalPage
    var deletedAt: Date = Date()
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
