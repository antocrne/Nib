# Nib

Nib copie des fichiers vers des disques et des NAS, puis **relit chaque fichier copié** pour vérifier qu'il est identique à l'original. Chaque copie suit quatre phases : **analyse (sans rien écrire) → plan → copie → vérification**.

Trois portes d'entrée, un seul moteur :

- **la fenêtre**, pour préparer une copie : choisir → analyser → (décider) → copier et vérifier → bilan, vers **une ou plusieurs destinations** ;
- **la barre des menus**, pour suivre toutes les copies en cours et les dernières terminées ;
- **le Finder** : clic droit, « Copier avec Nib », puis clic droit sur la destination, « Coller avec Nib ». Si rien ne demande de décision, la copie démarre seule, sans ouvrir de fenêtre.

Et autour : **historique** (⌘Y) avec « Copier aussi vers… », **destinations favorites et récentes**, **préréglages**, **manifeste de contrôle**, accueil au premier lancement, ouverture à la connexion.

Caractéristiques :

- macOS 26 minimum, Swift 6, SwiftUI, Swift Concurrency. Aucune dépendance tierce : xxHash64 est réimplémenté en Swift, SHA-256 vient de CryptoKit.
- **Langue : celle du Mac.** Français si macOS est en français, anglais s'il est en anglais, anglais pour toute autre langue. Pour forcer une langue : Réglages Système › Général › Langue et région › Applications › Nib.
- Thème noir graphite : aucune couleur d'accent, action principale blanche sur noir. Les seules couleurs sont celles des états : vert (vérifié), orange (vérification en cours, décision), rouge (échec ou action irréversible). Un léger halo signale la progression, la validation et les erreurs.
- Apparence réglable (⌘,) : **Sombre** (par défaut), Clair, ou Automatique (suit macOS).
- Données : `~/Library/Application Support/Nib` (copies en cours, historique, débits mesurés).
- Distribution hors App Store, sans sandbox. Pour l'instant, signature locale ad hoc : Nib est destiné à ce Mac.

Nib 2.0 remplace l'ancienne version (1.0) : nouvelle interface, même moteur. Les données de la version 1.0 n'ont pas été reprises.

## Compiler et lancer

```bash
cd ~/Documents/Programmation/Nib && xcodegen generate
```

Ouvrir `Nib.xcodeproj`, schéma **Nib**, puis ⌘R. Relancer `xcodegen generate` après chaque ajout ou suppression de fichier.

Une post-action du schéma recopie l'app compilée dans `/Applications/Nib.app` après chaque build réussi : l'extension Finder pointe ainsi toujours vers une seule copie de l'app.

Pour installer la version de tous les jours (optimisée, Release) :

```bash
xcodebuild -project Nib.xcodeproj -scheme Nib -configuration Release -destination 'platform=macOS' -derivedDataPath build/DerivedData build
```

Si le Finder ou le Dock gardent une ancienne icône : `touch /Applications/Nib.app` puis `killall Dock`.

### Activer l'extension Finder

Une fois : cocher **Nib** dans les extensions du Finder de Réglages Système. L'accueil, le panneau de la barre des menus et les réglages de Nib ont un bouton qui ouvre directement le bon écran.

### Lancer sur une source et une destination (Debug)

```bash
open /Applications/Nib.app --args -NibSource ~/Pictures/Carte -NibDestination /Volumes/Sauvegarde
```

### Tests du moteur

```bash
cd ~/Documents/Programmation/Nib/Packages/NibCore && swift test
```

## Comportement

| Règle | Pourquoi |
|---|---|
| Un dossier se copie lui-même (`Sauvegarde/Photos/…`), comme dans le Finder | Comme le Finder, sans surprise |
| La vérification est toujours active | C'est la promesse de Nib |
| L'analyse démarre seule dès que la source et la destination sont choisies | Un clic de moins, rien n'est écrit pendant l'analyse |
| Barre de progression : copie blanche puis verte une fois finie ; vérification orange puis verte si tout est arrivé intact (rouge sinon) | On voit d'un coup d'œil où en est la copie et si elle est sûre |
| Conflits : une seule question pour tout le lot (Ignorer, Remplacer, Garder les deux) | « Remplacer » rend le bouton rouge : « Remplacer et copier » |
| Collage depuis le Finder avec des conflits : la fenêtre s'ouvre sur la décision ; si un choix est en préparation dans la fenêtre, le collage attend dans la barre des menus (point sur l'icône) | Nib ne remplace jamais un fichier sans qu'on le lui demande |
| Noms interdits sur la destination (exFAT, SMB…) : adaptés automatiquement et signalés | Rien ne bloque pour un caractère |
| Fichiers illisibles : listés à part, le reste est copié | Une erreur ne bloque jamais le lot |
| Annuler et mettre en pause sont neutres (gris) | Ce sont des choix, pas des erreurs |
| Fermer la fenêtre laisse Nib dans la barre des menus ; l'icône du Dock n'apparaît qu'avec une fenêtre ouverte | Les copies continuent |
| Notification à la fin d'une copie, quand Nib n'est pas au premier plan | Pas besoin de surveiller |
| Plusieurs destinations : clic = cette destination seule ; « + » ou ⌘-clic = copier aussi vers celle-ci | Une carte vers deux disques en une seule opération |
| Les destinations sont copiées l'une après l'autre, chacune analysée, copiée et vérifiée | La file d'attente ne lit pas deux fois la même source en même temps ; le cœur de copie du moteur n'est pas modifié |
| Une destination bloquée (espace, lecture seule) peut être retirée : la copie part vers les autres | Un disque plein ne bloque pas toute l'opération |
| Favoris (étoile) en tête de liste, puis les disques branchés, puis jusqu'à trois dossiers récents | Les destinations habituelles sont à un clic |
| Préréglage : des destinations et leurs options (manifeste, éjection à la fin), en une pastille au-dessus de la liste | Une routine (« Carte caméra ») en un clic |
| Manifeste de contrôle (Réglages ou préréglage) : l'empreinte de chaque fichier, déposée à la racine de la destination ; expliqué dans les Réglages, l'écran Prêt, le bilan et l'historique | Revérifier une copie des mois plus tard, ou prouver qu'elle est identique, même sans Nib (`shasum -a 256 -c`, `xxhsum -c`) |
| Historique : recherche, bilan de chaque copie, manifeste, fichiers à vérifier, « Copier aussi vers… » si la source est encore branchée | Une deuxième sauvegarde de la même carte en un clic |
| Accueil en trois étapes au premier lancement : ce que fait Nib, l'extension Finder, l'ouverture à la connexion | L'extension Finder ne se découvrait pas seule |
| ⌘N n'efface rien pendant une copie | Aucun travail en route ne se perd |
| Quitter pendant une copie demande confirmation ; la copie reprend au lancement suivant | Rien n'est perdu |

## Structure

```
Nib/
├── project.yml                  Description XcodeGen (app + extension Finder)
├── Nib/                         Application SwiftUI
│   ├── App/
│   │   ├── NibApp.swift         Scènes (fenêtre, barre des menus, réglages), cycle de vie, liens nib://
│   │   ├── Engine.swift         Le moteur partagé : file d'attente, copies en cours, historique
│   │   ├── CopyFlow.swift       Le parcours de la fenêtre (une ou plusieurs destinations)
│   │   ├── PasteCenter.swift    Collages depuis le Finder : analyse en arrière-plan, départ automatique
│   │   ├── AnalysisDigest.swift Résumé de l'analyse pour l'interface (conflits, problèmes groupés)
│   │   ├── Destinations.swift   Disques et volumes réseau branchés, dossier choisi
│   │   ├── Preferences.swift    Favoris, récents, préréglages, manifeste, accueil, ouverture à la connexion
│   │   ├── Notifier.swift       Notifications de fin de copie
│   │   ├── Appearance.swift     Sombre, Clair, Automatique
│   │   └── Format.swift         Tailles, durées, nombres et pourcentages dans la langue de l'app
│   ├── Views/                   Thème, fenêtre, choix, cartes, progression, bilan, historique,
│   │                            accueil, barre des menus, réglages, symbole de Nib
│   └── Resources/               Icône (Icon Composer, graphite), Localizable.xcstrings (anglais),
│                                InfoPlist.xcstrings (autorisations en anglais)
├── NibFinderExtension/          Extension Finder sandboxée : menu contextuel uniquement
├── Shared/FinderClipboard.swift Presse-papiers partagé entre l'extension et l'app
├── Packages/NibCore/            Le moteur, Swift Package indépendant (sans AppKit ni SwiftUI)
├── Scripts/make_icon.swift      Génère les calques de l'icône et l'icône de la barre des menus
└── Design/Logo/                 Kit du logo
```

### Traduction

Les textes sont écrits en français dans le code. `Nib/Resources/Localizable.xcstrings` et `NibFinderExtension/Localizable.xcstrings` fournissent l'anglais ; `Nib/Resources/InfoPlist.xcstrings`, les demandes d'autorisation en anglais. `CFBundleDevelopmentRegion` vaut `en` : c'est la langue de secours. Les messages du moteur suivent la langue de l'app (`NibCore/Support/L10n.swift`).

Après l'ajout d'un texte, Xcode l'ajoute au catalogue à la compilation ; sa traduction anglaise reste à saisir dans l'éditeur du catalogue.

### Icône

L'icône est `Nib/Resources/AppIcon.icon` (Icon Composer) : deux calques dessinés par code, aux couleurs graphite dans `icon.json`. Pour régénérer les calques ou l'icône de la barre des menus :

```bash
cd ~/Documents/Programmation/Nib && swift Scripts/make_icon.swift svg Nib/Resources/AppIcon.icon/Assets
```

```bash
cd ~/Documents/Programmation/Nib && swift Scripts/make_icon.swift menubar Nib/Resources/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon.svg
```

Le kit du logo (`Design/Logo/kit`) est en noir graphite, comme l'app : encre `#0B0B0E`, blanc cassé `#F5F5F7`, gris `#8E8E93`. Ses dessins viennent de `Design/Logo/generer_kit.py` ; son guide d'usage est `Design/Logo/kit/GUIDE.md`.

### Signature et distribution

Le projet signe en ad hoc (`CODE_SIGN_IDENTITY: "-"`). Pour distribuer l'app :

1. dans `project.yml`, renseigner `DEVELOPMENT_TEAM` et remplacer l'identité par `Developer ID Application` ;
2. archiver (Product › Archive), notariser (`xcrun notarytool submit … --wait`), puis agrafer le ticket (`xcrun stapler staple`).

## Le moteur (NibCore)

`NibCore` n'importe ni AppKit ni SwiftUI. Une ligne de commande pourrait l'utiliser telle quelle.

### Flux de données

```
AnalysisRequest(sources, destination, options)
        │  Analyzer.analyze()            — aucune écriture
        ▼
AnalysisResult (éléments classés + problèmes + volumes + profil d'I/O)
        │  PlanBuilder.build(décisions)  — fonction pure, recalculée à chaque choix de l'utilisateur
        ▼
CopyPlan (actions : createDirectory / copy / replace / skip + totaux + espace)
        │  JobQueue.enqueue()            — le plan est figé et persisté
        ▼
CopyEngine.run()  →  JobEvent (état, progression)  →  JobQueue  →  Engine (@MainActor)
        │
        ▼
JobReport  →  HistoryStore  (+ export CSV / JSON, manifeste dans la destination)
```

### Phase 1 : analyse sans écriture

1. **Parcours parallèle** de la source et de la destination avec `fts(3)` : le `stat` vient gratuitement, les liens ne sont pas suivis et les points de montage ne sont pas traversés. Les règles d'exclusion s'appliquent pendant le parcours, et un dossier exclu n'est même pas ouvert.
2. **Comparaison en trois étapes**, de la moins coûteuse à la plus coûteuse :
   1. chemin + taille + date, avec une tolérance adaptée au système de fichiers (2 s sur FAT, 1 s sur HFS+/SMB, 1 µs sur APFS) ;
   2. si la taille est identique mais pas la date : **hash partiel** (taille + 64 Kio au début, au milieu et à la fin, soit au plus 192 Kio lus). S'il couvre tout le fichier, la conclusion est immédiate ;
   3. si les hashs partiels sont égaux : **hash complet** XXH64.
3. **Contenu déjà présent ailleurs** : un index par taille de la destination, puis hash partiel et hash complet sur 16 candidats au plus. Un `HashCache` garantit qu'aucun fichier n'est haché deux fois.
4. **Vérifications préalables** : espace disponible (calculé dans le plan, car il dépend des choix de conflits), limite de 4 Go en FAT32, caractères et noms interdits (FAT, exFAT, NTFS, SMB), noms de plus de 255 caractères, chemins de plus de 1 023 octets, permissions, fichiers verrouillés (`uchg`), fichiers ouverts avec un verrou exclusif, collisions de casse ou d'Unicode, destination à l'intérieur de la source, volume en lecture seule.
5. **Fichiers iCloud non téléchargés** : le drapeau `SF_DATALESS` est détecté au `stat`. En plus, `NibCore.configureProcess()` applique `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` à tout le processus : une lecture accidentelle échoue au lieu de télécharger. C'est une garantie du système, pas seulement une précaution du code.

### Phase 2 : plan

- La durée estimée s'appuie sur le débit **mesuré** lors des copies précédentes vers ce volume (`ThroughputStore`, par UUID de volume), ou à défaut sur une valeur typique selon le support. Elle inclut la vérification.
- Conflits : une règle pour tout le lot (ignorer, remplacer, garder les deux, garder le plus récent), modifiable fichier par fichier dans le moteur. Nib propose les trois premières, pour tout le lot.
- Les éléments écartés par les **règles d'exclusion** (`.DS_Store`, `._*`, `~$*`, `*.swp`…) sont comptés.
- Le moteur sait aussi exporter une simulation (dry run) en CSV ou JSON ; Nib ne la propose pas pour l'instant.

### Phase 3 : copie

`FileCopier` copie chaque fichier en cinq étapes :

1. écriture dans `.nib-<tâche>-<n>.partial` (fichier caché) dans le dossier cible. L'empreinte de la source est calculée **pendant** la lecture, donc la vérification n'aura qu'à relire la copie ;
2. `fsync`, ou `F_FULLFSYNC` en option, et préallocation (`F_PREALLOCATE`). Au-delà de 16 Mo, la lecture et l'écriture se font avec `F_NOCACHE` ;
3. copie des métadonnées avec `copyfile(COPYFILE_METADATA)` : attributs étendus, tags, Finder info, fork de ressources, ACL et permissions. Sur les volumes qui ne gèrent pas tout, le repli conserve ce qui peut l'être et le signale ;
4. pose exacte des dates de création et de modification, à la nanoseconde (`setattrlist`, `utimensat`), puis contrôle que la source n'a pas changé pendant la copie ;
5. **renommage atomique** : `renamex_np(RENAME_EXCL)` pour un nouveau fichier, ce qui refuse d'écraser un fichier apparu entre-temps, et `rename` seulement pour un remplacement confirmé. Un fichier verrouillé est re-verrouillé après le renommage.

Autres comportements de la copie :

- **Clonage APFS** (`COPYFILE_CLONE_FORCE`) quand la source et la destination sont sur le même volume : instantané et sans espace supplémentaire.
- **Liens symboliques** recréés à l'identique. Les **packages** (`.app`, `.photoslibrary`) sont copiés comme des dossiers, avec leur contenu, leurs liens internes et leurs attributs.
- **Profil d'I/O** selon le support (SSD, disque dur, réseau, détecté via IOKit) :
  - SSD : deux files simultanées, l'une pour les gros fichiers, l'autre pour les petits fichiers traités par lots dans l'ordre des dossiers ;
  - disque dur : un seul flux, dans l'ordre des inodes ;
  - réseau : parallélisme modéré et gros tampons.
- **Erreurs** : une erreur ne bloque jamais le lot. Les erreurs transitoires (réseau, disque occupé, fichier en cours d'écriture, fichier verrouillé par une autre app) sont réessayées par passes successives, avec un délai croissant de 2 s à 30 s. Les autres erreurs sont listées dans le rapport.
- **Volume débranché** : la tâche passe en « en attente du volume » et le retrouve par son **UUID** (ou son adresse de remontage pour un partage réseau, qui n'a en général pas d'UUID), même s'il est remonté sous un autre nom. Elle nettoie alors les fichiers temporaires et reprend seule. La racine de la destination n'est jamais recréée : cela écrirait sur le disque de démarrage à la place du volume absent.
- **Source ou destination déplacée** : un élément renommé ou déplacé dans son volume est suivi par son bookmark, sauf s'il est parti à la corbeille. Une source disparue n'arrête pas le lot : ses fichiers échouent un par un. Si la destination a disparu, la tâche le dit et attend qu'elle revienne ou qu'on l'annule.
- **Quitter pendant une copie** : fermer la fenêtre laisse Nib et les copies actifs dans la barre des menus (« Ouvrir Nib » dans le panneau rouvre la fenêtre). Quitter demande confirmation, puis enregistre l'état pour une reprise sans perte.
- **Destination pleine** : la tâche se met en pause avec un message clair et reprend après que l'utilisateur a libéré de l'espace.
- **Pause, reprise et annulation** : la pause est un point de contrôle entre deux blocs. L'annulation supprime les fichiers temporaires et les dossiers créés restés vides. Les fichiers déjà copiés, complets, sont conservés.
- **Confort** : veille empêchée (`IOPMAssertion`), notification à la fin et éjection optionnelle du volume.
- **Options du moteur sans interface pour l'instant** (`CopyOptions`) : limitation de débit (seau à jetons partagé), priorité I/O basse (`IOPOL_THROTTLE`), comparaison stricte, `F_FULLFSYNC`, manifeste, SHA-256, règle de conflit par défaut, nombre de tentatives. Elles restent disponibles pour une future ligne de commande.

### Phase 4 : vérification

- Chaque copie est relue depuis le support et son empreinte comparée à celle de la source calculée pendant la copie. `F_NOCACHE` seul ne suffit pas, car il n'évince pas les pages déjà en mémoire : le fichier est d'abord retiré du cache avec `msync(MS_INVALIDATE)`.
- En cas d'écart, le fichier est **recopié une fois** puis revérifié, même si un volume disparaît entre-temps, et même s'il est verrouillé.
- Les clones APFS partagent leurs données avec la source : ils ne sont ni relus ni hachés.
- Le **manifeste optionnel** est compatible `xxhsum -c` et `shasum -a 256 -c`.
- Le rapport final indique les fichiers copiés, ignorés, exclus, en échec et vérifiés, la durée active et le débit moyen.
- **« Terminée » signifie que tout ce qui était prévu est arrivé intact.** Un élément bloqué par l'analyse, illisible ou jamais traité donne « Terminée avec des problèmes », et figure dans la liste des problèmes du rapport.

### Modèle de persistance

```
~/Library/Application Support/Nib/
  Jobs/<uuid>/
    job.json        JobRecord : description, options, ancres de volumes, état, durée active
    plan.jsonl      plan figé, un élément par ligne (écrit une seule fois, atomiquement)
    journal.jsonl   journal en ajout seul : dernier état de chaque élément (+ empreinte)
    report.json     rapport final, avant archivage
    scan-issues.json  éléments que le parcours n'a pas pu inclure dans le plan
  History/<uuid>.summary.json + <uuid>.report.json
  throughput.json   débit mesuré par volume
```

Le format sépare ce qui ne change jamais (le plan), ce qui change rarement (le record) et ce qui change en permanence (le journal). Ainsi, aucun gros fichier n'est réécrit pendant la copie.

Le journal est écrit en mémoire tampon et vidé sur disque (`fsync`) au moins une fois par seconde. Après un plantage, une dernière ligne tronquée est ignorée.

L'ordre du renommage atomique garantit qu'un fichier visible est complet. À la reprise, `reconcile()` traite donc tout nouveau fichier présent avec la taille et la date de la source (à la précision du système de fichiers près) comme déjà copié, sans le recopier, de même qu'un lien symbolique qui a la même cible (c'est testé). Il ne lui manque que son empreinte, que la vérification recalcule.

Les fichiers temporaires ont un nom déterministe. Ils sont retrouvés et supprimés à la reprise. Ceux qu'aucune tâche connue ne peut reprendre (copie annulée pendant que le volume était absent) sont supprimés à la prochaine copie vers ce dossier.

### Choix techniques justifiés

| Choix | Raison |
|---|---|
| `fts` plutôt que `FileManager.enumerator` | Le `stat` est fourni par le parcours, sans appel de plus. Nettement plus rapide sur des centaines de milliers d'entrées. |
| Copie des données par boucle `read`/`write` plutôt que `copyfile(DATA)` | Permet de hacher la source pendant la copie (une lecture évitée à la vérification), de limiter le débit, de mettre en pause entre deux blocs, et d'appliquer `F_NOCACHE` et `F_PREALLOCATE`. |
| `copyfile(METADATA)` pour les métadonnées | C'est l'API système qui sait copier attributs étendus, ACL et fork de ressources sur tous les systèmes de fichiers. |
| XXH64 en Swift pur | Plusieurs Go/s en Release, donc jamais le facteur limitant face à un disque. Aucune dépendance, et conforme aux vecteurs officiels (testé). SHA-256 reste disponible pour un manifeste de type preuve. |
| JSON Lines + écritures atomiques plutôt que SQLite | Résiste naturellement aux plantages, se lit pour le diagnostic, sans dépendance. Si l'historique devait un jour être interrogé finement, SQLite (inclus dans macOS) serait la migration naturelle. |
| `actor JobQueue` + moteur sur des threads GCD | Les appels POSIX bloquants ne monopolisent jamais le pool coopératif de Swift Concurrency (`runBlocking`). Le parallélisme est borné par des `TaskGroup`. |
| `NSCondition` pour la pause | Un thread d'I/O en pause s'endort réellement, sans scrutation, et l'annulation le réveille immédiatement. |
| Ancre de volume (UUID + chemin dans le volume + bookmark) | Retrouve une destination remontée sous un autre nom (« Disque 1 »). Les *security-scoped* bookmarks ne servent à rien sans sandbox : l'app stocke des bookmarks classiques. |
| Sans sandbox, Developer ID | Accès direct aux volumes, IOKit, montages SMB et accès complet au disque possible, comme Carbon Copy Cloner ou ChronoSync. Les accès aux volumes amovibles et réseau passent par les invites TCC du système, avec des messages explicites (`NS…UsageDescription`). |

### Tests

74 tests (Swift Testing), dont certains sur de vraies images disque.

| Suite | Cas |
|---|---|
| Hachage | Vecteurs officiels XXH64, équivalence streaming / une passe, hash partiel (petit et gros fichier), SHA-256 |
| Détection des doublons | Identiques (métadonnées), même taille et contenu différent (hash partiel), taille différente, mode strict, **gros fichiers** (différence hors des blocs échantillonnés → hash complet), **renommés / déplacés**, **source verrouillée**, destination verrouillée, **fichier en cours d'utilisation**, Unicode NFD/NFC et casse |
| Plan et règles | Garder les deux, garder le plus récent, choix fichier par fichier, espace insuffisant, destination dans la source, règles exFAT/FAT/SMB, renommage de dossiers, exclusions, échappement CSV, **journal tronqué**, options rétrocompatibles |
| Dossier déposé | Contenu comparé à tout le contenu de la destination (identiques, déplacés, nouveaux), copie directe à la racine avec reprise après plantage, contenu copié dans le dossier parent, fichier seul |
| Non-régression | Vérification sur le support réel (HFS+, APFS, exFAT), recopie interrompue, fichier verrouillé réparé, éléments non copiés signalés, sous-dossiers fusionnés, source ou destination disparue, reprise en exFAT et FAT32, quitter puis reprendre, pause et file d'attente, clones, temporaires orphelins, rapports anciens lisibles |
| Récupération | Tous les formats retrouvés à l'octet près dans des données aléatoires, faux en-têtes ignorés, fichiers tronqués écartés, filtre par famille, **fichiers supprimés de vrais volumes FAT32 et exFAT retrouvés avec leur nom, leur dossier et leur date** (nom court 8.3, nom long, dossier supprimé, type inconnu), fichiers présents laissés de côté ou inclus sur demande, destination sur le disque analysé refusée |
| Moteur | Copie complète (contenu, dates à la ns, permissions, attributs étendus, liens, manifeste, nouvelle analyse vide), **annulation propre**, **reprise après plantage** (fichier partiel nettoyé, rien de recopié inutilement), **volume débranché puis rebranché**, jamais d'écrasement d'un fichier apparu, **corruption détectée et réparée**, remplacement confirmé, clonage APFS, file d'attente séquentielle sur un même disque |

### Limites connues du moteur

- Les liens physiques (hard links) sont copiés comme des fichiers indépendants. Les fichiers creux (sparse) perdent leurs trous.
- La comparaison par métadonnées suppose, comme rsync et Finder, qu'un fichier de même taille et de même date est identique. Le mode strict lève cette hypothèse.
- Les fichiers iCloud non téléchargés sont signalés et ignorés. Leur téléchargement, avec l'accord explicite de l'utilisateur, est prévu dans une version ultérieure.
- La détection « présent ailleurs » se limite aux sous-dossiers de la destination qui reçoivent la copie, pas à tout le disque.

### Récupération de fichiers supprimés (en attente)

**En attente : le code est dans `NibCore/Recovery` et ses tests passent, mais Nib ne propose pas cette fonction. Elle pourrait devenir une app à part.** Elle retrouve les fichiers supprimés d'une carte mémoire, d'une clé USB ou d'un disque externe, y compris après un formatage rapide. Elle est codée dans `NibCore/Recovery`, sans dépendance.

- **Noms, dossiers et dates (FAT12/16/32, exFAT)** : à la suppression, ces systèmes de fichiers ne font que marquer l'entrée de répertoire comme libre. `FileSystemIndex` trouve les volumes (support entier, table MBR ou GPT) et parcourt tous les répertoires, y compris ceux des dossiers supprimés. Il relève le nom, la taille, les dates et le premier cluster de chaque fichier :
  - FAT : le nom long survit à la suppression. La somme de contrôle du nom long redonne la première lettre effacée du nom court. Sans nom long (nom 8.3 comme `IMG_0001.JPG`), cette lettre vient du fichier AppleDouble `._IMG_0001.JPG` écrit par macOS, ou d'un voisin au nom semblable ; sinon elle devient `_`.
  - exFAT : le nom complet survit. La somme de contrôle de l'ensemble d'entrées confirme qu'elles n'ont pas été réécrites.
  - Les dates FAT sont en heure locale : comme macOS, Nib applique le décalage horaire actuel, ce qui redonne la date qu'affichait le Finder.
- **Principe (file carving)** : `RecoveryEngine` lit ensuite le support de bout en bout, secteur par secteur, et cherche au début de chaque secteur un en-tête connu (`FileSignature`). Il suit la structure du format pour trouver la fin du fichier : segments JPEG jusqu'à FFD9, blocs PNG jusqu'à IEND, boîtes ISO BMFF (MOV, MP4, HEIC, CR3, M4A), répertoires TIFF (TIFF, DNG, CR2, NEF, ARW, PEF), RIFF (WAV, AVI, WebP), répertoire central ZIP (DOCX, XLSX, PPTX, EPUB), dernier `%%EOF` d'un PDF. Un fichier dont la structure ne tient pas n'est pas retenu. Un fichier reconnu qui commence là où commençait un fichier de l'index prend son nom, son dossier et ses dates ; sinon il va dans « Fichiers sans nom/JPG/f0000123456.jpg ». La lecture complète retrouve aussi les fichiers d'un disque reformaté, dont les répertoires ont disparu.
- **Autres types** : un fichier supprimé d'un type sans signature connue (texte, XMP, MP3…) est recopié d'après son entrée de répertoire si son premier cluster est libre. Son contenu n'est pas vérifiable : le bilan le signale.
- **Fichiers encore présents** : par défaut, ils sont reconnus mais pas recopiés. Une option les inclut.
- **Lecture seule** : rien n'est jamais écrit sur le support analysé. Une destination sur le même disque physique (même partition, autre partition ou conteneur APFS) est refusée, car elle pourrait écraser ce qu'on cherche (`RecoverableDisk.checkDestination`).
- **Accès au disque brut** : `/dev/rdiskN` n'est lisible que par root. `authopen` (outil du système) affiche la demande d'autorisation, ouvre le périphérique et renvoie le descripteur à l'app par un socket Unix. L'app ne tourne jamais en root et n'installe aucun outil privilégié. Une image disque (`.dmg` brut, `.img`) s'analyse sans autorisation.
- **Secteurs défectueux** : une zone illisible est relue secteur par secteur ; chaque secteur perdu est remplacé par des zéros et compté dans le bilan.
- **Limites** : un fichier fragmenté n'est retrouvé que si ses morceaux se suivent (le cas le plus courant sur une carte d'appareil photo, et toujours le cas d'un fichier exFAT marqué contigu). Les noms ne sont retrouvés que sur FAT et exFAT, pas sur APFS, HFS+ ni NTFS. Le disque interne du Mac n'est pas proposé : il est chiffré et le SSD efface les blocs libérés (TRIM) peu après une suppression. Pour des formats exotiques, PhotoRec (GPL, ligne de commande) en reconnaît plusieurs centaines.
