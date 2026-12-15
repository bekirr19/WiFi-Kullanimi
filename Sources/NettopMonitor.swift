import Foundation
import Darwin

struct FlowBytes {
    /// Remote address, or "*" for wildcard (listening/multicast) sockets.
    let host: String
    let rx: UInt64
    let tx: UInt64
}

struct NettopEntry {
    let identity: AppIdentity
    var rx: UInt64
    var tx: UInt64
    /// The process's connections seen in this sample. Connections that opened
    /// and closed between two samples are missing, so these can add up to less.
    var flows: [FlowBytes] = []
}

/// Runs `nettop` in delta mode (one sample every 2 seconds, Wi-Fi only) and reports
/// per-process byte deltas. nettop block-buffers when writing to a pipe, so it
/// is given a pseudo-terminal instead to get each sample as soon as it's ready.
final class NettopMonitor {
    private let onSample: ([NettopEntry]) -> Void
    private let queue = DispatchQueue(label: "WiFiKullanim.nettop")
    private let resolver = AppResolver()
    private var process: Process?
    private var readSource: DispatchSourceRead?
    private var lineBuffer = Data()
    private var blockIndex = 0
    private var pending: [NettopEntry] = []
    /// Index in `pending` of the process whose connection lines follow.
    private var currentEntry: Int?
    private var stopped = false

    /// `onSample` is called on the main queue.
    init(onSample: @escaping ([NettopEntry]) -> Void) {
        self.onSample = onSample
    }

    func start() {
        queue.async {
            Self.killOrphans()
            self.launch()
        }
    }

    /// nettop keeps running if this app is killed without a chance to clean up;
    /// such leftovers are reparented to launchd (ppid 1), so remove those.
    private static func killOrphans() {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        // Also matches leftovers from earlier versions (per process, 1 s samples).
        pkill.arguments = ["-P", "1", "-f", "^/usr/bin/nettop (-P )?-d -L 0 -s [12] -x -n -t wifi "]
        try? pkill.run()
        pkill.waitUntilExit()
    }

    func stop() {
        queue.sync {
            stopped = true
            readSource?.cancel()
            readSource = nil
            if let process, process.isRunning { process.terminate() }
            process = nil
        }
    }

    private func launch() {
        guard !stopped else { return }

        var master: Int32 = -1
        var slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            scheduleRestart()
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        // Without -P: each process line is followed by its connection lines.
        process.arguments = ["-d", "-L", "0", "-s", "2", "-x", "-n",
                             "-t", "wifi", "-J", "bytes_in,bytes_out"]
        process.standardOutput = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        process.standardError = FileHandle.nullDevice
        // stdin must be the terminal too: on a tty nettop polls stdin for key
        // presses, and /dev/null (always at EOF) makes it spin at >100% CPU.
        process.standardInput = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.handleTermination() }
        }

        do {
            try process.run()
        } catch {
            close(master)
            close(slave)
            scheduleRestart()
            return
        }
        // The child has its own copy; closing ours lets reads hit EOF when it exits.
        close(slave)

        lineBuffer.removeAll()
        pending.removeAll()
        blockIndex = 0
        self.process = process

        let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable(from: master) }
        source.setCancelHandler { close(master) }
        readSource = source
        source.resume()
    }

    private func readAvailable(from fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        let count = read(fd, &chunk, chunk.count)
        guard count > 0 else {
            readSource?.cancel()
            readSource = nil
            return
        }
        lineBuffer.append(contentsOf: chunk[0..<count])
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let lineData = lineBuffer[lineBuffer.startIndex..<newline]
            lineBuffer.removeSubrange(lineBuffer.startIndex...newline)
            if let line = String(data: lineData, encoding: .utf8) {
                handle(line.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func handle(_ line: String) {
        // Every sample starts with the header ",bytes_in,bytes_out,".
        if line.hasPrefix(",") {
            // A process whose traffic was all local announcements has nothing left.
            let sample = pending.filter { $0.rx > 0 || $0.tx > 0 }
            if blockIndex >= 2, !sample.isEmpty {
                DispatchQueue.main.async { self.onSample(sample) }
            }
            pending.removeAll(keepingCapacity: true)
            currentEntry = nil
            blockIndex += 1
            return
        }
        // The first sample holds totals since each process started, not deltas.
        guard blockIndex >= 2 else { return }

        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 3,
              let rx = UInt64(fields[1]),
              let tx = UInt64(fields[2]) else { return }
        let ident = fields[0]

        // Connection line under its process: "tcp4 192.168.1.12:52314<->142.250.185.78:443"
        if let arrow = ident.range(of: "<->") {
            guard let index = currentEntry, rx > 0 || tx > 0 else { return }
            // Local-network announcements (mDNS, NetBIOS, SSDP…) reach every
            // process listening on the port, and nettop counts each packet once
            // per listener while the interface counts it once. Taken out of the
            // process's usage, they stay in the total's unattributed part.
            if Self.isDiscovery(ident[..<arrow.lowerBound]) {
                pending[index].rx -= min(rx, pending[index].rx)
                pending[index].tx -= min(tx, pending[index].tx)
                return
            }
            guard let host = Self.remoteHost(ident, after: arrow.upperBound) else { return }
            pending[index].flows.append(FlowBytes(host: host, rx: rx, tx: tx))
            return
        }

        // Process line: "<name>.<pid>"; the name is truncated to 15 characters.
        currentEntry = nil
        guard rx > 0 || tx > 0,
              let dot = ident.lastIndex(of: "."),
              let pid = Int32(ident[ident.index(after: dot)...]) else { return }
        // Resolve now rather than when the sample is delivered: a short-lived
        // process may still be running.
        let identity = resolver.identity(pid: pid, nettopName: String(ident[..<dot]))
        pending.append(NettopEntry(identity: identity, rx: rx, tx: tx))
        currentEntry = pending.count - 1
    }

    /// UDP ports used only for announcing and finding devices on the local
    /// network: DHCP, NetBIOS, SSDP, WS-Discovery, mDNS, LLMNR.
    private static let discoveryPorts: Set<Int> = [67, 68, 137, 138, 1900, 3702, 5353, 5355]

    /// Whether the local side of a connection line ("udp6 *.5353",
    /// "udp4 192.168.1.12:137") is a local-network discovery socket.
    private static func isDiscovery(_ local: Substring) -> Bool {
        guard local.hasPrefix("udp") else { return false }
        // The port follows whichever of "." (IPv6) or ":" (IPv4) comes last, so
        // this holds for udp4, udp6 and dual-stack udp46 lines alike.
        guard let separator = [local.lastIndex(of: "."), local.lastIndex(of: ":")].compactMap({ $0 }).max(),
              let port = Int(local[local.index(after: separator)...]) else { return false }
        return discoveryPorts.contains(port)
    }

    /// Remote host of a connection line; IPv6 lines separate the port with ".",
    /// IPv4 lines with ":". Wildcards ("*.*", "*:*") become "*".
    private static func remoteHost(_ ident: Substring, after start: Substring.Index) -> String? {
        let remote = ident[start...]
        let isIPv6 = ident.prefix(4).hasSuffix("6")
        guard let separator = remote.lastIndex(of: isIPv6 ? "." : ":") else { return nil }
        let host = String(remote[..<separator])
        return host.isEmpty ? nil : host
    }

    private func handleTermination() {
        readSource?.cancel()
        readSource = nil
        process = nil
        scheduleRestart()
    }

    private func scheduleRestart() {
        guard !stopped else { return }
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.launch() }
    }
}
