import Foundation

enum CoreResources {
    /// Bundled data files. Looked up in the app bundle first (where the app build puts
    /// them), then in the package's own resource bundle (tests and command-line tools).
    static func url(_ name: String, _ ext: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext) ?? Bundle.module.url(forResource: name, withExtension: ext)
    }
}
