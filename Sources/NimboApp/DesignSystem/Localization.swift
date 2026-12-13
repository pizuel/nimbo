import Foundation

// Localized-with-defaultValue helpers (Spanish default, `es`/`en` .strings tables).
// One helper per table owned by W5. Never interpolate inside the literal: use `fmt` with `%@` / `%lld`.

private func localized(_ key: StaticString, _ defaultValue: String.LocalizationValue, table: String) -> String {
    String(localized: key, defaultValue: defaultValue, table: table, bundle: .nimboResources)
}

func appL(_ key: StaticString, _ defaultValue: String.LocalizationValue) -> String {
    localized(key, defaultValue, table: "App")
}

func siteL(_ key: StaticString, _ defaultValue: String.LocalizationValue) -> String {
    localized(key, defaultValue, table: "Sites")
}

func setL(_ key: StaticString, _ defaultValue: String.LocalizationValue) -> String {
    localized(key, defaultValue, table: "Settings")
}

/// Formats a localized template that contains `%@` / `%lld` placeholders.
func fmt(_ template: String, _ args: any CVarArg...) -> String {
    String(format: template, arguments: args)
}
