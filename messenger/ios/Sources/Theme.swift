import SwiftUI
import UIKit

private func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    func mixed(with other: UIColor, _ amount: CGFloat) -> UIColor {
        var a = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)), b = a
        getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
        other.getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
        return UIColor(red: a.0 + (b.0 - a.0) * amount, green: a.1 + (b.1 - a.1) * amount, blue: a.2 + (b.2 - a.2) * amount, alpha: 1)
    }
}

// Warm paper in the light theme, warm grey (never pure black) in the dark one
extension Color {
    static let paper = adaptive(0xFBFAF8, 0x201E22)
    static let card = adaptive(0xF0EEEA, 0x2C2A2F)
    static let ink = adaptive(0x242226, 0xECE8E3)
    static let quiet = adaptive(0x6D6972, 0xA6A1AA)
    static let brand = adaptive(0x5A66B0, 0xA3ACE4)
    static let brandFill = Color(UIColor(hex: 0x5A66B0))
    static let danger = adaptive(0xB3382F, 0xF08A80)
    static let online = Color(UIColor(hex: 0x3E9A63))
}

/// The colour of a person: chosen in the profile, otherwise derived from the username the same way on every phone.
struct PersonTone {
    static let palette: [UInt32] = [0xB0426A, 0x3F7D5E, 0x7A58B5, 0xA85B2C, 0x2F739A, 0x856517, 0x5A66B0, 0x2B7878]
    let hex: UInt32

    init(username: String, custom: String? = nil) {
        if let c = custom, c.count == 7, let value = UInt32(c.dropFirst(), radix: 16), Self.palette.contains(value) {
            hex = value
        } else {
            let sum = OnlineRelayManager.clean(username).utf8.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) }
            hex = Self.palette[Int(sum % UInt32(Self.palette.count))]
        }
    }

    static func string(_ hex: UInt32) -> String { String(format: "#%06x", hex) }

    /// Background for white text
    var fill: Color { Color(UIColor(hex: hex)) }
    /// Text and icons on the page background
    var text: Color {
        let base = UIColor(hex: hex)
        return Color(UIColor { $0.userInterfaceStyle == .dark ? base.mixed(with: .white, 0.5) : base })
    }
    /// A faint wash
    var wash: Color { fill.opacity(0.11) }
}

extension MeshManager {
    func tone(_ username: String) -> PersonTone {
        PersonTone(username: username, custom: username == MeshManager.savedId ? "#5a66b0" : profiles[username]?.color)
    }
    var myTone: PersonTone { PersonTone(username: myUsername, custom: myColor) }
}

// MARK: - Glass

extension View {
    /// Liquid Glass on iOS 26, frosted glass of the same shape on older systems.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0.opacity(0.22)).interactive() } ?? Glass.regular.interactive(), in: shape)
        } else {
            frosted(shape, tint: tint)
        }
        #else
        frosted(shape, tint: tint)
        #endif
    }

    private func frosted<S: Shape>(_ shape: S, tint: Color?) -> some View {
        self
            .background { shape.fill((tint ?? .clear).opacity(0.12)) }
            .background(.ultraThinMaterial, in: shape)
            .overlay { shape.stroke(Color.ink.opacity(0.07), lineWidth: 0.5) }
    }
}

struct GlassIcon: View {
    let system: String
    var tint: Color? = nil

    var body: some View {
        Image(systemName: system)
            .font(.system(size: 17, weight: .medium))
            .foregroundColor(tint ?? .ink)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .glass(Circle(), tint: tint)
    }
}

struct Avatar: View {
    let name: String
    let tone: PersonTone
    var photo: Data? = nil
    var size: CGFloat = 52
    var isOnline = false

    private var initials: String {
        let parts = name.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).split(separator: " ")
        let letters = parts.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        return letters.isEmpty ? "P" : letters
    }

    var body: some View {
        Group {
            if let photo = photo, let image = AvatarCache.image(photo) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                tone.fill.opacity(0.88).overlay {
                    Text(initials).font(.system(size: size * 0.38, weight: .semibold)).foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(alignment: .bottomTrailing) {
            if isOnline {
                Circle().fill(Color.online)
                    .frame(width: size * 0.24, height: size * 0.24)
                    .overlay { Circle().stroke(Color.paper, lineWidth: 2) }
            }
        }
        .accessibilityHidden(true)
    }
}

struct SavedAvatar: View {
    var size: CGFloat = 52
    var body: some View {
        Image(systemName: "bookmark.fill").font(.system(size: size * 0.4)).foregroundColor(.white)
            .frame(width: size, height: size).background(Color.brandFill, in: Circle()).accessibilityHidden(true)
    }
}

enum AvatarCache {
    private static let cache = NSCache<NSData, UIImage>()
    static func image(_ data: Data) -> UIImage? {
        if let hit = cache.object(forKey: data as NSData) { return hit }
        guard let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: data as NSData)
        return image
    }
}

/// Keeps the swipe-back gesture although the system navigation bar is hidden
extension UINavigationController: UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }
    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

enum When {
    private static func text(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = format
        return f.string(from: date)
    }
    static func time(_ date: Date) -> String { text(date, "HH:mm") }
    static func short(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return time(date) }
        if Calendar.current.isDateInYesterday(date) { return "вчера" }
        return text(date, Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "d MMM" : "dd.MM.yy")
    }
    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Сегодня" }
        if Calendar.current.isDateInYesterday(date) { return "Вчера" }
        return text(date, Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "d MMMM" : "d MMMM yyyy")
    }
}
