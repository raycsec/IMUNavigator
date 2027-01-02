import Foundation

/// A horizontal movement is authorized by the row state at touch-down. Advancing to a
/// new state invalidates the previous gesture, so one long swipe cannot both reveal
/// and delete, nor can a recycled row consume a gesture begun on another file.
nonisolated struct ArchiveDeleteInteraction<ID: Hashable & Sendable> {
    enum Phase: Equatable {
        case closed, revealed(ID), confirming(ID)
    }
    struct Confirmation {
        fileprivate let id: ID
        fileprivate let generation: UInt64
    }
    struct Touch {
        fileprivate let id: ID
        fileprivate let phase: Phase
        fileprivate let generation: UInt64
    }
    private(set) var phase: Phase = .closed
    private(set) var inFlight: Set<ID> = []
    private var generation: UInt64 = 0

    func active(_ id: ID) -> Bool { phase == .revealed(id) || phase == .confirming(id) }
    func begin(_ id: ID) -> Touch? {
        inFlight.contains(id) ? nil : Touch(id:id, phase:phase, generation:generation)
    }

    /// Positive translations point toward the leading edge in either layout direction.
    /// A commit requires a second independent, sufficiently horizontal swipe.
    mutating func end(_ touch: Touch, id: ID, leading dx: Double, cross dy: Double, width: Double) -> ID? {
        guard id == touch.id, touch.generation == generation, phase == touch.phase,
              !inFlight.contains(id), dx.isFinite, dy.isFinite, width.isFinite, width > 0,
              abs(dx) >= 1.5 * abs(dy) else { return nil }
        let revealDistance = max(34, min(58, width * 0.14))
        if dx <= -revealDistance { reset(); return nil }
        guard dx >= revealDistance else { return nil }
        if !active(id) { reveal(id); return nil }
        guard dx >= max(72, min(130, width * 0.30)) else { return nil }
        return claim(id)
    }

    mutating func reveal(_ id: ID) {
        guard !inFlight.contains(id) else { return }
        advance(to: .revealed(id))
    }
    mutating func arm(_ id: ID) {
        guard !inFlight.contains(id) else { return }
        advance(to: .confirming(id))
    }
    // A queued button/assistive activation cannot inherit a later confirmation, even
    // if search/scroll closes the tray and the very same URL is armed again (ABA).
    func confirmation(for id: ID) -> Confirmation? {
        phase == .confirming(id) ? Confirmation(id:id,generation:generation) : nil
    }
    mutating func confirm(_ selection: Confirmation) -> ID? {
        guard selection.generation == generation, phase == .confirming(selection.id) else { return nil }
        return claim(selection.id)
    }
    mutating func reset() { advance(to: .closed) }
    mutating func finish(_ id: ID) { inFlight.remove(id) }

    private mutating func advance(to next: Phase) {
        generation &+= 1
        phase = next
    }
    private mutating func claim(_ id: ID) -> ID? {
        guard inFlight.insert(id).inserted else { return nil }
        reset()
        return id
    }
}
