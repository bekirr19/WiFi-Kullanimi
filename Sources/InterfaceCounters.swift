import Darwin

struct ByteCounters {
    var rx: UInt64
    var tx: UInt64
}

enum InterfaceCounters {
    /// Reads the kernel's 64-bit byte counters for one interface (e.g. "en0").
    /// These are the real totals that left/arrived over the interface, including
    /// traffic nettop can't attribute to a process.
    ///
    /// They come from the interface MIB (what netstat shows). The NET_RT_IFLIST2
    /// route list used before only fills in the low 32 bits on recent macOS, so
    /// it wraps every 4 GiB; it isn't used as a fallback either, since switching
    /// between the two would look like a jump of several GB.
    static func read(_ name: String) -> ByteCounters? {
        let index = if_nametoindex(name)
        guard index != 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
        var data = ifmibdata()
        var length = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &data, &length, nil, 0) == 0,
              length == MemoryLayout<ifmibdata>.size else { return nil }
        return ByteCounters(rx: data.ifmd_data.ifi_ibytes, tx: data.ifmd_data.ifi_obytes)
    }
}
