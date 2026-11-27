#!/usr/bin/env swift
//
// Génère les icônes de Nib : deux crochets identiques qui s'emboîtent, l'original et sa copie.
// Couleurs de l'app (noir graphite) : fond encre, original blanc cassé, copie grise.
// L'icône est Nib/Resources/AppIcon.icon (Icon Composer, sombre/teinté), dont les deux calques viennent de « svg ».
// L'icône de la barre des menus vient de « menubar ». Le kit du logo est dans Design/Logo.
//
//   swift Scripts/make_icon.swift svg Nib/Resources/AppIcon.icon/Assets
//   swift Scripts/make_icon.swift menubar Nib/Resources/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon.svg
//   swift Scripts/make_icon.swift preview <dossier>     (aperçus PNG)
//
// Le symbole est fait uniquement de formes pleines (contours calculés, sans trait ni `clip-path`) :
// le moteur d'Icon Composer rend mal les traits découpés, et l'icône de secours .icns devenait un disque plein.

import AppKit

let dark = 0x0B0B0E
let first = 0xF5F5F7
let second = 0x8E8E93

/// Le crochet : un carré moins sa copie décalée, agrandie de l'écart. L'autre pièce est la même, tournée de 180°.
struct Glyph {
    /// Côtés du carré d'origine, et début de sa copie décalée.
    var start: CGFloat
    var end: CGFloat
    var copyStart: CGFloat
    var cornerRadius: CGFloat
    /// L'écart entre les deux pièces, et le rayon du coin rentrant autour du vide central.
    var gap: CGFloat
    var hollowRadius: CGFloat
    /// Le centre de la rotation, qui est aussi le milieu du canevas.
    var center: CGFloat

    /// Icône d'app, sur la grille de 8 du logo (canevas de 256), dans sa version pour fond sombre.
    static let appIcon = Glyph(start: 24, end: 168, copyStart: 88, cornerRadius: 32, gap: 18, hollowRadius: 50, center: 128)
    /// Barre des menus, calée sur les points d'une image de 18 pt : écart de 1 pt, vide central plus franc.
    static let menuBar = Glyph(start: 1, end: 11, copyStart: 7, cornerRadius: 2, gap: 1, hollowRadius: 1, center: 9)

    /// Coins continus, comme ceux des icônes macOS : même rayon apparent qu'un arc,
    /// mais la courbure arrive progressivement (départ à 1,3 r, poignées à 0,348 r du coin).
    var original: CGPath {
        let a = start, b = end, e = copyStart - gap
        let r = cornerRadius, R = hollowRadius
        let s: CGFloat = 1.3, h: CGFloat = 0.348
        let path = CGMutablePath()
        path.move(to: CGPoint(x: a + s * r, y: a))
        path.addLine(to: CGPoint(x: b - s * r, y: a))
        path.addCurve(to: CGPoint(x: b, y: a + s * r), control1: CGPoint(x: b - h * r, y: a), control2: CGPoint(x: b, y: a + h * r))
        path.addLine(to: CGPoint(x: b, y: e))
        path.addLine(to: CGPoint(x: e + s * R, y: e))
        path.addCurve(to: CGPoint(x: e, y: e + s * R), control1: CGPoint(x: e + h * R, y: e), control2: CGPoint(x: e, y: e + h * R))
        path.addLine(to: CGPoint(x: e, y: b))
        path.addLine(to: CGPoint(x: a + s * r, y: b))
        path.addCurve(to: CGPoint(x: a, y: b - s * r), control1: CGPoint(x: a + h * r, y: b), control2: CGPoint(x: a, y: b - h * r))
        path.addLine(to: CGPoint(x: a, y: a + s * r))
        path.addCurve(to: CGPoint(x: a + s * r, y: a), control1: CGPoint(x: a, y: a + h * r), control2: CGPoint(x: a + h * r, y: a))
        path.closeSubpath()
        return path
    }

    var copy: CGPath {
        var turn = CGAffineTransform(translationX: 2 * center, y: 2 * center).scaledBy(x: -1, y: -1)
        return original.copy(using: &turn)!
    }
}

/// Place le symbole de l'icône sur une toile de 1024 (y vers le bas) : il y occupe 640 de côté.
func onIconCanvas(_ path: CGPath) -> CGPath {
    let scale: CGFloat = 640 / 208
    var transform = CGAffineTransform(translationX: 512 - 128 * scale, y: 512 - 128 * scale).scaledBy(x: scale, y: scale)
    return path.copy(using: &transform)!
}

func color(_ hex: Int) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Tracé SVG d'un `CGPath`.
func svgPath(_ path: CGPath) -> String {
    let f = { (p: CGPoint) in String(format: "%.2f %.2f", p.x, p.y) }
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

func svg(_ paths: [CGPath], canvas: Int) -> String {
    let body = paths.map { "  <path fill=\"#000000\" d=\"\(svgPath($0))\"/>" }.joined(separator: "\n")
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="\(canvas)" height="\(canvas)" viewBox="0 0 \(canvas) \(canvas)">
    \(body)
    </svg>

    """
}

func writePNG(_ ctx: CGContext, to path: String) {
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

func makeContext(size: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Repère de l'écran (y vers le bas), comme le SVG.
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

/// Aperçu de l'icône : gabarit macOS, corps de 824 pt aux coins arrondis.
func renderPreview(to path: String) {
    let ctx = makeContext(size: 1024)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
    ctx.setFillColor(color(dark))
    ctx.fillPath()
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 824.0 / 1024, y: 824.0 / 1024)
    ctx.translateBy(x: -512, y: -512)
    for (shape, fill) in [(Glyph.appIcon.original, first), (Glyph.appIcon.copy, second)] {
        ctx.addPath(onIconCanvas(shape))
        ctx.setFillColor(color(fill))
        ctx.fillPath()
    }
    writePNG(ctx, to: path)
}

/// Aperçu de l'icône de la barre des menus, en 18 pt @2x.
func renderMenuBarPreview(to path: String) {
    let ctx = makeContext(size: 36)
    ctx.scaleBy(x: 2, y: 2)
    ctx.setFillColor(color(0x000000))
    for shape in [Glyph.menuBar.original, Glyph.menuBar.copy] {
        ctx.addPath(shape)
        ctx.fillPath()
    }
    writePNG(ctx, to: path)
}

let arguments = CommandLine.arguments
switch arguments.count > 2 ? arguments[1] : "" {
case "svg":
    try! svg([onIconCanvas(Glyph.appIcon.original)], canvas: 1024).write(toFile: "\(arguments[2])/original.svg", atomically: true, encoding: .utf8)
    try! svg([onIconCanvas(Glyph.appIcon.copy)], canvas: 1024).write(toFile: "\(arguments[2])/copy.svg", atomically: true, encoding: .utf8)
case "menubar":
    try! svg([Glyph.menuBar.original, Glyph.menuBar.copy], canvas: 18).write(toFile: arguments[2], atomically: true, encoding: .utf8)
case "preview":
    renderPreview(to: "\(arguments[2])/icon.png")
    renderMenuBarPreview(to: "\(arguments[2])/menubar.png")
default:
    print("Usage : swift Scripts/make_icon.swift svg|menubar|preview <chemin>")
}
