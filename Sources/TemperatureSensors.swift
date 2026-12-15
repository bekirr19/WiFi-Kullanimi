import Foundation
import IOKit

// macOS has no public API for these sensors on Apple Silicon. The HID event
// system exposes them without any permission; these are its private calls.
@_silgen_name("IOHIDEventSystemClientCreate")
private func hidClientCreate(_ allocator: CFAllocator?) -> UnsafeMutableRawPointer?
@_silgen_name("IOHIDEventSystemClientSetMatching")
private func hidClientSetMatching(_ client: UnsafeMutableRawPointer, _ matching: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func hidClientCopyServices(_ client: UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func hidServiceCopyProperty(_ service: UnsafeRawPointer, _ key: CFString) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDServiceClientCopyEvent")
private func hidServiceCopyEvent(_ service: UnsafeRawPointer, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> UnsafeMutableRawPointer?
@_silgen_name("IOHIDEventGetFloatValue")
private func hidEventFloatValue(_ event: UnsafeMutableRawPointer, _ field: Int32) -> Double

/// Degrees Celsius; nil when this Mac has no such sensor.
struct Temperatures {
    var cpu: Double?
    var cpuHottest: Double?
    var gpu: Double?
    var ssd: Double?
    var battery: Double?

    var isEmpty: Bool { cpu == nil && gpu == nil && ssd == nil && battery == nil }
}

enum TemperatureSensors {
    static func read() -> Temperatures {
        var result = readHID()
        if isM2 {
            // The SMC separates CPU from GPU, which the HID sensors don't on this chip.
            let cpu = SMC.temperatures(keys: m2CPUKeys)
            let gpu = SMC.temperatures(keys: m2GPUKeys)
            if !cpu.isEmpty {
                result.cpu = average(cpu)
                result.cpuHottest = cpu.max()
            }
            if !gpu.isEmpty { result.gpu = average(gpu) }
        }
        return result
    }

    /// The CPU alone, for the menu bar: on an M2 it skips the slow HID sensors.
    static func readCPU() -> Double? {
        if isM2 {
            let cpu = SMC.temperatures(keys: m2CPUKeys)
            if !cpu.isEmpty { return average(cpu) }
        }
        return read().cpu
    }

    // MARK: SMC keys

    // Key meanings aren't documented. These were checked on an M2 by loading the
    // CPU and the GPU separately: each group rises most under its own load. Each
    // sensor has several keys; the last of a set jumps around, so it's not used.
    private static let m2CPUKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0b", "Tp0f", "Tp0j", "Tp0n", "Tp0r", "Te05"]
    private static let m2GPUKeys = ["Tg0f", "Tg0n", "Tg0r"]

    private static let isM2: Bool = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
        return String(cString: name).hasPrefix("Apple M2")
    }()

    // MARK: HID sensors

    private static let temperatureEventType: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    private static let client: UnsafeMutableRawPointer? = {
        guard let client = hidClientCreate(kCFAllocatorDefault) else { return nil }
        // Vendor usage page, temperature sensors.
        _ = hidClientSetMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        return client
    }()

    private static func readHID() -> Temperatures {
        guard let client, let services = hidClientCopyServices(client)?.takeRetainedValue() as? [AnyObject] else {
            return Temperatures()
        }
        var cpu: [Double] = [], gpu: [Double] = [], ssd: [Double] = [], battery: [Double] = []
        for service in services {
            let pointer = UnsafeRawPointer(Unmanaged.passUnretained(service).toOpaque())
            guard let name = hidServiceCopyProperty(pointer, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = hidServiceCopyEvent(pointer, temperatureEventType, 0, 0) else { continue }
            let value = hidEventFloatValue(event, temperatureField)
            Unmanaged<AnyObject>.fromOpaque(event).release()
            // Some sensors report nonsense (negative, NaN) when unused.
            guard value > 0, value < 150 else { continue }

            if name.contains("tdie") || name.contains("ACC MTR") || name.contains("SOC MTR") {
                cpu.append(value)
            } else if name.contains("GPU MTR") {
                gpu.append(value)
            } else if name.contains("NAND") {
                ssd.append(value)
            } else if name.contains("gas gauge battery") {
                battery.append(value)
            }
        }
        return Temperatures(cpu: average(cpu), cpuHottest: cpu.max(), gpu: average(gpu),
                            ssd: average(ssd), battery: average(battery))
    }

    private static func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}

/// Reads temperature keys from the System Management Controller.
private enum SMC {
    // The driver's 80-byte parameter block, by offset.
    private static let blockSize = 80
    private static let keyOffset = 0
    private static let dataSizeOffset = 28
    private static let resultOffset = 40
    private static let commandOffset = 42
    private static let bytesOffset = 48
    private static let readBytesCommand: UInt8 = 5
    private static let driverSelector: UInt32 = 2

    private static let connection: io_connect_t? = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        return IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS ? connection : nil
    }()

    static func temperatures(keys: [String]) -> [Double] {
        keys.compactMap(temperature)
    }

    private static func temperature(key: String) -> Double? {
        guard let connection else { return nil }
        var input = [UInt8](repeating: 0, count: blockSize)
        let code = key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        withUnsafeBytes(of: code) { input.replaceSubrange(keyOffset..<keyOffset + 4, with: $0) }
        // Temperatures are 4-byte floats, so the size needn't be looked up first.
        input[dataSizeOffset] = 4
        input[commandOffset] = readBytesCommand

        var output = [UInt8](repeating: 0, count: blockSize)
        var outputSize = blockSize
        guard IOConnectCallStructMethod(connection, driverSelector, input, blockSize, &output, &outputSize) == KERN_SUCCESS,
              output[resultOffset] == 0 else { return nil }
        let value = output.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: bytesOffset, as: Float.self) }
        return value > 5 && value < 150 ? Double(value) : nil
    }
}
