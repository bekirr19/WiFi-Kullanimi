import Foundation
import Network
import Security

/// Names the company or service behind a server address ("YouTube",
/// "Instagram / Facebook", "Yerel ağ"…). Traffic is encrypted, so the site
/// itself can't be seen; instead this uses, in order: the certificate the
/// server presents (a YouTube cache inside the ISP says "*.googlevideo.com"),
/// big providers' published address ranges (for servers that show no usable
/// certificate without a site name) and reverse DNS. Results are cached on
/// disk per address.
@MainActor
final class DestinationClassifier {
    nonisolated static let localNetwork = "Yerel ağ (evdeki cihazlar)"
    nonisolated static let unknown = "Tanınmayan sunucular"

    /// Called when a host's label becomes known.
    var onClassified: ((_ host: String, _ label: String) -> Void)?

    private struct Entry: Codable {
        let label: String
        let date: Date
    }

    private var cache: [String: Entry] = [:]
    private var inFlight = Set<String>()
    private var waiting: [String] = []
    private var running = 0
    private var saveScheduled = false
    private let fileURL: URL
    private static let maxConcurrentProbes = 4
    private static let maxAge: TimeInterval = 14 * 24 * 3600

    init(directory: URL) {
        fileURL = directory.appendingPathComponent("servers.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            // Unknown ones are retried each launch: a later version may know them.
            cache = saved.filter { Date().timeIntervalSince($0.value.date) < Self.maxAge && $0.value.label != Self.unknown }
        }
    }

    /// The label for `host` if known; otherwise starts identifying it and returns nil.
    func label(for host: String) -> String? {
        if Address.isLocal(host) { return Self.localNetwork }
        if let entry = cache[host] { return entry.label }
        if inFlight.insert(host).inserted {
            waiting.append(host)
            startNext()
        }
        return nil
    }

    private func startNext() {
        while running < Self.maxConcurrentProbes, !waiting.isEmpty {
            let host = waiting.removeFirst()
            running += 1
            Self.identify(host) { [weak self] label in
                guard let self else { return }
                self.running -= 1
                self.inFlight.remove(host)
                self.cache[host] = Entry(label: label, date: Date())
                self.scheduleSave()
                self.onClassified?(host, label)
                self.startNext()
            }
        }
    }

    private static func identify(_ host: String, completion: @escaping @MainActor (String) -> Void) {
        CertificateProbe.subject(host: host) { subject in
            if let subject, let label = label(forDomain: subject) {
                completion(label)
            } else if let owner = Address.knownOwner(host) {
                completion(owner)
            } else {
                DispatchQueue.global(qos: .utility).async {
                    let label = reverseDNS(host).flatMap { label(forDomain: $0) } ?? unknown
                    DispatchQueue.main.async { MainActor.assumeIsolated { completion(label) } }
                }
            }
        }
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveScheduled = false
                if let data = try? JSONEncoder().encode(self.cache) {
                    try? data.write(to: self.fileURL, options: .atomic)
                }
            }
        }
    }

    // MARK: Names

    /// Domain (from a certificate or reverse DNS) -> label, e.g.
    /// "rr1.sn-u0g3jxaa-n5fk.googlevideo.com" -> "YouTube". Unknown domains are
    /// shown as their registrable part ("example.com.tr").
    nonisolated static func label(forDomain name: String) -> String? {
        var domain = name.lowercased()
        if domain.hasPrefix("*.") { domain.removeFirst(2) }
        if domain.hasSuffix(".") { domain.removeLast() }
        guard domain.contains("."), !domain.hasSuffix(".invalid"), !domain.hasSuffix(".local"),
              Address.bytes(domain) == nil else { return nil }

        let labels = domain.split(separator: ".")
        for start in labels.indices {
            if let service = knownServices[labels[start...].joined(separator: ".")] { return service }
        }
        let twoLevelSuffixes: Set<Substring> = ["com", "net", "org", "gov", "edu", "co", "ac", "gen", "biz", "info", "bel", "k12", "web"]
        let keep = labels.count >= 3 && labels[labels.count - 1].count == 2
            && twoLevelSuffixes.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    private nonisolated static let knownServices: [String: String] = {
        let groups: [String: [String]] = [
            "YouTube": ["googlevideo.com", "youtube.com", "ytimg.com", "ggpht.com", "youtube-nocookie.com", "youtu.be"],
            "Google": ["1e100.net", "google.com", "google.com.tr", "gstatic.com", "googleapis.com",
                       "googleusercontent.com", "gvt1.com", "gvt2.com", "doubleclick.net", "googlesyndication.com",
                       "google-analytics.com", "googletagmanager.com", "googleadservices.com", "gmail.com", "android.com"],
            "Instagram / Facebook": ["facebook.com", "fbcdn.net", "facebook.net", "fb.com", "instagram.com",
                                     "cdninstagram.com", "messenger.com", "fbsbx.com"],
            "WhatsApp": ["whatsapp.net", "whatsapp.com"],
            "Netflix": ["netflix.com", "nflxvideo.net", "nflximg.net", "nflxext.com", "nflxso.net"],
            "Apple": ["apple.com", "icloud.com", "icloud-content.com", "mzstatic.com", "aaplimg.com", "cdn-apple.com",
                      "apple-cloudkit.com", "apple-dns.net", "itunes.com"],
            "Microsoft": ["microsoft.com", "msedge.net", "office.com", "office.net", "office365.com", "live.com",
                          "outlook.com", "windows.net", "windows.com", "azureedge.net", "azurefd.net", "skype.com",
                          "microsoftonline.com", "msn.com", "bing.com", "sharepoint.com", "trafficmanager.net",
                          "teams.microsoft.com", "msauth.net", "msftauth.net"],
            "LinkedIn": ["linkedin.com", "licdn.com"],
            "Akamai (birçok site)": ["akamai.net", "akamaiedge.net", "akamaitechnologies.com", "akamaized.net",
                                     "akamaihd.net", "edgekey.net", "edgesuite.net"],
            "Amazon / AWS (birçok site)": ["amazonaws.com", "cloudfront.net", "amazon.com", "media-amazon.com", "aiv-cdn.net",
                                           "amazontrust.com"],
            "Cloudflare (birçok site)": ["cloudflare.com", "cloudflare.net", "cloudflare-dns.com"],
            "Fastly (birçok site)": ["fastly.net", "fastly.com", "fastlylb.net"],
            "Twitch": ["twitch.tv", "ttvnw.net", "jtvnw.net"],
            "Spotify": ["spotify.com", "scdn.co", "spotifycdn.com"],
            "TikTok": ["tiktok.com", "tiktokcdn.com", "tiktokcdn-eu.com", "tiktokv.com", "byteoversea.com", "ibytedtos.com"],
            "X (Twitter)": ["twitter.com", "twimg.com", "x.com"],
            "Claude (Anthropic)": ["anthropic.com", "claude.ai", "claude.com"],
            "ChatGPT (OpenAI)": ["openai.com", "chatgpt.com", "oaiusercontent.com"],
            "Discord": ["discord.com", "discordapp.com", "discordapp.net", "discord.gg", "discord.media"],
            "Telegram": ["telegram.org", "t.me"],
            "GitHub": ["github.com", "githubusercontent.com", "githubassets.com"],
            "Zoom": ["zoom.us"],
            "Steam": ["steampowered.com", "steamcontent.com", "steamstatic.com", "steamserver.net"],
            "Dropbox": ["dropbox.com", "dropboxusercontent.com"],
            "Turkcell Superonline sunucuları": ["superonline.net"],
            "Türk Telekom sunucuları": ["ttnet.com.tr", "turktelekom.com.tr"],
        ]
        var map: [String: String] = [:]
        for (service, domains) in groups { for domain in domains { map[domain] = service } }
        return map
    }()

    private nonisolated static func reverseDNS(_ host: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(Address.stripZone(host), nil, &hints, &info) == 0, let info else { return nil }
        defer { freeaddrinfo(info) }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &name, socklen_t(name.count),
                          nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(cString: name)
    }
}

/// Reads the certificate a server presents on port 443 when no server name is
/// sent, then aborts the handshake. A few KB per address, done once.
enum CertificateProbe {
    static func subject(host: String, completion: @escaping @MainActor (String?) -> Void) {
        let queue = DispatchQueue(label: "WiFiKullanim.probe")
        var finished = false
        var connection: NWConnection?
        func finish(_ subject: String?) {
            guard !finished else { return }
            finished = true
            connection?.cancel()
            // The connection holds its handlers (through its TLS options), and
            // they hold this function: let go of it, or each probe stays in memory.
            connection?.stateUpdateHandler = nil
            connection = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(subject) } }
        }

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            let leaf = (SecTrustCopyCertificateChain(secTrust) as? [SecCertificate])?.first
            finish(leaf.flatMap { SecCertificateCopySubjectSummary($0) as String? })
            complete(false)  // only the certificate was wanted
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 4

        connection = NWConnection(host: NWEndpoint.Host(Address.stripZone(host)), port: 443,
                                  using: NWParameters(tls: tls, tcp: tcp))
        connection?.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled, .waiting: finish(nil)
            default: break
            }
        }
        connection?.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 6) { finish(nil) }
    }
}

/// IP address helpers.
enum Address {
    /// Raw bytes of an IPv4 (4) or IPv6 (16) address; IPv4-mapped IPv6 becomes IPv4.
    static func bytes(_ host: String) -> [UInt8]? {
        let host = stripZone(host)
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { return Array(bytes[12...]) }
        return bytes
    }

    /// "fe80::1%en0" -> "fe80::1"
    static func stripZone(_ host: String) -> String {
        host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
    }

    /// Wildcard sockets, private/link-local ranges, loopback and multicast.
    static func isLocal(_ host: String) -> Bool {
        if host == "*" { return true }
        guard let address = bytes(host) else { return false }
        return localRanges.contains { $0.contains(address) }
    }

    /// The provider owning `host`, from published address ranges.
    static func knownOwner(_ host: String) -> String? {
        guard let address = bytes(host) else { return nil }
        return ownerRanges.first { $0.prefixes.contains { $0.contains(address) } }?.owner
    }

    private struct Prefix {
        let bytes: [UInt8]
        let bits: Int

        init(_ cidr: String) {
            let parts = cidr.split(separator: "/")
            bytes = Address.bytes(String(parts[0]))!
            bits = Int(parts[1])!
        }

        func contains(_ address: [UInt8]) -> Bool {
            guard address.count == bytes.count else { return false }
            for bit in stride(from: 0, to: bits, by: 8) {
                let index = bit / 8
                let mask: UInt8 = bits - bit >= 8 ? 0xff : ~(0xff >> UInt8(bits - bit))
                if address[index] & mask != bytes[index] & mask { return false }
            }
            return true
        }
    }

    private static let localRanges = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8",
        "224.0.0.0/4", "255.255.255.255/32", "0.0.0.0/8",
        "fe80::/10", "fc00::/7", "ff00::/8", "::1/128", "::/128",
    ].map(Prefix.init)

    /// Published ranges of providers whose servers often show no usable
    /// certificate without a site name.
    private static let ownerRanges: [(owner: String, prefixes: [Prefix])] = [
        ("Google", [  // front ends for Search, Gmail, YouTube pages…
            "8.8.4.0/24", "8.8.8.0/24", "64.233.160.0/19", "66.102.0.0/20", "66.249.64.0/19", "72.14.192.0/18",
            "74.125.0.0/16", "108.177.0.0/17", "142.250.0.0/15", "172.217.0.0/16", "172.253.0.0/16",
            "173.194.0.0/16", "192.178.0.0/15", "209.85.128.0/17", "216.58.192.0/19", "216.239.32.0/19",
            "2001:4860::/32", "2404:6800::/32", "2607:f8b0::/32", "2800:3f0::/32", "2a00:1450::/32", "2c0f:fb50::/32",
        ]),
        ("Cloudflare (birçok site)", [
            "173.245.48.0/20", "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22", "141.101.64.0/18",
            "108.162.192.0/18", "190.93.240.0/20", "188.114.96.0/20", "197.234.240.0/22", "198.41.128.0/17",
            "162.158.0.0/15", "104.16.0.0/13", "104.24.0.0/14", "172.64.0.0/13", "131.0.72.0/22",
            "2400:cb00::/32", "2606:4700::/32", "2803:f800::/32", "2405:b500::/32", "2405:8100::/32",
            "2a06:98c0::/29", "2c0f:f248::/32",
        ]),
        ("Amazon / AWS (birçok site)", [  // CloudFront
            "13.32.0.0/15", "13.224.0.0/14", "18.64.0.0/14", "18.160.0.0/15", "52.84.0.0/15", "54.192.0.0/16",
            "54.230.0.0/16", "54.239.128.0/18", "99.84.0.0/16", "99.86.0.0/16", "143.204.0.0/16",
            "205.251.192.0/19", "216.137.32.0/19", "2600:9000::/28",
        ]),
        ("Instagram / Facebook", [
            "31.13.24.0/21", "31.13.64.0/18", "57.144.0.0/14", "66.220.144.0/20", "69.63.176.0/20",
            "69.171.224.0/19", "157.240.0.0/16", "173.252.64.0/18", "179.60.192.0/22", "185.60.216.0/22",
            "2a03:2880::/32",
        ]),
        ("Apple", ["17.0.0.0/8", "2620:149::/32", "2a01:b740::/32"]),
        ("Claude (Anthropic)", ["160.79.104.0/23", "2607:6bc0::/48"]),
    ].map { owner, cidrs in (owner, cidrs.map(Prefix.init)) }
}
