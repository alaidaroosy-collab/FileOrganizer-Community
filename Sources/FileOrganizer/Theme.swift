import SwiftUI
import AppKit

/// FO brand: the same yellow as the app icon. Text on yellow is always dark (white on yellow is unreadable).
enum Brand {
    static let yellow = Color(red: 1.00, green: 0.82, blue: 0.20)        // #FFD133
    static let yellowDeep = Color(red: 0.98, green: 0.70, blue: 0.05)    // #FAB20D
    static let ink = Color(red: 0.13, green: 0.12, blue: 0.10)           // text on yellow
    /// Accent for checkboxes, links, progress: deep amber in light mode (readable on white), bright yellow in dark mode.
    static let accent = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.00, green: 0.80, blue: 0.20, alpha: 1)
            : NSColor(srgbRed: 0.72, green: 0.49, blue: 0.00, alpha: 1)
    })
    static let soft = yellow.opacity(0.22)                                 // selections / chips
}

/// Main action button: yellow gradient, dark text.
struct BrandButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    func makeBody(configuration c: Configuration) -> some View {
        let large = size == .large
        c.label
            .font(large ? .body.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(Brand.ink)
            .padding(.horizontal, large ? 16 : 12).padding(.vertical, large ? 8 : 5)
            .background(
                RoundedRectangle(cornerRadius: large ? 9 : 7)
                    .fill(LinearGradient(colors: [Brand.yellow, Brand.yellowDeep], startPoint: .top, endPoint: .bottom))
                    .brightness(c.isPressed ? -0.08 : 0)
            )
            .overlay(RoundedRectangle(cornerRadius: large ? 9 : 7).stroke(Brand.ink.opacity(0.12)))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == BrandButtonStyle {
    static var brand: BrandButtonStyle { BrandButtonStyle() }
}

/// Small FO badge used in the sidebar header.
struct BrandBadge: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("FO").font(.system(size: 13, weight: .heavy)).foregroundStyle(Brand.ink)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(LinearGradient(colors: [Brand.yellow, Brand.yellowDeep], startPoint: .top, endPoint: .bottom)))
            VStack(alignment: .leading, spacing: 0) {
                Text("FileOrganizer").font(.headline)
                Text("فرز · تنظيف · تجميع").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// Text link in the brand accent (the system link style is always blue).
struct BrandLinkStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.foregroundStyle(Brand.accent).underline(c.isPressed).opacity(c.isPressed ? 0.7 : 1).contentShape(Rectangle())
    }
}
extension ButtonStyle where Self == BrandLinkStyle { static var brandLink: BrandLinkStyle { BrandLinkStyle() } }

// MARK: - design system (one place for sizes, so nothing on screen is tiny or random)

enum FO {
    static let body = Font.system(size: 14)
    static let small = Font.system(size: 12.5)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let title = Font.system(size: 22, weight: .bold)
    static let gap: CGFloat = 12
}

/// Yellow rounded square with a dark glyph — the one icon style used everywhere.
struct IconChip: View {
    let symbol: String
    var size: CGFloat = 30
    var filled = true
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(filled ? Brand.ink : Brand.accent)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26).fill(filled ? AnyShapeStyle(LinearGradient(colors: [Brand.yellow, Brand.yellowDeep], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Brand.soft)))
    }
}

/// A card: content only, no borders, no nested frames.
struct Panel<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: FO.gap) {
            if let t = title { Text(t).font(FO.heading) }
            content
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
    }
}

/// "i" button: the explanation is one click away instead of a paragraph on the page.
struct InfoTip: View {
    let text: String
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "info.circle").font(.system(size: 14)).foregroundStyle(.secondary) }
            .buttonStyle(.plain).help(text)
            .popover(isPresented: $shown) { Text(text).font(FO.body).padding(14).frame(width: 300).fixedSize(horizontal: false, vertical: true).environment(\.layoutDirection, .rightToLeft) }
    }
}

/// Bottom bar of a page: what comes before and what comes next — always in the same place.
struct FooterBar<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 10) { leading; Spacer(); trailing }
            .padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
    }
}
