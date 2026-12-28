import SwiftUI

extension UIColor {
    convenience init(hex: Int) {
        self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}
private func adaptive(_ light: Int, _ dark: Int) -> Color {
    Color(UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
}

extension Color {
    static let paper = adaptive(0xFBFAF8, 0x201E22)
    static let card = adaptive(0xF0EEEA, 0x2C2A2F)
    static let ink = adaptive(0x242226, 0xECE8E3)
    static let quiet = adaptive(0x6D6972, 0xA6A1AA)
    static let danger = adaptive(0xB3382F, 0xF08A80)
    static let fine = adaptive(0x2F7A4E, 0x7CC79A)
    static let caution = adaptive(0x85600F, 0xE0B860)
}

/// The colour picked in the settings: `fill` goes under white text, `text` stays readable on the page
struct Brand {
    static let palette = [0x5A66B0, 0xB0426A, 0x3F7D5E, 0x7A58B5, 0xA85B2C, 0x2F739A]
    var hex = palette[0]
    var fill: Color { Color(UIColor(hex: hex)) }
    var text: Color {
        let light = [(hex >> 16) & 255, (hex >> 8) & 255, hex & 255].reduce(0) { $0 << 8 | ($1 + 255) / 2 }
        return adaptive(hex, light)
    }
}
private struct BrandKey: EnvironmentKey { static let defaultValue = Brand() }
extension EnvironmentValues {
    var brand: Brand { get { self[BrandKey.self] } set { self[BrandKey.self] = newValue } }
}

extension View {
    /// Liquid Glass on iOS 26, frosted glass of the same shape on older systems
    @ViewBuilder
    func glass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(Glass.regular.interactive(), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay { shape.stroke(Color.ink.opacity(0.07), lineWidth: 0.5) }
        }
    }
}

struct Panel<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.quiet).padding(.horizontal, 6)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
                .padding(.vertical, 6)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }
}

struct Row<End: View>: View {
    let icon: String
    let title: String
    var note: String?
    var red = false
    @ViewBuilder var end: End

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note { Text(note).font(.footnote).foregroundColor(.quiet) }
            }
            Spacer(minLength: 8)
            end
        }
        .foregroundColor(red ? .danger : .ink)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 18).padding(.vertical, 8)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}
extension Row where End == EmptyView {
    init(icon: String, title: String, note: String? = nil, red: Bool = false) {
        self.init(icon: icon, title: title, note: note, red: red) { EmptyView() }
    }
}

struct Next: View {
    var value = ""
    var body: some View {
        HStack(spacing: 8) {
            Text(value).font(.subheadline)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
        }.foregroundColor(.quiet)
    }
}

struct SwitchRow: View {
    let icon: String
    let title: String
    var note: String?
    @Binding var isOn: Bool
    @Environment(\.brand) private var brand
    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 13) {
                Image(systemName: icon).font(.system(size: 17)).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundColor(.ink)
                    if let note { Text(note).font(.footnote).foregroundColor(.quiet) }
                }
            }
        }
        .tint(brand.fill)
        .foregroundColor(.ink)
        .padding(.horizontal, 18).padding(.vertical, 8)
        .frame(minHeight: 52)
    }
}

struct BigButton: View {
    let title: String
    var soft = false
    var progress: Double?
    let action: () -> Void
    @Environment(\.brand) private var brand
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).multilineTextAlignment(.center)
                .foregroundColor(soft ? brand.text : .white)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background {
                    ZStack(alignment: .leading) {
                        soft ? Color.card : brand.fill
                        if let progress {
                            GeometryReader { Color.white.opacity(0.22).frame(width: $0.size.width * progress) }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(progress != nil)
        .opacity(enabled || progress != nil ? 1 : 0.5)
        .animation(.easeOut(duration: 0.2), value: progress)
    }
}

struct Notice: View {
    let title: String
    let text: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(text).font(.subheadline)
        }
        .foregroundColor(.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Bottom sheet in the store's look
struct Sheet<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                if let note { Text(note).font(.subheadline).foregroundColor(.quiet) }
                content
            }
            .padding(.horizontal, 20).padding(.top, 30).padding(.bottom, 20)
        }
        .foregroundColor(.ink)
        .background(Color.paper.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
