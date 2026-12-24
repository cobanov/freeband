import Foundation

/// How this copy of the app was signed, as far as the screens need to know.
enum SignedCopy {
    /// Whether the file browser can hand over a folder. In a copy signed with another app's id its
    /// Open button does nothing (docs/MIFITNESS-EXPORT.md, section 8).
    static let opensFolders = matches(
        bundleID: Bundle.main.bundleIdentifier,
        profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) })

    /// Whether the app has the id it was signed with. `profile`: the provisioning profile inside
    /// the app. A copy from the App Store or TestFlight has none, and Apple signs it with the
    /// app's own id. One that can't be read says nothing against it.
    static func matches(bundleID: String?, profile: Data?) -> Bool {
        // A signed message around a property list, which is in there as plain text.
        guard let bundleID, let profile,
              let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound ..< profile.endIndex),
              let list = try? PropertyListSerialization.propertyList(from: Data(profile[start.lowerBound ..< end.upperBound]), format: nil) as? [String: Any],
              let entitlements = list["Entitlements"] as? [String: Any],
              // <team>.<app id>; the app id may end in * for any.
              let signed = entitlements["application-identifier"] as? String, let dot = signed.firstIndex(of: ".") else { return true }
        let id = signed[signed.index(after: dot)...]
        return id.last == "*" ? bundleID.hasPrefix(id.dropLast()) : bundleID == id
    }
}
