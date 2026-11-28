import Darwin
import Foundation
import IOKit
import IOKit.ps

/// The machine's state right now: what IMPROVE can know without a scan or a watch session.
public struct SystemSnapshot: Sendable, Equatable {
    public var takenAt = Date()
    public var volumeUsed: Int64 = 0
    public var volumeTotal: Int64 = 0
    public var memoryTotal: UInt64 = 0
    public var memoryUsed: UInt64 = 0
    public var compressed: UInt64 = 0
    public var swapUsed: UInt64 = 0
    /// 1 normal, 2 warning, 4 critical (`kern.memorystatus_vm_pressure_level`).
    public var memoryPressure = 1
    public var uptime: TimeInterval = 0
    /// `ProcessInfo.ThermalState` raw value: 0 nominal … 3 critical.
    public var thermalState = 0
    public var lowPowerMode = false
    public var hasBattery = false
    public var onBattery = false
    public var batteryCycles: Int?
    /// Full-charge capacity as a share of the design capacity, 0…1.
    public var batteryHealth: Double?
    /// macOS's own verdict: "Good", "Fair", "Poor", "Check Battery"…
    public var batteryCondition: String?
    public var osVersion = ""
    public var appleSilicon = true

    public var volumeFree: Int64 { max(volumeTotal - volumeUsed, 0) }
    public var freeShare: Double { volumeTotal > 0 ? Double(volumeFree) / Double(volumeTotal) : 1 }

    public init() {}

    /// Reads the live machine. Cheap; safe to call on the main thread.
    public static func live(volume path: String = "/") -> SystemSnapshot {
        var snapshot = SystemSnapshot()
        if let usage = SystemInfo.volumeUsage(at: path) {
            snapshot.volumeUsed = usage.used
            snapshot.volumeTotal = usage.total
        }
        snapshot.memoryTotal = ProcessInfo.processInfo.physicalMemory
        let pageSize = UInt64(getpagesize())
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if result == KERN_SUCCESS {
            let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
            snapshot.compressed = UInt64(stats.compressor_page_count) * pageSize
            snapshot.memoryUsed = min((app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * pageSize, snapshot.memoryTotal)
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { snapshot.swapUsed = swap.xsu_used }
        var level: Int32 = 0
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 { snapshot.memoryPressure = Int(level) }
        var boot = timeval()
        size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 {
            snapshot.uptime = Date().timeIntervalSince1970 - TimeInterval(boot.tv_sec)
        }
        var arm: Int32 = 0
        size = MemoryLayout<Int32>.size
        snapshot.appleSilicon = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0 && arm == 1
        snapshot.thermalState = ProcessInfo.processInfo.thermalState.rawValue
        snapshot.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        let version = ProcessInfo.processInfo.operatingSystemVersion
        snapshot.osVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        readBattery(&snapshot)
        return snapshot
    }

    private static func readBattery(_ snapshot: inout SystemSnapshot) {
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                snapshot.hasBattery = true
                snapshot.onBattery = description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
                snapshot.batteryCondition = description[kIOPSBatteryHealthKey] as? String
            }
        }
        guard snapshot.hasBattery else { return }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        let data = property("BatteryData") as? [String: Any] ?? [:]
        snapshot.batteryCycles = batteryNumber("CycleCount", top: property, data: data)
        snapshot.batteryHealth = batteryHealth(top: property, data: data)
    }

    /// A battery value from the top of the registry entry or, since macOS 27, from its `BatteryData`.
    static func batteryNumber(_ key: String, top: (String) -> Any?, data: [String: Any]) -> Int? {
        ((top(key) ?? data[key]) as? NSNumber)?.intValue
    }

    /// Full-charge capacity over design capacity. Nominal charge capacity first: it is what
    /// System Settings shows as Maximum Capacity.
    static func batteryHealth(top: (String) -> Any?, data: [String: Any]) -> Double? {
        func value(_ key: String) -> Int? { batteryNumber(key, top: top, data: data) }
        guard let design = value("DesignCapacity"), design > 0,
              let full = value("NominalChargeCapacity") ?? value("AppleRawMaxCapacity"), full > 0 else { return nil }
        return min(Double(full) / Double(design), 1.2)
    }
}
