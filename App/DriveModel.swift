import AppKit
import DiskArbitration
import NetFS
import Network
import Observation

struct Drive: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case system, disk, card, network, image }
    let path: String
    let name: String
    let kind: Kind
    var id: String { path }
    var canEject: Bool { kind != .system }
    var symbol: String {
        switch kind {
        case .system: "internaldrive"
        case .disk: "externaldrive"
        case .card: "sdcard"
        case .network: "externaldrive.connected.to.line.below"
        case .image: "opticaldiscdrive"
        }
    }
}

/// Mounted drives: internal, USB, memory cards and network ones. Updates itself when something is connected.
@MainActor @Observable
final class DriveModel {
    static let shared = DriveModel()

    private(set) var drives: [Drive] = []
    private(set) var servers: [String] = UserDefaults.standard.stringArray(forKey: "servers") ?? []
    private(set) var nearby: [String] = []
    @ObservationIgnored private var browser: NWBrowser?

    private init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DriveModel.shared.refresh() }
            }
        }
    }

    func refresh() {
        Task.detached(priority: .userInitiated) {
            let found = Self.scan()
            await MainActor.run { self.drives = found }
        }
    }

    nonisolated private static func scan() -> [Drive] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
        let session = DASessionCreate(nil)
        return urls.compactMap { url -> Drive? in
            let path = url.path(percentEncoded: false).trimmedSlash
            guard path == "/" || path.hasPrefix("/Volumes/") else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let name = values?.volumeLocalizedName ?? url.lastPathComponent
            if path == "/" { return Drive(path: path, name: name, kind: .system) }
            if values?.volumeIsLocal == false { return Drive(path: path, name: name, kind: .network) }
            var kind = Drive.Kind.disk
            if let session, let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL),
               let info = DADiskCopyDescription(disk) as? [CFString: Any] {
                let bus = info[kDADiskDescriptionDeviceProtocolKey] as? String ?? ""
                let model = (info[kDADiskDescriptionDeviceModelKey] as? String ?? "").lowercased()
                if bus == "Virtual Interface" || model.contains("disk image") { kind = .image }
                else if bus == "Secure Digital" || model.contains("card") || model.contains("sd") && info[kDADiskDescriptionMediaRemovableKey] as? Bool == true { kind = .card }
            }
            return Drive(path: path, name: name, kind: kind)
        }
        .sorted { ($0.kind == .system ? 0 : 1, $0.name) < ($1.kind == .system ? 0 : 1, $1.name) }
    }

    func eject(_ drive: Drive) async -> String? {
        AppModel.shared.left.leave(volume: drive.path)
        AppModel.shared.right.leave(volume: drive.path)
        try? await Task.sleep(for: .milliseconds(200))
        let error: Error? = await withCheckedContinuation { done in
            FileManager.default.unmountVolume(at: URL(fileURLWithPath: drive.path), options: [.allPartitionsAndEjectDisk, .withoutUI]) { done.resume(returning: $0) }
        }
        refresh()
        return error.map { $0.localizedDescription }
    }

    // MARK: Network

    /// "nas.local/zdjecia" → smb://nas.local/zdjecia. Passwords never belong in an address; macOS asks for them itself.
    nonisolated static func address(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        while s.hasPrefix("/") { s.removeFirst() }
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "smb://" + s }
        guard var parts = URLComponents(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URLComponents.init(string:)),
              let scheme = parts.scheme?.lowercased(), ["smb", "afp", "nfs", "http", "https", "ftp", "cifs"].contains(scheme),
              parts.host?.isEmpty == false else { return nil }
        parts.password = nil
        return parts.url
    }

    /// Mounts the share with the standard macOS sign-in window. Returns the folder it appeared in.
    func connect(_ url: URL) async -> Result<String, PosixError> {
        let result: (Int32, [String]) = await withCheckedContinuation { done in
            var request: AsyncRequestID?
            let options = NSMutableDictionary(dictionary: [kNAUIOptionKey: kNAUIOptionAllowUI])
            NetFSMountURLAsync(url as CFURL, nil, nil, nil, options as CFMutableDictionary, nil, &request, .main) { status, _, points in
                done.resume(returning: (status, points as? [String] ?? []))
            }
        }
        refresh()
        guard result.0 == 0 || result.0 == EEXIST, let point = result.1.first else { return .failure(PosixError(code: result.0 == 0 ? ENOENT : result.0)) }
        let text = url.absoluteString
        servers = [text] + servers.filter { $0 != text }.prefix(9)
        UserDefaults.standard.set(servers, forKey: "servers")
        return .success(point)
    }

    func forget(_ server: String) {
        servers.removeAll { $0 == server }
        UserDefaults.standard.set(servers, forKey: "servers")
    }

    func startBrowsing() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            let names = results.compactMap { r -> String? in if case .service(let name, _, _, _) = r.endpoint { name } else { nil } }.sorted()
            MainActor.assumeIsolated { DriveModel.shared.nearby = names }
        }
        b.start(queue: .main)
        browser = b
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }
}
