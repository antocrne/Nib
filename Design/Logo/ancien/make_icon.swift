#!/usr/bin/env swift
//
// Génère l'icône de Nib : une plume de stylo faite de deux moitiés décalées, l'original et sa copie.
// Couleurs de Void : fond sombre, symbole violet.
// L'icône est Nib/Resources/AppIcon.icon (Icon Composer, sombre/teinté), dont le symbole vient de « svg ».
//
//   swift Scripts/make_icon.swift svg Nib/Resources/AppIcon.icon/Assets/symbol.svg
//   swift Scripts/make_icon.swift preview <dossier>     (aperçu PNG)
//
// Le symbole est fait uniquement de formes pleines (contours calculés, sans trait ni `clip-path`) :
// le moteur d'Icon Composer rend mal les traits découpés, et l'icône de secours .icns devenait un disque plein.

import AppKit

let dark = 0x0B0B0E
let violet = 0xBAB5F4

/// Géométrie sur une toile de 1024 (y vers le bas).
enum Glyph {
    static let centerX: CGFloat = 512
    static let top: CGFloat = 204
    static let tip: CGFloat = 818
    /// Demi-largeur du col et des épaules de la plume.
    static let collar: CGFloat = 116
    static let shoulder: CGFloat = 232
    static let cornerRadius: CGFloat = 30
    /// La fente qui sépare les deux moitiés, et le décalage vertical de la copie.
    static let gap: CGFloat = 30
    static let offset: CGFloat = 56
    /// Le trou d'évent, à cheval sur les deux moitiés.
    static let holeCenter = CGPoint(x: 512, y: 510)
    static let holeRadius: CGFloat = 58

    /// Moitié droite, avant décalage : du haut, le long du col et de l'épaule, jusqu'à la pointe.
    static var rightHalf: CGPath {
        let height = tip - top
        let path = CGMutablePath()
        path.move(to: CGPoint(x: centerX, y: top))
        path.addLine(to: CGPoint(x: centerX + collar - cornerRadius, y: top))
        path.addQuadCurve(to: CGPoint(x: centerX + collar, y: top + cornerRadius),
                          control: CGPoint(x: centerX + collar, y: top))
        path.addLine(to: CGPoint(x: centerX + collar, y: top + height * 0.14))
        path.addCurve(to: CGPoint(x: centerX + shoulder, y: top + height * 0.46),
                      control1: CGPoint(x: centerX + collar, y: top + height * 0.26),
                      control2: CGPoint(x: centerX + shoulder, y: top + height * 0.31))
        path.addCurve(to: CGPoint(x: centerX, y: tip),
                      control1: CGPoint(x: centerX + shoulder, y: top + height * 0.64),
                      control2: CGPoint(x: centerX + shoulder * 0.44, y: tip - height * 0.17))
        path.closeSubpath()
        return path
    }

    /// Formes pleines du symbole : l'original à gauche, sa copie plus bas à droite, percés par l'évent.
    static var shapes: [CGPath] {
        var mirror = CGAffineTransform(translationX: 2 * centerX, y: 0).scaledBy(x: -1, y: 1)
        var original = CGAffineTransform(translationX: -gap / 2, y: -offset / 2)
        var copy = CGAffineTransform(translationX: gap / 2, y: offset / 2)
        let hole = CGPath(ellipseIn: CGRect(x: holeCenter.x - holeRadius, y: holeCenter.y - holeRadius,
                                            width: 2 * holeRadius, height: 2 * holeRadius), transform: nil)
        return [
            rightHalf.copy(using: &mirror)!.copy(using: &original)!.subtracting(hole),
            rightHalf.copy(using: &copy)!.subtracting(hole),
        ]
    }
}

func color(_ hex: Int) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Tracé SVG d'un `CGPath`.
func svgPath(_ path: CGPath) -> String {
    let f = { (p: CGPoint) in String(format: "%.1f %.1f", p.x, p.y) }
    var d: [String] = []
    path.applyWithBlock { element in
        let points = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: d.append("M \(f(points[0]))")
        case .addLineToPoint: d.append("L \(f(points[0]))")
        case .addQuadCurveToPoint: d.append("Q \(f(points[0])) \(f(points[1]))")
        case .addCurveToPoint: d.append("C \(f(points[0])) \(f(points[1])) \(f(points[2]))")
        case .closeSubpath: d.append("Z")
        @unknown default: break
        }
    }
    return d.joined(separator: " ")
}

func svg() -> String {
    let paths = Glyph.shapes.map { "  <path fill=\"#000000\" d=\"\(svgPath($0))\"/>" }.joined(separator: "\n")
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
    \(paths)
    </svg>

    """
}

/// Aperçu (clair ou sombre) : gabarit macOS, corps de 824 pt aux coins arrondis.
func renderPreview(background: Int, symbol: Int, to path: String) {
    let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Repère de l'écran (y vers le bas), comme le SVG.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
    ctx.setFillColor(color(background))
    ctx.fillPath()
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 0.93, y: 0.93)
    ctx.translateBy(x: -512, y: -512)
    ctx.setFillColor(color(symbol))
    for shape in Glyph.shapes {
        ctx.addPath(shape)
        ctx.fillPath()
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let arguments = CommandLine.arguments
switch arguments.count > 2 ? arguments[1] : "" {
case "svg":
    try! svg().write(toFile: arguments[2], atomically: true, encoding: .utf8)
case "preview":
    renderPreview(background: dark, symbol: violet, to: "\(arguments[2])/icon.png")
default:
    print("Usage : swift Scripts/make_icon.swift svg|preview <chemin>")
}
