import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import Security

/// Reads the process table with the calls that work inside the App Sandbox:
/// `sysctl` for the list, `proc_pidpath` and `proc_pidinfo` for details.
public struct LiveProcessProbe: ProcessProbe {
    private let timebase: (numer: UInt64, denom: UInt64)

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }

    public func processes() -> [ProcessSample] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // The table can grow between the two calls; leave headroom.
        let capacity = size / MemoryLayout<kinfo_proc>.stride + 32
        var table = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        size = capacity * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &table, &size, nil, 0) == 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride

        var samples: [ProcessSample] = []
        samples.reserveCapacity(count)
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

        for index in 0..<count {
            var entry = table[index]
            let pid = entry.kp_proc.p_pid
            guard pid > 0 else { continue }
            let name = withUnsafePointer(to: &entry.kp_proc.p_comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { String(cString: $0) }
            }
            let start = entry.kp_proc.p_starttime
            var sample = ProcessSample(
                pid: pid,
                parentPID: entry.kp_eproc.e_ppid,
                uid: entry.kp_eproc.e_ucred.cr_uid,
                startTime: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000,
                name: name,
                isTranslated: entry.kp_proc.p_flag & P_TRANSLATED != 0
            )
            if proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
                sample.path = String(cString: pathBuffer)
            }
            var info = proc_taskinfo()
            let wanted = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, wanted) == wanted {
                // Task times are in Mach time units, which are not nanoseconds on Apple silicon.
                sample.cpuTime = (info.pti_total_user + info.pti_total_system) * timebase.numer / timebase.denom
                sample.residentBytes = info.pti_resident_size
                // The figure Activity Monitor shows (it includes compressed memory) can only be
                // read outside the App Sandbox; inside it this call fails and resident size stays.
                var usage = rusage_info_v4()
                let result = withUnsafeMutablePointer(to: &usage) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                }
                if result == 0, usage.ri_phys_footprint > 0 { sample.residentBytes = usage.ri_phys_footprint }
                sample.threads = info.pti_threadnum
                sample.contextSwitches = UInt64(max(info.pti_csw, 0))
            }
            samples.append(sample)
        }
        return samples
    }
}

extension LiveProcessProbe {
    /// This process's executable, as the process table spells it.
    public static let ownExecutable: String? = {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(getpid(), &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }()

    /// Paths of the executables running now.
    public static func runningExecutables() -> Set<String> { Set(LiveProcessProbe().processes().compactMap(\.path)) }
}

public struct LiveSystemProbe: SystemProbe {
    private let memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    private let pageSize: UInt64 = UInt64(getpagesize())

    public init() {}

    public func sample() -> SystemSample {
        var sample = SystemSample()
        sample.memoryTotal = memoryTotal
        readCPU(&sample)
        readMemory(&sample)
        readNetwork(&sample)
        readBattery(&sample)
        sample.gpuLoad = Self.gpuLoad()
        sample.thermalState = ProcessInfo.processInfo.thermalState.rawValue
        sample.frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return sample
    }

    /// The busiest graphics processor's own figure, the one Activity Monitor's GPU history shows.
    private static func gpuLoad() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let percent = (statistics["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            busiest = max(busiest ?? 0, min(max(percent / 100, 0), 1))
        }
        return busiest
    }

    private func readCPU(_ sample: inout SystemSample) {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let ticks = load.cpu_ticks  // user, system, idle, nice
        sample.cpuBusyTicks = UInt64(ticks.0) + UInt64(ticks.1) + UInt64(ticks.3)
        sample.cpuIdleTicks = UInt64(ticks.2)
    }

    private func readMemory(_ sample: inout SystemSample) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            // Same definition as Activity Monitor's "Memory Used": app + wired + compressed.
            let anonymous = UInt64(stats.internal_page_count), purgeable = UInt64(stats.purgeable_count)
            let app = anonymous > purgeable ? anonymous - purgeable : 0
            let pages = app &+ UInt64(stats.wire_count) &+ UInt64(stats.compressor_page_count)
            sample.memoryUsed = min(pages.multipliedReportingOverflow(by: pageSize).overflow ? memoryTotal : pages * pageSize, memoryTotal)
        }
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            sample.memoryPressure = Int(level)
        }
    }

    private func readNetwork(_ sample: inout SystemSample) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        guard sysctl(&mib, 6, buffer, &size, nil, 0) == 0 else { return }

        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= size {
            let header = buffer.advanced(by: offset).loadUnaligned(as: if_msghdr.self)
            let length = Int(header.ifm_msglen)
            guard length > 0 else { break }
            if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                let info = buffer.advanced(by: offset).loadUnaligned(as: if_msghdr2.self)
                // Physical links only (Ethernet covers Wi-Fi); tunnels and bridges would count traffic twice.
                let type = Int32(info.ifm_data.ifi_type)
                if type == IFT_ETHER || type == IFT_CELLULAR {
                    sample.networkIn += info.ifm_data.ifi_ibytes
                    sample.networkOut += info.ifm_data.ifi_obytes
                }
            }
            offset += length
        }
    }

    private func readBattery(_ sample: inout SystemSample) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int else { continue }
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            sample.batteryLevel = maximum > 0 ? min(100, current * 100 / maximum) : current
            sample.onBattery = description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            return
        }
    }
}

public struct LiveSignatureProbe: SignatureProbe {
    public init() {}

    public func status(ofExecutableAt path: String) -> SigningStatus {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return .unknown }
        var information: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        if status == errSecCSUnsigned { return .unsigned }
        guard status == errSecSuccess, let info = information as? [String: Any] else { return .unknown }
        // An unsigned binary still yields a dictionary, just without an identifier.
        guard info[kSecCodeInfoIdentifier as String] != nil else { return .unsigned }

        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 { return .adHoc }
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String

        if satisfies(code, "anchor apple") { return .apple }
        if satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists") {
            return .appStore(team: team)
        }
        if satisfies(code, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists") {
            return .identifiedDeveloper(team: team)
        }
        // Signed with a certificate Apple issued that is not a distribution identity (a development one).
        if satisfies(code, "anchor apple generic") { return .identifiedDeveloper(team: team) }
        // Self-made certificates can claim any team id: nobody vouches for them.
        return .adHoc
    }

    private func satisfies(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        // Checks the signature and certificate chain without hashing every bundled resource.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
