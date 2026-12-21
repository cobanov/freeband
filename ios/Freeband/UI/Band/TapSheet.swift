import SwiftUI
import UIKit

struct TapSheet: View {
    let band: Band
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @State private var requested = false
    @State private var savedIdle: Bool?

    private var step: TapTransfer.Step? {
        link.tapBand == band.id ? link.tapStatus : nil
    }
    private var transferring: Bool {
        link.tapBand == band.id && link.purpose == .tap && link.phase.isBusy
    }
    private var complete: Bool { step == .installed || step == .present }

    private var message: String {
        switch step {
        case .connecting: return link.phase.label
        case .checking: return String(localized: "Checking the model and firmware…")
        case .listing: return String(localized: "Checking installed faces…")
        case .preparing, .negotiating: return String(localized: "Waiting for the band…")
        case .uploading(let n): return String(localized: "Sending to the band…") + " \(n)%"
        case .confirming: return String(localized: "Waiting for installation confirmation…")
        case .installed: return String(localized: "The band confirmed installation.")
        case .present: return String(localized: "Freeband Tap is already on the band.")
        case .stopped(let reason): return String(localized: "Transfer stopped.") + " " + reason
        case nil: return requested ? String(localized: "Couldn't start. Check the connection.") : ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: "Freeband Tap")
            ScrollView {
                VStack(spacing: FBSpace.m) {
                    if let preview = UIImage(named: "TapPreview.png") {
                        Image(uiImage: preview).resizable().scaledToFit().frame(height: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 32)).accessibilityHidden(true)
                    }
                    Text("Xiaomi Smart Band 10 Pro · 3.201.026").textStyle(.subhead)
                    if case .uploading(let n) = step {
                        ProgressView(value: Double(n), total: 100)
                    }
                    if !message.isEmpty { Text(message).textStyle(.body) }
                    if complete {
                        Footnote(String(localized: "Select Freeband Tap on your band and tap +1. The separate menu app is optional and lasts until a restart."))
                    } else {
                        Footnote(String(localized: "This adds a standalone counter as a watch face. Close AstroBox and Mi Fitness. Keep Freeband open and the band nearby."))
                    }
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.vertical, FBSpace.m)
            }
        }
        .fbPinnedPrimary(transferring ? String(localized: "Stop transfer") : String(localized: "Install Freeband Tap"),
                         isEnabled: !complete && (transferring || (!link.phase.isBusy && !model.isDemo))) {
            if transferring { link.stop() }
            else {
                requested = true
                model.start(band, .tap)
            }
        }
        .interactiveDismissDisabled(transferring)
        .onChange(of: transferring, initial: true) { _, busy in
            if busy {
                savedIdle = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else { restoreTimer() }
        }
        .onDisappear { restoreTimer() }
    }

    private func restoreTimer() {
        if let savedIdle {
            UIApplication.shared.isIdleTimerDisabled = savedIdle
            self.savedIdle = nil
        }
    }
}
