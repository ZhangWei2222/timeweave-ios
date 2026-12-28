import SwiftUI

/// Kept local to the assistant. Ledger screens use the original Palette.
enum AssistantTheme {
    static let ink = adaptive(0x15223C, 0xEFF4FF)
    static let muted = adaptive(0x586780, 0xB6C4DC)
    static let accent = adaptive(0x3154DA, 0xA4BEFF)
    static let action = adaptive(0x365BEA, 0x395DCE)
    static let panel = adaptive(0xFFFFFF, 0x202838)
    static let soft = adaptive(0xF3F7FD, 0x293650)
    static let edge = adaptive(0xDCE5F4, 0x3C4C69)
    static let surface = adaptive(0xFFFFFF, 0x111722)

    static var sky: some View {
        LinearGradient(stops: [
            .init(color: adaptive(0xEEF8FF, 0x182939), location: 0),
            .init(color: surface, location: 0.65)
        ], startPoint: .top, endPoint: .bottom)
        .overlay(RadialGradient(colors: [adaptive(0xD9E5FF, 0x26385E), .clear],
                                center: .topTrailing, startRadius: 24, endRadius: 390))
        .ignoresSafeArea()
    }

    private static func adaptive(_ light: UInt, _ dark: UInt) -> Color {
        Color(uiColor: UIColor { style in
            let value = style.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(value >> 16) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

struct AssistantMark: View {
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: size * 0.6, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [Color(red: 0.43, green: 0.59, blue: 1), AssistantTheme.action],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: size * 0.32))
            .accessibilityHidden(true)
    }
}

/// The small clock on the robot is a nod to the original time tracker.
struct AssistantMascot: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 156, y: size.height / 125)
            context.fill(Path(ellipseIn: CGRect(x: 31, y: 109, width: 98, height: 14)),
                         with: .linearGradient(Gradient(colors: [.clear, .indigo.opacity(0.19), .clear]),
                                               startPoint: CGPoint(x: 31, y: 116), endPoint: CGPoint(x: 129, y: 116)))
            var orbit = Path()
            orbit.move(to: CGPoint(x: 22, y: 89))
            orbit.addCurve(to: CGPoint(x: 70, y: 41), control1: CGPoint(x: -10, y: 86), control2: CGPoint(x: 27, y: 53))
            orbit.addCurve(to: CGPoint(x: 130, y: 65), control1: CGPoint(x: 144, y: 20), control2: CGPoint(x: 174, y: 26))
            context.stroke(orbit, with: .color(.white.opacity(0.75)), lineWidth: 1.8)

            func star(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: Color) {
                var path = Path()
                for i in 0..<8 {
                    let a = CGFloat(i) * .pi / 4
                    let r = i.isMultiple(of: 2) ? radius : radius / 3
                    let point = CGPoint(x: x + cos(a) * r, y: y + sin(a) * r)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            star(19, 30, 11, Color(red: 0.53, green: 0.63, blue: 0.98))
            star(136, 80, 9, Color(red: 1, green: 0.72, blue: 0.32))

            context.translateBy(x: 80, y: 65)
            context.rotate(by: .degrees(-9))
            context.translateBy(x: -80, y: -65)

            func shell(_ rect: CGRect, angle: Double = 0) {
                var c = context
                c.translateBy(x: rect.midX, y: rect.midY)
                c.rotate(by: .degrees(angle))
                c.translateBy(x: -rect.midX, y: -rect.midY)
                let shape = Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2)
                let enamel = Gradient(colors: [.white, Color(red: 0.90, green: 0.94, blue: 1),
                                                Color(red: 0.57, green: 0.68, blue: 0.94)])
                c.fill(shape, with: .linearGradient(enamel, startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                                   endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
            }
            var antenna = Path()
            antenna.move(to: CGPoint(x: 84, y: 25))
            antenna.addLine(to: CGPoint(x: 90, y: 9))
            context.stroke(antenna, with: .color(.blue.opacity(0.6)), lineWidth: 3)
            context.fill(Path(ellipseIn: CGRect(x: 86, y: 5, width: 10, height: 10)), with: .color(.orange))
            shell(CGRect(x: 53, y: 67, width: 48, height: 44))
            shell(CGRect(x: 35, y: 67, width: 18, height: 30), angle: 48)
            shell(CGRect(x: 98, y: 74, width: 20, height: 28), angle: -30)
            context.fill(Path(roundedRect: CGRect(x: 24, y: 39, width: 105, height: 34), cornerRadius: 16),
                         with: .color(AssistantTheme.action))
            shell(CGRect(x: 31, y: 19, width: 91, height: 66))
            let visor = Path(roundedRect: CGRect(x: 37, y: 29, width: 73, height: 48), cornerRadius: 23)
            let glass = Gradient(colors: [Color(red: 0.22, green: 0.31, blue: 0.62),
                                           Color(red: 0.055, green: 0.1, blue: 0.28)])
            context.fill(visor, with: .linearGradient(glass, startPoint: CGPoint(x: 40, y: 29), endPoint: CGPoint(x: 78, y: 77)))
            context.stroke(visor, with: .color(.white.opacity(0.8)), lineWidth: 1.8)
            var smile = Path()
            for x in [58.0, 87.0] {
                smile.move(to: CGPoint(x: x, y: 49))
                smile.addLine(to: CGPoint(x: x, y: 58))
            }
            smile.move(to: CGPoint(x: 68, y: 62))
            smile.addQuadCurve(to: CGPoint(x: 78, y: 62), control: CGPoint(x: 73, y: 68))
            context.stroke(smile, with: .color(Color(red: 0.46, green: 0.98, blue: 1)),
                           style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            context.fill(Path(ellipseIn: CGRect(x: 70, y: 88, width: 14, height: 14)), with: .color(AssistantTheme.action))
            var hands = Path()
            hands.move(to: CGPoint(x: 77, y: 91))
            hands.addLine(to: CGPoint(x: 77, y: 95))
            hands.addLine(to: CGPoint(x: 80, y: 96))
            context.stroke(hands, with: .color(.white), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        }
        .aspectRatio(156 / 125, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
