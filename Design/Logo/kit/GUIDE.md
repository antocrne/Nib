# Nib — guide d'usage du logo

## 1. Le logo

**Idée :** deux pièces identiques s'emboîtent. Retournée à 180°, chacune tombe exactement sur l'autre : l'original et sa copie.

| Version | Quand l'utiliser | Fichier (sans extension) |
|---|---|---|
| Horizontale | Par défaut : site, README, documents | `couleur/nib-horizontal-sur-clair` · `-sur-sombre` |
| Empilée | Formats hauts ou carrés | `couleur/nib-empile-sur-clair` · `-sur-sombre` |
| Symbole | Là où le nom est déjà présent | `couleur/nib-symbole-sur-clair` · `-sur-sombre` |
| Symbole petit | De 16 à 23 px, barre des menus | `master/nib-symbole-petit` |
| Mot seul | Là où le symbole est déjà présent | `master/nib-mot` |
| Icône d'app | Icône d'application, profils | `icones/nib-app-icone` |

Les autres fichiers :

- `master/` : dessins de référence, en noir.
- `une-couleur/` : noir ou blanc.
- `web/` : favicon et icônes web.
- `png/` : images prêtes à l'emploi.

## 2. Zone de protection

Laissez autour du logo un espace vide au moins égal à la largeur d'un bras du symbole, soit un quart de sa hauteur. Cet espace suit la taille du logo.

## 3. Taille minimale

| Version | Écran | Impression |
|---|---|---|
| Horizontale | 24 px de haut | 20 mm de large |
| Empilée | 64 px de haut | 15 mm de large |
| Symbole | 24 px | 8 mm |
| Symbole petit | 16 px | 5 mm |

## 4. Couleurs

Depuis Nib 2.0, le logo est en **noir graphite**, comme l'app : aucune couleur, seulement l'encre, le blanc cassé et le gris. Le violet de la version 1.0 n'est plus utilisé.

| Nom | HEX | RGB | CMJN (calcul, à valider) | Rôle |
|---|---|---|---|---|
| Encre | `#0B0B0E` | 11 11 14 | 21 21 0 95 | Seconde pièce et mot sur fond clair, fond de l'icône |
| Blanc cassé | `#F5F5F7` | 245 245 247 | 1 1 0 3 | Première pièce et mot sur fond sombre |
| Gris | `#8E8E93` | 142 142 147 | 3 3 0 42 | Seconde pièce sur fond sombre, première sur fond clair, favicon |

Ce sont aussi les couleurs de l'app (`Nib/Views/Theme.swift`) et de l'icône (`Nib/Resources/AppIcon.icon`). Les valeurs CMJN sont converties automatiquement : faites-les valider par l'imprimeur. Aucune référence Pantone n'est fixée.

**Contrastes :**

| Couleurs | Rapport |
|---|---|
| Blanc cassé sur Encre | 18:1 |
| Gris sur Encre | 6,1:1 |
| Encre sur blanc | 19,6:1 |
| Gris sur blanc | 3,2:1 : suffisant pour le symbole, pas pour du texte |
| Gris sur Blanc cassé | 3:1 : à éviter en petite taille |

**Associations autorisées :**

- Gris + Encre sur fond clair.
- Blanc cassé + Gris sur fond sombre.
- Une seule couleur : noir ou blanc.
- Sur une photo : la version blanche ou noire, sur une zone calme.
- Favicon : la version petite, en Gris, lisible sur les onglets clairs comme sombres.

## 5. Typographie

Le mot « nib » est dessiné, il ne dépend d'aucune police et ne se retape pas. Le point du i reprend la forme du vide central du symbole.

Pour le texte d'accompagnement, utilisez la police système de la plateforme (SF Pro sur Apple), comme l'app. Sa licence limite son usage aux produits Apple : pour un site ou un document imprimé, vérifiez-la ou prenez une autre police.

## 6. À éviter

- Déformer, faire pivoter ou incliner le logo.
- Inverser l'ordre des deux tons ou séparer les deux pièces.
- Réintroduire le violet de la version 1.0, ou toute autre couleur.
- Remplir le vide central.
- Ajouter une ombre, un contour, un dégradé ou un effet.
- Recomposer les associations ou changer le rapport entre le symbole et le mot.
- Utiliser le symbole normal sous 24 px ou le symbole petit au-dessus.

## 7. Fichiers sources

Tous les dessins viennent de `Design/Logo/generer_kit.py` : grille de 8, carrés de 144, décalage de 64, bras de 48, écart de 16 (18 sur fond sombre).

La version petite est calée sur une grille de 16 px. Sa largeur totale fait 14 px et son écart 1 px.

Dans l'app, les calques de l'icône et l'icône de la barre des menus viennent de `Scripts/make_icon.swift` ; les couleurs de l'icône sont dans `Nib/Resources/AppIcon.icon/icon.json`. La barre des menus a son propre dessin, calé sur une image de 18 pt, et l'ancienne plume est conservée dans `Design/Logo/ancien`.
