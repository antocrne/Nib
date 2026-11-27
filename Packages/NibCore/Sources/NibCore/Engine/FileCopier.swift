import Foundation
import Darwin

/// Paramètres de copie d'un élément.
struct FileCopyRequest {
    var source: String
    var destination: String
    var temporary: String
    /// Racine de la destination : jamais recréée, son absence signifie que le volume a disparu.
    var destinationRoot: String
    var kind: EntryKind
    /// Remplacement explicitement choisi ; sinon le renommage final refuse d'écraser.
    var replaceExisting: Bool
    /// Recopie de notre propre copie après un échec de vérification : son verrou peut être levé.
    var unlockDestination: Bool
    var allowClone: Bool
    /// Algorithme de l'empreinte calculée pendant la copie (`nil` : pas d'empreinte).
    var hashAlgorithm: HashAlgorithm?
    var bufferSize: Int
    var durability: Durability
    var control: JobControl
    var rateLimiter: RateLimiter?
    var onBytes: (Int) -> Void
}

/// Résultat d'une copie réussie.
struct FileCopyResult: Sendable {
    var hash: String?
    var cloned: Bool
    var bytes: Int64
    /// Métadonnées non conservées (ex. ACL sur un volume qui ne les gère pas).
    var warnings: [String]
}

/// Copie atomique d'un fichier ou d'un lien symbolique.
///
/// Séquence pour un fichier :
/// 1. copie des données dans `.nib-<tâche>-<n>.partial` (caché) dans le dossier cible,
///    en calculant l'empreinte de la source au passage (la vérification n'a plus qu'à relire la copie) ;
/// 2. `fsync` (ou `F_FULLFSYNC`) ;
/// 3. copie des métadonnées : attributs étendus (tags, Finder info, fork de ressources), ACL,
///    permissions, drapeaux, dates de création et de modification ;
/// 4. contrôle que la source n'a pas changé pendant la copie ;
/// 5. renommage atomique vers le nom final (`RENAME_EXCL` pour un nouveau fichier).
///
/// Un fichier partiel n'est donc jamais visible sous son vrai nom, quel que soit le moment de l'interruption.
enum FileCopier {
    static func copy(_ request: FileCopyRequest) throws -> FileCopyResult {
        switch request.kind {
        case .file: return try copyRegularFile(request)
        case .symlink: return try copySymlink(request)
        default: throw CopyFailure.unsupportedFileType(path: request.source)
        }
    }

    static func temporaryName(jobShortID: String, itemID: Int) -> String {
        "\(ExclusionRules.internalTemporaryPrefix)\(jobShortID)-\(itemID)\(ExclusionRules.internalTemporarySuffix)"
    }

    // MARK: - Fichier ordinaire

    private static func copyRegularFile(_ r: FileCopyRequest) throws -> FileCopyResult {
        unlinkQuietly(r.temporary)
        try ensureParentDirectory(of: r.destination, root: r.destinationRoot)

        let input = try openSource(r.source)
        defer { close(input) }
        let sourceStat = try FileStat.fstat(input, path: r.source)
        guard sourceStat.isRegularFile else { throw CopyFailure.unsupportedFileType(path: r.source) }
        guard !sourceStat.isDataless else { throw CopyFailure.sourceIsDataless(path: r.source) }

        // Détection précoce ; la vraie garantie reste `RENAME_EXCL` au moment du renommage.
        if !r.replaceExisting, (try? FileStat.lstat(r.destination)) != nil {
            throw CopyFailure.destinationAppeared(path: r.destination)
        }

        var cloned = false
        var hash: String?
        var warnings: [String] = []

        // Clonage APFS : instantané, ne consomme pas d'espace, conserve tout.
        // Pas d'empreinte ici : un clone n'est pas vérifié, et le manifeste la calcule au besoin.
        if r.allowClone {
            let flags = copyfile_flags_t(COPYFILE_CLONE_FORCE | COPYFILE_ALL | COPYFILE_NOFOLLOW_SRC)
            if copyfile(r.source, r.temporary, nil, flags) == 0 {
                cloned = true
                r.onBytes(Int(sourceStat.size))
            } else {
                unlinkQuietly(r.temporary)
            }
        }

        if !cloned {
            hash = try copyData(from: input, size: sourceStat.size, request: r)
            warnings += applyMetadata(from: r.source, to: r.temporary)
        }

        // La source a-t-elle changé pendant la copie ? (fichier encore en cours d'écriture)
        if let after = try? FileStat.lstat(r.source), !after.sameContentSignature(as: sourceStat) {
            unlinkQuietly(r.temporary)
            throw CopyFailure.sourceModifiedDuringCopy(path: r.source)
        }

        warnings += finalizeAttributes(of: r.temporary, from: sourceStat, cloned: cloned)
        try commit(r.temporary, to: r.destination, replace: r.replaceExisting, unlock: r.unlockDestination)

        // Fichier verrouillé dans Finder : on remet le verrou une fois le fichier en place.
        if sourceStat.flags & FileFlags.userImmutable != 0 {
            if let current = try? FileStat.lstat(r.destination),
               chflags(r.destination, current.flags | FileFlags.userImmutable) != 0 {
                warnings.append(L10n.tr("The lock could not be reapplied on the destination."))
            }
        }
        return FileCopyResult(hash: hash, cloned: cloned, bytes: sourceStat.size, warnings: warnings)
    }

    /// Ouvre la source avec un verrou partagé non bloquant : échoue immédiatement si
    /// une autre application détient un verrou exclusif (fichier « en cours d'utilisation »).
    private static func openSource(_ path: String) throws -> Int32 {
        var fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_SHLOCK | O_NONBLOCK)
        if fd < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
            throw CopyFailure.fileInUse(path: path)
        }
        if fd < 0 && (errno == ENOTSUP || errno == EOPNOTSUPP) {
            // Les volumes réseau ne gèrent pas toujours les verrous.
            fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw POSIXFailure.current("open", path) }
        // Les lectures bloquantes sont souhaitées.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        return fd
    }

    /// Boucle lecture → empreinte → écriture.
    private static func copyData(from input: Int32, size: Int64, request r: FileCopyRequest) throws -> String? {
        let output = open(r.temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw POSIXFailure.current("open", r.temporary) }
        var outputOpen = true
        defer { if outputOpen { close(output) } }

        if size >= FileHasher.noCacheThreshold {
            // Gros fichiers : pas de cache, pour ne pas évincer la mémoire des autres apps
            // et pour que la vérification relise réellement le support.
            _ = fcntl(input, F_NOCACHE, 1)
            _ = fcntl(output, F_NOCACHE, 1)
        }
        _ = fcntl(input, F_RDAHEAD, 1)
        preallocate(output, size: size)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: r.bufferSize, alignment: Int(getpagesize()))
        defer { buffer.deallocate() }
        var hasher = r.hashAlgorithm.map(ContentHasher.init)

        while true {
            try r.control.checkpoint()
            let n = read(input, buffer, r.bufferSize)
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXFailure.current("read", r.source)
            }
            if n == 0 { break }
            var written = 0
            while written < n {
                let w = write(output, buffer + written, n - written)
                if w < 0 {
                    if errno == EINTR { continue }
                    throw POSIXFailure.current("write", r.destination)
                }
                written += w
            }
            hasher?.update(UnsafeRawBufferPointer(start: buffer, count: n))
            r.rateLimiter?.consume(n)
            r.onBytes(n)
        }

        // Durabilité avant renommage : après un plantage, un fichier visible est forcément complet.
        if r.durability == .full {
            if fcntl(output, F_FULLFSYNC) != 0 && fsync(output) != 0 {
                throw POSIXFailure.current("fsync", r.destination)
            }
        } else if fsync(output) != 0 {
            throw POSIXFailure.current("fsync", r.destination)
        }
        outputOpen = false
        guard close(output) == 0 else { throw POSIXFailure.current("close", r.destination) }
        return hasher?.finalizeHex()
    }

    /// Réserve l'espace d'avance : moins de fragmentation et échec immédiat si le disque est plein.
    private static func preallocate(_ fd: Int32, size: Int64) {
        guard size > 1024 * 1024 else { return }
        var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE,
                             fst_offset: 0, fst_length: off_t(size), fst_bytesalloc: 0)
        _ = fcntl(fd, F_PREALLOCATE, &store)
    }

    /// Copie attributs étendus, ACL et attributs POSIX. Repli progressif sur les volumes
    /// qui ne gèrent pas tout (SMB, exFAT) : on conserve ce qui peut l'être et on le signale.
    private static func applyMetadata(from source: String, to destination: String) -> [String] {
        if copyfile(source, destination, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 { return [] }
        var warnings: [String] = []
        if copyfile(source, destination, nil, copyfile_flags_t(COPYFILE_XATTR)) != 0 {
            warnings.append(L10n.tr("Extended attributes (tags, Finder info) could not be preserved."))
        }
        if copyfile(source, destination, nil, copyfile_flags_t(COPYFILE_STAT)) != 0 {
            warnings.append(L10n.tr("Permissions could not be preserved."))
        }
        return warnings
    }

    /// Drapeaux et dates exactes (à la nanoseconde) sur le fichier temporaire.
    private static func finalizeAttributes(of path: String, from source: FileStat, cloned: Bool) -> [String] {
        // Jamais de drapeau « verrouillé » avant le renommage : il l'empêcherait.
        if cloned {
            if let current = try? FileStat.lstat(path), current.flags & FileFlags.anyImmutable != 0 {
                _ = chflags(path, current.flags & ~FileFlags.anyImmutable)
            }
        } else {
            // Données écrites par nous : seuls « caché » et « nodump » sont reportés
            // (jamais `UF_COMPRESSED`, qui décrirait une compression qu'on n'a pas reproduite).
            _ = chflags(path, source.flags & FileFlags.preservedOnDataCopy)
        }
        setCreationDate(path, source.creation)
        var times = [source.access, source.modification]
        if utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW) != 0 {
            return [L10n.tr("The modification date could not be preserved.")]
        }
        return []
    }

    /// Date de création (non gérée par `utimensat`). À poser avant la date de modification.
    private static func setCreationDate(_ path: String, _ time: timespec) {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var value = time
        _ = setattrlist(path, &list, &value, MemoryLayout<timespec>.size, UInt32(FSOPT_NOFOLLOW))
    }

    /// Renommage final atomique.
    private static func commit(_ temporary: String, to destination: String, replace: Bool, unlock: Bool = false) throws {
        if replace {
            if let existing = try? FileStat.lstat(destination), existing.isLocked,
               !unlock || chflags(destination, existing.flags & ~FileFlags.anyImmutable) != 0 {
                unlinkQuietly(temporary)
                throw CopyFailure.destinationLocked(path: destination)
            }
            guard rename(temporary, destination) == 0 else {
                let failure = POSIXFailure.current("rename", destination)
                unlinkQuietly(temporary)
                throw failure
            }
            return
        }
        if renamex_np(temporary, destination, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        switch code {
        case EEXIST:
            unlinkQuietly(temporary)
            throw CopyFailure.destinationAppeared(path: destination)
        case ENOTSUP, EINVAL:
            // Certains systèmes de fichiers (SMB, exFAT) ne gèrent pas RENAME_EXCL.
            if (try? FileStat.lstat(destination)) != nil {
                unlinkQuietly(temporary)
                throw CopyFailure.destinationAppeared(path: destination)
            }
            guard rename(temporary, destination) == 0 else {
                let failure = POSIXFailure.current("rename", destination)
                unlinkQuietly(temporary)
                throw failure
            }
        default:
            unlinkQuietly(temporary)
            throw POSIXFailure(code: code, operation: "rename", path: destination)
        }
    }

    // MARK: - Lien symbolique

    private static func copySymlink(_ r: FileCopyRequest) throws -> FileCopyResult {
        unlinkQuietly(r.temporary)
        try ensureParentDirectory(of: r.destination, root: r.destinationRoot)
        let sourceStat = try FileStat.lstat(r.source)
        let target = try readSymlink(r.source)
        guard symlink(target, r.temporary) == 0 else { throw POSIXFailure.current("symlink", r.temporary) }
        _ = copyfile(r.source, r.temporary, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW))
        var times = [sourceStat.access, sourceStat.modification]
        _ = utimensat(AT_FDCWD, r.temporary, &times, AT_SYMLINK_NOFOLLOW)
        try commit(r.temporary, to: r.destination, replace: r.replaceExisting)
        return FileCopyResult(hash: nil, cloned: false, bytes: 0, warnings: [])
    }

    // MARK: - Dossiers

    /// Crée un dossier. Renvoie `false` s'il existait déjà.
    static func createDirectory(_ path: String, root: String) throws -> Bool {
        if mkdir(path, 0o755) == 0 { return true }
        let code = errno
        if code == EEXIST, let existing = try? FileStat.lstat(path), existing.isDirectory { return false }
        if code == ENOENT {
            try ensureParentDirectory(of: path, root: root)
            if mkdir(path, 0o755) == 0 { return true }
        }
        throw POSIXFailure(code: errno, operation: "mkdir", path: path)
    }

    /// Reporte les métadonnées d'un dossier (après la copie de son contenu, qui modifie sa date).
    static func applyDirectoryMetadata(from source: String, to destination: String) {
        guard let sourceStat = try? FileStat.lstat(source) else { return }
        _ = copyfile(source, destination, nil, copyfile_flags_t(COPYFILE_METADATA))
        _ = chflags(destination, sourceStat.flags & FileFlags.preservedOnDataCopy)
        setCreationDate(destination, sourceStat.creation)
        var times = [sourceStat.access, sourceStat.modification]
        _ = utimensat(AT_FDCWD, destination, &times, 0)
    }

    /// Crée le dossier parent s'il manque, mais jamais la racine de la destination : si elle a disparu,
    /// le volume est débranché, et la recréer écrirait sur le disque de démarrage à la place.
    private static func ensureParentDirectory(of path: String, root: String) throws {
        let parent = (path as NSString).deletingLastPathComponent
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: parent, isDirectory: &isDirectory), isDirectory.boolValue { return }
        guard FileManager.default.fileExists(atPath: root) else {
            throw POSIXFailure(code: ENOENT, operation: "mkdir", path: parent)
        }
        do {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        } catch {
            throw CopyFailure.wrap(error)
        }
    }
}
