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

public enum FullDiskAccessProbe {
    public enum State: Sendable, Equatable { case on, off, unknown }

    /// Opens (and closes) a file only Full Disk Access unlocks. It never causes a dialog.
    /// Inside the sandbox the answer means something only once the folder was granted.
    public static func check(homePath: String) -> State {
        let fd = open(homePath + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 {
            close(fd)
            return .on
        }
        return errno == EPERM || errno == EACCES ? .off : .unknown
    }
}
