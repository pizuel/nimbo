import Foundation

extension Bundle {
    /// Resource bundle of NimboCore. Inside a packaged .app the bundle lives in Contents/Resources;
    /// under `swift run`/tests we fall back to `Bundle.module` (which crashes if the bundle is missing).
    public static let nimboCoreResources: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Nimbo_NimboCore.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }()
}

extension URL {
    /// `~/Library/Application Support/Nimbo/`
    public static var nimboAppSupport: URL {
        URL.applicationSupportDirectory.appending(path: "Nimbo", directoryHint: .isDirectory)
    }
}
