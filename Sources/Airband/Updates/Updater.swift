import Foundation

/// What the menu bar shows about updates. Kept so the menu code compiles; in
/// this fork the status is always `.idle`.
enum UpdateStatus: Equatable {
    case idle
    case checking
    case upToDate
    /// Found, not yet downloaded (automatic installs are off, or the check was manual).
    case available(version: String)
    case downloading(version: String, progress: Double?)
    /// Downloaded and staged. It installs on quit, or now via "Install & Restart".
    case readyToInstall(version: String)
    case installing(version: String)
    case failed(message: String)

    var version: String? {
        switch self {
        case .available(let v), .downloading(let v, _), .readyToInstall(let v), .installing(let v):
            return v
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }

    /// True when the menu bar icon should carry the update dot.
    var hasUpdate: Bool { version != nil }
}

/// Updates are disabled in this fork: Sparkle was removed so the app never
/// downloads or installs code on its own. Rebuild from source to update.
@MainActor
final class Updater {
    var onStatusChange: ((UpdateStatus) -> Void)?
    let status: UpdateStatus = .idle
    let isRunning = false
    var hasUpdate: Bool { false }
    var availableVersion: String? { nil }
    var canCheckForUpdates: Bool { false }
    var checksAutomatically: Bool { get { false } set {} }
    var installsAutomatically: Bool { get { false } set {} }

    init() {}

    func checkForUpdates() {}
    func installAndRestart() {}
}
