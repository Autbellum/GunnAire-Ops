import Foundation

/// Counts publications between the first QuickBooks request and the local save
/// of the returned ID. An automatic import that ran in between would not
/// recognize the new record and could add a second local copy.
@MainActor
final class QuickBooksPublicationActivity {
    static let shared = QuickBooksPublicationActivity()

    private var running = 0
    var isPublishing: Bool { running > 0 }

    func begin() { running += 1 }
    func end() { running = max(0, running - 1) }
}
