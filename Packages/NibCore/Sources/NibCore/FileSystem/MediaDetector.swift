import Foundation
import IOKit
import IOKit.storage

/// Détecte si un volume local est sur SSD ou disque dur, via le registre IOKit.
///
/// Le périphérique BSD du volume (ex. `disk5s1`) est un descendant de l'`IOBlockStorageDevice`
/// physique, qui publie « Device Characteristics » → « Medium Type » (« Solid State » ou
/// « Rotational »). Pour APFS, on remonte le conteneur jusqu'au disque physique.
enum MediaDetector {
    static func mediaKind(bsdDevice: String) -> MediaKind {
        guard bsdDevice.hasPrefix("/dev/") else { return .unknown }
        let bsdName = String(bsdDevice.dropFirst("/dev/".count))

        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return .unknown }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return .unknown }
        defer { IOObjectRelease(service) }

        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let property = IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault, options
        ), let characteristics = property as? [String: Any],
              let medium = characteristics["Medium Type"] as? String
        else { return .unknown }

        switch medium {
        case "Solid State": return .ssd
        case "Rotational": return .hdd
        default: return .unknown
        }
    }
}
