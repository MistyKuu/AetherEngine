import Foundation

/// How often a session may open a live source again because the source repeated itself.
///
/// The barren-cycle budget starts over with every segment, and a source that sends the same stretch on every
/// connection cuts segments each time. It was opened again without end, a connection every few seconds on an
/// account that may have one.
struct ReplayReopenBudget {
    static let reopens = 3
    static let windowSeconds = 300.0

    private var askedAt: [Double] = []

    mutating func note(now: Double) {
        askedAt = askedAt.filter { now - $0 < Self.windowSeconds } + [now]
    }

    func isSpent(now: Double) -> Bool {
        askedAt.filter { now - $0 < Self.windowSeconds }.count >= Self.reopens
    }
}
