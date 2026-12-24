import LocalAuthentication
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Shows a band's key as text to save outside the phone, after Face ID or the passcode. The text is
/// covered while Freeband isn't in front and locked again once it is in the background.
struct KeyBackupSheet: View {
    let band: Band

    /// How long a copied key stays on the clipboard.
    private static let clipboardMinutes = 2

    @Environment(\.scenePhase) private var scenePhase
    @State private var backup: String?
    @State private var asking = false
    @State private var copiedAt: Date?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: String(localized: "Back up the key"))
            ScrollView {
                VStack(alignment: .leading, spacing: FBSpace.m) {
                    Text("Freeband can't connect to the band without this key, and deleting Freeband deletes the key too.")
                        .textStyle(.body)
                        .foregroundStyle(.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                    Card {
                        HStack(alignment: .firstTextBaseline, spacing: FBSpace.s) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.low)
                                .accessibilityHidden(true)
                            Text("Anyone who has this key can connect to your band and read its data. Keep it somewhere private, such as a password manager.")
                                .textStyle(.body)
                                .foregroundStyle(.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if let backup {
                        // Not selectable: the system's own Copy would leave the key on the clipboard.
                        Text(verbatim: scenePhase == .active ? backup : String(repeating: "•", count: 8))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .privacySensitive()
                            .padding(FBSpace.s)
                            .fbCardBackground()
                        Footnote(String(localized: "Save the whole text. To use it, tap “I already have the key” when you set up Freeband."))
                        if copiedAt != nil { Footnote(copiedNote) }
                    } else {
                        Footnote(String(localized: "Freeband asks for Face ID, Touch ID or your passcode first."))
                    }
                    if let problem {
                        Label {
                            Text(problem).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.low)
                        }
                        .textStyle(.body)
                        .foregroundStyle(.textPrimary)
                    }
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.vertical, FBSpace.xs)
            }
        }
        .fbPinnedPrimary(backup == nil ? String(localized: "Show the key") : String(localized: "Copy"), isEnabled: !asking) {
            if let backup { copy(backup) } else { Task { await unlock() } }
        }
        .fbSheet(.form)
        .onChange(of: scenePhase) { _, phase in if phase == .background { lock() } }
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            do { try await Task.sleep(for: .seconds(Self.clipboardMinutes * 60)) } catch { return }
            copiedAt = nil
        }
    }

    private var copiedNote: String {
        String(localized: "Copied. It leaves the clipboard after \(Self.clipboardMinutes) minutes.")
    }

    private func lock() {
        backup = nil
        copiedAt = nil
        problem = nil
    }

    private func unlock() async {
        guard !asking else { return }
        asking = true
        defer { asking = false }
        problem = nil
        // Face ID or Touch ID, and the passcode when they fail or aren't set up.
        let context = LAContext()
        var unavailable: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &unavailable) else {
            fail(unavailable?.code == LAError.Code.passcodeNotSet.rawValue
                ? String(localized: "This iPhone has no passcode, so anyone holding it could take the key. Set one in the Settings app, then come back.")
                : String(localized: "Couldn't confirm it's you. Try again."))
            return
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                   localizedReason: String(localized: "Show your band's key")) else { return }
        } catch {
            switch (error as? LAError)?.code {
            case .userCancel?, .appCancel?, .systemCancel?: break
            default: fail(String(localized: "Couldn't confirm it's you. Try again."))
            }
            return
        }
        guard UIApplication.shared.applicationState != .background else { return }
        backup = KeyBackup.text(name: band.name, suffix: band.macSuffix, keys: Vault.bandKeys(band.id))
    }

    private func fail(_ text: String) {
        problem = text
        AccessibilityNotification.Announcement(text).post()
    }

    /// On this iPhone's clipboard only, not on the user's other devices, and only for a while.
    private func copy(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                      options: [.localOnly: true,
                                                .expirationDate: Date().addingTimeInterval(Double(Self.clipboardMinutes * 60))])
        copiedAt = Date()
        AccessibilityNotification.Announcement(copiedNote).post()
    }
}
