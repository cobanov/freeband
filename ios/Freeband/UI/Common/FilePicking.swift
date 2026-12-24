import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system's file browser, handing over a copy of what was picked. A copy needs no standing
/// permission for the original, and can be read for as long as the work takes. A folder is handed
/// over itself: open it between start- and stopAccessingSecurityScopedResource.
struct FilePicker: UIViewControllerRepresentable {
    var types: [UTType] = [.data]
    var allowsMultiple = false
    var asCopy = true
    /// Empty when the user cancelled.
    let done: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = allowsMultiple
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: ([URL]) -> Void

        init(done: @escaping ([URL]) -> Void) { self.done = done }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done([]) }
    }
}

/// Copies iOS made for Freeband: from the file browser, or from Share in another app.
enum PickedFiles {
    /// Deletes them once they have been read. Never touches a file outside Freeband's own folder.
    static func discard(_ files: [URL]) {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/"
        for file in files where file.resolvingSymlinksInPath().path.hasPrefix(home) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Files shared with Freeband earlier and never read: iOS leaves them in Documents/Inbox.
    static func clearInbox(except kept: URL) {
        let inbox = URL.documentsDirectory.appending(path: "Inbox")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? []
        discard(names.filter { $0 != kept.lastPathComponent }.map { inbox.appending(path: $0) })
    }
}

/// A long job on a file, kept by AppModel so that it goes on, and its result stays, when its
/// screen is left. Apart from AppModel so that its progress redraws only that screen.
@MainActor
final class FileJob<Outcome>: ObservableObject {
    enum State {
        case idle
        /// 0 to 1.
        case running(Double)
        case done(Outcome)
        case failed(String)
    }

    @Published var state = State.idle

    var isRunning: Bool { if case .running = state { true } else { false } }

    /// `explain`: what went wrong, for the screen.
    func run(explain: @escaping (Error) -> String, _ work: @escaping (@escaping @MainActor (Double) -> Void) async throws -> Outcome) {
        guard !isRunning else { return }
        state = .running(0)
        Task {
            do {
                let outcome = try await work { [weak self] share in
                    // A late report must not cover the result.
                    if let self, self.isRunning { self.state = .running(share) }
                }
                state = .done(outcome)
            } catch {
                state = .failed(explain(error))
            }
        }
    }
}

/// What went wrong, under the thing it is about.
struct ProblemLabel: View {
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.low)
        }
        .textStyle(.body)
        .foregroundStyle(.textPrimary)
    }
}
