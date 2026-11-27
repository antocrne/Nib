import Foundation
import Darwin
import IOKit
import IOKit.storage

/// Disque ou partition qu'on peut analyser pour retrouver des fichiers supprimés.
public struct RecoverableDisk: Sendable, Hashable, Identifiable {
    /// Nom BSD (`disk4`, `disk4s1`).
    public var bsdName: String
    public var name: String
    public var size: Int64
    /// Disque entier (toutes ses partitions), plutôt qu'une seule partition.
    public var isWholeDisk: Bool
    public var isInternal: Bool
    public var isDiskImage: Bool
    /// Volume monté sur cette partition, s'il y en a un.
    public var mountPoint: String?

    public var id: String { bsdName }
    /// Périphérique « brut » : lectures non bufferisées par le noyau, nettement plus rapides.
    public var devicePath: String { "/dev/r\(bsdName)" }

    /// Disques et partitions présents, hors volumes APFS synthétisés (qu'on analyse par leur
    /// partition physique) et partitions EFI.
    public static func list() -> [RecoverableDisk] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMedia"), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        let mounted = mountedVolumes()
        var disks: [RecoverableDisk] = []
        while case let media = IOIteratorNext(iterator), media != 0 {
            defer { IOObjectRelease(media) }
            guard let bsdName = property(media, kIOBSDNameKey) as? String,
                  let size = (property(media, kIOMediaSizeKey) as? NSNumber)?.int64Value, size > 0,
                  !hasAncestor(media, conformingTo: "AppleAPFSContainer"),
                  property(media, kIOMediaContentKey) as? String != "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
            else { continue }

            let location = protocolCharacteristic(media, "Physical Interconnect Location")
            let interconnect = protocolCharacteristic(media, "Physical Interconnect")
            let mountPoint = mounted[bsdName]
            var nameBuffer = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(media, &nameBuffer)
            let nameBytes = nameBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let mediaName = String(decoding: nameBytes, as: UTF8.self).replacingOccurrences(of: " Media", with: "")
            let volumeName = mountPoint.flatMap {
                try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.volumeNameKey]).volumeName
            }
            disks.append(RecoverableDisk(
                bsdName: bsdName,
                name: volumeName ?? (mediaName.isEmpty ? bsdName : mediaName),
                size: size,
                isWholeDisk: (property(media, kIOMediaWholeKey) as? Bool) ?? false,
                isInternal: location == "Internal",
                isDiskImage: interconnect == "Virtual Interface" || location == "File",
                mountPoint: mountPoint))
        }
        return disks.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }

    /// Ouvre le disque en lecture seule. macOS demande le mot de passe d'un administrateur
    /// (`authopen`) : l'app n'a ainsi besoin d'aucun outil privilégié installé à demeure.
    public func open() async throws -> RecoveryMedium {
        let path = devicePath
        return try await runBlocking(qos: .userInitiated) {
            let fd = try AuthorizedOpen.readOnly(path)
            return try RecoveryMedium(descriptor: fd, path: path)
        }
    }

    /// Refuse une destination sur le même disque physique : écrire ailleurs sur ce disque pourrait
    /// réutiliser l'espace des fichiers supprimés, et donc les détruire.
    public func checkDestination(_ destination: URL) throws {
        var fs = statfs()
        guard statfs(destination.path, &fs) == 0 else { return }
        let device = stringFromCTuple(fs.f_mntfromname)
        guard device.hasPrefix("/dev/") else { return }
        let destinationDisks = Self.ancestry(String(device.dropFirst("/dev/".count)))
        if !destinationDisks.isDisjoint(with: Self.ancestry(bsdName)) {
            throw RecoveryError.destinationOnSource
        }
    }

    // MARK: Registre IOKit

    /// Noms BSD du média et de tous les médias dont il dépend (partition, disque, conteneur APFS).
    static func ancestry(_ bsdName: String) -> Set<String> {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return [bsdName] }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        var names: Set<String> = [bsdName]
        while entry != 0 {
            if let name = property(entry, kIOBSDNameKey) as? String { names.insert(name) }
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            entry = result == KERN_SUCCESS ? parent : 0
        }
        return names
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func protocolCharacteristic(_ entry: io_registry_entry_t, _ key: String) -> String? {
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        let value = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, "Protocol Characteristics" as CFString,
                                                    kCFAllocatorDefault, options)
        return (value as? [String: Any])?[key] as? String
    }

    private static func hasAncestor(_ entry: io_registry_entry_t, conformingTo className: String) -> Bool {
        var current = entry
        IOObjectRetain(current)
        defer { if current != 0 { IOObjectRelease(current) } }
        while true {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
            IOObjectRelease(current)
            current = parent
            if IOObjectConformsTo(current, className) != 0 { return true }
        }
    }

    /// Point de montage de chaque volume monté, par nom BSD.
    private static func mountedVolumes() -> [String: String] {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&pointer, MNT_NOWAIT)
        guard count > 0, let pointer else { return [:] }
        var result: [String: String] = [:]
        for fs in UnsafeBufferPointer(start: pointer, count: Int(count)) {
            let device = stringFromCTuple(fs.f_mntfromname)
            guard device.hasPrefix("/dev/") else { continue }
            result[String(device.dropFirst("/dev/".count))] = stringFromCTuple(fs.f_mntonname)
        }
        return result
    }
}

/// Ouverture d'un périphérique protégé par `/usr/libexec/authopen`.
///
/// `authopen` affiche la demande d'autorisation du système, ouvre le fichier avec les droits
/// de l'administrateur et renvoie le descripteur par un socket Unix (`-stdoutpipe`). L'app ne
/// tourne jamais en root et ne voit jamais le mot de passe.
enum AuthorizedOpen {
    static func readOnly(_ path: String) throws -> Int32 {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw RecoveryError.cannotOpen(POSIXFailure.current("socketpair", path))
        }
        defer { close(sockets[0]) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, sockets[1], STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&actions, sockets[0])

        let arguments = ["/usr/libexec/authopen", "-stdoutpipe", "-o", String(O_RDONLY), path]
        let cArguments = arguments.map { strdup($0) } + [nil]
        defer { cArguments.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, arguments[0], &actions, nil, cArguments, environ)
        close(sockets[1])
        guard spawned == 0 else {
            throw RecoveryError.cannotOpen(POSIXFailure(code: spawned, operation: "posix_spawn", path: arguments[0]))
        }

        let fd = receiveDescriptor(sockets[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        guard let fd else { throw RecoveryError.authorizationDenied }
        return fd
    }

    /// Reçoit un descripteur envoyé avec `SCM_RIGHTS`.
    private static func receiveDescriptor(_ socket: Int32) -> Int32? {
        // CMSG_SPACE(sizeof(int)) sur Darwin : en-tête de 12 octets, aligné sur 4, puis l'entier.
        let headerLength = MemoryLayout<cmsghdr>.size
        var control = [UInt8](repeating: 0, count: headerLength + MemoryLayout<Int32>.size)
        var data = [UInt8](repeating: 0, count: 256)
        return data.withUnsafeMutableBytes { dataBuffer -> Int32? in
            control.withUnsafeMutableBytes { controlBuffer -> Int32? in
                var vector = iovec(iov_base: dataBuffer.baseAddress, iov_len: dataBuffer.count)
                return withUnsafeMutablePointer(to: &vector) { vectorPointer -> Int32? in
                    var message = msghdr()
                    message.msg_iov = vectorPointer
                    message.msg_iovlen = 1
                    message.msg_control = controlBuffer.baseAddress
                    message.msg_controllen = socklen_t(controlBuffer.count)
                    var received: Int
                    repeat { received = recvmsg(socket, &message, 0) } while received < 0 && errno == EINTR
                    guard received > 0, message.msg_controllen >= socklen_t(headerLength) else { return nil }
                    let header = controlBuffer.load(as: cmsghdr.self)
                    guard header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_RIGHTS else { return nil }
                    return controlBuffer.load(fromByteOffset: headerLength, as: Int32.self)
                }
            }
        }
    }
}
