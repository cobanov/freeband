import SwiftUI
import UIKit

struct TapSheet: View {
    let band: Band
    var face: TrialFace = .tap
    var daily: DailyScore? = nil
    @State private var sentSnapshot: ScoreSnapshot?

    private func snapshot(at now: Date = Date()) -> ScoreSnapshot? {
        guard face == .scores, let daily, daily.bandID == band.id,
              daily.dayIndex == DayKey.current(now).index else { return nil }
        return ScoreSnapshot(recovery: daily.recoveryScore, sleep: daily.sleepScore, at: now)
    }
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @State private var requested = false
    @State private var installedLive = ProcessInfo.processInfo.arguments.contains("-live-installed")
    @State private var savedIdle: Bool?

    private var step: TapTransfer.Step? {
        if face == .scores && !requested { return nil }
        return link.tapBand == band.id && link.selectedFace == face ? link.tapStatus : nil
    }
    private var transferring: Bool {
        link.tapBand == band.id && link.selectedFace == face && link.purpose.isInstall && link.phase.isBusy
    }
    private var complete: Bool {
        step == .installed || step == .present || (face == .live && installedLive && !transferring)
    }

    private var message: String {
        switch step {
        case .connecting: return link.phase.label
        case .checking: return String(localized: "Checking the model and firmware…")
        case .listing: return String(localized: "Checking installed faces…")
        case .preparing, .negotiating: return String(localized: "Waiting for the band…")
        case .uploading(let n): return String(localized: "Sending to the band…") + " \(n)%"
        case .confirming: return String(localized: "Waiting for installation confirmation…")
        case .installed: return String(localized: "The band confirmed installation.")
        case .present: return String(localized: "The watch face is already installed.")
        case .stopped(let reason): return String(localized: "Transfer stopped.") + " " + reason
        case nil: return requested ? String(localized: "Couldn't start. Check the connection.") : ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: face.title)
            ScrollView {
                VStack(spacing: FBSpace.m) {
                    if face == .scores {
                        ScoreDialPreview(snapshot: (complete || transferring) ? sentSnapshot : snapshot())
                    } else if !complete || face == .tap, let preview = UIImage(named: face == .tap ? "TapPreview.png" : "LivePreview.png") {
                        Image(uiImage: preview).resizable().scaledToFit().frame(height: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 32)).accessibilityHidden(true)
                    }
                    Text("Xiaomi Smart Band 10 Pro · 3.201.026").textStyle(.subhead)
                    if case .uploading(let n) = step {
                        ProgressView(value: Double(n), total: 100)
                    }
                    if !message.isEmpty { Text(message).textStyle(.body) }
                    if face == .scores {
                        if complete {
                            Footnote(String(localized: "Select Freeband Scores on the band. The bottom line shows the date and time you sent the scores."))
                        } else if snapshot() == nil {
                            Footnote(String(localized: "No scores for today yet. Sync Freeband, then open this screen again."))
                        } else if !transferring {
                            Footnote(String(localized: "Send today’s scores to a separate watch face. Send again to refresh it. A dash means a score is missing. Weather stays unchanged."))
                        }
                    } else if face == .live {
                        if complete {
                            sampleControls
                        } else {
                            if !transferring {
                                Button("Already installed? Start the test") { installedLive = true }
                            }
                            Footnote(String(localized: "Install this second watch face, then select Freeband Live on your band. Keep Freeband open and close AstroBox."))
                        }
                    } else if complete {
                        Footnote(String(localized: "Select Freeband Tap on your band and tap +1. The separate menu app is optional and lasts until a restart."))
                    } else {
                        Footnote(String(localized: "This adds a standalone counter as a watch face. Close AstroBox and Mi Fitness. Keep Freeband open and the band nearby."))
                    }
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.vertical, FBSpace.m)
            }
        }
        .fbPinnedPrimary(actionTitle,
                         isEnabled: complete || transferring || (!link.phase.isBusy && !model.isDemo
                            && (face != .scores || (snapshot() != nil && !model.ingestBusy)))) {
            if complete { dismiss() }
            else if transferring { link.stop() }
            else {
                if face == .scores {
                    guard !model.isDemo, !model.ingestBusy, let scores = snapshot() else { return }
                    sentSnapshot = scores
                }
                requested = true
                model.start(band, .tap(face, sentSnapshot))
            }
        }
        .interactiveDismissDisabled(transferring)
        .onChange(of: transferring, initial: true) { _, busy in
            if busy {
                savedIdle = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else { restoreTimer() }
        }
        .onDisappear {
            if sampling { link.stopSample() }
            restoreTimer()
        }
    }

    private var actionTitle: String {
        if complete { return String(localized: "Close") }
        if transferring { return String(localized: "Stop transfer") }
        if face == .scores { return String(localized: "Send scores") }
        return face == .tap ? String(localized: "Install Freeband Tap") : String(localized: "Install Freeband Live")
    }
    private var sampling: Bool {
        face == .live && link.sampleBand == band.id && link.purpose.isSampling && link.phase.isBusy
    }
    private var pending: Bool { sampling && (link.sampleState == .connecting || link.sampleState == .checkingCity) }

    private var sampleControls: some View {
        VStack(alignment: .leading, spacing: FBSpace.m) {
            Text("Select Freeband Live on the band. Send 17 first, then 32 while the screen stays awake.")
                .textStyle(.body)
            Footnote(String(localized: "The first saved weather city will be used."))
            Footnote(String(localized: "These samples replace the current weather on the band until the next weather sync."))
            HStack(spacing: FBSpace.s) {
                ForEach(LiveSample.allCases, id: \.rawValue) { value in
                    Button {
                        if sampling { link.sendSample(value) }
                        else { model.start(band, .liveSample(value)) }
                    } label: {
                        Text(value.caption).font(.headline.monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .disabled(model.isDemo || pending || (!sampling && link.phase.isBusy))
            if link.sampleBand == band.id {
                switch link.sampleState {
                case .connecting: Text(link.phase.label)
                case .checkingCity: Text("Checking weather cities…")
                case .delivered(let sample):
                    Text(String(localized: "Band received the packet") + " · " + sample.caption)
                case .sent(let sample):
                    Text(String(localized: "Sent from iPhone") + " · " + sample.caption)
                case .accepted(let sample):
                    Text(String(localized: "Band replied") + " · " + sample.caption)
                case .stopped(let error): Text(error)
                case nil: EmptyView()
                }
            }
        }
    }

    private func restoreTimer() {
        if let savedIdle {
            UIApplication.shared.isIdleTimerDisabled = savedIdle
            self.savedIdle = nil
        }
    }
}
