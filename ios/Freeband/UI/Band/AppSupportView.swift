import SwiftUI
import UIKit

/// A developer launch opens this isolated view once. No command line flag on ordinary launches.
struct AppSupportView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @State private var started = false
    @State private var savedIdle: Bool?
    @State private var unavailable = false
    @State private var reportError = false

    private var check: AppSupportCheck { link.appCheck }
    private var done: Bool { unavailable || (check.ended && !link.phase.isBusy) }
    private var title: String {
        if check.step == .observing { return String(localized: "Waiting for the band to restart") }
        if check.observe && check.validMenu && check.error == "disconnected" {
            return String(localized: "Band disconnected")
        }
        if unavailable || check.error != nil { return String(localized: "Check incomplete") }
        if !done { return String(localized: "Checking app support…") }
        if check.menuOnly {
            guard check.validMenu else { return String(localized: "Check incomplete") }
            return check.tapMenu ? String(localized: "Tap appears in the menu list")
                                 : String(localized: "No confirmed Tap entry")
        }
        if check.apps == "ready" { return String(localized: "Ready for an app transfer") }
        if check.prepareMini && check.apps != "silent" { return String(localized: "Install service replied") }
        if check.apps.hasPrefix("list-") { return String(localized: "App list received") }
        if check.apps == "silent" { return String(localized: "No reply from the app service") }
        return String(localized: "App service replied without a list")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer()
            Image(systemName: "applewatch.radiowaves.left.and.right")
                .font(.system(size: 36)).foregroundStyle(.secondary)
            Text(title).font(.title.bold())
            if !done { ProgressView().controlSize(.regular) }
            if check.step == .observing {
                Button("Stop waiting") { link.stop() }
            }
            if !unavailable {
                VStack(spacing: 14) {
                    row(String(localized: "Watch faces"), check.faces)
                    row(String(localized: "App menu"), check.menu)
                    if check.menuOnly {
                        if check.tapMenu { LabeledContent("Freeband Tap", value: "#\(check.tapPosition)") }
                    } else { row("Quick Apps", check.apps) }
                    LabeledContent(String(localized: "Connection checks"), value: String(check.controls))
                }.monospacedDigit()
            }
            if let error = check.error { Text(verbatim: error).font(.footnote) }
            if reportError { Text("Couldn't save the check result.") }
            Group {
                if check.prepareMini {
                    Text("Checking whether the band accepts Freeband Mini. No app file is transferred.")
                } else {
                    Text("Read only. No apps, watch faces or settings are changed.")
                }
            }.font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button { model.leaveAppCheck() } label: {
                Text("Return to Freeband").font(.headline).frame(maxWidth: .infinity, minHeight: 46)
            }.buttonStyle(.borderedProminent).disabled(!done)
        }
        .padding(26)
        .task {
            guard !started else { return }
            started = true
            guard !model.isDemo, let band = model.selectedBand(),
                  band.hardwareModel == TapTransfer.model || band.model == "band10pro",
                  let target = model.target(for: band), !link.phase.isBusy else {
                unavailable = true
                save("done=yes error=no-target")
                return
            }
            link.start(target, purpose: .appCheck)
            save(check.summary)
        }
        .onChange(of: link.appCheck) { _, value in
            if started && !unavailable { save(value.summary) }
            if value.step == .observing && savedIdle == nil {
                savedIdle = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else if value.ended { restoreIdle() }
        }
        .onDisappear { restoreIdle() }
    }

    private func restoreIdle() {
        if let savedIdle {
            UIApplication.shared.isIdleTimerDisabled = savedIdle
            self.savedIdle = nil
        }
    }

    private func row(_ caption: String, _ state: String) -> some View {
        let value: String
        switch state {
        case "pending": value = "…"
        case "silent": value = String(localized: "No reply")
        case "reply-without-list": value = String(localized: "No list")
        default: value = state.hasPrefix("list-") ? String(state.dropFirst(5)) : state
        }
        return LabeledContent(caption, value: value)
    }

    private func save(_ report: String) {
        // A single local cache file with anonymous aggregate GET outcomes only.
        let url = URL.cachesDirectory.appending(path: "app-support-check.txt")
        let line = "time=\(Int(Date().timeIntervalSince1970)) \(report)\n"
        do { try Data(line.utf8).write(to: url, options: .atomic) }
        catch { reportError = true }
    }
}
