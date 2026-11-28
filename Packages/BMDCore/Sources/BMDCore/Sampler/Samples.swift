import Foundation

/// One process as seen at one instant. Metrics are nil when the system does not
/// let bmd read them (other users' and system processes).
public struct ProcessSample: Sendable, Equatable {
    public var pid: Int32
    public var parentPID: Int32
    public var uid: UInt32
    /// Start time, seconds since 1970. Together with `pid` identifies one process run.
    public var startTime: Double
    /// Short kernel name (at most 16 characters); used when the path is unknown.
    public var name: String
    public var path: String?
    public var isTranslated: Bool
    /// Cumulative CPU time (user + system), nanoseconds.
    public var cpuTime: UInt64?
    public var residentBytes: UInt64?
    public var threads: Int32?
    /// Cumulative context switches; a stand-in for wakeups, which sandboxed apps cannot read.
    public var contextSwitches: UInt64?

    public init(
        pid: Int32, parentPID: Int32 = 1, uid: UInt32 = 501, startTime: Double = 0, name: String, path: String? = nil,
        isTranslated: Bool = false, cpuTime: UInt64? = nil, residentBytes: UInt64? = nil, threads: Int32? = nil,
        contextSwitches: UInt64? = nil
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.uid = uid
        self.startTime = startTime
        self.name = name
        self.path = path
        self.isTranslated = isTranslated
        self.cpuTime = cpuTime
        self.residentBytes = residentBytes
        self.threads = threads
        self.contextSwitches = contextSwitches
    }
}

public struct SystemSample: Sendable, Equatable {
    /// Cumulative CPU ticks across all cores.
    public var cpuBusyTicks: UInt64 = 0
    public var cpuIdleTicks: UInt64 = 0
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    /// 1 normal, 2 warning, 4 critical; 0 unknown.
    public var memoryPressure: Int = 0
    /// Cumulative bytes over physical network interfaces.
    public var networkIn: UInt64 = 0
    public var networkOut: UInt64 = 0
    /// 0...100, nil on Macs without a battery.
    public var batteryLevel: Int?
    public var onBattery: Bool = false
    /// 0 nominal, 1 fair, 2 serious, 3 critical.
    public var thermalState: Int = 0
    public var frontmostPID: Int32?
    /// How busy the graphics processor is, 0...1; nil when the Mac does not say.
    public var gpuLoad: Double?

    public init() {}
}

public protocol ProcessProbe: Sendable {
    func processes() -> [ProcessSample]
}

public protocol SystemProbe: Sendable {
    func sample() -> SystemSample
}

/// Who signed an executable.
public enum SigningStatus: Sendable, Equatable, Codable {
    case apple
    case appStore(team: String?)
    case identifiedDeveloper(team: String?)
    case adHoc
    case unsigned
    case unknown

    /// True when no identified party stands behind the code.
    public var isUnverified: Bool { self == .adHoc || self == .unsigned }

    public var summary: String {
        switch self {
        case .apple: "Apple"
        case .appStore: "App Store"
        case .identifiedDeveloper(let team): team.map { "Identified developer (\($0))" } ?? "Identified developer"
        case .adHoc: "Not signed by an identified developer (ad hoc)"
        case .unsigned: "Not signed"
        case .unknown: "Signature could not be read"
        }
    }
}

public protocol SignatureProbe: Sendable {
    func status(ofExecutableAt path: String) -> SigningStatus
}
