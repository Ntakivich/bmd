import Foundation
import Security

/// How macOS recognises this build when it remembers a permission.
public struct BuildIdentity: Sendable, Equatable {
    /// Hash of exactly this build.
    public var hash: String
    /// False for ad hoc signatures: their identity *is* the hash, so every new build is a
    /// stranger to macOS and permissions given to the last one do not apply.
    public var isLasting: Bool

    public static func current() -> BuildIdentity? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var still: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        var requirement: SecRequirement?, text: CFString?
        guard SecCodeCopyDesignatedRequirement(still, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return BuildIdentity(hash: unique.map { String(format: "%02x", $0) }.joined(), isLasting: !(text as String).contains("cdhash"))
    }
}

/// Whether Full Disk Access is on. macOS has no call that says so; Apple's advice is to try
/// what the switch unlocks. One file is not enough: macOS 27 no longer keeps the TCC database
/// where every app used to look, and a path that is gone says nothing either way. Several
/// places are tried, all of which refuse silently: none of them ever causes a dialog.
public enum FullDiskAccessProbe {
    public enum State: Sendable, Equatable { case on, off, partial, unknown }

    public struct Result: Sendable, Equatable {
        public var opened = 0
        public var refused = 0

        public init(opened: Int = 0, refused: Int = 0) {
            self.opened = opened
            self.refused = refused
        }

        public var tried: Int { opened + refused }

        /// Most places open: on. One that stays shut (a data vault, a security tool) does not
        /// change that. From macOS 27.3 a person can allow single folders: that is `partial`.
        public var state: State {
            if tried == 0 { return .unknown }
            if opened == 0 { return .off }
            return opened * 2 > tried ? .on : .partial
        }
    }

    private static let homePlaces = [
        "Library/Safari", "Library/Mail", "Library/Messages", "Library/Cookies", "Library/Application Support/com.apple.TCC/TCC.db",
    ]
    private static let systemPlaces = ["/Library/Preferences/com.apple.TimeMachine.plist", "/Library/Application Support/com.apple.TCC/TCC.db"]

    /// Opens (and closes) places only Full Disk Access unlocks.
    /// Inside the sandbox the answer means something only once the folder was granted.
    ///
    /// - Parameter wholeDisk: the grant covers the system's own folders too, not just the home folder.
    public static func check(homePath: String, wholeDisk: Bool = true) -> Result {
        var paths = homePlaces.map { homePath + "/" + $0 }
        if wholeDisk { paths += systemPlaces }
        return check(paths: paths)
    }

    static func check(paths: [String]) -> Result {
        var result = Result()
        for path in paths {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                result.opened += 1
            } else if errno == EPERM || errno == EACCES {
                result.refused += 1
            }
        }
        return result
    }
}
