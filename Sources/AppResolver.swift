import AppKit
import Darwin

struct AppIdentity {
    /// Stable id used to merge usage: the .app bundle path, the executable path,
    /// or "name:<nettop name>" when the process is already gone.
    let key: String
    let name: String
    let detail: String?
    let path: String?
    let isApp: Bool
}

/// Maps a pid to the app the user would recognise, so that e.g. "Google Chrome
/// Helper" and Safari's WebKit networking process count toward their app.
final class AppResolver {
    private var cache: [Int32: (nettopName: String, identity: AppIdentity)] = [:]
    /// What each (truncated) nettop name resolved to while its process was alive,
    /// for processes that exit before they can be looked up.
    private var byNettopName: [String: AppIdentity] = [:]

    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t
    private let responsiblePid: ResponsibleFunction? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(rtldDefault, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFunction.self)
    }()

    private static let friendlyNames: [String: String] = [
        "kernel_task": "macOS çekirdeği",
        "mDNSResponder": "DNS / ağ servisi",
        "nsurlsessiond": "Arka plan indirmeleri",
        "softwareupdated": "Yazılım Güncelleme",
        "mobileassetd": "Sistem bileşeni indirmeleri",
        "cloudd": "iCloud",
        "bird": "iCloud Drive",
        "fileproviderd": "iCloud Drive (dosya sağlayıcı)",
        "cloudphotod": "iCloud Fotoğraflar",
        "apsd": "Apple bildirim servisi",
        "rapportd": "Cihazlar arası iletişim",
        "identityservicesd": "iMessage / FaceTime servisi",
        "netbiosd": "Ağ paylaşımı (NetBIOS)",
        "sharingd": "AirDrop / Paylaşım",
        "storedownloadd": "App Store indirmeleri",
        "appstoreagent": "App Store",
        "com.apple.WebKit.Networking": "WebKit (web içeriği)",
    ]

    func identity(pid: Int32, nettopName: String) -> AppIdentity {
        if let cached = cache[pid], cached.nettopName == nettopName {
            return cached.identity
        }
        if cache.count > 4000 { cache.removeAll() }
        let identity = resolve(pid: pid, nettopName: nettopName)
        cache[pid] = (nettopName, identity)
        return identity
    }

    private func resolve(pid: Int32, nettopName: String) -> AppIdentity {
        guard let executable = executablePath(pid) else {
            return byNettopName[nettopName] ?? named(nettopName, key: "name:" + nettopName, path: nil)
        }
        let identity = resolve(pid: pid, executable: executable)
        byNettopName[nettopName] = identity
        return identity
    }

    private func resolve(pid: Int32, executable: String) -> AppIdentity {
        if let bundle = outermostAppBundle(executable) {
            return appIdentity(bundle)
        }
        // XPC services (e.g. WebKit networking) do the work for the app that launched them.
        if executable.contains(".xpc/"),
           let responsible = responsiblePid?(pid), responsible > 0, responsible != pid,
           let parentExecutable = executablePath(responsible),
           let bundle = outermostAppBundle(parentExecutable) {
            return appIdentity(bundle)
        }
        return named((executable as NSString).lastPathComponent, key: executable, path: executable)
    }

    private func named(_ processName: String, key: String, path: String?) -> AppIdentity {
        if let friendly = Self.friendlyNames[processName] {
            return AppIdentity(key: key, name: friendly, detail: processName, path: path, isApp: false)
        }
        return AppIdentity(key: key, name: processName, detail: nil, path: path, isApp: false)
    }

    private func appIdentity(_ bundlePath: String) -> AppIdentity {
        AppIdentity(key: bundlePath, name: Self.displayName(ofBundle: bundlePath), detail: nil,
                    path: bundlePath, isApp: true)
    }

    /// The app whose Application Support folder holds the bundle at `path`:
    /// Claude Code in ~/Library/Application Support/Claude -> /Applications/Claude.app.
    static func ownerApp(ofBundle path: String) -> String? {
        guard let range = path.range(of: "/Library/Application Support/"),
              let owner = path[range.upperBound...].split(separator: "/").first else { return nil }
        let app = "/Applications/\(owner).app"
        return app != path && FileManager.default.fileExists(atPath: app) ? app : nil
    }

    /// The name to show for an app bundle: its file name ("Google Chrome"), or
    /// the name it declares when the file is named like an executable
    /// ("claude.app" is "Claude Code").
    static func displayName(ofBundle path: String) -> String {
        var name = FileManager.default.displayName(atPath: path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        if name == name.lowercased(), let info = Bundle(path: path)?.infoDictionary,
           let declared = (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String, !declared.isEmpty {
            return declared
        }
        return name
    }

    private func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// "/Applications/Google Chrome.app/Contents/.../Helper.app/..." -> "/Applications/Google Chrome.app"
    private func outermostAppBundle(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }
}
