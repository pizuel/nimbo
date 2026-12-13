import Foundation

extension Bundle {
    /// Resource bundle of NimboApp. Inside a packaged .app it lives in Contents/Resources;
    /// under `swift run` we fall back to `Bundle.module` (which crashes if missing, hence the fallback order).
    static let nimboResources: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Nimbo_NimboApp.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }()
}
