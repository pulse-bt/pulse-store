import SwiftUI

/// Pulse's own stickers, drawn from paths. Only the number is sent, so the order must never change (Android: Stickers.kt).
struct Sticker {
    enum Fill { case none, white, ink }
    let name: String
    let color: UInt32
    let lines: [(String, Fill)]
    var ovals: [(CGFloat, CGFloat, CGFloat, CGFloat, Fill)] = [] // centre and radii

    static let shape = "M50 14c25 0 36 16 36 38S72 90 50 90 14 74 14 52s11-38 36-38z"
    static let all: [Sticker] = [
        Sticker(name: "Привет", color: 0xE9A23B, lines: [("M36 50q4-5 8 0M56 50q4-5 8 0M40 62q10 11 20 0", .none), ("M84 34q9-8 6-18", .none)]),
        Sticker(name: "Люблю", color: 0xD8627F, lines: [
            ("M40 56c-9-6-7-14-2-14 3 0 4 3 4 3s1-3 4-3c5 0 5 8-6 14zM62 56c-9-6-7-14-2-14 3 0 4 3 4 3s1-3 4-3c5 0 5 8-6 14z", .white),
            ("M42 66q8 7 16 0", .none)
        ]),
        Sticker(name: "Смешно", color: 0x5FA777, lines: [("M34 46l9 4-9 4M66 46l-9 4 9 4", .none), ("M38 61h24q-2 14-12 14q-10 0-12-14z", .white)]),
        Sticker(name: "Сплю", color: 0x7D86CC, lines: [("M35 51q5 5 10 0M55 51q5 5 10 0", .none), ("M76 20h10L76 32h10", .none)], ovals: [(50, 65, 4, 4, .none)]),
        Sticker(name: "Ого", color: 0xC98452, lines: [], ovals: [(40, 49, 4, 4, .ink), (60, 49, 4, 4, .ink), (50, 66, 6, 8, .none)]),
        Sticker(name: "Грущу", color: 0x6FA3BD, lines: [("M35 47q5-4 10 0M55 47q5-4 10 0M41 69q9-9 18 0", .none), ("M64 54q5 8 0 10-5-2 0-10z", .white)])
    ]
}

struct StickerView: View {
    let index: Int
    private static let ink = Color(UIColor(hex: 0x242226))

    var body: some View {
        if Sticker.all.indices.contains(index) {
            let sticker = Sticker.all[index]
            Canvas { context, size in
                context.scaleBy(x: size.width / 100, y: size.height / 100)
                let body = SVGPath.parse(Sticker.shape)
                context.fill(body, with: .color(Color(UIColor(hex: sticker.color))))
                context.stroke(body, with: .color(.white), lineWidth: 5)
                var parts = sticker.lines.map { (SVGPath.parse($0.0), $0.1) }
                parts += sticker.ovals.map { (Path(ellipseIn: CGRect(x: $0.0 - $0.2, y: $0.1 - $0.3, width: $0.2 * 2, height: $0.3 * 2)), $0.4) }
                for (path, fill) in parts {
                    if fill != .none { context.fill(path, with: .color(fill == .white ? .white : Self.ink)) }
                    context.stroke(path, with: .color(Self.ink), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityElement()
            .accessibilityLabel("Стикер «\(sticker.name)»")
        }
    }
}

/// The part of SVG path syntax the stickers use: M L H C S Q Z, absolute and relative
enum SVGPath {
    static func parse(_ text: String) -> Path {
        var path = Path()
        var at = CGPoint.zero, start = CGPoint.zero, lastControl: CGPoint?
        let pattern = try! NSRegularExpression(pattern: "[A-Za-z]|-?[0-9]*\\.?[0-9]+")
        let tokens = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        var i = 0
        var command: Character = "M"
        func number() -> CGFloat {
            defer { i += 1 }
            return i < tokens.count ? CGFloat(Double(tokens[i]) ?? 0) : 0
        }
        while i < tokens.count {
            if let letter = tokens[i].first, letter.isLetter {
                command = letter
                i += 1
            }
            let base = command.isLowercase ? at : .zero
            func point() -> CGPoint {
                let x = number(), y = number()
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            var control: CGPoint?
            switch command.uppercased() {
            case "M":
                at = point()
                start = at
                path.move(to: at)
                command = command == "m" ? "l" : "L"
            case "L":
                at = point()
                path.addLine(to: at)
            case "H":
                at = CGPoint(x: base.x + number(), y: at.y)
                path.addLine(to: at)
            case "Q":
                let c = point(), end = point()
                path.addQuadCurve(to: end, control: c)
                at = end
            case "C", "S":
                let first = command.uppercased() == "C" ? point() : lastControl.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                let second = point(), end = point()
                path.addCurve(to: end, control1: first, control2: second)
                at = end
                control = second
            case "Z":
                path.closeSubpath()
                at = start
            default:
                return path
            }
            lastControl = control
        }
        return path
    }
}
