#!/usr/bin/env python3
"""Génère les dessins du logo Nib (Crochets) : symbole, mot, associations, versions couleur et icône d'app.

    python3 Design/Logo/generer_kit.py Design/Logo/kit

Tout est construit sur une grille de 8 : carrés de 144, décalage de 64, bras de 48, écart de 16.
Les formes restent pleines (ni trait, ni masque), comme le demande Icon Composer.
"""
import math, os, sys

OUT = sys.argv[1]
# Noir graphite (Nib 2.0) : encre, blanc cassé et gris, comme l'app. Plus de violet.
ENCRE, GRIS, BLANC = "#0B0B0E", "#8E8E93", "#F5F5F7"


class Path:
    """Tracé en coordonnées absolues, transformable (échelle + translation, rotation de 180°)."""

    def __init__(self):
        self.ops = []

    def m(self, x, y): self.ops.append(("M", x, y)); return self
    def l(self, x, y): self.ops.append(("L", x, y)); return self
    def c(self, *p): self.ops.append(("C", *p)); return self
    def a(self, r, large, sweep, x, y): self.ops.append(("A", r, large, sweep, x, y)); return self
    def z(self): self.ops.append(("Z",)); return self

    def add(self, other):
        self.ops += other.ops
        return self

    def map(self, k=1, dx=0, dy=0):
        out = Path()
        for op in self.ops:
            t = op[0]
            if t == "A":
                out.ops.append(("A", op[1] * k, op[2], op[3], op[4] * k + dx, op[5] * k + dy))
            elif t == "Z":
                out.ops.append(op)
            else:
                nums = op[1:]
                out.ops.append((t, *[v * k + (dx if i % 2 == 0 else dy) for i, v in enumerate(nums)]))
        return out

    def turned(self, cx=128, cy=128):
        out = Path()
        for op in self.ops:
            t = op[0]
            if t == "A":
                out.ops.append(("A", op[1], op[2], op[3], 2 * cx - op[4], 2 * cy - op[5]))
            elif t == "Z":
                out.ops.append(op)
            else:
                nums = op[1:]
                out.ops.append((t, *[(2 * cx - v) if i % 2 == 0 else (2 * cy - v) for i, v in enumerate(nums)]))
        return out

    def d(self):
        fmt = lambda v: ("%.2f" % v).rstrip("0").rstrip(".")
        parts = []
        for op in self.ops:
            t = op[0]
            if t == "A":
                parts.append(f"A{fmt(op[1])} {fmt(op[1])} 0 {op[2]} {op[3]} {fmt(op[4])} {fmt(op[5])}")
            elif t == "Z":
                parts.append("Z")
            else:
                parts.append(t + " ".join(fmt(v) for v in op[1:]))
        return "".join(parts)


def piece(a=24, b=168, c=88, r=32, g=16, creux=None):
    """Le crochet : un carré (a..b) moins sa copie décalée (à partir de c), agrandie de l'écart g.

    Les coins sont continus, comme ceux des icônes macOS : même rayon apparent qu'un arc,
    mais la courbure arrive progressivement (départ à 1,3 r, poignées à 0,348 r du coin).
    """
    e = c - g
    R = creux if creux is not None else r + g
    s, h = 1.3, 0.348
    p = Path().m(a + s * r, a).l(b - s * r, a)
    p.c(b - h * r, a, b, a + h * r, b, a + s * r).l(b, e)          # haut droit, jusqu'à la coupe nette
    p.l(e + s * R, e)
    p.c(e + h * R, e, e, e + h * R, e, e + s * R).l(e, b)          # coin rentrant du vide central
    p.l(a + s * r, b)
    p.c(a + h * r, b, a, b - h * r, a, b - s * r).l(a, a + s * r)  # bas gauche
    p.c(a, a + h * r, a + h * r, a, a + s * r, a).z()              # haut gauche
    return p


def symbole(**kw):
    p = piece(**kw)
    return [p, p.turned()]


def feuille(x, y, s, r):
    """La forme du vide central : coins arrondis en haut à gauche et en bas à droite, vifs ailleurs."""
    h, k = 0.348, 1.3
    r2 = min(r, s / k)
    return (Path().m(x + k * r2, y).l(x + s, y).l(x + s, y + s - k * r2)
            .c(x + s, y + s - h * r2, x + s - h * r2, y + s, x + s - k * r2, y + s)
            .l(x, y + s).l(x, y + k * r2)
            .c(x, y + h * r2, x + h * r2, y, x + k * r2, y).z())


def mot():
    """nib en minuscules, base y=200, hauteur d'x 96, ascendante 40, fût 28.

    Le n et le b partagent la même courbe (R 54, r 26, soit 2 de débord optique) ;
    le point du i reprend la forme du vide central du symbole.
    """
    R, r, st, cy, base, xh, asc = 54, 26, 28, 148, 200, 96, 40
    yj = cy - math.sqrt(R ** 2 - (R - st) ** 2)
    yb = cy + math.sqrt(R ** 2 - (R - st) ** 2)
    n = (Path().m(0, xh).l(st, xh).l(st, yj).a(R, 0, 1, 2 * R, cy).l(2 * R, base).l(2 * R - st, base)
         .l(2 * R - st, cy).a(r, 0, 0, st, cy).l(st, base).l(0, base).z())
    gap = 26
    xi = 2 * R + gap
    i = Path().m(xi, xh).l(xi + st, xh).l(xi + st, base).l(xi, base).z()
    dot = feuille(xi - 4, asc, 36, 15)
    xb = xi + st + gap
    b = (Path().m(xb, asc).l(xb + st, asc).l(xb + st, yj).a(R, 1, 1, xb + st, yb).l(xb + st, base).l(xb, base).z()
         .m(xb + st, cy).a(r, 0, 1, xb + st + 2 * r, cy).a(r, 0, 1, xb + st, cy).z())
    return [n, i, dot, b], xb + 2 * R


def svg(name, title, w, h, shapes, bg=None, rx=0):
    body = ""
    if bg:
        body += f'  <rect width="{w}" height="{h}" rx="{rx}" fill="{bg}"/>\n'
    body += "".join(f'  <path fill="{col}" fill-rule="evenodd" d="{p.d()}"/>\n' for p, col in shapes)
    path = os.path.join(OUT, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {f2(w)} {f2(h)}" width="{f2(w)}" height="{f2(h)}" '
                f'role="img"><title>{title}</title>\n{body}</svg>\n')


def f2(v): return ("%.2f" % v).rstrip("0").rstrip(".")


# Symbole : normal, version sur fond sombre (écart élargi pour compenser l'irradiation), petite taille.
NORMAL = symbole()
INVERSE = symbole(g=18)
# Petite taille : calé sur la grille de 16 px (1 px = 16) ; écart de 1 px, bras de 4 px, vide central plus franc.
PETIT = symbole(a=16, b=160, c=96, r=24, g=16, creux=16)


def teinte(parts, *cols): return list(zip(parts, cols))


svg("master/nib-symbole.svg", "Nib", 256, 256, teinte(NORMAL, "#000000", "#000000"))
svg("master/nib-symbole-inverse.svg", "Nib, sur fond sombre", 256, 256, teinte(INVERSE, "#000000", "#000000"))
svg("master/nib-symbole-petit.svg", "Nib, petite taille", 256, 256, teinte(PETIT, "#000000", "#000000"))
svg("couleur/nib-symbole-sur-sombre.svg", "Nib", 256, 256, teinte(INVERSE, BLANC, GRIS))
svg("couleur/nib-symbole-sur-clair.svg", "Nib", 256, 256, teinte(NORMAL, GRIS, ENCRE))

LETTRES, LARGEUR = mot()


def mot_place(k, dx, dy): return [p.map(k, dx, dy) for p in LETTRES]


# Mot seul, marge de 24, hauteur 256.
K_MOT = 1.0
svg("master/nib-mot.svg", "nib", LARGEUR + 48, 256, teinte(mot_place(K_MOT, 24, 8), *["#000000"] * 4))

# Association horizontale : symbole de 192 de haut, mot de l'ascendante à la base, écart égal à un bras.
K_S = 192 / 208
def sym_h(parts): return [p.map(K_S, -24 * K_S + 24, -24 * K_S + 32) for p in parts]
GAP_H = 48 * K_S
X_MOT = 24 + 192 + GAP_H
K_H = 1.0
Y_MOT = 128 - (40 + 200) / 2 * K_H
L_H = X_MOT + LARGEUR * K_H + 24
horiz = lambda sym, col, c1, c2: teinte(sym_h(sym), c1, c2) + teinte(mot_place(K_H, X_MOT, Y_MOT), *[col] * 4)
svg("master/nib-horizontal.svg", "Nib", L_H, 256, horiz(NORMAL, "#000000", "#000000", "#000000"))
svg("couleur/nib-horizontal-sur-clair.svg", "Nib", L_H, 256, horiz(NORMAL, ENCRE, GRIS, ENCRE))
svg("couleur/nib-horizontal-sur-sombre.svg", "Nib", L_H, 256, horiz(INVERSE, BLANC, BLANC, GRIS))

# Association empilée : symbole au-dessus, mot centré.
K_E_S = 176 / 208
K_E_M = 0.72
L_E = max(176, LARGEUR * K_E_M) + 48
H_E = 24 + 176 + 44 + 160 * K_E_M + 24
def sym_e(parts): return [p.map(K_E_S, (L_E - 176) / 2 - 24 * K_E_S, 24 - 24 * K_E_S) for p in parts]
mot_e = mot_place(K_E_M, (L_E - LARGEUR * K_E_M) / 2, 24 + 176 + 44 - 40 * K_E_M)
empile = lambda sym, col, c1, c2: teinte(sym_e(sym), c1, c2) + teinte(mot_e, *[col] * 4)
svg("master/nib-empile.svg", "Nib", L_E, H_E, empile(NORMAL, "#000000", "#000000", "#000000"))
svg("couleur/nib-empile-sur-clair.svg", "Nib", L_E, H_E, empile(NORMAL, ENCRE, GRIS, ENCRE))
svg("couleur/nib-empile-sur-sombre.svg", "Nib", L_E, H_E, empile(INVERSE, BLANC, BLANC, GRIS))

# Icône d'app : tuile sombre, symbole à 74 %.
S = 0.74
O = (1 - S) * 128
svg("icones/nib-app-icone.svg", "Nib", 256, 256, teinte([p.map(S, O, O) for p in INVERSE], BLANC, GRIS), bg=ENCRE, rx=57)

# Icône pleine (Apple Touch, maskable) : sans coins arrondis, symbole dans la zone sûre.
S2 = 0.60
O2 = (1 - S2) * 128
svg("icones/nib-icone-carree.svg", "Nib", 256, 256, teinte([p.map(S2, O2, O2) for p in INVERSE], BLANC, GRIS), bg=ENCRE)
# Source du favicon : petite taille, en gris, lisible sur les onglets clairs et sombres.
svg("web/source-favicon.svg", "Nib", 256, 256, teinte(PETIT, GRIS, GRIS))

# Une couleur, en blanc : mêmes dessins que sur fond sombre.
W = "#FFFFFF"
svg("une-couleur/nib-symbole-white.svg", "Nib", 256, 256, teinte(INVERSE, W, W))
svg("une-couleur/nib-horizontal-white.svg", "Nib", L_H, 256, horiz(INVERSE, W, W, W))
svg("une-couleur/nib-empile-white.svg", "Nib", L_E, H_E, empile(INVERSE, W, W, W))
