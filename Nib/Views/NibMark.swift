import SwiftUI

/// Symbole de Nib (deux pièces identiques qui s'emboîtent), en graphite.
/// Tracé repris de `Design/Logo/kit/master/nib-symbole.svg` (canevas de 256).
struct NibMark: View {
    var size: CGFloat = 15

    var body: some View {
        ZStack {
            NibPiece(first: true).fill(Theme.logoFirst)
            NibPiece(first: false).fill(Theme.logoSecond)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct NibPiece: Shape {
    let first: Bool

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 256
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        if first {
            path.move(to: p(65.6, 24))
            path.addLine(to: p(126.4, 24))
            path.addCurve(to: p(168, 65.6), control1: p(156.86, 24), control2: p(168, 35.14))
            path.addLine(to: p(168, 72))
            path.addLine(to: p(134.4, 72))
            path.addCurve(to: p(72, 134.4), control1: p(88.7, 72), control2: p(72, 88.7))
            path.addLine(to: p(72, 168))
            path.addLine(to: p(65.6, 168))
            path.addCurve(to: p(24, 126.4), control1: p(35.14, 168), control2: p(24, 156.86))
            path.addLine(to: p(24, 65.6))
            path.addCurve(to: p(65.6, 24), control1: p(24, 35.14), control2: p(35.14, 24))
        } else {
            path.move(to: p(190.4, 232))
            path.addLine(to: p(129.6, 232))
            path.addCurve(to: p(88, 190.4), control1: p(99.14, 232), control2: p(88, 220.86))
            path.addLine(to: p(88, 184))
            path.addLine(to: p(121.6, 184))
            path.addCurve(to: p(184, 121.6), control1: p(167.3, 184), control2: p(184, 167.3))
            path.addLine(to: p(184, 88))
            path.addLine(to: p(190.4, 88))
            path.addCurve(to: p(232, 129.6), control1: p(220.86, 88), control2: p(232, 99.14))
            path.addLine(to: p(232, 190.4))
            path.addCurve(to: p(190.4, 232), control1: p(232, 220.86), control2: p(220.86, 232))
        }
        path.closeSubpath()
        return path
    }
}
